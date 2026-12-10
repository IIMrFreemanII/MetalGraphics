import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import ProfilerModel
import ProfilerRuntime
import XCTest

/// `profile_self`: its definition, the refusals, and the summary built from an injected recording.
final class ProfileSelfToolTests: XCTestCase {
  override func tearDown() {
    ProfileSelfTool.compiledIn = { Profiler.isCompiledIn }
    ProfileSelfTool.isRecording = { ProfilerRecorder.shared.isRecording }
    ProfileSelfTool.record = { options, seconds in
      let sink = ProfilerMemorySink()
      ProfilerRecorder.shared.start(sink: sink, options: options)
      try? await Task.sleep(for: .seconds(seconds))
      ProfilerRecorder.shared.stop()
      return sink.bytes
    }
  }

  private func text(_ outcome: AgentToolOutcome?) -> String { outcome?.recordText ?? "" }

  func testDefinitionIsReadOnly() {
    XCTAssertEqual(ProfileSelfTool.definition.name, "profile_self")
    XCTAssertEqual(ProfileSelfTool.definition.effect, .readOnly)
  }

  func testOutOfRangeSecondsIsAnError() async {
    for seconds in [0.0, 0.1, 11.0] {
      let outcome = await ProfileSelfTool.call("profile_self", ["seconds": .number(seconds)])
      XCTAssertEqual(outcome?.isError, true)
      XCTAssertTrue(text(outcome).contains("between 0.2 and 10"))
    }
  }

  func testNotCompiledInSaysHowToRebuild() async {
    ProfileSelfTool.compiledIn = { false }
    let outcome = await ProfileSelfTool.call("profile_self", [:])
    XCTAssertEqual(outcome?.isError, true)
    XCTAssertTrue(text(outcome).contains("MG_PROFILER=1"))
  }

  func testARunningRecordingIsRefused() async {
    ProfileSelfTool.compiledIn = { true }
    ProfileSelfTool.isRecording = { true }
    let outcome = await ProfileSelfTool.call("profile_self", [:])
    XCTAssertEqual(outcome?.isError, true)
    XCTAssertTrue(text(outcome).contains("already running"))
  }

  func testSummaryAndSpikesFromARecording() async throws {
    ProfileSelfTool.compiledIn = { true }
    ProfileSelfTool.isRecording = { false }
    ProfileSelfTool.record = { _, _ in SyntheticCapture.data() }
    let outcome = await ProfileSelfTool.call("profile_self", ["seconds": 1])
    XCTAssertEqual(outcome?.isError, false)
    let value = try JSONDecoder().decode(AutomationValue.self, from: Data(text(outcome).utf8))
    XCTAssertEqual(value["summary"]["frames"].number, 240)
    XCTAssertEqual(value["spikes"].array?.count, 3)
    XCTAssertTrue(value["text"].string?.hasPrefix("240 frames") == true)
  }

  func testOtherToolsReturnNil() async {
    let outcome = await ProfileSelfTool.call("perf", [:])
    XCTAssertNil(outcome)
    XCTAssertNil(ProfileSelfTool.summary("perf", [:]))
    XCTAssertEqual(ProfileSelfTool.summary("profile_self", ["seconds": 3]), "3 s")
  }
}
