import XCTest
import ProfilerRuntime
@testable import ProfilerModel

final class ProfileCaptureTests: XCTestCase {
  func testRecordsWithoutCrashingAndOnlyBuildsWithTheFlagHaveZones() {
    let capture = ProfileCapture.record {
      Profiler.zone("probe") { _ = (0..<100).reduce(0, +) }
    }
    XCTAssertEqual(capture.sessions.count, 1)
    XCTAssertTrue(capture.isEnded)
    if Profiler.isCompiledIn {
      XCTAssertEqual(capture.zoneStat("probe")?.count, 1)
    } else {
      XCTAssertEqual(capture.threads.reduce(0) { $0 + $1.zones.count }, 0)
    }
  }

  func testDirectEmitsAreReadBackInEveryBuild() {
    let capture = ProfileCapture.record {
      ProfilerRecorder.shared.emit(.zoneBegin, "x")
      ProfilerRecorder.shared.emit(.zoneEnd, "x")
    }
    XCTAssertEqual(capture.zoneStat("x")?.count, 1)
  }

  func testRethrowsAndStillStops() {
    struct Boom: Error {}
    XCTAssertThrowsError(try ProfileCapture.record { throw Boom() })
    XCTAssertFalse(ProfilerRecorder.shared.isRecording)
  }
}
