import simd

/// An outline of lines and curves, and everything a vector draw needs to keep of it: its parsed
/// commands, the morph between two of them, the flattened outline and its tile of the window's
/// dynamic atlas. The retained `Path` element wraps one; an animated glyph keeps its own.
///
/// The distance field is baked into the atlas, and baked again only when the outline changes (a
/// morph, a new value, or growing so much on screen that it needs more resolution). Stroke width
/// and trim are applied when drawing, so animating them costs nothing.
///
/// A path is bound to the window of the first draw that baked it: give its tile back with
/// `releaseBake()` when its owner goes.
public final class VectorPath {
  private enum Source {
    /// Between two command lists, `morphProgress` of the way.
    case commands
    /// Run with `value` whenever it changes.
    case builder((inout PathBuilder, float4) -> Void)
  }

  private var source: Source
  public private(set) var d: String? = nil
  private var from: [SVGPathCommand] = []
  private var to: [SVGPathCommand] = []
  /// Between `from` (0) and `to` (1); values past either overshoot. Setting it marks the
  /// outline changed.
  public var morphProgress: Float = 1 {
    didSet { self.outlineChanged = true }
  }
  /// What a builder path is built from. Its unused lanes are zero.
  package var value: float4 = .zero

  /// Set when the outline changes; the next draw rebuilds it and bakes.
  package var outlineChanged = true
  private var outline = VectorOutline([], closing: true, tolerance: 1)
  private var outlineIsStroke: Bool? = nil
  private var slot: SDFSlot? = nil
  /// The window's baker `slot` is a tile of.
  private weak var baker: VectorBaker? = nil
  private var region: BakedRegion? = nil
  /// The resolution asked for at the last bake, in texels per local unit.
  private var bakedTexelsPerUnit: Float = 0
  /// How far around the outline the last stroke bake reaches, in local units.
  private var bakedHalfWidth: Float = 0

  /// A path from SVG path data (`M`, `L`, `C`, `A`, `Z` and the rest), in the drawing's units.
  public init(d: String) {
    self.source = .commands
    self.d = d
    self.to = SVGPathData.parse(d)
    self.from = self.to
  }

  /// A path built once by `build`.
  public init(_ build: (inout PathBuilder) -> Void) {
    var builder = PathBuilder()
    build(&builder)
    self.source = .commands
    self.to = builder.commands
    self.from = self.to
  }

  /// A path `build` makes from `value`, and makes again each time `value` changes.
  public init(_ value: Float, _ build: @escaping (inout PathBuilder, Float) -> Void) {
    self.source = .builder { builder, value in build(&builder, value.x) }
    self.value = float4(value, 0, 0, 0)
  }

  public init(_ value: float2, _ build: @escaping (inout PathBuilder, float2) -> Void) {
    self.source = .builder { builder, value in build(&builder, float2(value.x, value.y)) }
    self.value = float4(value.x, value.y, 0, 0)
  }

  public init(_ value: float4, _ build: @escaping (inout PathBuilder, float4) -> Void) {
    self.source = .builder(build)
    self.value = value
  }

  /// Between two outlines of the same commands, `morphProgress` of the way (0 at `from`).
  public init(morphing from: String, to: String) {
    self.source = .commands
    self.d = to
    self.from = SVGPathData.parse(from)
    self.to = SVGPathData.parse(to)
    self.morphProgress = 0
  }

  /// Gives its tile of the atlas back.
  public func releaseBake() {
    if let slot = self.slot {
      self.baker?.free(slot)
      self.slot = nil
      self.region = nil
    }
  }

  // MARK: - Outline

  /// The commands as presented now.
  package var presentedCommands: [SVGPathCommand] {
    switch self.source {
    case .commands:
      return self.morphProgress >= 1
        ? self.to
        : PathMorph.interpolate(self.from, self.to, Double(self.morphProgress))
    case .builder(let build):
      var builder = PathBuilder()
      build(&builder, self.value)
      return builder.commands
    }
  }

