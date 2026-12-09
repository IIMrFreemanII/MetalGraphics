import Foundation
import MetalGraphicsLib
import simd

/// The Charts group: every chart kind of the marks grammar, the presets, a live feed and a
/// dashboard. Data comes from `ChartSamples` (seeded), dates in UTC and numbers in en_US_POSIX,
/// so goldens never follow the clock, the machine's zone or its locale. The immediate
/// Storybook has the same components, stories and args (`Sources/ImmediateStorybook/Stories/ChartStories.swift`).
enum ChartStories {
  static let all: [ComponentStories] = [
    lineChart, areaChart, barChart, histogram, scatterChart, heatmap, pieChart, gauge, sparkline, statTile,
    streamingChart, dashboard,
  ]

  static let source = "Sources/MetalGraphicsLib/RetainedModeUI/Charts/Chart.swift"
  static let interactionOptions = ["hover", "all", "none"]

  static func interactions(_ name: String) -> ChartInteractions {
    switch name {
    case "all": .all
    case "none": .none
    default: .hover
    }
  }

  static func legend(_ name: String) -> ChartLegendPosition {
    switch name {
    case "bottom": .bottom
    case "none": .none
    default: .top
    }
  }

  static func curve(_ name: String) -> ChartCurve {
    switch name {
    case "monotone": .monotone
    case "step": .step
    default: .linear
    }
  }

  static func stacking(_ name: String) -> ChartStacking {
    switch name {
    case "stacked": .stacked
    case "normalized": .normalized
    default: .none
    }
  }

  /// A chart sized as the stories show it.
  static func sized(_ chart: UIElement, width: Float = 520, height: Float = 280) -> UIElement {
    chart.frame(width: width, height: height)
  }

  /// Reports hovers, brushes and toggles to the Actions panel.
  static func reporting(_ chart: Chart, _ context: StoryContext) -> Chart {
    let hover = context.action("hover", String.self)
    let brush = context.action("brush", String.self)
    chart
      .onChartHover { h in if let h { hover("series \(h.series) · point \(h.index)") } }
      .onBrush { range in brush(range.map { String(format: "%.1f – %.1f", $0.lower, $0.upper) } ?? "cleared") }
      .onSeriesToggle { [unowned chart] hidden in
        let names = hidden.sorted().map { chart.plot.engine.seriesName($0) }
        context.action("toggled \(names.joined(separator: ", "))")()
      }
    return chart
  }

  // MARK: Line

