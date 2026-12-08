import simd

// The vector primitives a UI draws through `Graphics2D.draw(_:paint:placement:...)`: a shape,
// how it is painted and where it is put. The retained `VectorShape` elements and the animated
// glyph player build these and call the same function.

/// A shape, in its drawing's own units, y down. Circles, ellipses and rounded rectangles are
/// evaluated analytically, so changing them is free; only a `VectorPath` whose outline changes
/// is baked again.
public enum VectorGeometry {
  case circle(center: float2, radius: Float)
  case ellipse(center: float2, radii: float2)
  /// `origin` is the top left corner; `cornerRadius` is clamped to half the shorter side. The
  /// stroke starts where the top edge does and runs clockwise.
  case roundedRect(origin: float2, size: float2, cornerRadius: Float)
  case path(VectorPath)
}

/// How a shape is painted.
public struct VectorPaint {
  /// A stroke along the outline, round capped and joined, `lineWidth` wide; else a fill.
  public var isStroke: Bool
  public var color: float4
  public var lineWidth: Float
  /// The part of a stroke drawn, as fractions of its length: from, to. Fills are never trimmed.
  public var trim: float2

  public init(isStroke: Bool = false, color: float4 = .black, lineWidth: Float = 1, trim: float2 = float2(0, 1)) {
    self.isStroke = isStroke
    self.color = color
    self.lineWidth = lineWidth
    self.trim = trim
  }
}

/// Where a shape is put, in its drawing's units: scaled about its anchor, turned about its
/// anchor, offset, then `extra`. None of it ever re-bakes anything.
public struct VectorPlacement {
  /// Degrees, clockwise on screen, about `rotationAnchor`: the shape's center when nil.
  public var rotation: Float
  /// About `scaleAnchor`: the shape's center when nil. A stroke scales with it.
  public var scale: Float
  public var rotationAnchor: float2?
  public var scaleAnchor: float2?
  public var offset: float2
  public var opacity: Float
  /// A map applied after offset, rotation and scale: what an animated glyph part's skew and
  /// uneven scale go through.
  public var extra: (linear: float2x2, translation: float2)?

  public init(
    rotation: Float = 0, scale: Float = 1, rotationAnchor: float2? = nil, scaleAnchor: float2? = nil,
    offset: float2 = .zero, opacity: Float = 1, extra: (linear: float2x2, translation: float2)? = nil
  ) {
    self.rotation = rotation
    self.scale = scale
    self.rotationAnchor = rotationAnchor
    self.scaleAnchor = scaleAnchor
    self.offset = offset
    self.opacity = opacity
    self.extra = extra
  }
}

/// The map from a window point to a drawn shape's local units, and where the shape covered
/// anything, as of one draw: what hit-testing it needs until the next.
public struct VectorHitTransform {
  /// `local = linear * point + translation`, for a point in the window, top left origin.
  public var linear: float2x2
  public var translation: float2
  /// Where the shape covered anything, in the same window points.
  public var clipMin: float2
  public var clipMax: float2
}

// MARK: - Evaluating a shape

extension VectorGeometry {
  /// Called before anything else each frame it is drawn, with how many points and pixels one
  /// local unit covers. False when there is nothing to draw.
  package func prepare(paint: VectorPaint, pixelsPerUnit: Float, baker: VectorBaker) -> Bool {
    switch self {
    case .path(let path):
      return path.prepare(isStroke: paint.isStroke, lineWidth: paint.lineWidth, pixelsPerUnit: pixelsPerUnit, baker: baker)
    default:
      return true
    }
  }

  /// Holds the outline, not the stroke around it.
  package var localBounds: (min: float2, max: float2)? {
    switch self {
    case .circle(let center, let radius):
      return radius > 0 ? (center - radius, center + radius) : nil
    case .ellipse(let center, let radii):
      return radii.x > 0 && radii.y > 0 ? (center - radii, center + radii) : nil
    case .roundedRect(let origin, let size, _):
      return size.x > 0 && size.y > 0 ? (origin, origin + size) : nil
    case .path(let path):
      return path.localBounds
    }
  }

