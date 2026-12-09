import simd

/// How a gauge is drawn.
public enum ChartGaugeStyle: UInt8, Sendable, BitwiseCopyable {
  /// Three quarters of a ring, open at the bottom, the value in the middle.
  case radial
  /// A track with a fill, the value at its end.
  case linear
}

/// Where a gauge changes colour: past `warning` to the warning colour, past `critical` to the
/// destructive one. NaN for neither. Plain values, so a frame passing them allocates nothing.
public struct ChartThresholds: Equatable, Sendable, BitwiseCopyable {
  public var warning: Double
  public var critical: Double

  public init(warning: Double = .nan, critical: Double = .nan) {
    self.warning = warning
    self.critical = critical
  }

  /// One value: past it, destructive. Two: warning, then destructive.
  public init(_ values: [Double]) {
    switch values.count {
    case 0: self.init()
    case 1: self.init(critical: values[0])
    default: self.init(warning: values[0], critical: values[1])
    }
  }

  public static let none = ChartThresholds()
  public var isEmpty: Bool { self.warning.isNaN && self.critical.isNaN }
}

/// Draws a gauge: a value in a range, coloured by the thresholds it has passed. Shared by the
/// retained `Gauge` and the immediate `ui.gauge`; it keeps its text layouts, so a steady gauge
/// allocates nothing.
public final class ChartGaugeRenderer {
  public static let radialSweep: Float = 1.5 * .pi
  public static let radialWidth: Float = 10
  public static let linearHeight: Float = 8

  private var valueText = ""
  private var valueLayout: TextLayout?
  private var labelText = ""
  private var labelLayout: TextLayout?
  public let formatter = ChartFormatter()
  /// What it measures, drawn under the value when `draw` is given no label.
  public var label = ""
  /// Identifies `label`, so an immediate frame makes its string only when it changes.
  public var labelKey: UInt64 = 0
  /// Added to the value when `draw` is given no suffix.
  public var suffix = ""

  public init() {}

  /// The colour for `value`: the accent with no thresholds; else success, warning past
  /// `warning`, destructive past `critical`.
  public static func color(_ value: Double, thresholds: ChartThresholds) -> float4 {
    guard !thresholds.isEmpty else { return .accent }
    if !thresholds.critical.isNaN, value >= thresholds.critical { return .destructive }
    if !thresholds.warning.isNaN, value >= thresholds.warning { return .warning }
    return .success
  }

  private func layout(_ text: String, _ font: TextFont, _ cache: inout String, _ layout: inout TextLayout?) -> TextLayout {
    if let l = layout, cache == text { return l }
    let l = layoutText(runs: [TextRunInput(string: text, style: TextRunStyle(font: font))], paragraph: TextParagraph(), maxSize: nil, keepsFirstLine: true)
    cache = text
    layout = l
    return l
  }

  private var textValue = Double.nan
  private var textSuffix = ""
  private var textCache = ""

  /// The value as the gauge writes it; the same value twice makes no new string.
  public func text(_ value: Double, suffix: String) -> String {
    if value == self.textValue, suffix == self.textSuffix { return self.textCache }
    self.formatter.valueSuffix = suffix
    self.textValue = value
    self.textSuffix = suffix
    self.textCache = self.formatter.number(value, digits: abs(value) < 10 && value.rounded() != value ? 1 : 0)
    return self.textCache
  }

  /// Draws it in `size` with its top left at `origin` (window centered, as `Graphics2D` draws).
  public func draw(
    _ g: Graphics2D, origin: float2, size: float2, value: Double, range: ClosedRange<Double>, style: ChartGaugeStyle,
    thresholds: ChartThresholds = .none, label: String? = nil, suffix: String? = nil, opacity: Float = 1
  ) {
    let label = label ?? self.label
    let suffix = suffix ?? self.suffix
    let span = range.upperBound - range.lowerBound
    let t = Float(span > 0 ? min(max((value - range.lowerBound) / span, 0), 1) : 0)
    var fill = Self.color(value, thresholds: thresholds)
    fill.w *= opacity
    var track = float4.fill
    track.w *= opacity
    var labelColor = float4.secondaryLabel
    labelColor.w *= opacity
    var valueColor = float4.label
    valueColor.w *= opacity
    let typography = ThemeTypography.standard
    let valueLayout = self.layout(self.text(value, suffix: suffix), style == .radial ? typography.title2 : typography.callout, &self.valueText, &self.valueLayout)
    let labelLayout = label.isEmpty ? nil : self.layout(label, typography.footnote, &self.labelText, &self.labelLayout)
    switch style {
    case .radial:
      let outer = max(min(size.x, size.y * 1.15) * 0.5 - 2, 4)
      let center = origin + float2(size.x * 0.5, 2 + outer)
      let inner = max(outer - Self.radialWidth, 0)
      let start = -Self.radialSweep * 0.5
      g.draw(sector: center, innerRadius: inner, outerRadius: outer, startAngle: start, endAngle: start + Self.radialSweep, color: track)
      if t > 0 {
        g.draw(sector: center, innerRadius: inner, outerRadius: outer, startAngle: start, endAngle: start + Self.radialSweep * t, color: fill)
      }
      // Threshold ticks across the track.
      for k in 0..<2 {
        let th = k == 0 ? thresholds.warning : thresholds.critical
        guard span > 0, !th.isNaN else { continue }
        let a = start + Self.radialSweep * Float(min(max((th - range.lowerBound) / span, 0), 1))
        let dir = float2(sin(a), -cos(a))
        var c = float4.contentBackground
        c.w *= opacity
        g.draw(stroke: center + dir * (inner - 1), to: center + dir * (outer + 1), width: 1.5, color: c)
      }
      g.draw(textLayout: valueLayout, at: center - valueLayout.size * 0.5, color: valueColor)
      if let labelLayout {
        g.draw(textLayout: labelLayout, at: center + float2(-labelLayout.size.x * 0.5, valueLayout.size.y * 0.5 + 2), color: labelColor)
      }
    case .linear:
      var y = origin.y
      if let labelLayout {
        g.draw(textLayout: labelLayout, at: float2(origin.x, y), color: labelColor)
        g.draw(textLayout: valueLayout, at: float2(origin.x + size.x - valueLayout.size.x, y + labelLayout.size.y - valueLayout.size.y), color: valueColor)
        y += max(labelLayout.size.y, valueLayout.size.y) + 4
      }
      let h = Self.linearHeight
      let r = float4(repeating: h * 0.5)
      g.draw(roundedRect: float2(origin.x, y), size: float2(size.x, h), radii: r, color: track)
      if t > 0 { g.draw(roundedRect: float2(origin.x, y), size: float2(max(size.x * t, h), h), radii: r, color: fill) }
      for k in 0..<2 {
        let th = k == 0 ? thresholds.warning : thresholds.critical
        guard span > 0, !th.isNaN else { continue }
        let x = origin.x + size.x * Float(min(max((th - range.lowerBound) / span, 0), 1))
        var c = float4.contentBackground
        c.w *= opacity
        g.draw(stroke: float2(x, y - 1), to: float2(x, y + h + 1), width: 1.5, color: c)
      }
      if labelLayout == nil {
        g.draw(textLayout: valueLayout, at: float2(origin.x + size.x - valueLayout.size.x, y + h + 4), color: valueColor)
      }
    }
  }

  /// The size a gauge asks for, `width` wide.
  public static func idealSize(style: ChartGaugeStyle, width: Float) -> float2 {
    switch style {
    case .radial: float2(width, width * 0.86)
    case .linear: float2(width, 34)
    }
  }
}
