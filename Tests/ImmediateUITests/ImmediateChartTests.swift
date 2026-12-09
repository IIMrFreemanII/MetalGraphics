import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// `ui.chart`: hover through the pointer, the legend's clicks, the wheel taken before a scroll
/// view, gauges, and no allocation in a steady frame or while hovering.
@MainActor
final class ImmediateChartTests: XCTestCase {
  final class Model: @unchecked Sendable {
    let stores = ChartSamples.walks(count: 3, points: 60)
    var config: ChartConfig = {
      var c = ChartConfig()
      c.legend = .top
      c.interactions = .all
      return c
    }()
    var response = ChartResponse()
    var gaugeValue = 40.0
  }

  private func plotRect(_ h: ImmediateHarness) -> float4 {
    let nodes = h.context.nodes
    for i in 0..<nodes.count where nodes.kind[i] == .chart { return nodes.rect[i] }
    XCTFail("no chart")
    return .zero
  }

  private func harness(_ model: Model, inScroll: Bool = false) -> ImmediateHarness {
    ImmediateHarness(size: float2(520, 360)) { ui in
      let body = {
        model.response = ui.chart("Test chart", .frame(width: 480, height: 300), config: model.config, locale: ChartSamples.locale) { c in
          for s in model.stores { c.line(s) }
        }
      }
      if inScroll {
        ui.scroll("page", .fill()) { ui.vstack(.alignment(.topLeading)) { body(); ui.spacer(minLength: 600) } }
      } else {
        ui.vstack(.alignment(.topLeading).fill()) { body() }
      }
    }
  }

  func testHoverReportsThePointUnderThePointer() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let engine = try XCTUnwrap(h.context.chartEngine(labelled: "Test chart"))
    let r = self.plotRect(h)
    let p = try XCTUnwrap(engine.location(series: 0, point: 25))
    h.move(to: float2(r.x, r.y) + p)
    h.step()
    h.step()
    XCTAssertEqual(model.response.hovered?.index, 25)
    XCTAssertEqual(engine.tooltipLines().first, "25")
  }

  func testTheLegendHidesASeries() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    h.tap("Series C")
    h.step(frames: 2)
    let engine = try XCTUnwrap(h.context.chartEngine(labelled: "Test chart"))
    XCTAssertEqual(engine.hiddenSeries, [2])
  }

  func testTheChartTakesTheWheelBeforeAScrollView() throws {
    let model = Model()
    let h = self.harness(model, inScroll: true)
    h.step(frames: 3)
    let r = self.plotRect(h)
    h.scroll(by: float2(0, 60), at: float2(r.x + r.z / 2, r.y + r.w / 2))
    h.step()
    h.step()
    let engine = try XCTUnwrap(h.context.chartEngine(labelled: "Test chart"))
    XCTAssertNotNil(engine.zoomDomain, "the chart zoomed")
    XCTAssertEqual(self.plotRect(h).y, r.y, accuracy: 0.5, "and the page did not scroll")
  }

  func testAGaugeDrawsItsValueAndAChangeRedraws() {
    let model = Model()
    let h = ImmediateHarness(size: float2(200, 200)) { ui in
      ui.gauge("CPU", value: model.gaugeValue, in: 0...100, thresholds: ChartThresholds(warning: 70, critical: 90), suffix: "%")
    }
    h.step(frames: 2)
    XCTAssertFalse(h.content.needsRender)
    model.gaugeValue = 95
    h.content.update(size: h.size, input: h.input, graphics: h.graphics)
    XCTAssertTrue(h.content.needsRender)
    XCTAssertEqual(ChartGaugeRenderer.color(95, thresholds: ChartThresholds(warning: 70, critical: 90)), .destructive)
  }

  func testASteadyChartAllocatesNothingAndIdles() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    let h = ImmediateHarness(size: float2(520, 360), mode: .continuous) { ui in
      ui.vstack(.alignment(.topLeading).fill()) {
        model.response = ui.chart("Test chart", .frame(width: 480, height: 300), config: model.config, locale: ChartSamples.locale) { c in
          for s in model.stores { c.line(s) }
          c.rule(y: 80, label: "limit")
        }
        ui.sparkline("Spark", model.stores[0])
        ui.gauge("CPU", value: 40, in: 0...100)
      }
    }
    h.step(frames: 10)
    let r = self.plotRect(h)
    h.move(to: float2(r.x + r.z / 2, r.y + r.w / 2))
    for _ in 0..<10 { h.step() }
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.update() }
    }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(count, 0)
  }
}
