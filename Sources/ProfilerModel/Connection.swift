import Darwin
import Foundation
import ProfilerRuntime

/// A running profiling build, as published in `<pid>.json`.
public struct ProfilerTarget: Codable, Equatable, Sendable, Identifiable {
  public var app: String
  public var pid: Int32
  public var socket: String
  public var configuration: String
  /// `timeIntervalSince1970` when its server started.
  public var started: Double
  public var id: Int32 { self.pid }

  public init(app: String, pid: Int32, socket: String, configuration: String, started: Double) {
    self.app = app
    self.pid = pid
    self.socket = socket
    self.configuration = configuration
    self.started = started
  }
}

/// Finds the profiling builds running on this machine.
public enum ProfilerDiscovery {
  /// Running profiling builds, newest first. The files of processes that are gone are removed.
  public static func targets(in directory: URL = ProfilerServer.directory) -> [ProfilerTarget] {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    var found: [ProfilerTarget] = []
    for file in files where file.pathExtension == "json" {
      guard let data = try? Data(contentsOf: file), let target = try? JSONDecoder().decode(ProfilerTarget.self, from: data) else { continue }
      // `kill(pid, 0)` only checks: EPERM means it exists but is not ours.
      if kill(target.pid, 0) != 0 && errno != EPERM {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(atPath: target.socket)
        continue
      }
      found.append(target)
    }
    return found.sorted { $0.started > $1.started }
  }
}

public struct ProfilerConnectionError: Error, CustomStringConvertible {
  public var description: String
  public init(_ description: String) { self.description = description }
}

/// A client of a profiling build's socket: sends control requests, receives the recording.
public final class ProfilerConnection: @unchecked Sendable {
  private final class Waiter {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<[String: Any], ProfilerConnectionError>?
    var abandoned = false
  }

  private let socketPath: String
  private let lock = NSLock()
  private let sendLock = NSLock()
  private var fd: Int32 = -1
  private var waiters: [Waiter] = []
  private var connected = false
  private var closedCalled = false
  private var readerThread: Thread?

  /// Data chunks (everything but `reply`), re-framed with their headers, in arrival order on the
  /// reader thread, batched per read. Set before `connect()`.
  public var onData: (@Sendable (Data) -> Void)?
  /// Called once, on the reader thread, when the connection ends (either side closing it).
  public var onClose: (@Sendable () -> Void)?

  public init(socketPath: String) {
    self.socketPath = socketPath
  }

  public convenience init(target: ProfilerTarget) {
    self.init(socketPath: target.socket)
  }

  public var isConnected: Bool { self.lock.withLock { self.connected } }