  /// Sets `kind`, `params0`, `params1`, `stroke.w` (the outline's length) and the closed flag.
  package func describe(_ item: inout VectorItem, isStroke: Bool) {
    switch self {
    case .circle(let center, let radius):
      item.kind = VectorItem.Kind.ellipse.rawValue
      item.params0 = float4(center.x, center.y, radius, radius)
      item.stroke.w = self.length
      item.flags |= VectorItem.closedFlag
    case .ellipse(let center, let radii):
      item.kind = VectorItem.Kind.ellipse.rawValue
      item.params0 = float4(center.x, center.y, radii.x, radii.y)
      item.stroke.w = self.length
      item.flags |= VectorItem.closedFlag
    case .roundedRect(let origin, let size, let cornerRadius):
      let center = origin + size * 0.5
      item.kind = VectorItem.Kind.roundedBox.rawValue
      item.params0 = float4(center.x, center.y, size.x * 0.5, size.y * 0.5)
      item.params1 = float4(repeating: Self.effectiveRadius(size, cornerRadius))
      item.stroke.w = self.length
      item.flags |= VectorItem.closedFlag
    case .path(let path):
      path.describe(&item, isStroke: isStroke)
    }
  }

  /// A rounded rectangle's corner radius, clamped to half the shorter side.
  package static func effectiveRadius(_ size: float2, _ cornerRadius: Float) -> Float {
    min(max(cornerRadius, 0), min(size.x, size.y) * 0.5)
  }

  /// Length of the outline in local units, for placing trimmed ends.
  package var length: Float {
    switch self {
    case .circle(_, let radius):
      return 2 * .pi * radius
    case .ellipse(_, let radii):
      // Ramanujan's approximation
      let a = radii.x, b = radii.y
      return .pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot())
    case .roundedRect(_, let size, let cornerRadius):
      let r = Self.effectiveRadius(size, cornerRadius)
      return 2 * (size.x - 2 * r) + 2 * (size.y - 2 * r) + 2 * .pi * r
    case .path(let path):
      return path.length
    }
  }

  package var isClosed: Bool {
    switch self {
    case .path(let path): path.isClosed
    default: true
    }
  }

  /// Signed distance to the outline, negative inside, and the position along it (0...1) of the
  /// nearest point when `along` is asked for.
  package func distance(to point: float2, along: Bool, isStroke: Bool) -> (distance: Float, along: Float) {
    switch self {
    case .circle(let center, let radius):
      let q = point - center
      return (simd_length(q) - radius, along ? VectorMath.ellipseAlong(q, float2(repeating: radius)) : 0)
    case .ellipse(let center, let radii):
      let q = point - center
      return (VectorMath.ellipseDistance(q, radii), along ? VectorMath.ellipseAlong(q, radii) : 0)
    case .roundedRect(let origin, let size, let cornerRadius):
      let q = point - (origin + size * 0.5)
      let half = size * 0.5
      let r = Self.effectiveRadius(size, cornerRadius)
      return (
        VectorMath.roundedBoxDistance(q, half, r),
        along ? VectorMath.roundedBoxAlong(q, half, r) : 0
      )
    case .path(let path):
      return path.distance(to: point, isStroke: isStroke)
    }
  }
}

/// Whether a point, in the shape's own units, is inside what is drawn: the fill, or the trimmed
/// stroke. A path answers from the outline of its last draw, so draw it first.
public func vectorHitTest(_ geometry: VectorGeometry, paint: VectorPaint, point: float2) -> Bool {
  if !paint.isStroke {
    return geometry.distance(to: point, along: false, isStroke: false).distance <= 0
  }
  let trimmed = paint.trim.x > 0 || paint.trim.y < 1
  let nearest = geometry.distance(to: point, along: trimmed, isStroke: true)
  return VectorMath.trimmedStroke(
    abs(nearest.distance), nearest.along, halfWidth: paint.lineWidth * 0.5,
    trim: paint.trim, length: geometry.length, closed: geometry.isClosed
  ) <= 0
}

