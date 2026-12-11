import XCTest
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import MetalGraphicsTesting

/// The retained `Chart`: hover through the pointer, the legend's clicks, scroll zoom and the
/// double click that resets, a brush by drag, keys, and data appended redrawing it.
@MainActor
final class ChartElementTests: XCTestCase {
  final class Log {
    var hovers = 0
    var toggles: [Set<Int32>] = []
    var brushes: [(Double, Double)?] = []
  }

  private func harness(_ log: Log, interactions: ChartInteractions = .all, stores: [ChartSeriesStore]) -> (UIHarness, Chart) {
    var chart: Chart!
    let h = UIHarness(size: float2(480, 320)) {
      chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        for s in stores { LineMark(s) }
      }
      .chartLegend(.top)
      .chartInteractions(interactions)
      .chartTitle("Test chart")
      .onChartHover { h in if h != nil { log.hovers += 1 } }
      .onSeriesToggle { log.toggles.append($0) }
      .onBrush { r in log.brushes.append(r.map { ($0.lower, $0.upper) }) }
      return chart.frame(width: 460, height: 300)
    }
    h.input.isWindowKey = true
    h.step(frames: 2)
    return (h, chart)
  }

  private func plotPoint(_ chart: Chart, series: Int32, point: Int) -> float2 {
    chart.plot.hitPosition + chart.plot.engine.location(series: series, point: point)!
  }

  func testHoverShowsTheTooltipAndRedraws() {
    let log = Log()
    let (h, chart) = self.harness(log, stores: ChartSamples.walks(count: 2, points: 30))
    let p = self.plotPoint(chart, series: 0, point: 12)
    h.move(to: p)
    h.step()
    XCTAssertEqual(chart.plot.engine.hover?.index, 12)
    XCTAssertEqual(chart.plot.engine.tooltipLines().first, "12")
    XCTAssertGreaterThan(log.hovers, 0)
    let renders = h.renders
    h.move(to: self.plotPoint(chart, series: 0, point: 13))
    h.step()
    XCTAssertEqual(chart.plot.engine.hover?.index, 13)
    XCTAssertGreaterThan(h.renders, renders)
  }

  func testTheLegendHidesASeries() {
    let log = Log()
    let (h, chart) = self.harness(log, stores: ChartSamples.walks(count: 3, points: 20))
    let entry = try! XCTUnwrap(h.all(Text.self).first { $0.text == "Series B" })
    h.click(at: entry.position + entry.size * 0.5)
    h.step(frames: 30)
    XCTAssertEqual(chart.plot.engine.hiddenSeries, [1])
    XCTAssertEqual(log.toggles.last, [1])
    XCTAssertNotNil(h.settle(), "the morph ends and the window goes idle")
  }

  func testScrollZoomsAndADoubleClickResets() {
    let log = Log()
    let (h, chart) = self.harness(log, stores: ChartSamples.walks(count: 1, points: 200))
    let p = self.plotPoint(chart, series: 0, point: 100)
    h.scroll(by: float2(0, 80), at: p)
    h.step()
    XCTAssertNotNil(chart.plot.engine.zoomDomain)
    h.doubleClick(at: p)
    h.step()
    XCTAssertNil(chart.plot.engine.zoomDomain)
  }

  func testADragBrushesARangeAndEscapeClearsIt() {
    let log = Log()
    let (h, chart) = self.harness(log, stores: ChartSamples.walks(count: 1, points: 100))
    let a = self.plotPoint(chart, series: 0, point: 20), b = self.plotPoint(chart, series: 0, point: 60)
    h.drag(from: float2(a.x, a.y), to: float2(b.x, a.y))
    h.step()
    let brush = try! XCTUnwrap(chart.plot.engine.brush)
    XCTAssertEqual(brush.lower, 20, accuracy: 1.5)
    XCTAssertEqual(brush.upper, 60, accuracy: 1.5)
    XCTAssertNotNil(log.brushes.last ?? nil)
    h.press(.escape)
    h.step()
    XCTAssertNil(chart.plot.engine.brush)
  }

  func testArrowsStepThePoint() {
    let log = Log()
    let (h, chart) = self.harness(log, stores: ChartSamples.walks(count: 1, points: 10))
    h.click(at: self.plotPoint(chart, series: 0, point: 3))
    h.step()
    h.press(.rightArrow)
    h.step()
    XCTAssertEqual(chart.plot.engine.hover?.index, 4)
  }

  func testAppendingRedrawsAndAnUnchangedChartIdles() {
    let log = Log()
    let store = ChartSamples.walks(count: 1, points: 10)[0]
    let (h, chart) = self.harness(log, interactions: .none, stores: [store])
    XCTAssertNotNil(h.settle())
    let renders = h.renders
    store.append(x: 10, y: 60)
    XCTAssertTrue(h.context.needsRender, "the store tells the chart")
    h.step()
    XCTAssertGreaterThan(h.renders, renders)
    XCTAssertEqual(chart.plot.engine.inputPoints, 11)
    XCTAssertNotNil(h.settle())
  }

  func testGoldens() {
    for theme in [Theme.light, .dark] {
      let h = UIHarness(size: float2(360, 220)) {
        VStack(spacing: 8) {
          Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
            for s in ChartSamples.categorical(count: 2, categories: 6) { BarMark(s, stacking: .stacked) }
            RuleMark(y: 100, label: "target")
          }
          .chartCategories(Array(ChartSamples.months.prefix(6)))
          .chartLegend(.top)
          .frame(width: 340, height: 200)
        }
        .padding(10)
        .background(.contentBackground)
      }
      h.context.setTheme(theme)
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "stacked-bars-\(theme.appearance == .light ? "light" : "dark")", testCase: self)
      // The theme is the thread's too: put it back, as the other golden tests do.
      h.context.setTheme(.light)
    }
  }
}
