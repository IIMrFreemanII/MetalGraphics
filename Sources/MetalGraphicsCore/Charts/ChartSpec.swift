import simd

/// What a mark draws.
public enum ChartMarkKind: UInt8, Sendable, BitwiseCopyable {
  /// A line through a series' points.
  case line
  /// The region between a series' line and its baseline (or the series stacked below).
  case area
  /// A bar per point: a category's (band scale) or a bin's (linear scale, `width` wide).
  case bar
  /// A heatmap's cells, from a `ChartMatrix`.
  case rect
  /// A dot per point; a bubble when the series has sizes.
  case point
  /// A straight line across the plot at `value`: a target, a limit.
  case rule
  /// A pie's or donut's slices, one per point of a series.
  case sector
}

/// How a line goes from point to point.
public enum ChartCurve: UInt8, Sendable, BitwiseCopyable {
  case linear
  /// A monotone cubic: smooth, and never overshoots a point.
  case monotone
  /// Level until the next point, then straight up or down.
  case step
}

/// How marks of one kind share a value axis.
public enum ChartStacking: UInt8, Sendable, BitwiseCopyable {
  /// Each from the baseline; bars side by side.
  case none
  /// On top of one another, by point index.
  case stacked
  /// Stacked, then scaled so each index sums to 1.
  case normalized
}

/// Which way bars grow.
public enum ChartOrientation: UInt8, Sendable, BitwiseCopyable {
  case vertical
  /// Categories down the y axis, values along x.
  case horizontal
}

public enum ChartAxis: UInt8, Sendable, BitwiseCopyable {
  case x, y
}

/// A chart's x or y domain.
public enum ChartDomain: Equatable, Sendable {
  /// The data's, widened to nice steps (and to 0 for bars and areas).
  case automatic
  case fixed(Double, Double)
  /// The last `span` of the data on x: a live feed's window, which moves as points arrive. Until
  /// the data spans it, the window starts at the first point and fills from the left.
  case follow(Double)
}

/// What a chart answers to.
public struct ChartInteractions: OptionSet, Sendable, Hashable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  /// A card with the values at the pointer.
  public static let tooltip = ChartInteractions(rawValue: 1 << 0)
  /// A rule at the pointer's x, and a dot on each line there.
  public static let crosshair = ChartInteractions(rawValue: 1 << 1)
  /// Scrolling or pinching zooms x about the pointer; a double click resets.
  public static let zoomX = ChartInteractions(rawValue: 1 << 2)
  /// Dragging a zoomed chart moves along x.
  public static let panX = ChartInteractions(rawValue: 1 << 3)
  /// Dragging (or ⇧-dragging when panning is on) selects an x range.
  public static let brushX = ChartInteractions(rawValue: 1 << 4)
  /// A legend entry's click hides its series; ⌥-click shows only it.
  public static let legendToggle = ChartInteractions(rawValue: 1 << 5)
  /// ← and → move the hovered point when the chart has focus.
  public static let keyboard = ChartInteractions(rawValue: 1 << 6)

  public static let none: ChartInteractions = []
  public static let hover: ChartInteractions = [.tooltip, .crosshair]
  public static let all: ChartInteractions = [.tooltip, .crosshair, .zoomX, .panX, .brushX, .legendToggle, .keyboard]
}

/// Where a chart's legend goes. Each UI draws it with its own controls, so its entries are
/// reachable by label.
public enum ChartLegendPosition: UInt8, Sendable, BitwiseCopyable {
  case top, bottom, none
}

/// One mark of a chart: what it draws, from which data, how. Plain values, so a chart compares
/// this frame's marks with the last in a few loads and does nothing when they match.
public struct ChartMark: Equatable, Sendable {
  public var kind: ChartMarkKind
  /// The data: an index the engine's `add(series:)` or `add(matrix:)` returned.
  public var source: Int32 = -1
  /// The series this mark belongs to: its colour (`.chart(series)`) and legend entry.
  public var series: Int32 = 0
  /// A colour of its own; `.zero` for the series'.
  public var color: float4 = .zero
  public var curve: ChartCurve = .linear
  public var stacking: ChartStacking = .none
  public var orientation: ChartOrientation = .vertical
  public var lineWidth: Float = 1.5
  public var cornerRadius: Float = 3
  /// A sector's hole, as a share of its radius: 0 a pie, 0.6 a donut.
  public var innerRadius: Float = 0
  /// A point's diameter; a bubble's largest.
  public var pointSize: Float = 6
  /// A rule's value on `axis`; a linear-x bar's width in data units (0: the gap between points).
  public var value: Double = 0
  /// A rule's axis: `.y` a horizontal rule.
  public var axis: ChartAxis = .y
  /// An area fading to clear at its baseline.
  public var gradient = false
  /// A heatmap's colours.
  public var ramp: ChartRamp = .sequential
  /// Opacity of an area's fill or a point's dot.
  public var opacity: Float = 1
  /// A rule's annotation.
  public var label: String = ""

  public init(_ kind: ChartMarkKind) { self.kind = kind }
}

/// Everything about a chart but its marks.
public struct ChartConfig: Equatable, Sendable {
  public var xScale: ChartScaleType = .linear
  public var yScale: ChartScaleType = .linear
  public var xDomain: ChartDomain = .automatic
  public var yDomain: ChartDomain = .automatic
  /// A band axis's names, and a pie's slices'.
  public var categories: [String] = []
  /// Names by series index, for the legend and tooltip; a series' store name otherwise.
  public var seriesNames: [String] = []
  public var showsXAxis = true
  public var showsYAxis = true
  public var showsGrid = true
  public var legend: ChartLegendPosition = .none
  public var interactions: ChartInteractions = .hover
  /// How long a data change morphs, in seconds; 0 snaps.
  public var animationDuration: Float = 0.35
  /// Whether the first data drawn grows from the baseline (off, so a chart opens still).
  public var animatesAppearance = false
  /// Added to each value in the tooltip: " ms", "%".
  public var valueSuffix = ""
  /// About how many ticks each axis gets per 100 points.
  public var tickDensity: Float = 1.2
  /// Space round the plot: the board's 8, or less for a sparkline.
  public var padding: Float = ChartMetrics.plotPadding

  public init() {}
}

/// What the pointer is over.
public struct ChartHover: Equatable, Sendable {
  public var mark: Int32
  public var series: Int32
  /// The point's index in its series, a heatmap cell's row × columns + column.
  public var index: Int32
  public var x: Double
  public var y: Double
  /// Where it is drawn, in the chart's points from its top left.
  public var location: float2
}

/// A legend entry, for the UI to draw with its own controls.
public struct ChartLegendItem: Equatable {
  public var series: Int32
  public var name: String
  public var color: float4
  public var isHidden: Bool
}

/// What changed in the last call into the engine, for the UI to invalidate no more than that.
public struct ChartChange: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  /// Something drawn changed: redraw.
  public static let redraw = ChartChange(rawValue: 1 << 0)
  public static let hover = ChartChange(rawValue: 1 << 1)
  public static let brush = ChartChange(rawValue: 1 << 2)
  public static let domain = ChartChange(rawValue: 1 << 3)
  public static let legend = ChartChange(rawValue: 1 << 4)
}