  /// Points the path at `d`. With `animated` and the same commands as what is shown, it keeps
  /// what is shown as `from`, restarts at `morphProgress` 0 and returns true: the caller runs
  /// the animation to 1. Otherwise it snaps and returns false.
  package func retarget(to d: String, animated: Bool) -> Bool {
    self.d = d
    let target = SVGPathData.parse(d)
    let current = self.presentedCommands
    self.source = .commands
    if animated, PathMorph.compatible(current, target) {
      self.from = current
      self.to = target
      self.morphProgress = 0
      return true
    }
    self.from = target
    self.to = target
    self.morphProgress = 1
    return false
  }

  // MARK: - Drawing

  /// Flattens and bakes the outline for a draw: `pixelsPerUnit` is how many pixels one local
  /// unit covers. False when there is nothing to draw.
  package func prepare(
    isStroke: Bool, lineWidth: Float, pixelsPerUnit: Float, baker: VectorBaker
  ) -> Bool {
    // A little over one texel per pixel, in steps of √2, so a path growing or shrinking on
    // screen re-bakes only when it crosses a step.
    let wanted = min(max(pixelsPerUnit * 1.1, 1e-3), 1e4)
    let texelsPerUnit = Float(pow(2, (log2(wanted) * 2).rounded(.up) / 2))

    let resolutionChanged = self.region != nil
      && (texelsPerUnit > self.bakedTexelsPerUnit || texelsPerUnit < self.bakedTexelsPerUnit * 0.5)
    if self.outlineChanged || self.outlineIsStroke != isStroke || resolutionChanged {
      // fills close their subpaths, strokes leave them as they are
      self.outline = VectorOutline(
        self.presentedCommands, closing: !isStroke, tolerance: 0.25 / texelsPerUnit
      )
      self.outlineIsStroke = isStroke
      self.region = nil
      self.outlineChanged = false
    }
    guard !self.outline.isEmpty else { return false }

    let halfWidth = isStroke ? lineWidth * 0.5 : 0
    if self.region == nil || halfWidth > self.bakedHalfWidth {
      // Room for the stroke to grow a little without baking again.
      let reach = isStroke ? halfWidth * 1.25 : 0
      self.baker = baker
      self.region = baker.bake(
        self.outline.segments,
        mode: isStroke ? .stroke : .fillNonZero,
        totalLength: self.outline.totalLength,
        boundsMin: self.outline.boundsMin - reach, boundsMax: self.outline.boundsMax + reach,
        texelsPerUnit: texelsPerUnit, slot: &self.slot
      )
      self.bakedTexelsPerUnit = texelsPerUnit
      self.bakedHalfWidth = reach
    }
    return self.region != nil
  }

  package var localBounds: (min: float2, max: float2)? {
    self.outline.isEmpty ? nil : (self.outline.boundsMin, self.outline.boundsMax)
  }

  package func describe(_ item: inout VectorItem, isStroke: Bool) {
    guard let region = self.region else { return }
    item.kind = (isStroke ? VectorItem.Kind.bakedStroke : .bakedFill).rawValue
    item.params0 = float4(region.boundsMin.x, region.boundsMin.y, region.boundsMax.x, region.boundsMax.y)
    item.params1 = float4(region.uvMin.x, region.uvMin.y, region.uvMax.x, region.uvMax.y)
    item.stroke.w = self.outline.totalLength
    if self.outline.isClosed {
      item.flags |= VectorItem.closedFlag
    }
  }

  package var length: Float { self.outline.totalLength }

  package var isClosed: Bool { self.outline.isClosed }

  package func distance(to point: float2, isStroke: Bool) -> (distance: Float, along: Float) {
    let nearest = self.outline.nearest(to: point)
    let distance = nearest.distanceSquared.squareRoot()
    if !isStroke, self.outline.winding(at: point) != 0 {
      return (-distance, nearest.along)
    }
    return (distance, nearest.along)
  }
}
