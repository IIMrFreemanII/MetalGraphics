import Darwin
import XCTest
@testable import ProfilerRuntime

/// A minimal client of the profiler socket, for the server's tests.
final class RawClient {
  let fd: Int32
  /// Every non-reply chunk received, framed.
  private(set) var data = Data()
  private(set) var replies: [[String: Any]] = []
  private var pending: [UInt8] = []

  init(path: String) throws {
    self.fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: path.utf8)
      raw[path.utf8.count] = 0
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafePointer(to: &address) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(self.fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    if result != 0 { throw NSError(domain: "RawClient", code: Int(errno)) }
  }

  deinit { close(self.fd) }

  func send(_ body: [String: Any]) {
    var out: [UInt8] = []
    ProfilerFormat.appendChunk(.control, payload: Array((try? JSONSerialization.data(withJSONObject: body)) ?? Data()), to: &out)
    _ = out.withUnsafeBytes { write(self.fd, $0.baseAddress, $0.count) }
  }

  /// Reads for up to `timeout` seconds until `done` holds.
  @discardableResult
  func pump(timeout: TimeInterval = 2, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    var block = [UInt8](repeating: 0, count: 65_536)
    while !done() {
      let remaining = deadline.timeIntervalSinceNow
      if remaining <= 0 { return false }
      var pfd = pollfd(fd: self.fd, events: Int16(POLLIN), revents: 0)
      if poll(&pfd, 1, Int32(min(remaining, 0.05) * 1000) + 1) <= 0 { continue }
      let n = read(self.fd, &block, block.count)
      if n <= 0 { return done() }
      self.pending.append(contentsOf: block[0..<n])
      let consumed = self.pending.withUnsafeBytes { raw in
        ProfilerFormat.forEachChunk(in: raw) { kind, rawKind, payload in
          if kind == .reply {
            if let object = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any] { self.replies.append(object) }
          } else {
            self.data.append(contentsOf: withUnsafeBytes(of: rawKind.littleEndian) { Array($0) })
            self.data.append(contentsOf: withUnsafeBytes(of: UInt32(payload.count).littleEndian) { Array($0) })
            self.data.append(contentsOf: payload)
          }
        }
      }
      self.pending.removeFirst(consumed)
    }
    return true
  }

  /// Sends `body` and waits for its reply.
  func call(_ body: [String: Any]) -> [String: Any]? {
    let before = self.replies.count
    self.send(body)
    self.pump { self.replies.count > before }
    return self.replies.count > before ? self.replies[before] : nil
  }
}

final class ProfilerServerTests: XCTestCase {
  var directory: URL!

  override func setUp() {
    super.setUp()
    // Short, because a socket path must fit in 104 bytes.
    self.directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pst\(UInt32.random(in: 0..<1_000_000))")
  }

  override func tearDown() {
    ProfilerRecorder.shared.stop()
    ProfilerServer.stop()
    try? FileManager.default.removeItem(at: self.directory)
    super.tearDown()
  }

  /// `METALGRAPHICS_PROFILER_DIRECTORY` moves where builds publish (and the Profiler looks):
  /// an isolated Profiler finds the apps it launches.
  func testTheDirectoryFollowsTheEnvironment() {
    let saved = ProcessInfo.processInfo.environment["METALGRAPHICS_PROFILER_DIRECTORY"]
    defer {
      if let saved { setenv("METALGRAPHICS_PROFILER_DIRECTORY", saved, 1) } else { unsetenv("METALGRAPHICS_PROFILER_DIRECTORY") }
    }
    unsetenv("METALGRAPHICS_PROFILER_DIRECTORY")
    XCTAssertEqual(ProfilerServer.directory.path, "/tmp/metalgraphics-profiler-\(getuid())")
    setenv("METALGRAPHICS_PROFILER_DIRECTORY", "/tmp/mgp-isolated", 1)
    XCTAssertEqual(ProfilerServer.directory.path, "/tmp/mgp-isolated")
    setenv("METALGRAPHICS_PROFILER_DIRECTORY", "", 1)
    XCTAssertEqual(ProfilerServer.directory.path, "/tmp/metalgraphics-profiler-\(getuid())", "empty is unset")
  }

