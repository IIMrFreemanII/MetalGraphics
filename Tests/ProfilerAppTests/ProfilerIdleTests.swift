import Foundation
import MetalGraphicsAutomation
import MetalGraphicsCore
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// What the Profiler costs while it waits and while data streams in: recording an app that
/// draws nothing redraws only the clock, once a second (and the clock does tick); a stream of
/// frames redraws at most 30 times a second; the header's numbers change at most four times a
/// second. Real time, as the recording's notifications are.
final class ProfilerIdleTests: ProfilerWindowTestCase {
  private var wasRecordingStats = false

  override func setUp() {
    // Before the window opens: it keeps frame statistics only if they are on then.
    wasRecordingStats = AutomationFrameStats.isRecording
    AutomationFrameStats.isRecording = true
    super.setUp()
  }

  override func tearDown() {
    AutomationFrameStats.isRecording = wasRecordingStats
    super.tearDown()
  }

  /// Runs the app for `seconds` of real time, a frame whenever one is asked for, calling `each`
  /// after every turn; returns the frames drawn.
  private func drawnFrames(over seconds: Double, each: () -> Void = {}) -> Int {
    // The redraw a burst of data always ends with comes within a thirtieth of a second.
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    app.settle()
    _ = window.automationStats?.take()
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.002))
      app.settle()
      each()
    }
    return window.automationStats?.take().drawn ?? -1
  }

  /// An app that draws nothing sends no frames: the elapsed time inside Stop still counts.
  func testTheClockTicksWhileTheTargetDrawsNothing() throws {
    try startRecording(app: "Silent")
    app.settle()
    XCTAssertTrue(window.shows("0:00"), "\(window.shownTexts)")
    XCTAssertTrue(waitFor(2.5) { self.window.shows("0:02") }, "the clock is stuck: \(window.shownTexts)")
  }

  /// Recording an app that draws nothing redraws only the clock: a frame or two a second.
  func testRecordingAnIdleAppRedrawsOnlyTheClock() throws {
    try startRecording(app: "Silent")
    app.settle()
    let drawn = drawnFrames(over: 2.2)
    XCTAssertGreaterThanOrEqual(drawn, 2, "the clock redraws")
    XCTAssertLessThanOrEqual(drawn, 3, "\(drawn) frames in 2.2 s with nothing arriving")
  }

  /// A stream of 500 frames a second redraws the window at most 30 times a second.
  func testAStreamOfFramesRedrawsAtMost30TimesASecond() throws {
    try startRecording(app: "Stream")
    emitFrames(600, interval: 0.002)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 20 }, "frames arrive")
    let drawn = drawnFrames(over: 1.0)
    XCTAssertGreaterThanOrEqual(drawn, 10, "the window follows the stream")
    XCTAssertLessThanOrEqual(drawn, 36, "\(drawn) frames drawn in a second of streaming")
  }

  /// The header's numbers change at most four times a second while frames stream in.
  func testTheHeaderNumbersChangeAtMostFourTimesASecond() throws {
    try startRecording(app: "Numbers")
    emitFrames(800, interval: 0.002)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 20 }, "frames arrive")
    var changes = 0
    var last = inspect["header"]["live"]["frames"]
    _ = drawnFrames(over: 1.5) {
      let now = self.inspect["header"]["live"]["frames"]
      if now != last {
        changes += 1
        last = now
      }
    }
    XCTAssertGreaterThanOrEqual(changes, 3, "the numbers follow the stream")
    XCTAssertLessThanOrEqual(changes, 7, "\(changes) changes in 1.5 s")
  }

  /// Stopped, the window goes idle: no clock, no frames.
  func testAfterStopTheWindowGoesIdle() throws {
    try startRecording(app: "Stopped")
    emitFrames(20)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 20 })
    try session.stop()
    app.settle()
    XCTAssertEqual(drawnFrames(over: 1.2), 0)
    XCTAssertTrue(app.isIdle)
  }
}
