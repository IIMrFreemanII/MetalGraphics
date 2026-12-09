import MetalGraphicsAutomation
@testable import Demo
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import XCTest

/// The Frame Stats page: frames counted by the sink land in its charts ten times a second, a
/// pause stops the sampling (and the window goes idle), and its charts answer `chart.*`.
@MainActor
final class FrameStatsE2ETests: AppTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(DemoAutomation.commands[name], name)
    let result = try await command(arguments)
    self.app.settle()
    return result
  }

  override func tearDown() {
    FrameStatsModel.shared.setPaused(false)
    super.tearDown()
  }

  func testThePageSamplesFramesIntoItsCharts() async throws {
    _ = try await run("demo.selectPage", ["page": "Frame Stats"])
    let page = try XCTUnwrap(self.main.first(FrameStatsDemo.self))
    let inspected = try await run("framestats.inspect")
    XCTAssertEqual(inspected["attached"], true)
    // Frames as the windows would report them, then a tenth of a second for the page to sample.
    for _ in 0..<6 { FrameStatsModel.shared.add(8, drawn: true, waking: false) }
    FrameStatsModel.shared.add(30, drawn: false, waking: false)
    for _ in 0..<12 { self.app.step() }
    XCTAssertGreaterThan(page.average.count, 0, "a sample landed")
    XCTAssertGreaterThan(page.drawn.count, 0)
    let charts = try await run("chart.list")
    XCTAssertTrue((charts["charts"].array ?? []).contains("Frame time"))
    let frames = try await run("chart.inspect", ["chart": "Frames"])
    XCTAssertEqual(frames["series"], ["Drawn", "Not drawn"])
  }

  func testPausingStopsSamplingAndTheWindowIdles() async throws {
    _ = try await run("demo.selectPage", ["page": "Frame Stats"])
    let page = try XCTUnwrap(self.main.first(FrameStatsDemo.self))
    let state = try await run("framestats.pause", ["paused": true])
    XCTAssertEqual(state["paused"], true)
    let count = page.average.count
    XCTAssertNotNil(self.app.settle(), "paused, the window goes idle")
    for _ in 0..<12 { self.app.step() }
    XCTAssertEqual(page.average.count, count, "no samples while paused")
    _ = try await run("framestats.pause", ["paused": false])
    for _ in 0..<12 { self.app.step() }
    XCTAssertGreaterThan(page.average.count, count, "sampling resumed")
  }
}
