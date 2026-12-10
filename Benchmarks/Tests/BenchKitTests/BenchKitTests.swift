import Testing
@testable import BenchKit

@Suite struct BenchKitTests {
  @Test func parsesOptionsWithDefaults() throws {
    let options = try BenchOptions.parse(["--scenario", "s4-scroll", "--duration", "3", "--out", "x.json"])
    #expect(options.scenario == .scroll)
    #expect(options.n == 10_000)
    #expect(options.windows == 1)
    #expect(options.duration == 3)
    #expect(options.warmup == 5)
    #expect(options.out == "x.json")
    #expect(try BenchOptions.parse(["--scenario", "s8-windows"]).windows == 3)
    #expect(options.quiet == .off)
    #expect(try BenchOptions.parse(["--scenario", "s1-static", "--quiet", "1"]).quiet == .transparent)
    #expect(try BenchOptions.parse(["--scenario", "s1-static", "--quiet", "offscreen"]).quiet == .offscreen)
    #expect(throws: BenchOptions.ParseError.self) { try BenchOptions.parse(["--scenario", "s1-static", "--quiet", "x"]) }
  }

  @Test func parsesCapture() throws {
    #expect(try BenchOptions.parse(["--scenario", "s1-static", "--capture", "/tmp/x.mgtrace"]).capture == "/tmp/x.mgtrace")
    #expect(try BenchOptions.parse(["--scenario", "s1-static"]).capture == nil)
    #expect(throws: BenchOptions.ParseError.self) { try BenchOptions.parse(["--scenario", "s1-static", "--capture"]) }
  }

  @Test func rejectsBadOptions() {
    #expect(throws: BenchOptions.ParseError.self) { try BenchOptions.parse(["--scenario", "nope"]) }
    #expect(throws: BenchOptions.ParseError.self) { try BenchOptions.parse(["--scenario", "s1-static", "--n", "x"]) }
    #expect(throws: BenchOptions.ParseError.self) { try BenchOptions.parse(["--scenario", "s1-static", "--bogus", "1"]) }
  }

  @Test func summarisesPercentiles() {
    let summary = Summary((1...100).map(Double.init))
    #expect(summary.count == 100)
    #expect(summary.median == 50.5)
    #expect(abs(summary.p95 - 95.05) < 1e-9)
    #expect(summary.max == 100)
    #expect(Summary([]) == .empty)
  }

  @Test func dataIsDeterministic() {
    #expect(BenchData.rows(50) == BenchData.rows(50))
    #expect(BenchData.rows(3).map(\.id) == [0, 1, 2])
    let form = BenchData.form(elements: 200)
    #expect(form.count == 8)
  }

  @Test func editScriptKeepsTheListNearItsSize() {
    var rows = BenchData.rows(100)
    var script = EditScript(initialCount: rows.count)
    for _ in 0..<3000 { rows.apply(script.next(count: rows.count)) }
    #expect(abs(rows.count - 100) <= 2)
    #expect(Set(rows.map(\.id)).count == rows.count)
  }

  @Test func scrollAndResizeStayInRange() {
    for tick in stride(from: 0, to: 5000, by: 7) {
      let offset = BenchSpec.scrollOffset(tick: tick, contentHeight: 3000, viewportHeight: 600)
      #expect(offset >= 0 && offset <= 2400)
      let width = BenchSpec.resizeWidth(tick: tick)
      #expect(width >= BenchSpec.resizeMinWidth - 1e-9 && width <= BenchSpec.resizeMaxWidth + 1e-9)
    }
    #expect(BenchSpec.scrollOffset(tick: 0, contentHeight: 3000, viewportHeight: 600) == 0)
  }
}

@Suite struct WindowServerTests {
  @Test func parsesPsTimes() {
    #expect(WindowServer.parse("11:04.27") == 664_270)
    #expect(WindowServer.parse("1:00:00.50") == 3_600_500)
    #expect(WindowServer.parse("0.01") == 10)
    #expect(WindowServer.parse("x") == nil)
  }
}
