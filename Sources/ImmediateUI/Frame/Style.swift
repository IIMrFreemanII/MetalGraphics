import MetalGraphicsCore
import simd

/// How a node is sized, padded and painted: a plain value built with chained calls, passed to any
/// widget, written into the node's columns as it is recorded. No allocation, no closure.
///
///     ui.vstack(.padding(16).frame(maxWidth: .infinity).background(.controlBackground).cornerRadius(6)) { … }
///     ui.text("Name", .frame(width: 120, alignment: .leading))
///
/// The immediate counterpart of the retained modifiers (`.padding`, `.frame`, `.background`,
/// `.border`, `.cornerRadius`, `.glass`, `.offset`, `.opacity`, `.clipped`, `.help`), on one node
/// instead of a wrapper per modifier.
public struct Style: BitwiseCopyable, @unchecked Sendable {
  @usableFromInline var spec = LayoutSpec()
  @usableFromInline var paint = BoxPaint()
  @usableFromInline var hasPaint = false
  @usableFromInline var flags: NodeFlags = []
  /// Overrides the container's default spacing when set.
  @usableFromInline var spacing: Float = .nan
  /// Overrides the container's default child alignment, per axis, when set.
  @usableFromInline var align = float2(.nan, .nan)
  /// A label for automation and tooltips (`.help`), or empty.
  @usableFromInline var help: ImText = .empty
  /// Shadow and scale (`.shadow`, `.scale`), drawn over the node's subtree.
  @usableFromInline var effect = EffectPayload()
  @usableFromInline var hasEffect = false

  @inlinable public init() {}

  public static let none = Style()

  // MARK: Size

  /// A fixed width and/or height; nil leaves that axis to the content. `alignment` places
  /// children in a frame bigger than they are.
  @inlinable
  public func frame(width: Float? = nil, height: Float? = nil, alignment: Alignment? = nil) -> Style {
    var s = self
    if let width { s.spec.x.mode = .fixed; s.spec.x.value = width }
    if let height { s.spec.y.mode = .fixed; s.spec.y.value = height }
    if let alignment { s.align = alignment.unit }
    return s
  }

  /// Bounds on the size; a max of `.infinity` grows to fill what the parent offers.
  @inlinable
  public func frame(
    minWidth: Float? = nil, maxWidth: Float? = nil, minHeight: Float? = nil, maxHeight: Float? = nil,
    alignment: Alignment? = nil
  ) -> Style {
    var s = self
    if let minWidth { s.spec.x.min = minWidth }
    if let maxWidth {
      s.spec.x.max = maxWidth
      if maxWidth == .infinity { s.spec.x.mode = .grow }
    }
    if let minHeight { s.spec.y.min = minHeight }
    if let maxHeight {
      s.spec.y.max = maxHeight
      if maxHeight == .infinity { s.spec.y.mode = .grow }
    }
    if let alignment { s.align = alignment.unit }
    return s
  }

  /// Fills what the parent offers along both axes, or `axes`.
  @inlinable
  public func fill(_ axes: Axes = .both) -> Style {
    var s = self
    if axes.contains(.horizontal) { s.spec.x.mode = .grow; s.spec.x.max = .infinity }
    if axes.contains(.vertical) { s.spec.y.mode = .grow; s.spec.y.max = .infinity }
    return s
  }

  // MARK: Spacing

  @inlinable
  public func padding(_ length: Float) -> Style {
    var s = self
    s.spec.padding += float4(repeating: length)
    return s
  }

  @inlinable
  public func padding(horizontal: Float = 0, vertical: Float = 0) -> Style {
    var s = self
    s.spec.padding += float4(vertical, horizontal, vertical, horizontal)
    return s
  }

  @inlinable
  public func padding(top: Float = 0, leading: Float = 0, bottom: Float = 0, trailing: Float = 0) -> Style {
    var s = self
    s.spec.padding += float4(top, leading, bottom, trailing)
    return s
  }