// MARK: - Drawing

extension Graphics2D {
  /// Draws `geometry` painted with `paint`, put by `placement`, through the drawing's map from
  /// local units to points: `origin + point * unitScale`, where `origin` and `unitScale` are in
  /// points, window centered (the window's center is (0, 0)), y down, and `clipMin`...`clipMax`
  /// cut it in the same space. `opacity` multiplies the paint's alpha and the placement's.
  ///
  /// Draws above everything drawn so far. Returns the map back to local units, in window points
  /// with the top left as origin, for hit-testing until the next draw; nil when nothing was drawn.
  @discardableResult
  public func draw(
    _ geometry: VectorGeometry, paint: VectorPaint, placement: VectorPlacement = VectorPlacement(),
    origin: float2, unitScale: Float, clipMin: float2, clipMax: float2, opacity: Float = 1
  ) -> VectorHitTransform? {
    var color = paint.color
    color.w *= placement.opacity * opacity
    let scale = placement.scale
    guard color.w != 0, scale > 0, unitScale > 0 else { return nil }

    let pointsPerUnit = unitScale * scale
    guard
      geometry.prepare(paint: paint, pixelsPerUnit: pointsPerUnit * self.pixelsPerPoint, baker: self.vectorBaker),
      let bounds = geometry.localBounds
    else { return nil }

    // local -> drawing: scale about its anchor, turn about its anchor, then offset
    let center = (bounds.min + bounds.max) * 0.5
    let scaleAnchor = placement.scaleAnchor ?? center
    let rotationAnchor = placement.rotationAnchor ?? center
    let turn = float2x2(rotation: placement.rotation * .pi / 180)
    var linear = turn * scale
    var translation = turn * (scaleAnchor * (1 - scale) - rotationAnchor) + rotationAnchor + placement.offset
    if let extra = placement.extra {
      linear = extra.linear * linear
      translation = extra.linear * translation + extra.translation
      // squashed flat (a scale through zero): nothing to draw, and no inverse
      guard abs(linear.determinant) > 1e-6 else { return nil }
    }
    // drawing -> points
    let toPoints = linear * unitScale
    let toPointsOffset = origin + translation * unitScale

    // where it can cover anything: its bounds, its stroke and a pixel for anti-aliasing
    let margin = (paint.isStroke ? paint.lineWidth * 0.5 : 0) + 1 / pointsPerUnit
    let lo = bounds.min - margin
    let hi = bounds.max + margin
    var coverMin = float2(repeating: .greatestFiniteMagnitude)
    var coverMax = float2(repeating: -.greatestFiniteMagnitude)
    for corner in [lo, float2(hi.x, lo.y), float2(lo.x, hi.y), hi] {
      let p = toPoints * corner + toPointsOffset
      coverMin = simd_min(coverMin, p)
      coverMax = simd_max(coverMax, p)
    }
    coverMin = simd_max(coverMin, clipMin)
    coverMax = simd_min(coverMax, clipMax)
    guard coverMin.x < coverMax.x, coverMin.y < coverMax.y else { return nil }

    let inverse = toPoints.inverse
    let inverseOffset = -(inverse * toPointsOffset)

    var item = VectorItem()
    item.row0 = float4(inverse[0][0], inverse[1][0], inverseOffset.x, pointsPerUnit)
    item.row1 = float4(inverse[0][1], inverse[1][1], inverseOffset.y, 0)
    item.color = color
    item.clip = float4(coverMin.x, coverMin.y, coverMax.x, coverMax.y)
    item.stroke = float4(paint.isStroke ? paint.lineWidth * 0.5 : 0, paint.trim.x, paint.trim.y, 0)
    item.flags = paint.isStroke ? VectorItem.strokeFlag : 0
    geometry.describe(&item, isStroke: paint.isStroke)
    self.draw(vector: item)

    // The same map from a window point, top left origin.
    let halfWindow = self.size * 0.5
    return VectorHitTransform(
      linear: inverse, translation: inverseOffset - inverse * halfWindow,
      clipMin: coverMin + halfWindow, clipMax: coverMax + halfWindow
    )
  }
}