  public func connect() throws {
    if self.isConnected { return }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw ProfilerConnectionError("socket: \(String(cString: strerror(errno)))") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard self.socketPath.utf8.count < capacity else {
      Darwin.close(descriptor)
      throw ProfilerConnectionError("socket path too long: \(self.socketPath)")
    }
    let path = self.socketPath
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: path.utf8)
      raw[path.utf8.count] = 0
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard result == 0 else {
      let message = String(cString: strerror(errno))
      Darwin.close(descriptor)
      throw ProfilerConnectionError("connect \(self.socketPath): \(message)")
    }
    var on: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    self.lock.withLock {
      self.fd = descriptor
      self.connected = true
      self.closedCalled = false
    }
    let thread = Thread { [self] in self.readLoop(descriptor) }
    thread.name = "Profiler connection"
    thread.qualityOfService = .userInitiated
    self.lock.withLock { self.readerThread = thread }
    thread.start()
  }

  /// Sends a control request and waits up to `timeout` seconds for its reply. Not for the reader
  /// thread (`onData`, `onClose`).
  public func request(_ op: String, _ arguments: [String: Any] = [:], timeout: TimeInterval = 5) throws -> [String: Any] {
    guard self.isConnected else { throw ProfilerConnectionError("not connected") }
    if Thread.current === self.lock.withLock({ self.readerThread }) {
      throw ProfilerConnectionError("request called on the reader thread")
    }
    var body = arguments
    body["op"] = op
    let json = try JSONSerialization.data(withJSONObject: body)
    var out: [UInt8] = []
    ProfilerFormat.appendChunk(.control, payload: Array(json), to: &out)

    let waiter = Waiter()
    // The waiter joins the queue and its request goes out under one lock, so replies (in order)
    // match requests.
    try self.sendLock.withLock {
      self.lock.withLock { self.waiters.append(waiter) }
      do {
        try self.send(out)
      } catch {
        self.lock.withLock { self.waiters.removeAll { $0 === waiter } }
        throw error
      }
    }
    if waiter.semaphore.wait(timeout: .now() + timeout) == .timedOut {
      // Stays queued, so a late reply is matched to it and dropped, not given to the next request.
      self.lock.withLock { waiter.abandoned = true }
      throw ProfilerConnectionError("\(op): no reply in \(timeout) s")
    }
    switch self.lock.withLock({ waiter.result }) {
    case .success(let reply)?: return reply
    case .failure(let error)?: throw error
    case nil: throw ProfilerConnectionError("\(op): no reply")
    }
  }

  /// Closes the connection. `onClose` is called as the reader thread ends.
  public func close() {
    let descriptor = self.lock.withLock { () -> Int32 in
      self.connected = false
      return self.fd
    }
    if descriptor >= 0 { shutdown(descriptor, SHUT_RDWR) }
  }

  private func send(_ bytes: [UInt8]) throws {
    let descriptor = self.lock.withLock { self.fd }
    try bytes.withUnsafeBytes { raw in
      var sent = 0
      while sent < raw.count {
        let n = Darwin.write(descriptor, raw.baseAddress! + sent, raw.count - sent)
        if n < 0 {
          if errno == EINTR { continue }
          throw ProfilerConnectionError("write: \(String(cString: strerror(errno)))")
        }
        sent += n
      }
    }
  }

  private func readLoop(_ descriptor: Int32) {
    var pending: [UInt8] = []
    var block = [UInt8](repeating: 0, count: 256 * 1024)
    while true {
      let n = read(descriptor, &block, block.count)
      if n < 0 && errno == EINTR { continue }
      if n <= 0 { break }
      pending.append(contentsOf: block[0..<n])
      var batch = Data()
      let consumed = pending.withUnsafeBytes { raw in
        ProfilerFormat.forEachChunk(in: raw) { kind, rawKind, payload in
          if kind == .reply {
            self.deliver(Data(payload))
          } else {
            var header = Data()
            withUnsafeBytes(of: rawKind.littleEndian) { header.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(payload.count).littleEndian) { header.append(contentsOf: $0) }
            batch.append(header)
            batch.append(contentsOf: payload)
          }
        }
      }
      pending.removeFirst(consumed)
      if !batch.isEmpty { self.onData?(batch) }
    }
    self.finish(descriptor)
  }

  private func deliver(_ payload: Data) {
    let reply = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
    let waiter = self.lock.withLock { () -> Waiter? in
      self.waiters.isEmpty ? nil : self.waiters.removeFirst()
    }
    guard let waiter else { return }
    self.lock.withLock { waiter.result = .success(reply) }
    waiter.semaphore.signal()
  }

  private func finish(_ descriptor: Int32) {
    let (waiters, callClose) = self.lock.withLock { () -> ([Waiter], Bool) in
      self.connected = false
      self.fd = -1
      let w = self.waiters
      self.waiters.removeAll()
      let first = !self.closedCalled
      self.closedCalled = true
      for waiter in w { waiter.result = .failure(ProfilerConnectionError("connection closed")) }
      return (w, first)
    }
    Darwin.close(descriptor)
    for waiter in waiters { waiter.semaphore.signal() }
    if callClose { self.onClose?() }
  }
}
