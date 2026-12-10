import Foundation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import Profiler

/// The session against a profiling server in this process: it lists, attaches, records into a
/// capture and stops.
final class ProfilerLiveTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    // A short path: socket paths are limited to about a hundred bytes.
    directory = URL(fileURLWithPath: "/tmp/mgp-\(UInt32.random(in: 0..<UInt32.max))", isDirectory: true)
    try ProfilerServer.start(app: "LiveTest", directory: directory)
  }

  override func tearDown() {
    ProfilerServer.stop()
    try? FileManager.default.removeItem(at: directory)
  }

  /// Runs the main run loop until `condition` holds, at most `seconds`.
  private func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return condition()
  }

  func testAttachRecordsFramesFromTheServerAndStops() throws {
    let session = ProfilerSession()
    session.discoveryDirectory = directory
    let targets = session.targets()
    XCTAssertEqual(targets.map(\.app), ["LiveTest"])
    try session.attach(try XCTUnwrap(targets.first))
    XCTAssertEqual(session.status, .attached)
    XCTAssertEqual(session.captureName, "LiveTest")
    try session.record(sampler: false, allocations: false)
    XCTAssertEqual(session.status, .recording)
    XCTAssertTrue(session.follow)
    // The server's start replies before it resets the rings: wait for the recording's hello.
    XCTAssertTrue(wait(3) { session.withLock { !session.capture.sessions.isEmpty } }, "the recording started")

    let emitter = Thread {
      let recorder = ProfilerRecorder.shared
      _ = recorder.registerCurrentThread(name: "Fake window", sampled: false)
      for _ in 0..<5 {
        recorder.emit(.frameBegin, nameID: 0, value: 1)
        recorder.emit(.zoneBegin, "update")
        Thread.sleep(forTimeInterval: 0.002)
        recorder.emit(.zoneEnd, "update")
        recorder.emit(.frameEnd, nameID: 0, value: 1, flags: ProfilerFrameFlags.drawn.rawValue)
        Thread.sleep(forTimeInterval: 0.005)
      }
    }
    emitter.start()
    XCTAssertTrue(wait(3) { session.withLock { session.capture.frames.count >= 3 } }, "frames arrived")
    session.withLock {
      XCTAssertEqual(session.phases.frameCount, session.capture.frames.count)
      XCTAssertNotNil(session.selectedFrame, "Live selects the newest drawn frame")
      XCTAssertGreaterThan(session.bytesReceived, 0)
    }
    try session.stop()
    XCTAssertEqual(session.status, .attached)
    session.detach()
    XCTAssertEqual(session.status, .idle)
    XCTAssertGreaterThanOrEqual(session.capture.frames.count, 3, "the capture stays")
  }

  func testRecordingWithoutATargetThrows() {
    let session = ProfilerSession()
    XCTAssertThrowsError(try session.record())
    XCTAssertThrowsError(try session.stop())
  }
}
