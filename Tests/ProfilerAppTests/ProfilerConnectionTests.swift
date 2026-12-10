import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The connection's life in the app, against a profiling server in this process: the target
/// going away and coming back (a relaunch), going away for good, dropping events, detaching while
/// recording, and attaching elsewhere while a lost target is still looked for.
final class ProfilerConnectionTests: ProfilerWindowTestCase {
  override func tearDown() {
    session.reconnectWindow = 30
    super.tearDown()
  }

  /// A relaunched app comes back under a new pid. The server in this process keeps its pid, so
  /// the relaunch is announced as pid 1 (alive, and not this process) on the same socket.
  private func announceRelaunch(app name: String) throws {
    let info: [String: Any] = [
      "app": name, "pid": 1, "socket": discovery.appendingPathComponent("\(getpid()).sock").path,
      "configuration": "debug", "started": Date().timeIntervalSince1970,
    ]
    try JSONSerialization.data(withJSONObject: info).write(to: discovery.appendingPathComponent("1.json"))
  }

  private var headerText: String { window.shownTexts.joined(separator: " | ") }

  /// The server going away while recording: the session looks for the app again, says so in
  /// the header, and when it is back records into the same capture with the same options.
  func testARelaunchedTargetIsRecordedIntoTheSameCapture() throws {
    try startRecording(app: "Relaunch")
    emitFrames(10)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 10 }, "\(frameCount) frames")
    let before = frameCount

    ProfilerServer.stop()
    XCTAssertTrue(waitFor(3) { self.session.status == .reconnecting }, "\(session.status)")
    app.settle()
    XCTAssertEqual(inspect["status"], "reconnecting")
    XCTAssertTrue(window.shownTexts.contains { $0.contains("Reconnecting") }, headerText)
    XCTAssertEqual(frameCount, before, "the capture is kept while the app is away")

    try ProfilerServer.start(app: "Relaunch", directory: discovery)
    try announceRelaunch(app: "Relaunch")
    XCTAssertTrue(waitFor(5) { self.session.status == .recording }, "\(session.status)")
    XCTAssertTrue(waitFor(3) { self.session.withLock { self.session.capture.sessions.count == 2 } }, "a second session")
    let second = try XCTUnwrap(session.withLock { session.capture.sessions.last })
    XCTAssertFalse(second.allocations, "recorded again without the allocation hook, as before the relaunch")
    XCTAssertFalse(second.sampler)
    XCTAssertEqual(session.captureName, "Relaunch")

    emitFrames(10)
    XCTAssertTrue(waitFor(3) { self.frameCount >= before + 10 }, "\(frameCount) frames")
  }

  /// The server going away for good: after the reconnect window the session is idle with the
  /// capture, which can still be saved.
  func testATargetThatNeverComesBackLeavesTheCapture() throws {
    session.reconnectWindow = 0.4
    try startRecording(app: "Gone")
    emitFrames(10)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 10 })
    ProfilerServer.stop()
    XCTAssertTrue(waitFor(4) { self.session.status == .idle }, "\(session.status)")
    XCTAssertNil(session.target)
    XCTAssertGreaterThanOrEqual(frameCount, 10)
    app.settle()
    XCTAssertTrue(window.shows("Not attached") || window.shownTexts.contains { $0.hasPrefix("Capture") }, headerText)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("gone-\(UUID().uuidString).mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    try session.save(to: url)
    XCTAssertEqual(try Capture.load(url).frames.count, frameCount)
  }

  /// A ring that overflows drops events; the header says how many, with ▲.
  func testDroppedEventsShowInTheHeader() throws {
    try startRecording(app: "Drops")
    let flood = Thread {
      let recorder = ProfilerRecorder.shared
      _ = recorder.registerCurrentThread(name: "Flood", sampled: false)
      recorder.emit(.frameBegin, nameID: 0, value: 1)
      // Far more than a ring holds (32k events) between two drains (10 ms).
      for _ in 0..<150_000 {
        recorder.emit(.zoneBegin, "update")
        recorder.emit(.zoneEnd, "update")
      }
      recorder.emit(.frameEnd, nameID: 0, value: 1, flags: ProfilerFrameFlags.drawn.rawValue)
    }
    flood.start()
    XCTAssertTrue(waitFor(5) { self.session.withLock { self.session.capture.dropped > 0 } }, "events were dropped")
    // The header summarises frames: some whole ones after the flood.
    emitFrames(5)
    XCTAssertTrue(waitFor(5) { self.frameCount >= 3 }, "\(frameCount) frames")
    // Past the numbers' quarter-second throttle.
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    session.changed()
    app.settle()
    let dropped = try XCTUnwrap(inspect["header"]["live"]["dropped"].int)
    XCTAssertGreaterThan(dropped, 0)
    XCTAssertTrue(window.shownTexts.contains { $0.contains("▲") && $0.contains("dropped") }, headerText)
    let details = session.statusDetails()
    let row = try XCTUnwrap(details.sections.flatMap(\.rows).first { $0.title == "Dropped" })
    XCTAssertTrue(row.warns)
  }

  /// Detaching while recording stops it: the capture stays, Follow is off and disabled.
  func testDetachingWhileRecordingKeepsTheCapture() throws {
    try startRecording(app: "Detach")
    emitFrames(10)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 10 })
    session.detach()
    app.settle()
    XCTAssertEqual(session.status, .idle)
    XCTAssertNil(session.target)
    XCTAssertGreaterThanOrEqual(frameCount, 10)
    XCTAssertTrue(window.shows("Record"), headerText)
    XCTAssertFalse(window.shows("Stop"))
    XCTAssertTrue(try XCTUnwrap(window.first(ToggleChip.self)).isDisabled, "Follow means nothing now")
    XCTAssertEqual(inspect["header"]["followEnabled"].bool, false)
    // Nothing more arrives.
    emitFrames(5)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    XCTAssertEqual(frameCount, session.withLock { session.capture.frames.count })
  }

  /// Attaching to another app while a lost one is looked for ends the search: the new capture is
  /// not taken over when the old app shows up again.
  func testAttachingElsewhereEndsTheSearchForTheLostTarget() throws {
    try startRecording(app: "First")
    emitFrames(5)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 5 })
    ProfilerServer.stop()
    XCTAssertTrue(waitFor(3) { self.session.status == .reconnecting })

    try ProfilerServer.start(app: "Second", directory: discovery)
    let second = try XCTUnwrap(session.targets().first { $0.app == "Second" })
    try session.attach(second)
    XCTAssertEqual(session.captureName, "Second")
    XCTAssertEqual(frameCount, 0, "a new capture")
    // The lost app "comes back" on the same socket: the search was ended, so it is not attached.
    try announceRelaunch(app: "First")
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    XCTAssertEqual(session.target?.app, "Second")
    XCTAssertEqual(session.captureName, "Second")
    XCTAssertEqual(session.status, .attached)
  }
}
