import simd

/// A shape drawn by a `VectorCanvas`, in the canvas's own units, y down.
///
/// Every attribute is a presented value, animated through the setters in
/// UIElement+ReactiveSetters.swift. Moving, turning, scaling, recoloring, fading, stroking and
/// trimming a shape never re-bakes anything: they only change the one `VectorItem` it draws as.
/// Circles, ellipses and rounded rectangles are evaluated analytically, so changing their
/// geometry is free as well; only a `Path` whose outline changes is baked again.
///
/// Shapes are drawn in the order they are written, each above the ones before it, and hit in
/// the reverse order — each exactly inside its own outline.
open class VectorShape: UIElement, Hittable, PointerHandling {
  public enum Style {
    case fill
    case stroke
  }

  public internal(set) var style: Style = .fill
  public internal(set) var color: float4 = .black
  public internal(set) var lineWidth: Float = 1
  /// The part of a stroke drawn, as fractions of its length. Fills are never trimmed.
  public internal(set) var trim = float2(0, 1)
  /// Degrees, clockwise on screen, about `rotationAnchor` — the shape's center when nil.
  public internal(set) var rotation: Float = 0
  public internal(set) var rotationAnchor: float2? = nil
  /// About `scaleAnchor` — the shape's center when nil. A stroke scales with it.
  public internal(set) var scale: Float = 1
  public internal(set) var scaleAnchor: float2? = nil
  public internal(set) var offset: float2 = .zero
  public internal(set) var opacity: Float = 1
  /// A map applied after offset, rotation and scale, in canvas units: what an `AnimatedIcon`
  /// part's skew and uneven scale go through. Only the one `VectorItem` changes, never a bake.
  var extraTransform: (linear: float2x2, translation: float2)? = nil

  // MARK: Hittable

  public var onTap: ((Input) -> Void)?
  public var onHover: ((Bool, Input) -> Void)?
  public var onPress: ((Bool, Input) -> Void)?
  public var onDrag: ((Input) -> Void)? { nil }
  public var pointer: PointerHandlers?
  public var isHovered = false
  public var isPressed = false
  /// The canvas's laid-out rect: the grid files every shape of a canvas under all of it, and
  /// `hitTest` narrows it down to the outline.
  public internal(set) var hitPosition: float2 = .zero
  public internal(set) var hitSize: float2 = .zero

  /// Maps a window point to local units, and where the shape was drawn, as of the last frame.
  private var hitTransform: VectorHitTransform? = nil

  public override init() {
    super.init()
  }

  public override func mount(_ context: UIContext) {
    context.registerHittableView(self)
  }

  public override func unmount(_ context: UIContext) {
    self.isHovered = false
    self.isPressed = false
    self.hitTransform = nil
    context.unregisterHittableView(self)
  }

  public func hitTest(_ point: float2) -> Bool {
    guard let hit = self.hitTransform,
          point.x >= hit.clipMin.x, point.y >= hit.clipMin.y,
          point.x <= hit.clipMax.x, point.y <= hit.clipMax.y
    else { return false }
    return self.contains(hit.linear * point + hit.translation)
  }

  // MARK: - What it draws

  /// The shape to draw, in local units; nil when there is none. The core draws and hit-tests it
  /// (`VectorPrimitive.swift`).
  var vectorGeometry: VectorGeometry? { nil }

  private var vectorPaint: VectorPaint {
    VectorPaint(isStroke: self.style == .stroke, color: self.color, lineWidth: self.lineWidth, trim: self.trim)
  }

  private var vectorPlacement: VectorPlacement {
    VectorPlacement(
      rotation: self.rotation, scale: self.scale, rotationAnchor: self.rotationAnchor,
      scaleAnchor: self.scaleAnchor, offset: self.offset, opacity: self.opacity, extra: self.extraTransform
    )
  }

  /// Whether a local point is inside what is drawn: the fill, or the trimmed stroke.
  func contains(_ point: float2) -> Bool {
    guard let geometry = self.vectorGeometry else { return false }
    return vectorHitTest(geometry, paint: self.vectorPaint, point: point)
  }

  // MARK: - Drawing

  /// Draws the shape through the canvas's map from local units to points (window centered,
  /// y down): `origin + point * unitScale`, cut to `clipMin`...`clipMax`.
  final func draw(
    _ renderer: Graphics2D, origin: float2, unitScale: Float,
    clipMin: float2, clipMax: float2, opacity: Float
  ) {
    self.hitTransform = nil
    guard let geometry = self.vectorGeometry else { return }
    self.hitTransform = renderer.draw(
      geometry, paint: self.vectorPaint, placement: self.vectorPlacement,
      origin: origin, unitScale: unitScale, clipMin: clipMin, clipMax: clipMax, opacity: opacity
    )
  }

  // MARK: - Modifiers

  /// Fills the shape with `color`. Sets this shape and returns it.
  public func fill(_ color: float4) -> Self {
    self.style = .fill
    self.color = color
    return self
  }