  static let lineChart = ComponentStories(
    .charts, "LineChart", web: "Chart",
    summary: "Lines through series: linear, monotone or stepped, a rule for a limit, a legend that hides series. Hover shows a crosshair and a tooltip; with all interactions, scroll zooms, drag pans or brushes, ←/→ step.",
    source: source,
    args: [
      ArgType("series", .number(1...8, step: 1), .number(3), "How many series."),
      ArgType("points", .number(8...2000, step: 1), .number(40), "Points per series."),
      ArgType("curve", .options(["linear", "monotone", "step"]), .option("linear"), "How a line joins its points."),
      ArgType("legend", .options(["top", "bottom", "none"]), .option("top"), "Where the legend sits."),
      ArgType("interactions", .options(interactionOptions), .option("hover"), "What it answers to."),
      ArgType("rule", .bool, .bool(false), "A limit rule at 80."),
    ],
    stories: [
      Story("Multi-series", play: [.hover("Line chart"), .expectAction("hover")]),
      Story("Monotone", ["curve": .option("monotone"), "series": .number(2)]),
      Story("Step", ["curve": .option("step"), "series": .number(1), "points": .number(24)]),
      Story("With rule", ["rule": .bool(true)]),
      Story("Interactive", ["interactions": .option("all"), "points": .number(400)], play: [.click("Series B"), .expectAction("toggled Series B")]),
    ],
    render: { args, context in
      let stores = ChartSamples.walks(count: Int(args.number("series")), points: Int(args.number("points")))
      let curve = Self.curve(args.option("curve"))
      let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        for s in stores { LineMark(s).interpolation(curve) }
        if args.bool("rule") { RuleMark(y: 80, label: "limit") }
      }
      .chartLegend(Self.legend(args.option("legend")))
      .chartInteractions(Self.interactions(args.option("interactions")))
      .chartTitle("Line chart")
      return Self.sized(Self.reporting(chart, context))
    },
    snippet: { args in
      let curve = args.option("curve") == "linear" ? "" : ".interpolation(.\(args.option("curve")))"
      return """
      Chart {
        for series in data { LineMark(series)\(curve) }\(args.bool("rule") ? "\n  RuleMark(y: 80, label: \"limit\")" : "")
      }
      .chartLegend(.\(args.option("legend")))
      .chartInteractions(.\(args.option("interactions")))
      """
    }
  )

  // MARK: Area

  static let areaChart = ComponentStories(
    .charts, "AreaChart", web: "Chart",
    summary: "Areas under series, stacked or normalized to 100 %, optionally fading to clear. Drawn from analytic strips, so a live area costs one shape per column.",
    source: source,
    args: [
      ArgType("series", .number(1...6, step: 1), .number(3), "How many series."),
      ArgType("stacking", .options(["none", "stacked", "normalized"]), .option("stacked"), "How the areas share the y axis."),
      ArgType("gradient", .bool, .bool(false), "Fade each area to clear at its baseline."),
      ArgType("curve", .options(["linear", "monotone", "step"]), .option("monotone"), "How the edge joins points."),
    ],
    stories: [
      Story("Stacked", play: [.click("Series A"), .expectAction("toggled Series A")]),
      Story("Normalized", ["stacking": .option("normalized")]),
      Story("Gradient", ["stacking": .option("none"), "gradient": .bool(true), "series": .number(1)]),
    ],
    render: { args, context in
      let stores = ChartSamples.walks(count: Int(args.number("series")), points: 30, seed: 11, base: 30, spread: 3)
      let stacking = Self.stacking(args.option("stacking"))
      let curve = Self.curve(args.option("curve"))
      let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        for s in stores {
          AreaMark(s, stacking: stacking).interpolation(curve).gradient(args.bool("gradient")).opacity(stacking == .none ? (args.bool("gradient") ? 0.5 : 0.3) : 0.85)
          if stacking == .none { LineMark(s).interpolation(curve) }
        }
      }
      .chartLegend(.top)
      .chartInteractions([.tooltip, .crosshair, .legendToggle])
      .chartTitle("Area chart")
      return Self.sized(Self.reporting(chart, context))
    },
    snippet: { args in
      "Chart {\n  for series in data { AreaMark(series, stacking: .\(args.option("stacking")))\(args.bool("gradient") ? ".gradient()" : "") }\n}\n.chartLegend(.top)"
    }
  )

  // MARK: Bars

  static let barChart = ComponentStories(
    .charts, "BarChart", web: "Chart",
    summary: "Bars per category: side by side, stacked, or growing right; negative values hang below the zero line. Corners round at the end a bar grows to.",
    source: source,
    args: [
      ArgType("series", .number(1...4, step: 1), .number(3), "How many series."),
      ArgType("stacking", .options(["none", "stacked"]), .option("none"), "Side by side, or stacked."),
      ArgType("orientation", .options(["vertical", "horizontal"]), .option("vertical"), "Which way bars grow."),
      ArgType("negative", .bool, .bool(false), "Some values below zero."),
      ArgType("cornerRadius", .number(0...8, step: 1), .number(3), "The rounding at a bar's end."),
    ],
    stories: [
      Story("Grouped", play: [.hover("Bar chart"), .expectAction("hover")]),
      Story("Stacked", ["stacking": .option("stacked")]),
      Story("Horizontal", ["orientation": .option("horizontal"), "series": .number(1)]),
      Story("Negative values", ["negative": .bool(true), "series": .number(2)]),
    ],
    render: { args, context in
      let categories = Int(args.option("orientation") == "horizontal" ? 6 : 8)
      let stores = ChartSamples.categorical(count: Int(args.number("series")), categories: categories, negative: args.bool("negative"))
      let stacking = Self.stacking(args.option("stacking"))
      let orientation: ChartOrientation = args.option("orientation") == "horizontal" ? .horizontal : .vertical
      let radius = args.float("cornerRadius")
      let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        for s in stores { BarMark(s, stacking: stacking, orientation: orientation).cornerRadius(radius) }
      }
      .chartCategories(orientation == .horizontal ? Array(ChartSamples.languages.prefix(categories)) : Array(ChartSamples.months.prefix(categories)))
      .chartLegend(stores.count > 1 ? .top : .none)
      .chartInteractions([.tooltip, .legendToggle])
      .chartTitle("Bar chart")
      return Self.sized(Self.reporting(chart, context))
    },
    snippet: { args in
      "Chart {\n  for series in data { BarMark(series, stacking: .\(args.option("stacking")), orientation: .\(args.option("orientation"))) }\n}\n.chartCategories(months)"
    }
  )

  // MARK: Histogram

  static let histogram = ComponentStories(
    .charts, "Histogram", web: "Chart",
    summary: "Values counted into equal bins (ChartBinning), drawn as touching bars on a linear axis; the bin count by Freedman–Diaconis or fixed.",
    source: "Sources/MetalGraphicsCore/Charts/ChartData.swift",
    args: [
      ArgType("samples", .number(50...5000, step: 50), .number(1000), "How many values."),
      ArgType("bins", .options(["automatic", "10", "20", "40"]), .option("automatic"), "How many bins."),
    ],
    stories: [
      Story("Automatic bins"),
      Story("Fixed bins", ["bins": .option("10")]),
    ],
    render: { args, context in
      let values = ChartSamples.normal(count: Int(args.number("samples")))
      let rule: ChartBinning.Rule = Int(args.option("bins")).map { .count($0) } ?? .automatic
      let (store, width) = ChartBinning.bin(values, rule: rule)
      let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        BarMark(store, width: width).cornerRadius(1)
      }
      .chartInteractions(.hover)
      .chartTitle("Histogram")
      return Self.sized(Self.reporting(chart, context))
    },
    snippet: { args in
      let rule = args.option("bins") == "automatic" ? ".automatic" : ".count(\(args.option("bins")))"
      return "let (bins, width) = ChartBinning.bin(values, rule: \(rule))\nChart { BarMark(bins, width: width) }"
    }
  )

  // MARK: Scatter

  static let scatterChart = ComponentStories(
    .charts, "ScatterChart", web: "Chart",
    summary: "A dot per point, a bubble sized by area when the series has sizes; past 5,000 points in view, a density grid in the series' colour.",
    source: source,
    args: [
      ArgType("points", .number(20...50000, step: 10), .number(160), "How many points."),
      ArgType("bubble", .bool, .bool(false), "Size each point by a third value."),
    ],
    stories: [
      Story("Scatter", play: [.hover("Scatter chart")]),
      Story("Bubble", ["bubble": .bool(true), "points": .number(40)]),
      Story("Density", ["points": .number(50000)]),
    ],
    render: { args, context in
      let a = ChartSamples.scatter(count: Int(args.number("points")), sizes: args.bool("bubble"))
      let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        PointMark(a)
      }
      .chartInteractions(.hover)
      .chartTitle("Scatter chart")
      return Self.sized(Self.reporting(chart, context))
    },
    snippet: { _ in "Chart { PointMark(points) }" }
  )

  // MARK: Heatmap

  static let heatmap = ComponentStories(
    .charts, "Heatmap", web: "Chart",
    summary: "A grid of values coloured by the theme's sequential or diverging ramp; hover outlines a cell and names its row and column.",
    source: source,
    args: [
      ArgType("ramp", .options(["sequential", "diverging"]), .option("sequential"), "The colour ramp."),
      ArgType("rows", .number(2...7, step: 1), .number(7), "Rows."),
      ArgType("columns", .number(2...12, step: 1), .number(12), "Columns."),
    ],
    stories: [
      Story("Sequential", play: [.hover("Heatmap"), .expectAction("hover")]),
      Story("Diverging", ["ramp": .option("diverging")]),
    ],
    render: { args, context in
      let diverging = args.option("ramp") == "diverging"
      let matrix = ChartSamples.matrix(rows: Int(args.number("rows")), columns: Int(args.number("columns")), diverging: diverging)
      let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        RectMark(matrix, ramp: diverging ? .diverging : .sequential)
      }
      .chartInteractions(.hover)
      .chartTitle("Heatmap")
      return Self.sized(Self.reporting(chart, context), height: 240)
    },
    snippet: { args in "Chart { RectMark(activity, ramp: .\(args.option("ramp"))) }" }
  )

  // MARK: Pie

  static let pieChart = ComponentStories(
    .charts, "PieChart", web: "Chart",
    summary: "Slices of a whole, a donut with a hole; shares inside the slices with room, names in the legend. Hover lifts a slice out.",
    source: source,
    args: [
      ArgType("innerRadius", .number(0...0.85, step: 0.05), .number(0), "The hole, as a share of the radius."),
      ArgType("legend", .options(["top", "bottom", "none"]), .option("bottom"), "Where the legend sits."),
    ],
    stories: [
      Story("Pie", play: [.click("Python"), .expectAction("toggled Python")]),
      Story("Donut", ["innerRadius": .number(0.6)]),
    ],
    render: { args, context in
      let shares = ChartSamples.shares()
      let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
        SectorMark(shares, innerRadius: args.float("innerRadius"))
      }
      .chartCategories(ChartSamples.languages)
      .chartLegend(Self.legend(args.option("legend")))
      .chartInteractions([.tooltip, .legendToggle])
      .chartTitle("Pie chart")
      return Self.sized(Self.reporting(chart, context), width: 360, height: 300)
    },
    snippet: { args in "Chart { SectorMark(shares, innerRadius: \(swiftNumber(args.number("innerRadius")))) }\n.chartCategories(languages)" }
  )

  // MARK: Gauge

  static let gauge = ComponentStories(
    .charts, "Gauge",
    summary: "A value in a range: three quarters of a ring or a track, accent-coloured, or success, warning and destructive as it passes its thresholds.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Charts/ChartPresets.swift",
    args: [
      ArgType("value", .number(0...100, step: 1), .number(64), "The value."),
      ArgType("style", .options(["radial", "linear"]), .option("radial"), "A ring or a track."),
      ArgType("thresholds", .bool, .bool(false), "Warn at 70, alarm at 90."),
      ArgType("label", .text, .text("CPU"), "What it measures."),
    ],
    stories: [
      Story("Radial"),
      Story("Linear", ["style": .option("linear")]),
      Story("Thresholds", ["thresholds": .bool(true), "value": .number(82)]),
    ],
    render: { args, _ in
      let style: ChartGaugeStyle = args.option("style") == "linear" ? .linear : .radial
      return Gauge(
        value: args.number("value"), in: 0...100, style: style, thresholds: args.bool("thresholds") ? [70, 90] : [],
        label: args.string("label"), suffix: "%"
      ).frame(width: style == .radial ? 160 : 260)
    },
    snippet: { args in
      "Gauge(value: \(swiftNumber(args.number("value"))), in: 0...100, style: .\(args.option("style"))\(args.bool("thresholds") ? ", thresholds: [70, 90]" : ""), label: \(swiftString(args.string("label"))))"
    }
  )

  // MARK: Sparkline

  static let sparkline = ComponentStories(
    .charts, "Sparkline",
    summary: "A small line with no axes or legend: a trend beside a number, optionally over a fading area.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Charts/ChartPresets.swift",
    args: [
      ArgType("trend", .options(["up", "down"]), .option("up"), "Which way it heads."),
      ArgType("area", .bool, .bool(false), "A fading area under the line."),
      ArgType("points", .number(8...200, step: 1), .number(40), "How many points."),
    ],
    stories: [
      Story("Up"),
      Story("Down", ["trend": .option("down")]),
      Story("Area", ["area": .bool(true)]),
    ],
    render: { args, _ in
      let store = Self.trend(up: args.option("trend") == "up", points: Int(args.number("points")))
      return Sparkline(store, color: args.option("trend") == "up" ? .chart(0) : .chart(3), area: args.bool("area"))
    },
    snippet: { args in "Sparkline(latency\(args.bool("area") ? ", area: true" : ""))" }
  )

  /// A rising or falling walk, for sparklines and tiles.
  static func trend(up: Bool, points: Int, seed: UInt64 = 9) -> ChartSeriesStore {
    var r = ChartSamples.Random(seed)
    var y = 50.0
    let values = (0..<points).map { _ -> Double in
      y += (up ? 0.6 : -0.6) + r.normal() * 1.8
      return y
    }
    return ChartSeriesStore(name: up ? "Trend up" : "Trend down", values: values)
  }

  // MARK: Stat tile

  static let statTile = ComponentStories(
    .charts, "StatTile",
    summary: "A key figure on a card: its title, value, change (▲ success, ▼ destructive) and a sparkline of its trend.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Charts/ChartPresets.swift",
    args: [
      ArgType("title", .text, .text("Requests"), "What it counts."),
      ArgType("value", .text, .text("12.4k"), "The figure, written out."),
      ArgType("delta", .number(-50...50, step: 0.1), .number(3.2), "The change, in percent."),
      ArgType("spark", .bool, .bool(true), "A sparkline of the trend."),
    ],
    stories: [
      Story("Up"),
      Story("Down", ["delta": .number(-4.8), "title": .text("Errors"), "value": .text("38")]),
      Story("No sparkline", ["spark": .bool(false)]),
    ],
    render: { args, _ in
      let delta = args.number("delta")
      return StatTile(
        args.string("title"), value: args.string("value"), delta: delta,
        spark: args.bool("spark") ? Self.trend(up: delta >= 0, points: 30) : nil, color: delta >= 0 ? .chart(0) : .chart(3)
      )
    },
    snippet: { args in
      "StatTile(\(swiftString(args.string("title"))), value: \(swiftString(args.string("value"))), delta: \(swiftNumber(args.number("delta")))\(args.bool("spark") ? ", spark: trend" : ""))"
    }
  )

  // MARK: Streaming

  static let streamingChart = ComponentStories(
    .charts, "StreamingChart", web: "Chart",
    summary: "A live feed: 100,000 points in a ring, a window following the newest, decimated to four points per pixel column; an append folds in only the new points.",
    source: "Sources/MetalGraphicsCore/Charts/ChartDecimator.swift",
    args: [
      ArgType("running", .bool, .bool(false), "Append points every frame."),
      ArgType("rate", .number(10...5000, step: 10), .number(1000), "Points appended per frame."),
      ArgType("window", .number(5...1000, step: 5), .number(120), "Seconds of x shown."),
      ArgType("frames", .number(1...100_000, step: 1), .number(240), "How many frames it appends for, running; then it holds still."),
    ],
    stories: [
      Story("Paused"),
      Story("Live", ["running": .bool(true)]),
    ],
    render: { args, _ in
      StreamingStoryView(running: args.bool("running"), rate: Int(args.number("rate")), window: args.number("window"), frames: Int(args.number("frames")))
        .frame(width: 560, height: 280)
    },
    snippet: { args in
      """
      let feed = ChartSeriesStore(name: "Signal", capacity: 100_000)
      Chart { LineMark(feed) }
        .chartXScale(.linear, domain: .follow(\(swiftNumber(args.number("window")))))
      // each frame: feed.append(x:y:) × \(Int(args.number("rate")))
      """
    }
  )

  // MARK: Dashboard

  static let dashboard = ComponentStories(
    .charts, "Dashboard",
    summary: "Stat tiles over a line, stacked bars, a donut and a heatmap on cards: the Charts board's composite. Brushing the line names the range.",
    source: "Sources/Storybook/Stories/ChartStories.swift",
    args: [
      ArgType("interactions", .options(interactionOptions), .option("all"), "What the line chart answers to."),
    ],
    stories: [
      Story("Overview", layout: .padded, play: [.hover("Requests chart"), .expectAction("hover")]),
    ],
    render: { args, context in Self.dashboardView(interactions: Self.interactions(args.option("interactions")), context) },
    snippet: { _ in "HStack { StatTile(…) × 4 }\nHStack { card(Chart { LineMark(requests) }), card(Chart { BarMark(…, stacking: .stacked) }) }\nHStack { card(Chart { SectorMark(shares, innerRadius: 0.6) }), card(Chart { RectMark(activity) }) }" }
  )

  static func card(_ title: String, _ content: UIElement) -> UIElement {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(ThemeTypography.standard.headline).foregroundColor(.label)
      content
    }
    .padding(12)
    .background(.card, in: .rect(cornerRadius: 10))
    .border(.separator, width: 0.5, in: .rect(cornerRadius: 10))
  }

  static func dashboardView(interactions: ChartInteractions, _ context: StoryContext) -> UIElement {
    let requests = ChartSamples.hourly(days: 7)
    let errors = ChartSamples.hourly(days: 7, seed: 8, name: "Errors", base: 140)
    let bars = ChartSamples.categorical(count: 3, categories: 7, seed: 21)
    let range = Text("Drag across the chart to select a range").font(ThemeTypography.standard.footnote).foregroundColor(.secondaryLabel)
    let line = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
      AreaMark(requests).gradient().opacity(0.4)
      LineMark(requests).interpolation(.monotone)
      LineMark(errors).interpolation(.monotone)
    }
    .chartXScale(.time)
    .chartLegend(.top)
    .chartInteractions(interactions)
    .chartTitle("Requests chart")
    let brush = context.action("brush", String.self)
    let hover = context.action("hover", String.self)
    line.onBrush { [weak range] r in
      guard let range else { return }
      let text = r.map { "Selected \(line.plot.engine.formatter.time($0.lower, step: 3600)) – \(line.plot.engine.formatter.time($0.upper, step: 3600))" } ?? "Drag across the chart to select a range"
      if let context = line.plot.context { range.setText(text, context) }
      brush(text)
    }
    line.onChartHover { h in if let h { hover("point \(h.index)") } }
    let stacked = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
      for s in bars { BarMark(s, stacking: .stacked) }
    }
    .chartCategories(ChartSamples.weekdays)
    .chartSeriesNames(["Web", "iOS", "macOS"])
    .chartLegend(.top)
    .chartInteractions([.tooltip, .legendToggle])
    .chartTitle("Platforms chart")
    let donut = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
      SectorMark(ChartSamples.shares(), innerRadius: ChartMetrics.donutInnerRadius)
    }
    .chartCategories(ChartSamples.languages)
    .chartLegend(.bottom)
    .chartInteractions([.tooltip, .legendToggle])
    .chartTitle("Languages chart")
    let heat = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
      RectMark(ChartSamples.matrix())
    }
    .chartInteractions(.hover)
    .chartTitle("Activity chart")
    return VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 12) {
        StatTile("Requests", value: "201k", delta: 3.2, spark: Self.trend(up: true, points: 30), width: 191)
        StatTile("Errors", value: "1,284", delta: -4.8, spark: Self.trend(up: false, points: 30, seed: 10), color: .chart(3), width: 191)
        StatTile("p95 latency", value: "182 ms", delta: 1.1, spark: Self.trend(up: true, points: 30, seed: 12), color: .chart(2), width: 191)
        StatTile("Uptime", value: "99.98%", delta: 0.0, spark: nil, width: 191)
      }
      HStack(alignment: .top, spacing: 12) {
        Self.card("Requests", VStack(alignment: .leading, spacing: 6) { line.frame(width: 440, height: 220); range })
        Self.card("Platforms", stacked.frame(width: 300, height: 240))
      }
      HStack(alignment: .top, spacing: 12) {
        Self.card("Languages", donut.frame(width: 260, height: 240))
        Self.card("Activity", heat.frame(width: 480, height: 240))
      }
    }
  }
}

