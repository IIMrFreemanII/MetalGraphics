import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The Charts group: the retained Storybook's chart components, stories and args
/// (`Sources/Storybook/Stories/ChartStories.swift`), drawn with `ui.chart`. Data comes from
/// `ChartSamples` and is made only when the args it depends on change, so a steady frame
/// allocates nothing; numbers in en_US_POSIX, dates in UTC.
enum ChartStories {
  static func register(_ builder: inout CatalogBuilder) {
    let source: StaticString = "Sources/ImmediateUI/Widgets/Chart.swift"
    builder.component(
      .charts, "LineChart", web: "Chart",
      summary: "Lines through series: linear, monotone or stepped, a rule for a limit, a legend that hides series. Hover shows a crosshair and a tooltip; with all interactions, scroll zooms, drag pans or brushes, ←/→ step.",
      source: source, args: LineStory.args, stories: LineStory.stories, render: LineStory.render, snippet: LineStory.snippet
    )
    builder.component(
      .charts, "AreaChart", web: "Chart",
      summary: "Areas under series, stacked or normalized to 100 %, optionally fading to clear. Drawn from analytic strips, so a live area costs one shape per column.",
      source: source, args: AreaStory.args, stories: AreaStory.stories, render: AreaStory.render, snippet: AreaStory.snippet
    )
    builder.component(
      .charts, "BarChart", web: "Chart",
      summary: "Bars per category: side by side, stacked, or growing right; negative values hang below the zero line. Corners round at the end a bar grows to.",
      source: source, args: BarStory.args, stories: BarStory.stories, render: BarStory.render, snippet: BarStory.snippet
    )
    builder.component(
      .charts, "Histogram", web: "Chart",
      summary: "Values counted into equal bins (ChartBinning), drawn as touching bars on a linear axis; the bin count by Freedman–Diaconis or fixed.",
      source: "Sources/MetalGraphicsCore/Charts/ChartData.swift",
      args: HistogramStory.args, stories: HistogramStory.stories, render: HistogramStory.render, snippet: HistogramStory.snippet
    )
    builder.component(
      .charts, "ScatterChart", web: "Chart",
      summary: "A dot per point, a bubble sized by area when the series has sizes; past 5,000 points in view, a density grid in the series' colour.",
      source: source, args: ScatterStory.args, stories: ScatterStory.stories, render: ScatterStory.render, snippet: ScatterStory.snippet
    )
    builder.component(
      .charts, "Heatmap", web: "Chart",
      summary: "A grid of values coloured by the theme's sequential or diverging ramp; hover outlines a cell and names its row and column.",
      source: source, args: HeatmapStory.args, stories: HeatmapStory.stories, render: HeatmapStory.render, snippet: HeatmapStory.snippet
    )
    builder.component(
      .charts, "PieChart", web: "Chart",
      summary: "Slices of a whole, a donut with a hole; shares inside the slices with room, names in the legend. Hover lifts a slice out.",
      source: source, args: PieStory.args, stories: PieStory.stories, render: PieStory.render, snippet: PieStory.snippet
    )
    builder.component(
      .charts, "Gauge",
      summary: "A value in a range: three quarters of a ring or a track, accent-coloured, or success, warning and destructive as it passes its thresholds.",
      source: source, args: GaugeStory.args, stories: GaugeStory.stories, render: GaugeStory.render, snippet: GaugeStory.snippet
    )
    builder.component(
      .charts, "Sparkline", summary: "A small line with no axes or legend: a trend beside a number, optionally over a fading area.",
      source: source, args: SparklineStory.args, stories: SparklineStory.stories, render: SparklineStory.render, snippet: SparklineStory.snippet
    )
    builder.component(
      .charts, "StatTile", summary: "A key figure on a card: its title, value, change (▲ success, ▼ destructive) and a sparkline of its trend.",
      source: source, args: StatTileStory.args, stories: StatTileStory.stories, render: StatTileStory.render, snippet: StatTileStory.snippet
    )
    builder.component(
      .charts, "StreamingChart", web: "Chart",
      summary: "A live feed: 100,000 points in a ring, a window following the newest, decimated to four points per pixel column; an append folds in only the new points.",
      source: "Sources/MetalGraphicsCore/Charts/ChartDecimator.swift",
      args: StreamingStory.args, stories: StreamingStory.stories, render: StreamingStory.render, snippet: StreamingStory.snippet
    )
    builder.component(
      .charts, "Dashboard",
      summary: "Stat tiles over a line, stacked bars, a donut and a heatmap on cards: the Charts board's composite. Brushing the line names the range.",
      source: "Sources/ImmediateStorybook/Stories/ChartStories.swift",
      args: DashboardStory.args, stories: DashboardStory.stories, render: DashboardStory.render, snippet: DashboardStory.snippet
    )
  }