  func testPublishesItsFilesAndRemovesThemOnStop() throws {
    try ProfilerServer.start(app: "ServerTest", directory: self.directory)
    let pid = getpid()
    let json = self.directory.appendingPathComponent("\(pid).json")
    let socket = self.directory.appendingPathComponent("\(pid).sock")
    XCTAssertTrue(FileManager.default.fileExists(atPath: socket.path))
    XCTAssertEqual(ProfilerServer.socketPath, socket.path)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
    XCTAssertEqual(object["app"] as? String, "ServerTest")
    XCTAssertEqual(object["pid"] as? Int, Int(pid))
    XCTAssertEqual(object["socket"] as? String, socket.path)
    XCTAssertNotNil(object["configuration"] as? String)
    XCTAssertNotNil(object["started"] as? Double)
    let mode = try FileManager.default.attributesOfItem(atPath: self.directory.path)[.posixPermissions] as? Int
    XCTAssertEqual(mode, 0o700)

    // Starting again does nothing.
    try ProfilerServer.start(app: "Other", directory: self.directory)
    XCTAssertEqual(ProfilerServer.socketPath, socket.path)

    ProfilerServer.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: json.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path))
    XCTAssertNil(ProfilerServer.socketPath)
  }

  func testHelloStartMarkStopAndUnknownOp() throws {
    try ProfilerServer.start(app: "ServerTest", directory: self.directory)
    let client = try RawClient(path: try XCTUnwrap(ProfilerServer.socketPath))

    let hello = try XCTUnwrap(client.call(["op": "hello"]))
    XCTAssertEqual(hello["app"] as? String, "ServerTest")
    XCTAssertEqual(hello["pid"] as? Int, Int(getpid()))
    XCTAssertEqual(hello["compiledIn"] as? Bool, Profiler.isCompiledIn)
    XCTAssertEqual(hello["recording"] as? Bool, false)

    let unknown = try XCTUnwrap(client.call(["op": "frobnicate"]))
    XCTAssertEqual(unknown["error"] as? String, "unknown op frobnicate")

    let started = try XCTUnwrap(client.call(["op": "start", "sampler": false, "allocations": false]))
    XCTAssertEqual(started["ok"] as? Bool, true)
    // The reply comes before the recording starts: wait for its `hello` before emitting. `start`
    // writes the `hello` just before it sets the flag, so wait for the flag too: under load the
    // client can read the one before the other is set.
    XCTAssertTrue(client.pump { !Decoded(client.data).hellos.isEmpty && ProfilerRecorder.shared.isRecording })
    XCTAssertTrue(ProfilerRecorder.shared.isRecording)
    ProfilerRecorder.shared.registerCurrentThread(name: nil, sampled: false)
    ProfilerRecorder.shared.emit(.mark, "fromTest")
    XCTAssertTrue(client.pump { Decoded(client.data).names(.mark).contains("fromTest") }, "no events chunk with the mark")
    XCTAssertEqual(Decoded(client.data).hellos.first?.app, "ServerTest")

    let again = try XCTUnwrap(client.call(["op": "hello"]))
    XCTAssertEqual(again["recording"] as? Bool, true)

    let stopped = try XCTUnwrap(client.call(["op": "stop"]))
    XCTAssertEqual(stopped["ok"] as? Bool, true)
    XCTAssertTrue(client.pump { Decoded(client.data).ended })
    XCTAssertFalse(ProfilerRecorder.shared.isRecording)

    // The images op queues an images chunk while recording.
    _ = client.call(["op": "start", "sampler": false, "allocations": false])
    client.pump { Decoded(client.data).hellos.count >= 2 }
    XCTAssertEqual(client.call(["op": "images"])?["ok"] as? Bool, true)
    XCTAssertTrue(client.pump { self.containsChunk(.images, in: client.data) })
  }

  func testADisconnectStopsItsRecording() throws {
    try ProfilerServer.start(app: "ServerTest", directory: self.directory)
    do {
      let client = try RawClient(path: try XCTUnwrap(ProfilerServer.socketPath))
      _ = client.call(["op": "start", "sampler": false, "allocations": false])
      client.pump { !Decoded(client.data).hellos.isEmpty }
      XCTAssertTrue(ProfilerRecorder.shared.isRecording)
    }
    let deadline = Date().addingTimeInterval(2)
    while ProfilerRecorder.shared.isRecording, Date() < deadline { usleep(10_000) }
    XCTAssertFalse(ProfilerRecorder.shared.isRecording)
  }

  func testANewClientReplacesTheOldOne() throws {
    try ProfilerServer.start(app: "ServerTest", directory: self.directory)
    let path = try XCTUnwrap(ProfilerServer.socketPath)
    let first = try RawClient(path: path)
    _ = first.call(["op": "start", "sampler": false, "allocations": false])
    first.pump { !Decoded(first.data).hellos.isEmpty }
    XCTAssertTrue(ProfilerRecorder.shared.isRecording)
    let second = try RawClient(path: path)
    XCTAssertEqual(second.call(["op": "hello"])?["app"] as? String, "ServerTest")
    // The first client's recording ended with it.
    let deadline = Date().addingTimeInterval(2)
    while ProfilerRecorder.shared.isRecording, Date() < deadline { usleep(10_000) }
    XCTAssertFalse(ProfilerRecorder.shared.isRecording)
  }

  private func containsChunk(_ wanted: ProfilerChunkKind, in data: Data) -> Bool {
    var found = false
    data.withUnsafeBytes { raw in
      ProfilerFormat.forEachChunk(in: raw) { kind, _, _ in if kind == wanted { found = true } }
    }
    return found
  }
}
