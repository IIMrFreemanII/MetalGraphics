import Darwin
import Foundation

/// The profiler socket a profiling build serves, so the Profiler can find and attach to it.
/// docs/Profiler.md ▸ Transport.
///
/// The app publishes `<pid>.json` (its name and socket) and listens on `<pid>.sock`. One client
/// at a time: the Profiler sends `control` chunks (JSON with an `op`), the app answers each with
/// one `reply` chunk, and a recording's chunks go out on the same connection. Ops: `hello`,
/// `start` (`sampler`, `allocations`, `samplerHz`), `stop`, `tree`, `images`.
public enum ProfilerServer {
  /// Where running profiling builds publish `<pid>.json` (their socket and name):
  /// `METALGRAPHICS_PROFILER_DIRECTORY` (an isolated folder: a Profiler launched for automation
  /// and the apps it launches share it), else `/tmp/metalgraphics-profiler-<uid>`.
  public static var directory: URL {
    if let path = ProcessInfo.processInfo.environment["METALGRAPHICS_PROFILER_DIRECTORY"], !path.isEmpty {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    return URL(fileURLWithPath: "/tmp/metalgraphics-profiler-\(getuid())", isDirectory: true)
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var core: ServerCore?
  nonisolated(unsafe) private static var exitHookInstalled = false

  /// Serves the socket when profiling is compiled in, unless `METALGRAPHICS_PROFILER=0` (and
  /// never under XCTest). Called once at launch by the window host; later calls do nothing.
  public static func startIfEnabled(app: String) {
    guard Profiler.isCompiledIn,
      ProcessInfo.processInfo.environment["METALGRAPHICS_PROFILER"] != "0",
      NSClassFromString("XCTestCase") == nil
    else { return }
    try? self.start(app: app)
  }

  /// Serves the socket in `directory` whatever the flag says (tests use a temporary directory).
  /// Does nothing while already serving.
  public static func start(app: String, directory: URL = ProfilerServer.directory) throws {
    try self.lock.withLock {
      if self.core != nil { return }
      let recorder = ProfilerRecorder.shared
      recorder.appName = app
      ProfilerSampler.install()
      ProfilerAllocations.install()
      if pthread_main_np() != 0 { recorder.registerCurrentThread(name: nil, sampled: true) }
      self.core = try ServerCore(app: app, directory: directory)
      if !self.exitHookInstalled {
        self.exitHookInstalled = true
        atexit { ProfilerServer.removeFilesAtExit() }
      }
    }
  }

  /// Stops serving: ends the recording this server started, closes the sockets, removes the files.
  public static func stop() {
    let core = self.lock.withLock { () -> ServerCore? in
      let c = self.core
      self.core = nil
      return c
    }
    core?.shutdown()
  }

  /// The socket being served, if any.
  public static var socketPath: String? { self.lock.withLock { self.core?.socketPath } }

  private static func removeFilesAtExit() {
    // At exit another thread may hold the lock; the files matter more than a clean state.
    let core = self.core
    core?.removeFiles()
  }
}

/// A listening socket, its published files and its client.
private final class ServerCore: @unchecked Sendable {
  let app: String
  let socketPath: String
  let jsonPath: String
  private var listenFD: Int32 = -1
  private let stateLock = NSLock()
  private var stopping = false
  private var client: ClientSession?

  init(app: String, directory: URL) throws {
    self.app = app
    let pid = getpid()
    let socketPath = directory.appendingPathComponent("\(pid).sock").path
    self.socketPath = socketPath
    self.jsonPath = directory.appendingPathComponent("\(pid).json").path

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    unlink(socketPath)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ProfilerServerError("socket: \(String(cString: strerror(errno)))") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard socketPath.utf8.count < capacity else {
      close(fd)
      throw ProfilerServerError("socket path too long: \(socketPath)")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: socketPath.utf8)
      raw[socketPath.utf8.count] = 0
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0, listen(fd, 4) == 0 else {
      let message = String(cString: strerror(errno))
      close(fd)
      throw ProfilerServerError("bind \(socketPath): \(message)")
    }
    chmod(socketPath, 0o600)
    self.listenFD = fd

    let info: [String: Any] = [
      "app": app, "pid": Int(pid), "socket": socketPath,
      "configuration": ProfilerRecorder.shared.configuration, "started": Date().timeIntervalSince1970,
    ]
    let json = try JSONSerialization.data(withJSONObject: info, options: [.sortedKeys])
    try json.write(to: URL(fileURLWithPath: self.jsonPath), options: .atomic)

    let thread = Thread { [self] in self.acceptLoop(fd) }
    thread.name = "Profiler server"
    thread.qualityOfService = .utility
    thread.start()
  }

  private func acceptLoop(_ fd: Int32) {
    defer { close(fd) }
    while !self.isStopping {
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pfd, 1, 100)
      if ready <= 0 { continue }
      let connection = accept(fd, nil, nil)
      if connection < 0 { continue }
      var on: Int32 = 1
      setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
      let session = ClientSession(fd: connection, core: self)
      // A new client replaces the current one.
      let old = self.stateLock.withLock { () -> ClientSession? in
        let o = self.client
        self.client = session
        return o
      }
      old?.cancel()
      let thread = Thread { session.serve() }
      thread.name = "Profiler client"
      thread.qualityOfService = .utility
      thread.start()
    }
  }

  var isStopping: Bool { self.stateLock.withLock { self.stopping } }

  func sessionEnded(_ session: ClientSession) {
    self.stateLock.withLock { if self.client === session { self.client = nil } }
  }

  func shutdown() {
    let session = self.stateLock.withLock { () -> ClientSession? in
      self.stopping = true
      return self.client
    }
    session?.cancel()
    self.removeFiles()
  }

  func removeFiles() {
    unlink(self.socketPath)
    unlink(self.jsonPath)
  }
}

private struct ProfilerServerError: Error, CustomStringConvertible {
  var description: String
  init(_ description: String) { self.description = description }
}

/// One connected client: reads its control chunks and is the sink of the recording it starts.
private final class ClientSession: ProfilerSink, @unchecked Sendable {
  let fd: Int32
  unowned let core: ServerCore
  /// Replies and sink writes share this lock, so chunks never interleave.
  private let writeLock = NSLock()
  private var broken = false
  private let stateLock = NSLock()
  private var cancelled = false
  private var recording = false