  /// The gap between a stack's children.
  @inlinable
  public func spacing(_ length: Float) -> Style {
    var s = self
    s.spacing = length
    return s
  }

  /// Where a container's children sit in spare room.
  public func alignment(_ alignment: Alignment) -> Style {
    var s = self
    s.flags.subtract(.baselines)
    switch alignment.vertical.key.kind {
    case .firstTextBaseline: s.flags.insert(.firstBaseline)
    case .lastTextBaseline: s.flags.insert(.lastBaseline)
    default: break
    }
    // A baseline says nothing about where a stack sits in spare room: that stays the default.
    s.align = s.flags.isDisjoint(with: .baselines) ? alignment.unit : float2(alignment.xOffset, .nan)
    return s
  }

  @inlinable
  public func offset(x: Float = 0, y: Float = 0) -> Style {
    var s = self
    s.spec.offset += float2(x, y)
    return s
  }

  // MARK: Paint

  /// A fill behind the node: a colour or a role (`.controlBackground`, `.selection`).
  @inlinable
  public func background(_ color: float4) -> Style {
    var s = self
    s.paint.fill = color
    s.hasPaint = true
    return s
  }

  @inlinable
  public func border(_ color: float4, width: Float = 1) -> Style {
    var s = self
    s.paint.stroke = color
    s.paint.strokeWidth = width
    s.hasPaint = true
    return s
  }

  @inlinable
  public func cornerRadius(_ radius: Float) -> Style {
    var s = self
    s.paint.radii = float4(repeating: radius)
    return s
  }

  /// Corners as round as the size allows: a circle, a capsule.
  @inlinable
  public func capsule() -> Style {
    var s = self
    s.flags.insert(.capsule)
    return s
  }

  /// Frosted glass behind the node, made of the theme's material for `role`.
  @inlinable
  public func glass(_ role: ThemeMaterial) -> Style {
    var s = self
    s.paint.glass = Int8(role.rawValue)
    s.hasPaint = true
    return s
  }

  @inlinable
  public func opacity(_ value: Float) -> Style {
    var s = self
    s.paint.opacity *= value
    s.hasPaint = true
    return s
  }

  /// A soft shadow under everything the node draws, blurred by `radius` (about a standard
  /// deviation, in points) and moved by `x`, `y`; each shape under it casts its own, as the
  /// retained `.shadow`. Changes no size and is never culled.
  @inlinable
  public func shadow(color: float4 = float4(0, 0, 0, 0.33), radius: Float, x: Float = 0, y: Float = 0) -> Style {  // design: SwiftUI's default, as the retained ShadowElement
    var s = self
    s.effect.shadowColor = color
    s.effect.shadowRadius = radius
    s.effect.shadowOffset = float2(x, y)
    s.hasEffect = true
    return s
  }

  /// Draws the node and its subtree scaled by `scale` around `anchor` (a fraction of its rect,
  /// the middle by default). Purely visual: layout and hit-testing are unchanged.
  @inlinable
  public func scale(_ scale: Float, anchor: float2 = float2(0.5, 0.5)) -> Style {
    var s = self
    s.effect.scale *= scale
    s.effect.anchor = anchor
    s.hasEffect = true
    return s
  }

  /// Keeps what is drawn and hit under the node inside it.
  @inlinable
  public func clipped() -> Style {
    var s = self
    s.flags.insert(.clips)
    return s
  }

  /// A label for automation and the tooltip shown on hover, as `.help` on a retained element.
  @inlinable
  public func help(_ text: ImText) -> Style {
    var s = self
    s.help = text
    return s
  }

  @inlinable
  public func disabled(_ disabled: Bool = true) -> Style {
    var s = self
    if disabled { s.flags.insert(.disabled) } else { s.flags.remove(.disabled) }
    return s
  }

