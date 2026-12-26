import Foundation
import Darwin

/// A persistent, newline-delimited JSON connection to an explicitly enabled local app.
public final class AutomationConnection: @unchecked Sendable {
  private var descriptor: Int32
  private var pending = Data()
  private let lock = NSLock()
  public init(path: String, timeout: Int = 30) throws {
    descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw AutomationError("connection", "Cannot allocate local socket") }
    var noSignal: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var duration = timeval(tv_sec: timeout, tv_usec: 0)
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &duration, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &duration, socklen_t(MemoryLayout<timeval>.size))
    do {
      var address = try socketAddress(path)
      let result = withUnsafePointer(to: &address) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
      }
      guard result == 0 else { throw AutomationError("disconnected", "The app session is no longer reachable") }
    } catch { Darwin.close(descriptor); descriptor = -1; throw error }
  }
  deinit { if descriptor >= 0 { Darwin.close(descriptor) } }
  public func call(_ request: AutomationValue) throws -> AutomationValue {
    try lock.withLock {
      try sendJSON(request, to: descriptor)
      guard let response = try receiveJSON(from: descriptor, pending: &pending) else {
        throw AutomationError("disconnected", "The app closed the connection")
      }
      return response
    }
  }
}

public enum AutomationDiscovery {
  public static var directory: URL { URL(fileURLWithPath: "/tmp/metalgraphics-automation-\(getuid())", isDirectory: true) }
  /// The automation sessions running now (agent links and Agent apps are not sessions: see
  /// `agentLinks()` and `agentApps()`).
  public static func sessions() -> [AutomationValue] {
    published().filter { $0["mode"].string != "agent-link" && $0["mode"].string != "agent-app" }
  }

  /// The Agent apps running now (mode "agent-app"), for an app that wants one to connect to it.
  public static func agentApps() -> [AutomationValue] {
    published().filter { $0["mode"].string == "agent-app" }
  }

  /// The apps serving an agent link now (mode "agent-link"), for the Agent app.
  public static func agentLinks() -> [AutomationValue] {
    published().filter { $0["mode"].string == "agent-link" }
  }

  private static func published() -> [AutomationValue] {
    guard let paths = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
    return paths.filter { $0.pathExtension == "json" }.compactMap { url in
      guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(AutomationValue.self, from: data),
            let pid = value["pid"].number, pid > 0, pid <= Double(Int32.max), kill(Int32(pid), 0) == 0 else { return nil }
      return value
    }.sorted { ($0["session"].string ?? "") < ($1["session"].string ?? "") }
  }
}

/// Local user-only listener. Requests across connections execute serially in arrival order.
public final class AutomationSocketServer: @unchecked Sendable {
  public let metadata: AutomationValue
  private let descriptor: Int32
  private let socketPath: String
  private let metadataURL: URL?
  private let handler: @Sendable (AutomationValue) async -> AutomationValue

