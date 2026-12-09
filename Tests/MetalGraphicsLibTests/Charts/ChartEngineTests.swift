import XCTest
import simd
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib

/// The chart engine both UIs draw with: scales, ticks, decimation, stacks, bins, hit testing,
/// the legend, zoom, brush, and that an unchanged update does nothing.
final class ChartEngineTests: XCTestCase {
  private func engine(_ marks: [ChartMark], _ series: [ChartSeriesStore], config: ChartConfig = ChartConfig(), size: float2 = float2(400, 240)) -> ChartEngine {
    let e = ChartEngine(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone)
    e.setContent(marks: marks, series: series, config: config, now: 0)
    e.layout(size: size)
    e.prepare()
    return e
  }

  private func mark(_ kind: ChartMarkKind, source: Int32, series: Int32? = nil, _ change: (inout ChartMark) -> Void = { _ in }) -> ChartMark {
    var m = ChartMark(kind)
    m.source = source
    m.series = series ?? source
    change(&m)
    return m
  }

  // MARK: Scales and ticks

  func testNiceSteps() {
    XCTAssertEqual(ChartTicks.niceStep(0, 97, count: 5), 20)
    XCTAssertEqual(ChartTicks.niceStep(0, 1, count: 5), 0.2, accuracy: 1e-12)
    let n = ChartTicks.nice(3, 97, count: 5)
    XCTAssertEqual(n.lower, 0)
    XCTAssertEqual(n.upper, 100)
  }

  func testScalesRoundTrip() {
    for type in [ChartScaleType.linear, .log, .sqrt] {
      let s = ChartScale(type: type, lower: 1, upper: 1000, rangeLower: 0, rangeUpper: 500)
      for v in [1.0, 10, 99, 500, 1000] { XCTAssertEqual(s.invert(s.map(v)), v, accuracy: v * 1e-4, "\(type) \(v)") }
    }
    let band = ChartScale(type: .band, lower: 0, upper: 4, rangeLower: 0, rangeUpper: 400)
    XCTAssertEqual(band.bandIndex(at: 150), 1)
    XCTAssertNil(band.bandIndex(at: 401))
    XCTAssertEqual(band.band(0).width, 80, accuracy: 0.01, "20 % padding")
  }

  func testTimeTicksFallOnWholeUnits() {
    var ticks: [Double] = []
    let s = ChartScale(type: .time, lower: ChartSamples.start + 1234, upper: ChartSamples.start + 86400, rangeLower: 0, rangeUpper: 600)
    ChartTicks.values(s, count: 6, timeZone: ChartSamples.timeZone, into: &ticks)
    XCTAssertGreaterThanOrEqual(ticks.count, 4)
    let step = ticks[1] - ticks[0]
    XCTAssertTrue(ChartTicks.timeSteps.contains(step))
    for t in ticks { XCTAssertEqual(t.truncatingRemainder(dividingBy: step), 0, "\(t) on a whole \(step) s") }
  }

  func testFormatterFollowsLocale() {
    let f = ChartFormatter(locale: Locale(identifier: "de_DE"))
    XCTAssertEqual(f.number(1234.5, digits: 1), "1.234,5")
    f.locale = Locale(identifier: "en_US")
    XCTAssertEqual(f.number(1234.5, digits: 1), "1,234.5")
    XCTAssertEqual(f.axisNumber(25_000, step: 5_000), "25k")
  }

  // MARK: Decimation

  func testDecimationKeepsEveryExtremeWithinFourPointsPerColumn() {
    let n = 100_000
    var r = ChartSamples.Random(42)
    let store = ChartSeriesStore(name: "s", xs: (0..<n).map(Double.init), ys: (0..<n).map { _ in r.normal() })
    store.append(x: Double(n), y: 50)  // a lone spike
    var d = ChartDecimator()
    d.update(store, lo: 0, hi: Double(n), columns: 200)
    var xs: [Double] = [], ys: [Double] = []
    d.emit(lo: 0, hi: Double(n), xs: &xs, ys: &ys)
    XCTAssertLessThanOrEqual(xs.count, 4 * 204)
    XCTAssertEqual(ys.max(), 50, "the spike survives")
    XCTAssertEqual(ys.min(), store.yExtent.lo, "so does the lowest point")
    XCTAssertEqual(xs, xs.sorted(), "in x order")
  }