  /// Strokes the outline with `color`, `lineWidth` wide, with round caps and joins.
  public func stroke(_ color: float4, lineWidth: Float = 1) -> Self {
    self.style = .stroke
    self.color = color
    self.lineWidth = lineWidth
    return self
  }

  /// Draws only the part of the stroke from `from` to `to`, as fractions of its length.
  public func trim(from: Float = 0, to: Float = 1) -> Self {
    self.trim = float2(from, to)
    return self
  }

  /// Turns the shape `degrees` clockwise about `anchor`, in canvas units: its center when nil.
  public func rotationEffect(_ degrees: Float, anchor: float2? = nil) -> Self {
    self.rotation = degrees
    self.rotationAnchor = anchor
    return self
  }

  /// Scales the shape, stroke and all, about `anchor`, in canvas units: its center when nil.
  public func scaleEffect(_ scale: Float, anchor: float2? = nil) -> Self {
    self.scale = scale
    self.scaleAnchor = anchor
    return self
  }

  /// Moves the shape by `offset` canvas units. Unlike `UIElement.offset`, nothing wraps it.
  public func offset(_ offset: float2) -> Self {
    self.offset = offset
    return self
  }

  public func offset(x: Float = 0, y: Float = 0) -> Self {
    self.offset(float2(x, y))
  }

  public func opacity(_ opacity: Float) -> Self {
    self.opacity = opacity
    return self
  }

  /// Called on a click inside the shape's own outline — the topmost shape there.
  public func onTap(_ callback: @escaping (Input) -> Void) -> Self {
    self.onTap = callback
    return self
  }

  /// Called with true when the pointer enters the shape's own outline, false when it leaves.
  public func onHover(_ callback: @escaping (Bool, Input) -> Void) -> Self {
    self.onHover = callback
    return self
  }

  /// Called with true when the left button goes down inside the shape's outline, and with false
  /// when it comes up, wherever the pointer is by then.
  public func onPress(_ callback: @escaping (Bool, Input) -> Void) -> Self {
    self.onPress = callback
    return self
  }

  /// The pointer's shape over the shape's outline.
  public func pointerStyle(_ style: PointerStyle?) -> Self {
    self.pointerStyle = style
    return self
  }

  /// Where the pointer is over the outline, as it moves; `.local` is the canvas's.
  public func onContinuousHover(
    coordinateSpace: CoordinateSpace = .local, perform action: @escaping (HoverPhase) -> Void
  ) -> Self {
    self.setContinuousHover(coordinateSpace, action)
    return self
  }

  /// Called when `count` clicks end inside the outline.
  public func onTapGesture(count: Int = 1, perform action: @escaping () -> Void) -> Self {
    self.setTapGesture(count, .local, HittableView.tapAction(action))
    return self
  }

  /// Called with where `count` clicks ended inside the outline.
  public func onTapGesture(
    count: Int = 1, coordinateSpace: CoordinateSpace = .local, perform action: @escaping (float2) -> Void
  ) -> Self {
    self.setTapGesture(count, coordinateSpace, action)
    return self
  }

  public func gesture(_ gesture: some Gesture) -> Self {
    self.gesture = gesture
    return self
  }
}

// MARK: - Shapes

/// A circle around `center`. Analytic: every attribute animates without baking.
public final class Circle: VectorShape {
  public internal(set) var center: float2
  public internal(set) var radius: Float

  public init(center: float2, radius: Float) {
    self.center = center
    self.radius = radius
    super.init()
  }

  override var vectorGeometry: VectorGeometry? { .circle(center: self.center, radius: self.radius) }
}

/// An ellipse around `center`. Analytic: every attribute animates without baking.
public final class Ellipse: VectorShape {
  public internal(set) var center: float2
  public internal(set) var radii: float2

  public init(center: float2, radii: float2) {
    self.center = center
    self.radii = radii
    super.init()
  }

  override var vectorGeometry: VectorGeometry? { .ellipse(center: self.center, radii: self.radii) }
}

/// A rectangle with its top left corner at `origin`, corners rounded by `cornerRadius`.
/// Analytic: every attribute animates without baking. Its stroke starts where the top edge
/// does and runs clockwise.
public class RoundedRectangle: VectorShape {
  public internal(set) var origin: float2
  public internal(set) var size: float2
  public internal(set) var cornerRadius: Float

  public init(origin: float2, size: float2, cornerRadius: Float = 0) {
    self.origin = origin
    self.size = size
    self.cornerRadius = cornerRadius
    super.init()
  }

  override var vectorGeometry: VectorGeometry? {
    .roundedRect(origin: self.origin, size: self.size, cornerRadius: self.cornerRadius)
  }
}

/// A rounded rectangle whose shorter sides are half circles.
public final class Capsule: RoundedRectangle {
  public init(origin: float2, size: float2) {
    super.init(origin: origin, size: size, cornerRadius: .greatestFiniteMagnitude)
  }
}
