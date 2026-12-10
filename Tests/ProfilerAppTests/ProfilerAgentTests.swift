import AppGraph
import Foundation
import ProfilerModel
import XCTest

@testable import MetalGraphicsAgent
import MetalGraphicsAutomation
@testable import Profiler

/// The Profiler's agent without a window: its tools through `agent.tools` and `agent.call`, as
/// Claude Code reaches them, and its graph provider.
@MainActor
final class ProfilerAgentTests: XCTestCase {
  private var agent: ProfilerAgent!

  override func setUp() async throws {
    ProfilerSession.shared.reset()
    ProfilerSession.shared.loadSynthetic()
    agent = ProfilerAgent(store: AgentChatStore(directory: nil), environment: [:])
  }

  override func tearDown() async throws {
    ProfilerSession.shared.reset()
  }

  private func call(_ tool: String, _ arguments: AutomationValue = [:]) async throws -> (json: AutomationValue, text: String, isError: Bool) {
    let result = try await AgentAutomation.call(["tool": .string(tool), "arguments": arguments], session: agent.session)
    let text = (result["content"].array ?? []).compactMap { $0["text"].string }.joined(separator: "\n")
    let json = (try? JSONDecoder().decode(AutomationValue.self, from: Data(text.utf8))) ?? .null
    return (json, text, result["isError"].bool == true)
  }

  func testTheProfileToolsAreListedWithTheirEffects() throws {
    let listed = AgentAutomation.tools(agent.host.catalog)
    var effects: [String: String] = [:]
    for tool in listed["tools"].array ?? [] { effects[tool["name"].string ?? ""] = tool["effect"].string }
    for name in ["profile_summary", "profile_frame", "profile_spikes", "profile_redraws", "profile_compare", "profile_self"] {
      XCTAssertEqual(effects[name], "readOnly", name)
    }
    XCTAssertEqual(effects["profile_select"], "view")
    XCTAssertNotNil(effects["ui_inspect"])
    XCTAssertNotNil(effects["graph_query"])
  }

  func testSummaryReadsTheCaptureOnScreen() async throws {
    let result = try await call("profile_summary")
    XCTAssertFalse(result.isError, result.text)
    XCTAssertEqual(result.json["frames"].number, 240)
    XCTAssertTrue(result.json["text"].string?.hasPrefix("240 frames · mean") == true, result.text)
    XCTAssertFalse((result.json["topZones"].array ?? []).isEmpty)
    let narrowed = try await call("profile_summary", ["from": 10, "to": 29])
    XCTAssertEqual(narrowed.json["frames"].number, 20)
    let bad = try await call("profile_summary", ["from": 500])
    XCTAssertTrue(bad.isError)
  }

  func testAFrameHasItsZonesAndAnUnknownFrameIsAnError() async throws {
    let result = try await call("profile_frame", ["frame": 100])
    XCTAssertFalse(result.isError, result.text)
    XCTAssertEqual(result.json["frame"].number, 100)
    let zones = result.json["zones"].array ?? []
    XCTAssertFalse(zones.isEmpty)
    XCTAssertLessThanOrEqual(zones.count, 200)
    XCTAssertNotNil(zones.first?["selfMs"].number)
    XCTAssertTrue(zones.contains { $0["name"].string == "layout" })
    let bad = try await call("profile_frame", ["frame": 99999])
    XCTAssertTrue(bad.isError, bad.text)
    let missing = try await call("profile_frame")
    XCTAssertTrue(missing.isError)
  }

  func testSpikesRedrawsAndCompare() async throws {
    let spikes = try await call("profile_spikes", ["count": 3])
    XCTAssertEqual(spikes.json["spikes"].array?.count, 3, spikes.text)
    let redraws = try await call("profile_redraws")
    XCTAssertGreaterThanOrEqual(redraws.json["elements"].array?.count ?? 0, 4, redraws.text)
    let trail = try await call("profile_redraws", ["element": 102])
    XCTAssertEqual(trail.json["trail"].array?.first?["cause"].string, "text", trail.text)
    let none = try await call("profile_compare")
    XCTAssertTrue(none.isError)
    XCTAssertTrue(none.text.contains("No baseline"), none.text)
    ProfilerSession.shared.setBaseline(SyntheticCapture.make(frames: 240, seed: 2), name: "B")
    let compared = try await call("profile_compare")
    XCTAssertFalse(compared.isError, compared.text)
    XCTAssertFalse((compared.json["rows"].array ?? []).isEmpty)
    XCTAssertEqual(compared.json["a"].string, "B")
  }

  func testSelectChangesWhatTheWindowShows() async throws {
    let session = ProfilerSession.shared
    let result = try await call("profile_select", ["frame": 42, "zone": "layout", "tab": "stats"])
    XCTAssertFalse(result.isError, result.text)
    XCTAssertEqual(session.selectedFrame, 42)
    XCTAssertEqual(session.selectedZoneName, "layout")
    XCTAssertEqual(session.bottomTab, .stats)
    XCTAssertEqual(result.json["selectedFrame"].number, 42)
    let badFrame = try await call("profile_select", ["frame": 99999])
    let badTab = try await call("profile_select", ["tab": "nope"])
    let badZone = try await call("profile_select", ["zone": "no such zone"])
    XCTAssertTrue(badFrame.isError && badTab.isError && badZone.isError)
    XCTAssertEqual(session.selectedFrame, 42)
  }

  func testTheGraphHoldsTheCaptureItsFramesAndZones() async throws {
    let session = ProfilerSession.shared
    session.selectFrame(77)
    let graph = AppGraphSession(providers: [ProfilerGraphProvider()])
    let current = await graph.current()
    let capture = try XCTUnwrap(current.node("mg://capture/current"))
    XCTAssertEqual(capture.kind, "capture")
    XCTAssertEqual(capture.label, "Synthetic")
    XCTAssertEqual(capture.attribute("frames"), "240")
    XCTAssertNotNil(capture.attribute("p95"))
    let selected = try XCTUnwrap(current.node("mg://frame/77"))
    XCTAssertEqual(selected.kind, "frame")
    let zones = current.nodes.filter { $0.kind == "zone" }
    XCTAssertEqual(zones.count, 10)
    XCTAssertNotNil(zones.first?.attribute("totalMs"))
    let relations = Set(current.edges.map(\.relation))
    XCTAssertTrue(relations.isSuperset(of: ["in", "selected_in"]), "\(relations)")
    XCTAssertFalse(current.summaryLines.isEmpty)
  }

  func testTheAgentsOwnGraphHasTheCaptureToo() async throws {
    let current = await agent.graph.current()
    XCTAssertNotNil(current.node("mg://capture/current"))
  }
}