  func testAnAppendFoldsInOnlyTheNewPointsAndMatchesAFullPass() {
    let store = ChartSamples.stream(capacity: 20_000, prefill: 20_000)
    var incremental = ChartDecimator()
    let span = 60.0
    var hi = store.x(store.count - 1)
    incremental.update(store, lo: hi - span, hi: hi, columns: 512)
    XCTAssertGreaterThan(incremental.lastWork, 5000)
    ChartSamples.feed(store, count: 300)
    hi = store.x(store.count - 1)
    incremental.update(store, lo: hi - span, hi: hi, columns: 512)
    XCTAssertEqual(incremental.lastWork, 300, "only the appended points are read")
    var full = ChartDecimator()
    full.update(store, lo: hi - span, hi: hi, columns: 512)
    var a = ([Double](), [Double]()), b = ([Double](), [Double]())
    incremental.emit(lo: hi - span, hi: hi, xs: &a.0, ys: &a.1)
    full.emit(lo: hi - span, hi: hi, xs: &b.0, ys: &b.1)
    XCTAssertEqual(a.0, b.0)
    XCTAssertEqual(a.1, b.1)
  }

  func testAStreamingChartDrawsAtMostAFewPointsPerColumn() {
    let store = ChartSamples.stream()
    var config = ChartConfig()
    config.xDomain = .follow(120)
    let e = self.engine([self.mark(.line, source: 0)], [store], config: config, size: float2(600, 300))
    XCTAssertEqual(e.inputPoints, 100_000)
    XCTAssertLessThanOrEqual(e.drawnPoints, 4 * 2 * 600, "four per pixel column, at two pixels per point")
    ChartSamples.feed(store, count: 1000)
    XCTAssertEqual(e.syncData(now: 0), .redraw)
    e.prepare()
    XCTAssertEqual(e.decimationWork, 1000, "an append reads only what is new")
  }

  // MARK: Stacks and bins

  func testStacksSumAndNormalizedFillsOne() {
    let a = ChartSeriesStore(name: "A", values: [10, 20, 30])
    let b = ChartSeriesStore(name: "B", values: [5, 5, 5])
    var config = ChartConfig()
    config.categories = ["x", "y", "z"]
    let stacked = self.engine([self.mark(.bar, source: 0) { $0.stacking = .stacked }, self.mark(.bar, source: 1) { $0.stacking = .stacked }], [a, b], config: config)
    XCTAssertGreaterThanOrEqual(stacked.yScale.upper, 35)
    let normalized = self.engine([self.mark(.area, source: 0) { $0.stacking = .normalized }, self.mark(.area, source: 1) { $0.stacking = .normalized }], [a, b])
    XCTAssertEqual(normalized.yScale.lower, 0)
    XCTAssertEqual(normalized.yScale.upper, 1)
  }

  func testBinningCountsEveryValue() {
    let values = ChartSamples.normal(count: 1000)
    let (store, width) = ChartBinning.bin(values, rule: .count(20))
    XCTAssertEqual(store.count, 20)
    XCTAssertGreaterThan(width, 0)
    XCTAssertEqual((0..<store.count).reduce(0.0) { $0 + store.y($1) }, 1000)
  }

  // MARK: Interaction

  func testHoverFindsTheNearestPointAndItsTooltip() {
    let stores = ChartSamples.walks(count: 2, points: 40)
    var config = ChartConfig()
    config.interactions = .hover
    let e = self.engine([self.mark(.line, source: 0), self.mark(.line, source: 1)], stores, config: config)
    let p = try! XCTUnwrap(e.location(series: 0, point: 10))
    XCTAssertTrue(e.pointerMoved(to: p + float2(2, 0)).contains(.hover))
    XCTAssertEqual(e.hover?.index, 10)
    XCTAssertEqual(e.tooltipLines().first, "10")
    XCTAssertEqual(e.tooltipLines().count, 3, "the x, then both series")
    XCTAssertEqual(e.pointerMoved(to: p + float2(2, 0)), [], "the same point is no change")
    XCTAssertTrue(e.pointerMoved(to: nil).contains(.hover))
    XCTAssertNil(e.hover)
  }

  func testLegendTogglesHideASeriesAndIsolate() {
    let stores = ChartSamples.walks(count: 3, points: 20)
    let e = self.engine((0..<3).map { self.mark(.line, source: Int32($0)) }, stores)
    XCTAssertEqual(e.legendCount, 3)
    XCTAssertEqual(e.legendItem(1).name, "Series B")
    e.toggleSeries(1)
    XCTAssertTrue(e.legendItem(1).isHidden)
    XCTAssertEqual(e.snapshot().hidden, ["Series B"])
    e.toggleSeries(0, isolate: true)
    XCTAssertEqual(Set(e.snapshot().hidden), ["Series B", "Series C"])
    e.toggleSeries(0, isolate: true)
    XCTAssertEqual(e.snapshot().hidden, [], "isolating the one alone shows them all again")
  }