// MARK: - Math

/// The distances `compute2D` evaluates, for hit-testing on the CPU.
package enum VectorMath {
  static func trimmedStroke(
    _ centerDistance: Float, _ along: Float, halfWidth: Float, trim: float2, length: Float, closed: Bool
  ) -> Float {
    let from = trim.x, to = trim.y
    if from <= 0 && to >= 1 { return centerDistance - halfWidth }
    if to <= from { return .greatestFiniteMagnitude }
    var past: Float = 0
    if along < from || along > to {
      if closed {
        let toFrom = along < from ? from - along : 1 - along + from
        let fromTo = along > to ? along - to : along + 1 - to
        past = min(toFrom, fromTo)
      } else {
        past = along < from ? from - along : along - to
      }
    }
    return simd_length(float2(past * length, centerDistance)) - halfWidth
  }

  /// Close to the true distance near the outline, which is all a pointer needs.
  static func ellipseDistance(_ p: float2, _ radii: float2) -> Float {
    let k0 = simd_length(p / radii)
    let k1 = simd_length(p / (radii * radii))
    guard k1 > 0 else { return -min(radii.x, radii.y) }
    return k0 * (k0 - 1) / k1
  }

  static func ellipseAlong(_ p: float2, _ radii: float2) -> Float {
    let angle = atan2(p.y / radii.y, p.x / radii.x)
    let t = angle / (2 * .pi) + 1
    return t - t.rounded(.down)
  }

  static func roundedBoxDistance(_ p: float2, _ half: float2, _ r: Float) -> Float {
    let q = simd_abs(p) - half + r
    return min(max(q.x, q.y), 0) + simd_length(simd_max(q, .zero)) - r
  }

  /// Mirrors `roundedBoxAlong` in Shaders.metal.
  static func roundedBoxAlong(_ q: float2, _ half: float2, _ r: Float) -> Float {
    let inner = simd_max(half - r, .zero)
    let width = 2 * inner.x, height = 2 * inner.y
    let arc = 0.5 * .pi * r
    let total = 2 * width + 2 * height + 4 * arc
    guard total > 0 else { return 0 }
    let k = simd_clamp(q, -inner, inner)
    var e = q - k
    if e.x == 0 && e.y == 0 {
      if half.x - abs(q.x) < half.y - abs(q.y) {
        e = float2(q.x >= 0 ? 1 : -1, 0)
      } else {
        e = float2(0, q.y >= 0 ? 1 : -1)
      }
    }
    let along: Float
    if e.x == 0 && e.y < 0 {
      along = k.x + inner.x
    } else if e.x > 0 && e.y < 0 {
      along = width + atan2(e.x, -e.y) * r
    } else if e.x > 0 && e.y == 0 {
      along = width + arc + k.y + inner.y
    } else if e.x > 0 && e.y > 0 {
      along = width + arc + height + atan2(e.y, e.x) * r
    } else if e.x == 0 && e.y > 0 {
      along = width + 2 * arc + height + inner.x - k.x
    } else if e.x < 0 && e.y > 0 {
      along = 2 * width + 2 * arc + height + atan2(-e.x, e.y) * r
    } else if e.x < 0 && e.y == 0 {
      along = 2 * width + 3 * arc + height + inner.y - k.y
    } else {
      along = 2 * width + 3 * arc + 2 * height + atan2(-e.y, -e.x) * r
    }
    return along / total
  }
}