  static let interactionOptions = ["hover", "all", "none"]

  static func interactions(_ i: Int) -> ChartInteractions { i == 1 ? .all : i == 2 ? .none : .hover }
  static func legend(_ i: Int) -> ChartLegendPosition { i == 1 ? .bottom : i == 2 ? .none : .top }
  static func curve(_ i: Int) -> ChartCurve { i == 1 ? .monotone : i == 2 ? .step : .linear }
  static func stacking(_ i: Int) -> ChartStacking { i == 1 ? .stacked : i == 2 ? .normalized : .none }

  /// Logs a hover, brush or toggle to Actions only on the frame it changes.
  static func report(_ r: ChartResponse, _ engine: ChartEngine?, _ state: ChartStoryState, _ env: StoryEnv) {
    if r.hovered != state.lastHover {
      state.lastHover = r.hovered
      if let h = r.hovered { env.action("hover", "series \(h.series) · point \(h.index)") }
    }
    if r.brushChanged {
      env.action("brush", r.brushed.map { String(format: "%.1f – %.1f", $0.lower, $0.upper) } ?? "cleared")
    }
    if r.toggled != nil, let engine {
      let names = engine.hiddenSeries.sorted().map { engine.seriesName($0) }
      env.action("toggled \(names.joined(separator: ", "))")
    }
  }
}

/// Data and what was last reported, kept across frames: one per story component.
final class ChartStoryState: @unchecked Sendable {
  var key: [Double] = []
  var stores: [ChartSeriesStore] = []
  var matrix: ChartMatrix?
  var width = 0.0
  var lastHover: ChartHover?
  var config = ChartConfig()

  /// Whether `key` differs from the last: the data must be made again.
  func changed(_ k0: Double, _ k1: Double = 0, _ k2: Double = 0, _ k3: Double = 0) -> Bool {
    if self.key.count == 4, self.key[0] == k0, self.key[1] == k1, self.key[2] == k2, self.key[3] == k3 { return false }
    self.key = [k0, k1, k2, k3]
    self.lastHover = nil
    return true
  }
}

let chartLocale = ChartSamples.locale
let chartZone = ChartSamples.timeZone

// MARK: - Line