  /// Whether the node and everything in it can be hit: with `false` they are drawn but never
  /// hovered, pressed, clicked or focused by the pointer (a story's specimen shown beside its
  /// controls, say).
  @inlinable
  public func hitTesting(_ enabled: Bool) -> Style {
    var s = self
    if enabled { s.flags.remove(.noHit) } else { s.flags.insert(.noHit) }
    return s
  }

  // MARK: Static starters, so a style can begin with a dot

  @inlinable public static func frame(width: Float? = nil, height: Float? = nil, alignment: Alignment? = nil) -> Style {
    Style().frame(width: width, height: height, alignment: alignment)
  }

  @inlinable public static func frame(
    minWidth: Float? = nil, maxWidth: Float? = nil, minHeight: Float? = nil, maxHeight: Float? = nil,
    alignment: Alignment? = nil
  ) -> Style {
    Style().frame(minWidth: minWidth, maxWidth: maxWidth, minHeight: minHeight, maxHeight: maxHeight, alignment: alignment)
  }

  @inlinable public static func fill(_ axes: Axes = .both) -> Style { Style().fill(axes) }
  @inlinable public static func padding(_ length: Float) -> Style { Style().padding(length) }
  @inlinable public static func padding(horizontal: Float = 0, vertical: Float = 0) -> Style {
    Style().padding(horizontal: horizontal, vertical: vertical)
  }
  @inlinable public static func padding(top: Float = 0, leading: Float = 0, bottom: Float = 0, trailing: Float = 0) -> Style {
    Style().padding(top: top, leading: leading, bottom: bottom, trailing: trailing)
  }
  @inlinable public static func spacing(_ length: Float) -> Style { Style().spacing(length) }
  @inlinable public static func alignment(_ alignment: Alignment) -> Style { Style().alignment(alignment) }
  @inlinable public static func offset(x: Float = 0, y: Float = 0) -> Style { Style().offset(x: x, y: y) }
  @inlinable public static func background(_ color: float4) -> Style { Style().background(color) }
  @inlinable public static func border(_ color: float4, width: Float = 1) -> Style { Style().border(color, width: width) }
  @inlinable public static func cornerRadius(_ radius: Float) -> Style { Style().cornerRadius(radius) }
  @inlinable public static func capsule() -> Style { Style().capsule() }
  @inlinable public static func glass(_ role: ThemeMaterial) -> Style { Style().glass(role) }
  @inlinable public static func opacity(_ value: Float) -> Style { Style().opacity(value) }
  @inlinable public static func clipped() -> Style { Style().clipped() }
  @inlinable public static func shadow(color: float4 = float4(0, 0, 0, 0.33), radius: Float, x: Float = 0, y: Float = 0) -> Style {  // design: SwiftUI's default
    Style().shadow(color: color, radius: radius, x: x, y: y)
  }
  @inlinable public static func scale(_ scale: Float, anchor: float2 = float2(0.5, 0.5)) -> Style { Style().scale(scale, anchor: anchor) }
  @inlinable public static func help(_ text: ImText) -> Style { Style().help(text) }
  @inlinable public static func disabled(_ disabled: Bool = true) -> Style { Style().disabled(disabled) }
  @inlinable public static func hitTesting(_ enabled: Bool) -> Style { Style().hitTesting(enabled) }

  /// The axes a style fills.
  public struct Axes: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let horizontal = Axes(rawValue: 1)
    public static let vertical = Axes(rawValue: 2)
    public static let both: Axes = [.horizontal, .vertical]
  }
}

extension Alignment {
  /// 0 (leading, top) ... 1 (trailing, bottom), per axis.
  @inlinable
  var unit: float2 { float2(self.xOffset, self.yOffset) }
}

extension Alignment {
  /// An `hstack`'s children lined up on the baseline of the first line of text each has (its
  /// bottom when it has none), as SwiftUI's `.firstTextBaseline`.
  public static let firstTextBaseline = Alignment(horizontal: .center, vertical: .firstTextBaseline)
  /// The same on the last line of text.
  public static let lastTextBaseline = Alignment(horizontal: .center, vertical: .lastTextBaseline)
}
