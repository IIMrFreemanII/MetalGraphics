import XCTest
import ProfilerRuntime
@testable import ProfilerModel

/// Collects what a connection delivers.
private final class Collector: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  private var closed = false

  func add(_ more: Data) { self.lock.withLock { self.data.append(more) } }
  func close() { self.lock.withLock { self.closed = true } }
  var isClosed: Bool { self.lock.withLock { self.closed } }

  /// The chunk kinds seen so far, and the names of the mark events (via the string table).
  var summary: (kinds: [ProfilerChunkKind], marks: [String]) {
    let bytes = self.lock.withLock { self.data }
    var kinds: [ProfilerChunkKind] = []
    var strings: [UInt32: String] = [:]
    var markNames: [UInt32] = []
    bytes.withUnsafeBytes { raw in
      ProfilerFormat.forEachChunk(in: raw) { kind, _, payload in
        guard let kind else { return }
        kinds.append(kind)
        if kind == .string {
          let n = ProfilerFormat.named(payload)
          strings[n.id] = n.text
        } else if kind == .events {
          for event in ProfilerFormat.events(in: payload).events where event.kind == ProfilerEventKind.mark.rawValue {
            markNames.append(event.name)
          }
        }
      }
    }
    return (kinds, markNames.compactMap { strings[$0] })
  }

  func wait(timeout: TimeInterval = 2, _ done: (Collector) -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !done(self) {
      if Date() > deadline { return false }
      usleep(5_000)
    }
    return true
  }
}

final class ConnectionTests: XCTestCase {
  var directory: URL!

  override func setUp() {
    super.setUp()
    self.directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pct\(UInt32.random(in: 0..<1_000_000))")
  }

  override func tearDown() {
    ProfilerRecorder.shared.stop()
    ProfilerServer.stop()
    try? FileManager.default.removeItem(at: self.directory)
    super.tearDown()
  }

  func testDiscoversConnectsAndStreamsARecording() throws {
    try ProfilerServer.start(app: "ConnectionTest", directory: self.directory)
    let targets = ProfilerDiscovery.targets(in: self.directory)
    XCTAssertEqual(targets.count, 1)
    let target = try XCTUnwrap(targets.first)
    XCTAssertEqual(target.app, "ConnectionTest")
    XCTAssertEqual(target.pid, getpid())
    XCTAssertEqual(target.id, getpid())

    let collector = Collector()
    let connection = ProfilerConnection(target: target)
    connection.onData = { collector.add($0) }
    connection.onClose = { collector.close() }
    XCTAssertFalse(connection.isConnected)
    try connection.connect()
    XCTAssertTrue(connection.isConnected)

    XCTAssertEqual(try connection.request("hello")["app"] as? String, "ConnectionTest")
    XCTAssertEqual(try connection.request("start", ["sampler": false, "allocations": false])["ok"] as? Bool, true)
    // The reply comes before the recording starts: wait for its `hello` before emitting.
    XCTAssertTrue(collector.wait { $0.summary.kinds.contains(.hello) })
    ProfilerRecorder.shared.registerCurrentThread(name: nil, sampled: false)
    ProfilerRecorder.shared.emit(.mark, "fromConnectionTest")
    XCTAssertTrue(collector.wait { $0.summary.marks.contains("fromConnectionTest") })
    XCTAssertTrue(collector.summary.kinds.contains(.hello))

    XCTAssertEqual(try connection.request("stop")["ok"] as? Bool, true)
    XCTAssertTrue(collector.wait { $0.summary.kinds.contains(.end) })
    XCTAssertEqual(try connection.request("nope")["error"] as? String, "unknown op nope")

    connection.close()
    XCTAssertTrue(collector.wait { $0.isClosed })
    XCTAssertFalse(connection.isConnected)
    XCTAssertThrowsError(try connection.request("hello"))
  }

  func testConnectingToNothingThrows() {
    let connection = ProfilerConnection(socketPath: self.directory.appendingPathComponent("none.sock").path)
    XCTAssertThrowsError(try connection.connect()) { error in
      XCTAssertTrue(error is ProfilerConnectionError)
    }
  }

  func testTheServerGoingAwayClosesTheConnectionAndFailsRequests() throws {
    try ProfilerServer.start(app: "ConnectionTest", directory: self.directory)
    let collector = Collector()
    let connection = ProfilerConnection(socketPath: try XCTUnwrap(ProfilerServer.socketPath))
    connection.onClose = { collector.close() }
    try connection.connect()
    XCTAssertEqual(try connection.request("hello")["app"] as? String, "ConnectionTest")
    ProfilerServer.stop()
    XCTAssertTrue(collector.wait { $0.isClosed })
    XCTAssertThrowsError(try connection.request("hello"))
  }

  func testDiscoveryRemovesTheFilesOfDeadProcesses() throws {
    try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    let json = self.directory.appendingPathComponent("999999.json")
    let socket = self.directory.appendingPathComponent("999999.sock")
    let stale = ProfilerTarget(app: "Gone", pid: 999_999, socket: socket.path, configuration: "debug", started: 1)
    try JSONEncoder().encode(stale).write(to: json)
    FileManager.default.createFile(atPath: socket.path, contents: Data())
    XCTAssertEqual(ProfilerDiscovery.targets(in: self.directory), [])
    XCTAssertFalse(FileManager.default.fileExists(atPath: json.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path))
  }

  func testNewestFirst() throws {
    try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    // Two live pids: this process and its parent.
    let a = ProfilerTarget(app: "Old", pid: getpid(), socket: "/x", configuration: "debug", started: 10)
    let b = ProfilerTarget(app: "New", pid: getppid(), socket: "/y", configuration: "debug", started: 20)
    try JSONEncoder().encode(a).write(to: self.directory.appendingPathComponent("a.json"))
    try JSONEncoder().encode(b).write(to: self.directory.appendingPathComponent("b.json"))
    XCTAssertEqual(ProfilerDiscovery.targets(in: self.directory).map(\.app), ["New", "Old"])
  }
}