enum LineStory {
  static let series = 0, points = 1, curve = 2, legend = 3, interactions = 4, rule = 5
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .number("series", 1...8, step: 1, 3, "How many series."),
    .number("points", 8...2000, step: 1, 40, "Points per series."),
    .options("curve", ["linear", "monotone", "step"], "linear", "How a line joins its points."),
    .options("legend", ["top", "bottom", "none"], "top", "Where the legend sits."),
    .options("interactions", ChartStories.interactionOptions, "hover", "What it answers to."),
    .bool("rule", false, "A limit rule at 80."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Multi-series", play: [.hover("Line chart"), .expectAction("hover")]),
    StorySpec("Monotone", [("curve", .option("monotone")), ("series", .number(2))]),
    StorySpec("Step", [("curve", .option("step")), ("series", .number(1)), ("points", .number(24))]),
    StorySpec("With rule", [("rule", .bool(true))]),
    StorySpec("Interactive", [("interactions", .option("all")), ("points", .number(400))], play: [.click("Series B"), .expectAction("toggled Series B")]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    if s.changed(args[number: series], args[number: points]) {
      s.stores = ChartSamples.walks(count: Int(args[number: series]), points: Int(args[number: points]))
    }
    s.config.legend = ChartStories.legend(args[option: legend])
    s.config.interactions = ChartStories.interactions(args[option: interactions])
    let c = ChartStories.curve(args[option: curve])
    let showRule = args[bool: rule]
    let r = ui.chart("Line chart", .frame(width: 520, height: 280), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
      for store in s.stores { rec.line(store, curve: c) }
      if showRule { rec.rule(y: 80, label: "limit") }
    }
    ChartStories.report(r, ui.chartEngine(labelled: "Line chart"), s, env)
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.chart(\"Line chart\", config: config) { c in\n  for series in data { c.line(series, curve: .\(["linear", "monotone", "step"][args[option: curve]])) }\n}")
  }
}

// MARK: - Area

enum AreaStory {
  static let series = 0, stackingArg = 1, gradient = 2, curve = 3
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .number("series", 1...6, step: 1, 3, "How many series."),
    .options("stacking", ["none", "stacked", "normalized"], "stacked", "How the areas share the y axis."),
    .bool("gradient", false, "Fade each area to clear at its baseline."),
    .options("curve", ["linear", "monotone", "step"], "monotone", "How the edge joins points."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Stacked", play: [.click("Series A"), .expectAction("toggled Series A")]),
    StorySpec("Normalized", [("stacking", .option("normalized"))]),
    StorySpec("Gradient", [("stacking", .option("none")), ("gradient", .bool(true)), ("series", .number(1))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    if s.changed(args[number: series]) {
      s.stores = ChartSamples.walks(count: Int(args[number: series]), points: 30, seed: 11, base: 30, spread: 3)
    }
    s.config.legend = .top
    s.config.interactions = [.tooltip, .crosshair, .legendToggle]
    let stacking = ChartStories.stacking(args[option: stackingArg])
    let fades = args[bool: gradient]
    let c = ChartStories.curve(args[option: curve])
    let opacity: Float = stacking == .none ? (fades ? 0.5 : 0.3) : 0.85
    let r = ui.chart("Area chart", .frame(width: 520, height: 280), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
      for store in s.stores {
        rec.area(store, stacking: stacking, curve: c, gradient: fades, opacity: opacity)
        if stacking == .none { rec.line(store, curve: c) }
      }
    }
    ChartStories.report(r, ui.chartEngine(labelled: "Area chart"), s, env)
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.chart(\"Area chart\") { c in\n  for series in data { c.area(series, stacking: .\(["none", "stacked", "normalized"][args[option: stackingArg]])) }\n}")
  }
}

// MARK: - Bars

enum BarStory {
  static let series = 0, stackingArg = 1, orientation = 2, negative = 3, cornerRadius = 4
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .number("series", 1...4, step: 1, 3, "How many series."),
    .options("stacking", ["none", "stacked"], "none", "Side by side, or stacked."),
    .options("orientation", ["vertical", "horizontal"], "vertical", "Which way bars grow."),
    .bool("negative", false, "Some values below zero."),
    .number("cornerRadius", 0...8, step: 1, 3, "The rounding at a bar's end."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Grouped", play: [.hover("Bar chart"), .expectAction("hover")]),
    StorySpec("Stacked", [("stacking", .option("stacked"))]),
    StorySpec("Horizontal", [("orientation", .option("horizontal")), ("series", .number(1))]),
    StorySpec("Negative values", [("negative", .bool(true)), ("series", .number(2))]),
  ]

  static let months = Array(ChartSamples.months.prefix(8))
  static let languages = Array(ChartSamples.languages.prefix(6))

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    let horizontal = args[option: orientation] == 1
    if s.changed(args[number: series], horizontal ? 1 : 0, args[bool: negative] ? 1 : 0) {
      s.stores = ChartSamples.categorical(count: Int(args[number: series]), categories: horizontal ? 6 : 8, negative: args[bool: negative])
    }
    s.config.categories = horizontal ? self.languages : self.months
    s.config.legend = s.stores.count > 1 ? .top : .none
    s.config.interactions = [.tooltip, .legendToggle]
    let stacking: ChartStacking = args[option: stackingArg] == 1 ? .stacked : .none
    let radius = args[float: cornerRadius]
    let r = ui.chart("Bar chart", .frame(width: 520, height: 280), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
      for store in s.stores { rec.bar(store, stacking: stacking, orientation: horizontal ? .horizontal : .vertical, cornerRadius: radius) }
    }
    ChartStories.report(r, ui.chartEngine(labelled: "Bar chart"), s, env)
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.chart(\"Bar chart\", config: config) { c in\n  for series in data { c.bar(series, stacking: .\(args[option: stackingArg] == 1 ? "stacked" : "none"), orientation: .\(args[option: orientation] == 1 ? "horizontal" : "vertical")) }\n}")
  }
}

// MARK: - Histogram

enum HistogramStory {
  static let samples = 0, bins = 1
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .number("samples", 50...5000, step: 50, 1000, "How many values."),
    .options("bins", ["automatic", "10", "20", "40"], "automatic", "How many bins."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Automatic bins"),
    StorySpec("Fixed bins", [("bins", .option("10"))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    if s.changed(args[number: samples], Double(args[option: bins])) {
      let counts = [0, 10, 20, 40]
      let rule: ChartBinning.Rule = args[option: bins] == 0 ? .automatic : .count(counts[args[option: bins]])
      let (store, width) = ChartBinning.bin(ChartSamples.normal(count: Int(args[number: samples])), rule: rule)
      s.stores = [store]
      s.width = width
    }
    s.config.interactions = .hover
    let r = ui.chart("Histogram", .frame(width: 520, height: 280), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
      rec.bar(s.stores[0], width: s.width, cornerRadius: 1)
    }
    ChartStories.report(r, nil, s, env)
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("let (bins, width) = ChartBinning.bin(values)\nui.chart(\"Histogram\") { c in c.bar(bins, width: width) }")
  }
}

// MARK: - Scatter

enum ScatterStory {
  static let points = 0, bubble = 1
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .number("points", 20...50000, step: 10, 160, "How many points."),
    .bool("bubble", false, "Size each point by a third value."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Scatter", play: [.hover("Scatter chart")]),
    StorySpec("Bubble", [("bubble", .bool(true)), ("points", .number(40))]),
    StorySpec("Density", [("points", .number(50000))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    if s.changed(args[number: points], args[bool: bubble] ? 1 : 0) {
      s.stores = [ChartSamples.scatter(count: Int(args[number: points]), sizes: args[bool: bubble])]
    }
    s.config.interactions = .hover
    let r = ui.chart("Scatter chart", .frame(width: 520, height: 280), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
      rec.point(s.stores[0])
    }
    ChartStories.report(r, nil, s, env)
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.chart(\"Scatter chart\") { c in c.point(points) }")
  }
}

// MARK: - Heatmap

enum HeatmapStory {
  static let ramp = 0, rows = 1, columns = 2
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .options("ramp", ["sequential", "diverging"], "sequential", "The colour ramp."),
    .number("rows", 2...7, step: 1, 7, "Rows."),
    .number("columns", 2...12, step: 1, 12, "Columns."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Sequential", play: [.hover("Heatmap"), .expectAction("hover")]),
    StorySpec("Diverging", [("ramp", .option("diverging"))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    let diverging = args[option: ramp] == 1
    if s.changed(Double(args[option: ramp]), args[number: rows], args[number: columns]) {
      s.matrix = ChartSamples.matrix(rows: Int(args[number: rows]), columns: Int(args[number: columns]), diverging: diverging)
    }
    s.config.interactions = .hover
    guard let matrix = s.matrix else { return }
    let r = ui.chart("Heatmap", .frame(width: 520, height: 240), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
      rec.rect(matrix, ramp: diverging ? .diverging : .sequential)
    }
    ChartStories.report(r, nil, s, env)
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.chart(\"Heatmap\") { c in c.rect(activity, ramp: .\(args[option: ramp] == 1 ? "diverging" : "sequential")) }")
  }
}

// MARK: - Pie

enum PieStory {
  static let innerRadius = 0, legend = 1
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .number("innerRadius", 0...0.85, step: 0.05, 0, "The hole, as a share of the radius."),
    .options("legend", ["top", "bottom", "none"], "bottom", "Where the legend sits."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Pie", play: [.click("Python"), .expectAction("toggled Python")]),
    StorySpec("Donut", [("innerRadius", .number(0.6))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    if s.stores.isEmpty { s.stores = [ChartSamples.shares()] }
    s.config.categories = ChartSamples.languages
    s.config.legend = ChartStories.legend(args[option: legend])
    s.config.interactions = [.tooltip, .legendToggle]
    let inner = args[float: innerRadius]
    let r = ui.chart("Pie chart", .frame(width: 360, height: 300), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
      rec.sector(s.stores[0], innerRadius: inner)
    }
    ChartStories.report(r, ui.chartEngine(labelled: "Pie chart"), s, env)
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.chart(\"Pie chart\", config: config) { c in c.sector(shares, innerRadius: \(String(format: "%.2f", args[number: innerRadius]))) }")
  }
}

// MARK: - Gauge

enum GaugeStory {
  static let value = 0, style = 1, thresholds = 2, label = 3

  static let args: [ArgSpec] = [
    .number("value", 0...100, step: 1, 64, "The value."),
    .options("style", ["radial", "linear"], "radial", "A ring or a track."),
    .bool("thresholds", false, "Warn at 70, alarm at 90."),
    .text("label", "CPU", "What it measures."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Radial"),
    StorySpec("Linear", [("style", .option("linear"))]),
    StorySpec("Thresholds", [("thresholds", .bool(true)), ("value", .number(82))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let radial = args[option: style] == 0
    ui.gauge(
      ImText(args[text: label]), value: args[number: value], in: 0...100, style: radial ? .radial : .linear,
      thresholds: args[bool: thresholds] ? ChartThresholds(warning: 70, critical: 90) : .none, suffix: "%",
      .frame(width: radial ? 160 : 260)
    )
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.gauge(\(swiftString(args[text: label])), value: \(String(format: "%.0f", args[number: value])), in: 0...100, style: .\(args[option: style] == 0 ? "radial" : "linear"))")
  }
}

// MARK: - Sparkline

enum SparklineStory {
  static let trend = 0, area = 1, points = 2
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .options("trend", ["up", "down"], "up", "Which way it heads."),
    .bool("area", false, "A fading area under the line."),
    .number("points", 8...200, step: 1, 40, "How many points."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Up"),
    StorySpec("Down", [("trend", .option("down"))]),
    StorySpec("Area", [("area", .bool(true))]),
  ]

  /// The retained story's walk (`ChartStories.trend`), the same numbers.
  static func trendStore(up: Bool, points: Int, seed: UInt64 = 9) -> ChartSeriesStore {
    var r = ChartSamples.Random(seed)
    var y = 50.0
    let values = (0..<points).map { _ -> Double in
      y += (up ? 0.6 : -0.6) + r.normal() * 1.8
      return y
    }
    return ChartSeriesStore(name: up ? "Trend up" : "Trend down", values: values)
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    let up = args[option: trend] == 0
    if s.changed(up ? 1 : 0, args[number: points]) { s.stores = [self.trendStore(up: up, points: Int(args[number: points]))] }
    ui.sparkline("Sparkline", s.stores[0], color: up ? .chart(0) : .chart(3), area: args[bool: area])
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.sparkline(\"Latency\", latency\(args[bool: area] ? ", area: true" : ""))")
  }
}

// MARK: - Stat tile

enum StatTileStory {
  static let title = 0, value = 1, delta = 2, spark = 3
  static let state = ChartStoryState()

  static let args: [ArgSpec] = [
    .text("title", "Requests", "What it counts."),
    .text("value", "12.4k", "The figure, written out."),
    .number("delta", -50...50, step: 0.1, 3.2, "The change, in percent."),
    .bool("spark", true, "A sparkline of the trend."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Up"),
    StorySpec("Down", [("delta", .number(-4.8)), ("title", .text("Errors")), ("value", .text("38"))]),
    StorySpec("No sparkline", [("spark", .bool(false))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    let d = args[number: delta]
    if s.changed(d >= 0 ? 1 : 0) { s.stores = [SparklineStory.trendStore(up: d >= 0, points: 30)] }
    ui.statTile(
      ImText(args[text: title]), value: ImText(args[text: value]), delta: d, spark: args[bool: spark] ? s.stores[0] : nil,
      color: d >= 0 ? .chart(0) : .chart(3)
    )
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.statTile(\(swiftString(args[text: title])), value: \(swiftString(args[text: value])), delta: \(String(format: "%.1f", args[number: delta])))")
  }
}

// MARK: - Streaming

enum StreamingStory {
  static let running = 0, rate = 1, window = 2, frames = 3
  static let state = ChartStoryState()
  nonisolated(unsafe) static var framesLeft = 0

  static let args: [ArgSpec] = [
    .bool("running", false, "Append points every frame."),
    .number("rate", 10...5000, step: 10, 1000, "Points appended per frame."),
    .number("window", 5...1000, step: 5, 120, "Seconds of x shown."),
    .number("frames", 1...100_000, step: 1, 240, "How many frames it appends for, running; then it holds still."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Paused"),
    StorySpec("Live", [("running", .bool(true))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    if s.changed(args[bool: running] ? 1 : 0, args[number: rate], args[number: window], args[number: frames]) {
      s.stores = [ChartSamples.stream()]
      self.framesLeft = Int(args[number: frames])
    }
    if args[bool: running], self.framesLeft > 0 {
      self.framesLeft -= 1
      ChartSamples.feed(s.stores[0], count: Int(args[number: rate]))
      ui.requestFrame()
    }
    s.config.xDomain = .follow(args[number: window])
    s.config.yDomain = .fixed(0, 100)
    s.config.interactions = .hover
    s.config.animationDuration = 0
    ui.vstack(.spacing(6).alignment(.leading)) {
      ui.chart("Streaming chart", .frame(width: 560, height: 260), config: s.config, locale: chartLocale, timeZone: chartZone) { rec in
        rec.line(s.stores[0], width: 1)
      }
      ui.text("\(s.stores[0].count) points in view of \(s.stores[0].appendedCount) appended", role: .footnote, color: .secondaryLabel)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("config.xDomain = .follow(\(String(format: "%.0f", args[number: window])))\nui.chart(\"Signal\", config: config) { c in c.line(feed) }\n// each frame: feed.append(x:y:) × \(Int(args[number: rate]))")
  }
}

// MARK: - Dashboard

enum DashboardStory {
  static let interactions = 0
  static let state = ChartStoryState()
  nonisolated(unsafe) static var data: (requests: ChartSeriesStore, errors: ChartSeriesStore, bars: [ChartSeriesStore], shares: ChartSeriesStore,
    matrix: ChartMatrix, sparks: [ChartSeriesStore])?
  nonisolated(unsafe) static var range = "Drag across the chart to select a range"
  static let platformNames = ["Web", "iOS", "macOS"]

  static let args: [ArgSpec] = [
    .options("interactions", ChartStories.interactionOptions, "all", "What the line chart answers to."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Overview", layout: .padded, play: [.hover("Requests chart"), .expectAction("hover")]),
  ]

  static func card(_ ui: ImmediateContext, _ title: ImText, _ body: () -> Void) {
    ui.vstack(.padding(12).spacing(8).alignment(.topLeading).background(.card).cornerRadius(10).border(.separator, width: 0.5)) {
      ui.text(title, role: .headline)
      body()
    }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    if self.data == nil {
      self.data = (
        ChartSamples.hourly(days: 7), ChartSamples.hourly(days: 7, seed: 8, name: "Errors", base: 140),
        ChartSamples.categorical(count: 3, categories: 7, seed: 21), ChartSamples.shares(), ChartSamples.matrix(),
        [SparklineStory.trendStore(up: true, points: 30), SparklineStory.trendStore(up: false, points: 30, seed: 10),
         SparklineStory.trendStore(up: true, points: 30, seed: 12)]
      )
    }
    guard let d = self.data else { return }
    let s = self.state
    var line = ChartConfig()
    line.xScale = .time
    line.legend = .top
    line.interactions = ChartStories.interactions(args[option: interactions])
    var bars = ChartConfig()
    bars.categories = ChartSamples.weekdays
    bars.seriesNames = self.platformNames
    bars.legend = .top
    bars.interactions = [.tooltip, .legendToggle]
    var donut = ChartConfig()
    donut.categories = ChartSamples.languages
    donut.legend = .bottom
    donut.interactions = [.tooltip, .legendToggle]
    var heat = ChartConfig()
    heat.interactions = .hover

    ui.vstack(.spacing(12).alignment(.topLeading)) {
      ui.hstack(.spacing(12).alignment(.top)) {
        ui.statTile("Requests", value: "201k", delta: 3.2, spark: d.sparks[0], width: 191)
        ui.statTile("Errors", value: "1,284", delta: -4.8, spark: d.sparks[1], color: .chart(3), width: 191)
        ui.statTile("p95 latency", value: "182 ms", delta: 1.1, spark: d.sparks[2], color: .chart(2), width: 191)
        ui.statTile("Uptime", value: "99.98%", delta: 0.0, width: 191)
      }
      ui.hstack(.spacing(12).alignment(.top)) {
        self.card(ui, "Requests") {
          let r = ui.chart("Requests chart", .frame(width: 440, height: 220), config: line, locale: chartLocale, timeZone: chartZone) { c in
            c.area(d.requests, gradient: true, opacity: 0.4)
            c.line(d.requests, curve: .monotone)
            c.line(d.errors, curve: .monotone)
          }
          if r.brushChanged, let engine = ui.chartEngine(labelled: "Requests chart") {
            self.range = r.brushed.map { "Selected \(engine.formatter.time($0.lower, step: 3600)) – \(engine.formatter.time($0.upper, step: 3600))" }
              ?? "Drag across the chart to select a range"
            env.action("brush", self.range)
          }
          if r.hovered != s.lastHover {
            s.lastHover = r.hovered
            if let h = r.hovered { env.action("hover", "point \(h.index)") }
          }
          ui.text(ImText(self.range), role: .footnote, color: .secondaryLabel)
        }
        self.card(ui, "Platforms") {
          ui.chart("Platforms chart", .frame(width: 300, height: 240), config: bars, locale: chartLocale, timeZone: chartZone) { c in
            for b in d.bars { c.bar(b, stacking: .stacked) }
          }
        }
      }
      ui.hstack(.spacing(12).alignment(.top)) {
        self.card(ui, "Languages") {
          ui.chart("Languages chart", .frame(width: 260, height: 240), config: donut, locale: chartLocale, timeZone: chartZone) { c in
            c.sector(d.shares, innerRadius: ChartMetrics.donutInnerRadius)
          }
        }
        self.card(ui, "Activity") {
          ui.chart("Activity chart", .frame(width: 480, height: 240), config: heat, locale: chartLocale, timeZone: chartZone) { c in
            c.rect(d.matrix)
          }
        }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.hstack { ui.statTile(…) × 4 }\nui.hstack { card { ui.chart(\"Requests\") { … } }; card { ui.chart(\"Platforms\") { … } } }\nui.hstack { card { ui.chart(\"Languages\") { c.sector(…) } }; card { ui.chart(\"Activity\") { c.rect(…) } } }")
  }
}