  init(fd: Int32, core: ServerCore) {
    self.fd = fd
    self.core = core
  }

  private var isCancelled: Bool { self.stateLock.withLock { self.cancelled } }

  /// Ends this session from outside: stops its recording and wakes its reader.
  func cancel() {
    self.stateLock.withLock { self.cancelled = true }
    self.stopRecordingIfOurs()
    shutdown(self.fd, SHUT_RDWR)
  }

  private func stopRecordingIfOurs() {
    let ours = self.stateLock.withLock { () -> Bool in
      let r = self.recording
      self.recording = false
      return r
    }
    // Only the recording into this session: another client may have started one since.
    if ours { ProfilerRecorder.shared.stop(only: self) }
  }

  // MARK: ProfilerSink

  func write(_ bytes: UnsafeRawBufferPointer) {
    self.writeLock.withLock {
      guard !self.broken else { return }
      var sent = 0
      while sent < bytes.count {
        let n = Darwin.write(self.fd, bytes.baseAddress! + sent, bytes.count - sent)
        if n < 0 {
          if errno == EINTR { continue }
          if errno == EAGAIN || errno == ENOBUFS {
            usleep(1000)
            continue
          }
          self.broken = true
          return
        }
        sent += n
      }
    }
  }

  /// The recording ending does not end the connection.
  func close() {}

  // MARK: Serving

  func serve() {
    var pending: [UInt8] = []
    var block = [UInt8](repeating: 0, count: 65_536)
    while !self.isCancelled, !self.core.isStopping {
      var pfd = pollfd(fd: self.fd, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pfd, 1, 100)
      if ready < 0 {
        if errno == EINTR { continue }
        break
      }
      if ready == 0 { continue }
      let n = read(self.fd, &block, block.count)
      if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
      if n <= 0 { break }
      pending.append(contentsOf: block[0..<n])
      let consumed = pending.withUnsafeBytes { raw in
        ProfilerFormat.forEachChunk(in: raw) { kind, _, payload in
          if kind == .control { self.handle(Data(payload)) }
        }
      }
      pending.removeFirst(consumed)
    }
    self.stopRecordingIfOurs()
    Darwin.close(self.fd)
    self.core.sessionEnded(self)
  }

  private func handle(_ payload: Data) {
    guard let request = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any], let op = request["op"] as? String else {
      self.reply(["error": "malformed request"])
      return
    }
    let recorder = ProfilerRecorder.shared
    switch op {
    case "hello":
      self.reply([
        "app": recorder.appName, "pid": Int(getpid()), "configuration": recorder.configuration,
        "compiledIn": Profiler.isCompiledIn, "recording": recorder.isRecording,
      ])
    case "start":
      let options = ProfilerRecorder.Options(
        sampler: request["sampler"] as? Bool ?? true, samplerHz: request["samplerHz"] as? Int ?? 1000,
        allocations: request["allocations"] as? Bool ?? true)
      // The reply first, so the client sees it ahead of the recording's `hello` chunk.
      self.reply(["ok": true])
      self.stateLock.withLock { self.recording = true }
      recorder.start(sink: self, options: options)
      recorder.treeRequest?()
    case "stop":
      self.stopRecordingIfOurs()
      self.reply(["ok": true])
    case "tree":
      recorder.treeRequest?()
      self.reply(["ok": true])
    case "images":
      recorder.enqueueChunk(ProfilerImages.chunk())
      self.reply(["ok": true])
    default:
      self.reply(["error": "unknown op \(op)"])
    }
  }

  private func reply(_ object: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    var out: [UInt8] = []
    ProfilerFormat.appendChunk(.reply, payload: Array(data), to: &out)
    out.withUnsafeBytes { self.write($0) }
  }
}
