import simd

/// One mark of a `Chart`, with the data it draws: what a `@ChartContentBuilder` collects. Made
/// by `LineMark`, `AreaMark`, `BarMark`, `PointMark`, `RectMark`, `RuleMark` and `SectorMark`,
/// and changed by their modifiers.
public struct ChartMarkContent {
  public var mark: ChartMark
  public var series: ChartSeriesStore?
  public var matrix: ChartMatrix?
  /// Whether `.series(_:)` set the mark's series index, rather than its data's order.
  var explicitSeries = false

  init(_ kind: ChartMarkKind, series: ChartSeriesStore? = nil, matrix: ChartMatrix? = nil) {
    self.mark = ChartMark(kind)
    self.series = series
    self.matrix = matrix
  }

  private func with(_ change: (inout ChartMarkContent) -> Void) -> ChartMarkContent {
    var copy = self
    change(&copy)
    return copy
  }

  /// The series this mark belongs to, for its colour and legend entry; by default, its data's
  /// place among the chart's series.
  public func series(_ index: Int) -> ChartMarkContent { self.with { $0.mark.series = Int32(index); $0.explicitSeries = true } }
  /// A colour of its own, a role or hue, instead of the series'.
  public func foregroundStyle(_ color: float4) -> ChartMarkContent { self.with { $0.mark.color = color } }
  public func interpolation(_ curve: ChartCurve) -> ChartMarkContent { self.with { $0.mark.curve = curve } }
  public func lineWidth(_ width: Float) -> ChartMarkContent { self.with { $0.mark.lineWidth = width } }
  public func stacking(_ stacking: ChartStacking) -> ChartMarkContent { self.with { $0.mark.stacking = stacking } }
  public func cornerRadius(_ radius: Float) -> ChartMarkContent { self.with { $0.mark.cornerRadius = radius } }
  public func opacity(_ opacity: Float) -> ChartMarkContent { self.with { $0.mark.opacity = opacity } }
  /// An area fading to clear at its baseline.
  public func gradient(_ on: Bool = true) -> ChartMarkContent { self.with { $0.mark.gradient = on } }
  /// A point's diameter; a bubble's largest.
  public func symbolSize(_ size: Float) -> ChartMarkContent { self.with { $0.mark.pointSize = size } }
  /// A rule's annotation.
  public func annotation(_ label: String) -> ChartMarkContent { self.with { $0.mark.label = label } }
}

/// A line through a series: `LineMark(cpu).interpolation(.monotone)`.
public func LineMark(_ series: ChartSeriesStore) -> ChartMarkContent {
  ChartMarkContent(.line, series: series)
}

/// The area under a series, or over the series stacked below it: `AreaMark(a, stacking: .stacked)`.
public func AreaMark(_ series: ChartSeriesStore, stacking: ChartStacking = .none) -> ChartMarkContent {
  var c = ChartMarkContent(.area, series: series)
  c.mark.stacking = stacking
  c.mark.opacity = stacking == .none ? 0.25 : 0.85
  return c
}

/// A bar per point: per category (with `chartCategories`) side by side or stacked, or per bin
/// `width` wide on a linear x, as a histogram.
public func BarMark(
  _ series: ChartSeriesStore, stacking: ChartStacking = .none, orientation: ChartOrientation = .vertical, width: Double = 0
) -> ChartMarkContent {
  var c = ChartMarkContent(.bar, series: series)
  c.mark.stacking = stacking
  c.mark.orientation = orientation
  c.mark.value = width
  c.mark.cornerRadius = ChartMetrics.barCornerRadius
  return c
}

/// A dot per point; a bubble, sized by area, when the series has sizes.
public func PointMark(_ series: ChartSeriesStore) -> ChartMarkContent {
  var c = ChartMarkContent(.point, series: series)
  if series.hasSizes {
    c.mark.pointSize = 28
    c.mark.opacity = 0.7
  }
  return c
}

/// A heatmap's cells, coloured by the theme's ramp.
public func RectMark(_ matrix: ChartMatrix, ramp: ChartRamp = .sequential) -> ChartMarkContent {
  var c = ChartMarkContent(.rect, matrix: matrix)
  c.mark.ramp = ramp
  return c
}

/// A horizontal rule at `y`: a target, a limit.
public func RuleMark(y: Double, label: String = "") -> ChartMarkContent {
  var c = ChartMarkContent(.rule)
  c.mark.value = y
  c.mark.axis = .y
  c.mark.lineWidth = 1
  c.mark.label = label
  return c
}

/// A vertical rule at `x`.
public func RuleMark(x: Double, label: String = "") -> ChartMarkContent {
  var c = ChartMarkContent(.rule)
  c.mark.value = x
  c.mark.axis = .x
  c.mark.lineWidth = 1
  c.mark.label = label
  return c
}

/// A pie's slices, one per point of `series`, named by `chartCategories`; a donut with an
/// `innerRadius` (a share of the radius, the board's 0.6).
public func SectorMark(_ series: ChartSeriesStore, innerRadius: Float = 0) -> ChartMarkContent {
  var c = ChartMarkContent(.sector, series: series)
  c.mark.innerRadius = innerRadius
  return c
}

/// Collects a chart's marks, with `if`, `if`/`else` and `for`.
@resultBuilder
public enum ChartContentBuilder {
  public static func buildExpression(_ mark: ChartMarkContent) -> [ChartMarkContent] { [mark] }
  public static func buildExpression(_ marks: [ChartMarkContent]) -> [ChartMarkContent] { marks }
  public static func buildBlock(_ parts: [ChartMarkContent]...) -> [ChartMarkContent] { parts.flatMap { $0 } }
  public static func buildOptional(_ part: [ChartMarkContent]?) -> [ChartMarkContent] { part ?? [] }
  public static func buildEither(first: [ChartMarkContent]) -> [ChartMarkContent] { first }
  public static func buildEither(second: [ChartMarkContent]) -> [ChartMarkContent] { second }
  public static func buildArray(_ parts: [[ChartMarkContent]]) -> [ChartMarkContent] { parts.flatMap { $0 } }
}