  /// A private listener at `socketPath`, published nowhere: only a process told the path (and
  /// any token the handler checks) connects. Used for an agent's tool bridge.
  public init(socketPath: String, handler: @escaping @Sendable (AutomationValue) async -> AutomationValue) throws {
    self.handler = handler
    self.socketPath = socketPath
    metadataURL = nil
    metadata = [:]
    unlink(socketPath)
    descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw AutomationError("connection", "Cannot allocate local listener") }
    do {
      var address = try socketAddress(socketPath)
      let result = withUnsafePointer(to: &address) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
      }
      guard result == 0, listen(descriptor, 4) == 0 else { throw AutomationError("connection", "Cannot bind local listener") }
      chmod(socketPath, 0o600)
    } catch { Darwin.close(descriptor); unlink(socketPath); throw error }
    DispatchQueue.global(qos: .userInitiated).async { [self] in acceptConnections() }
  }
  private let requests = DispatchQueue(label: "MetalGraphics automation requests")
  private let state = NSLock()
  private var stopped = false
  private var clients: Set<Int32> = []

  public init(app: String, mode: String, handler: @escaping @Sendable (AutomationValue) async -> AutomationValue) throws {
    self.handler = handler
    let directory = AutomationDiscovery.directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(directory.path, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFDIR,
          info.st_mode & 0o077 == 0 else { throw AutomationError("permissions", "Automation directory must be owned by this user with mode 0700") }
    let session = UUID().uuidString.lowercased()
    socketPath = directory.appendingPathComponent(session + ".sock").path
    let metadataURL = directory.appendingPathComponent(session + ".json")
    self.metadataURL = metadataURL
    metadata = ["session": .string(session), "app": .string(app), "mode": .string(mode),
                "pid": .number(Double(getpid())), "socket": .string(socketPath),
                "launchID": .string(ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_LAUNCH_ID"] ?? ""),
                // Where an MCP launch keeps the app's log and documents, and the suite its
                // preferences are kept in: any MCP server can read the log or close it later.
                "directory": .string(ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_TEMP"] ?? ""),
                "preferences": .string(ProcessInfo.processInfo.environment["METALGRAPHICS_DEFAULTS_SUITE"] ?? "")]
    descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw AutomationError("connection", "Cannot allocate local listener") }
    do {
      var address = try socketAddress(socketPath)
      let result = withUnsafePointer(to: &address) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
      }
      guard result == 0, listen(descriptor, 8) == 0 else { throw AutomationError("connection", "Cannot bind local automation listener") }
      chmod(socketPath, 0o600)
      try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
      chmod(metadataURL.path, 0o600)
    } catch { Darwin.close(descriptor); unlink(socketPath); throw error }
    DispatchQueue.global(qos: .userInitiated).async { [self] in acceptConnections() }
  }

  public func stop() {
    state.lock()
    guard !stopped else { state.unlock(); return }
    stopped = true
    shutdown(descriptor, SHUT_RDWR)
    Darwin.close(descriptor)
    for client in clients { shutdown(client, SHUT_RDWR) }
    state.unlock()
    unlink(socketPath)
    if let metadataURL { try? FileManager.default.removeItem(at: metadataURL) }
  }

  private func acceptConnections() {
    while !state.withLock({ stopped }) {
      let client = accept(descriptor, nil, nil)
      if client < 0 { if errno == EINTR { continue }; break }
      var uid: uid_t = 0, gid: gid_t = 0
      guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { Darwin.close(client); continue }
      var noSignal: Int32 = 1
      setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
      let accepted = state.withLock { () -> Bool in
        guard !stopped, clients.count < 16 else { return false }
        clients.insert(client)
        return true
      }
      guard accepted else { Darwin.close(client); continue }
      DispatchQueue.global(qos: .userInitiated).async { [self] in serve(client) }
    }
  }

  private func serve(_ client: Int32) {
    defer { state.withLock { _ = clients.remove(client) }; Darwin.close(client) }
    var pending = Data()
    do {
      while let request = try receiveJSON(from: client, pending: &pending) {
        // Only a socket worker blocks. AppKit and window threads remain available to the handler.
        requests.sync {
          let done = DispatchSemaphore(value: 0)
          Task {
            let response = await handler(request)
            try? sendJSON(response, to: client)
            done.signal()
          }
          done.wait()
        }
      }
    } catch { /* A disconnected or malformed client releases its connection. */ }
  }
}

private func socketAddress(_ path: String) throws -> sockaddr_un {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(path.utf8) + [0]
  guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw AutomationError("path", "Local socket path is too long") }
  withUnsafeMutableBytes(of: &address.sun_path) { target in target.copyBytes(from: bytes) }
  address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
  return address
}

private func sendJSON(_ value: AutomationValue, to descriptor: Int32) throws {
  var data = try JSONEncoder().encode(value)
  data.append(10)
  try data.withUnsafeBytes { bytes in
    var offset = 0
    while offset < bytes.count {
      let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { throw AutomationError("disconnected", "Socket write failed") }
      offset += count
    }
  }
}

private func receiveJSON(from descriptor: Int32, pending: inout Data) throws -> AutomationValue? {
  var buffer = [UInt8](repeating: 0, count: 16_384)
  // How much of `pending` is known not to hold the end of a message. A picture of a window arrives in hundreds of pieces: looked through from the start after each, it took seconds.
  var searched = 0
  while true {
    if let newline = pending[(pending.startIndex + searched)...].firstIndex(of: 10) {
      let line = pending[..<newline]
      let value = try JSONDecoder().decode(AutomationValue.self, from: line)
      pending.removeSubrange(...newline)
      return value
    }
    searched = pending.count
    guard searched < 64 * 1024 * 1024 else { throw AutomationError("size", "Automation message exceeds 64 MiB") }
    let count = Darwin.read(descriptor, &buffer, buffer.count)
    if count == 0 { return nil }
    if count < 0, errno == EINTR { continue }
    guard count > 0 else { throw AutomationError("timeout", "The app did not respond before the connection deadline; inspect state before retrying a mutation") }
    pending.append(contentsOf: buffer.prefix(count))
  }
}