/// A live feed for the StreamingChart story: appends `rate` points of `ChartSamples`' signal
/// each frame while running, and keeps frames coming only then.
final class StreamingStoryView: SingleChildElement, UIFrameObserver {
  let store = ChartSamples.stream()
  let running: Bool
  let rate: Int
  private var framesLeft: Int
  private let caption: Text

  init(running: Bool, rate: Int, window: Double, frames: Int) {
    self.running = running
    self.rate = rate
    self.framesLeft = frames
    let caption = Text("").font(ThemeTypography.standard.footnote).foregroundColor(.secondaryLabel)
    self.caption = caption
    super.init()
    let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
      LineMark(self.store).lineWidth(1)
    }
    .chartXScale(.linear, domain: .follow(window))
    .chartYScale(.linear, domain: .fixed(0, 100))
    .chartInteractions(.hover)
    .chartAnimation(0)
    .chartTitle("Streaming chart")
    self.caption.text = Self.describe(self.store, chart.plot.engine)
    self.chartEngine = chart.plot.engine
    self.child = VStack(alignment: .leading, spacing: 6) { chart; caption }
  }

  static func describe(_ store: ChartSeriesStore, _ engine: ChartEngine) -> String {
    "\(store.count) points in view of \(store.appendedCount) appended"
  }

  private weak var chartEngine: ChartEngine?

  override func mount(_ context: UIContext) {
    if self.running { context.addFrameObserver(self) }
  }

  override func unmount(_ context: UIContext) {
    context.removeFrameObserver(self)
  }

  func frameDidUpdate(_ input: Input, _ context: UIContext) {
    guard self.running, self.framesLeft > 0 else { return }
    self.framesLeft -= 1
    ChartSamples.feed(self.store, count: self.rate)
    if let engine = self.chartEngine { self.caption.setText(Self.describe(self.store, engine), context) }
    context.requestFrame()
  }
}
