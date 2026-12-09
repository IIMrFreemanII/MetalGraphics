import Foundation
import simd

/// A small line with no axes, legend or interaction: a trend beside a number.
///
///     Sparkline(latency).sparklineArea()
public final class Sparkline: SingleChildElement {
  public let plot: ChartPlot
  public static let idealSize = float2(120, 32)

  public init(_ series: ChartSeriesStore, color: float4 = .chart(0), area: Bool = false, size: float2 = Sparkline.idealSize) {
    var config = ChartConfig()
    config.showsXAxis = false
    config.showsYAxis = false
    config.showsGrid = false
    config.interactions = .none
    config.padding = 2
    config.animationDuration = 0
    var content = [LineMark(series).foregroundStyle(color).lineWidth(1.5)]
    if area { content.insert(AreaMark(series).foregroundStyle(color).gradient().opacity(0.35), at: 0) }
    let plot = ChartPlot(content: content, config: config)
    plot.title = series.name
    self.plot = plot
    super.init()
    self.applyContent([plot.frame(width: size.x, height: size.y)])
  }
}

/// The sizes of a `StatTile`: the Charts board's.
public enum StatTileMetrics {
  public static let padding: Float = 12
  public static let radius: Float = 10
  public static let titleFont = ThemeTypography.standard.subheadline
  public static let valueFont = ThemeTypography.standard.title2
  public static let deltaFont = ThemeTypography.standard.footnote
  public static let width: Float = 210
  /// The sparkline, right of the text.
  public static let sparkSize = float2(72, 32)
  public static let spacing: Float = 12
}

/// A key figure on a card: its title, value and change (▲ in the success colour, ▼ in the
/// destructive one) stacked on the left and, if given, a sparkline of its trend on the right,
/// as the Charts board lays it out.
///
///     StatTile("Requests", value: "12.4k", delta: 3.2, spark: requests)
public final class StatTile: SingleChildElement {
  public init(_ title: String, value: String, delta: Double? = nil, spark: ChartSeriesStore? = nil, color: float4 = .chart(0), width: Float = StatTileMetrics.width) {
    super.init()
    let deltaText: Text? = delta.map { d in
      let up = d >= 0
      let formatted = String(format: "%@%.1f%%", up ? "▲ " : "▼ ", abs(d))
      return Text(formatted).font(StatTileMetrics.deltaFont).foregroundColor(up ? .success : .destructive)
    }
    let text = VStack(alignment: .leading, spacing: 2) {
      Text(title).font(StatTileMetrics.titleFont).foregroundColor(.secondaryLabel)
      Text(value).font(StatTileMetrics.valueFont).foregroundColor(.label)
      if let deltaText { deltaText }
    }
    // Found by the tile's title, as the immediate tile's is: series names repeat.
    let line = spark.map { series -> Sparkline in
      let line = Sparkline(series, color: color, area: true, size: StatTileMetrics.sparkSize)
      line.plot.title = title
      return line
    }
    let content = HStack(alignment: .center, spacing: StatTileMetrics.spacing) {
      text.frame(maxWidth: .infinity, alignment: .leading)
      if let line { line }
    }
    self.applyContent([
      content
        .padding(StatTileMetrics.padding)
        .frame(width: width, alignment: .leading)
        .background(.card, in: .rect(cornerRadius: StatTileMetrics.radius))
        .border(.separator, width: 0.5, in: .rect(cornerRadius: StatTileMetrics.radius)),
    ])
  }
}

/// A value in a range: three quarters of a ring, or a track, coloured by the thresholds passed
/// (accent with none; else success, warning, destructive).
///
///     Gauge(value: 72, in: 0...100, style: .radial, thresholds: [70, 90], label: "CPU")
public final class Gauge: UIRenderableElement, AutomationLabelled {
  public private(set) var value: Double
  public let range: ClosedRange<Double>
  public let style: ChartGaugeStyle
  public let thresholds: [Double]
  public let label: String
  public var suffix: String
  private let renderer = ChartGaugeRenderer()
  private var position = float2.zero
  private var size = float2.zero
  private weak var context: UIContext?
  private var shown: Double
  private var animationFrom = 0.0
  private var animationStart = 0.0

  public init(value: Double, in range: ClosedRange<Double> = 0...1, style: ChartGaugeStyle = .radial, thresholds: [Double] = [], label: String = "", suffix: String = "") {
    self.value = value
    self.shown = value
    self.range = range
    self.style = style
    self.thresholds = thresholds
    self.label = label
    self.suffix = suffix
    super.init()
  }

  package var automationLabel: String? { self.label.isEmpty ? nil : "\(self.label) \(self.renderer.text(self.value, suffix: self.suffix))" }

  /// Moves the gauge to `value`, easing over the theme's interaction time.
  public func setValue(_ value: Double, _ context: UIContext) {
    guard value != self.value else { return }
    self.animationFrom = self.shown
    self.animationStart = context.clock()
    self.value = value
    context.requestFrame()
  }

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
  }

  public override func unmount(_ context: UIContext) {
    context.unregisterRenderableView(self)
    self.context = nil
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    ChartGaugeRenderer.idealSize(style: self.style, width: proposal.width ?? (self.style == .radial ? 140 : 220))
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = self.sizeThatFits(proposal)
    return self.size
  }

  public override func getSize() -> float2 { self.size }
  public override func calcPosition(_ position: float2) { self.position = position }
  public override var paintBounds: ClipRect? { ClipRect(position: self.position, size: self.size) }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    if self.shown != self.value, let context = self.context {
      let t = Float(min((context.clock() - self.animationStart) / 0.25, 1))
      let e = 1 - (1 - t) * (1 - t) * (1 - t)
      self.shown = t >= 1 ? self.value : self.animationFrom + (self.value - self.animationFrom) * Double(e)
      if t < 1 { context.requestFrame() }
    }
    let origin = effect.apply(to: self.position) - renderer.size * 0.5
    self.renderer.draw(
      renderer, origin: origin, size: self.size * effect.scale, value: self.shown, range: self.range, style: self.style,
      thresholds: ChartThresholds(self.thresholds), label: self.label, suffix: self.suffix, opacity: effect.opacity
    )
  }
}
