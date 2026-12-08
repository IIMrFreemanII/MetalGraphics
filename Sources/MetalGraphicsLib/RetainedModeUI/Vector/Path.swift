import simd

/// An outline of lines and curves: from SVG path data, from a builder closure run once, or from
/// one run again whenever the value it is given changes.
///
/// A path's distance field is baked into a tile of the dynamic atlas, and baked again only when
/// its outline changes — a morph, a new value, or growing so much on screen that it needs more
/// resolution. Stroke width and trim are applied when drawing, so animating them costs nothing.
///
/// The outline, its bake and its morph live in the core's `VectorPath`; this is the element.
public final class Path: VectorShape {
  /// What it draws.
  let vectorPath: VectorPath

  public var d: String? { self.vectorPath.d }
  var morphProgress: Float {
    get { self.vectorPath.morphProgress }
    set { self.vectorPath.morphProgress = newValue }
  }
  /// What a builder path is built from. Its unused lanes are zero.
  var value: float4 {
    get { self.vectorPath.value }
    set { self.vectorPath.value = newValue }
  }

  /// Set when the outline changes; the next draw rebuilds it and bakes.
  var outlineChanged: Bool {
    get { self.vectorPath.outlineChanged }
    set { self.vectorPath.outlineChanged = newValue }
  }

  /// A path from SVG path data (`M`, `L`, `C`, `A`, `Z` and the rest), in canvas units. An
  /// animated change of `d` morphs when both have the same commands in the same order.
  public init(d: String) {
    self.vectorPath = VectorPath(d: d)
    super.init()
  }

  /// A path built once by `build`.
  public init(_ build: (inout PathBuilder) -> Void) {
    self.vectorPath = VectorPath(build)
    super.init()
  }

  /// A path `build` makes from `value`, and makes again each frame `value` animates.
  public init(_ value: Float, _ build: @escaping (inout PathBuilder, Float) -> Void) {
    self.vectorPath = VectorPath(value, build)
    super.init()
  }

  public init(_ value: float2, _ build: @escaping (inout PathBuilder, float2) -> Void) {
    self.vectorPath = VectorPath(value, build)
    super.init()
  }

  public init(_ value: float4, _ build: @escaping (inout PathBuilder, float4) -> Void) {
    self.vectorPath = VectorPath(value, build)
    super.init()
  }

  /// Between two outlines of the same commands, `morphProgress` of the way (0 at `from`).
  init(morphing from: String, to: String) {
    self.vectorPath = VectorPath(morphing: from, to: to)
    super.init()
  }

  public override func unmount(_ context: UIContext) {
    super.unmount(context)
    self.releaseBake()
  }

  /// Gives its tile of the atlas back: for a path drawn without being mounted, when its owner
  /// goes.
  func releaseBake() {
    self.vectorPath.releaseBake()
  }

  // MARK: - Outline

  /// A new `d`: morphs to it with an animation when it has the same commands as what is shown,
  /// and snaps otherwise.
  func morph(to d: String, _ context: UIContext, animation: UIAnimation?) {
    guard d != self.d else { return }
    if self.vectorPath.retarget(to: d, animated: animation != nil), let animation {
      context.animator.run(
        self, .morph, from: Float(0).packed, to: Float(1).packed, animation, context, restart: true,
        apply: { element, value, context in
          let path = unsafeDowncast(element, to: Path.self)
          path.morphProgress = value.x
          path.outlineChanged = true
          context.invalidate()
        },
        completion: nil
      )
    } else {
      context.animator.cancel(self, .morph)
    }
    self.outlineChanged = true
    context.invalidate()
  }

  // MARK: - Drawing

  override var vectorGeometry: VectorGeometry? { .path(self.vectorPath) }
}