  func testZoomStaysInTheDataAndResets() {
    let stores = ChartSamples.walks(count: 1, points: 100)
    var config = ChartConfig()
    config.interactions = .all
    let e = self.engine([self.mark(.line, source: 0)], stores, config: config)
    let center = float2(e.plotRect.x + e.plotRect.z / 2, e.plotRect.y + e.plotRect.w / 2)
    XCTAssertTrue(e.scroll(delta: 100, at: center).contains(.domain))
    e.prepare()
    let z = try! XCTUnwrap(e.zoomDomain)
    XCTAssertGreaterThanOrEqual(z.lower, 0)
    XCTAssertLessThanOrEqual(z.upper, 99)
    XCTAssertLessThan(z.upper - z.lower, 99)
    e.setZoom(-50, 500)
    XCTAssertNil(e.zoomDomain, "zooming out past the data is no zoom")
  }

  func testDragBrushesARange() {
    let stores = ChartSamples.walks(count: 1, points: 100)
    var config = ChartConfig()
    config.interactions = .all
    let e = self.engine([self.mark(.line, source: 0)], stores, config: config)
    let r = e.plotRect
    e.dragBegan(at: float2(r.x + r.z * 0.25, r.y + 20))
    e.pointerMoved(to: float2(r.x + r.z * 0.5, r.y + 20))
    XCTAssertTrue(e.dragEnded().contains(.brush))
    let b = try! XCTUnwrap(e.brush)
    XCTAssertEqual(b.lower, 99 * 0.25, accuracy: 1)
    XCTAssertEqual(b.upper, 99 * 0.5, accuracy: 1)
  }

  // MARK: Work follows change

  func testAnUnchangedUpdateDoesNothing() {
    let stores = ChartSamples.walks(count: 2, points: 50)
    let marks = [self.mark(.line, source: 0), self.mark(.line, source: 1)]
    let e = self.engine(marks, stores)
    let builds = e.rebuildCount
    XCTAssertEqual(e.setContent(marks: marks, series: stores, config: ChartConfig(), now: 1), [])
    XCTAssertEqual(e.syncData(now: 1), [])
    e.prepare()
    XCTAssertEqual(e.rebuildCount, builds)
  }

  func testAReplaceMorphsAndAnAppendDoesNot() {
    let store = ChartSeriesStore(name: "A", values: [1, 2, 3, 4])
    var config = ChartConfig()
    config.categories = ["a", "b", "c", "d"]
    let e = self.engine([self.mark(.bar, source: 0)], [store], config: config)
    store.replace(ys: [4, 3, 2, 1])
    e.syncData(now: 1)
    e.prepare()
    XCTAssertTrue(e.isAnimating(at: 1.1))
    XCTAssertFalse(e.isAnimating(at: 2))
    store.append(x: 4, y: 5)
    e.syncData(now: 3)
    e.prepare()
    XCTAssertFalse(e.isAnimating(at: 3.05))
  }

  func testAPiesLegendAndNamesAreItsCategories() {
    var config = ChartConfig()
    config.categories = ChartSamples.languages
    let e = self.engine([self.mark(.sector, source: 0, series: 0)], [ChartSamples.shares()], config: config, size: float2(300, 300))
    XCTAssertEqual(e.legendCount, 6)
    XCTAssertEqual(e.legendItem(3).name, "Python")
    XCTAssertEqual(e.seriesName(3), "Python")
    let p = try! XCTUnwrap(e.location(series: 0, point: 0))
    e.pointerMoved(to: p)
    XCTAssertEqual(e.hover?.index, 0)
    XCTAssertEqual(e.tooltipLines().first, "Swift")
  }

  func testSectorBoundsCoverTheSweep() {
    let b = Graphics2D.sectorBounds(innerRadius: 0, outerRadius: 10, start: 0, end: .pi / 2)
    XCTAssertEqual(b.x, 0, accuracy: 1e-4)
    XCTAssertEqual(b.y, -10, accuracy: 1e-4)
    XCTAssertEqual(b.z, 10, accuracy: 1e-4)
    XCTAssertEqual(b.w, 0, accuracy: 1e-4)
  }

  // MARK: Theme

  func testChartColoursResolveLikeRoles() {
    func near(_ a: float4, _ b: float4) -> Bool { simd_distance(a, b) < 1e-5 }
    XCTAssertTrue(near(Theme.light.resolve(.chart(0)), Theme.light.chart.series[0]))
    XCTAssertTrue(near(Theme.dark.resolve(.chart(9)), Theme.dark.chart.series[1]), "past the palette, they wrap")
    XCTAssertTrue(near(Theme.light.resolve(.chartRamp(.sequential, 0)), Theme.light.chart.sequential[0]))
    XCTAssertTrue(near(Theme.light.resolve(.chartRamp(.diverging, 1)), Theme.light.chart.diverging.last!))
    XCTAssertEqual(Theme.light.resolve(.chart(2, alpha: 0.5)).w, 0.5, accuracy: 1e-6)
  }
}
