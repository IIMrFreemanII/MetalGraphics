import simd

// The analytic shapes charts are drawn from, beside the rounded boxes and ellipses they also use.
// None is baked: a sector or an area strip changing every frame costs one `VectorItem` write.

extension Graphics2D {
  /// Fills a ring's sector centred at `center`, window centered, y down, in points: from
  /// `startAngle` to `endAngle` (radians, clockwise from 12 o'clock), between `innerRadius` (0 for a
  /// pie slice) and `outerRadius`, leaving `gap` points along each straight edge.
  public func draw(
    sector center: float2, innerRadius: Float, outerRadius: Float, startAngle: Float, endAngle: Float,
    gap: Float = 0, color: float4
  ) {
    let sweep = endAngle - startAngle
    guard outerRadius > innerRadius, sweep > 0, color.w != 0 else { return }
    var item = VectorItem(kind: VectorItem.Kind.annularSector.rawValue, flags: VectorItem.closedFlag)
    item.row0 = float4(1, 0, 0, 1)
    item.row1 = float4(0, 1, 0, 0)
    item.params0 = float4(center.x, center.y, max(innerRadius, 0), outerRadius)
    item.params1 = float4((startAngle + endAngle) * 0.5, min(sweep * 0.5, .pi), gap * 0.5, 0)
    let bounds = Self.sectorBounds(innerRadius: max(innerRadius, 0), outerRadius: outerRadius, start: startAngle, end: endAngle)
    let pad = 1 / self.pixelsPerPoint
    item.clip = float4(center.x + bounds.x - pad, center.y + bounds.y - pad, center.x + bounds.z + pad, center.y + bounds.w + pad)
    item.color = color
    self.draw(vector: item)
  }

  /// Fills one vertical strip of an area, window centered, y down, in points: `x0`..<`x1`,
  /// between the top edge from `top.x` (at x0) to `top.y` (at x1) and the bottom edge from
  /// `bottom.x` to `bottom.y`. With `bottomColor`, it fades from `color` at `gradient.x` to
  /// `bottomColor` at `gradient.y`. Strips that share an x butt with no seam.
  public func draw(
    areaSlice x0: Float, _ x1: Float, top: float2, bottom: float2, color: float4,
    bottomColor: float4? = nil, gradient: float2 = .zero
  ) {
    guard x1 > x0, color.w != 0 || (bottomColor?.w ?? 0) != 0 else { return }
    var item = VectorItem(kind: VectorItem.Kind.areaSlice.rawValue, flags: VectorItem.closedFlag)
    item.row0 = float4(1, 0, 0, 1)
    item.row1 = float4(0, 1, 0, 0)
    item.params0 = float4(x0, x1, top.x, top.y)
    let fades = bottomColor != nil && gradient.y > gradient.x
    item.params1 = float4(bottom.x, bottom.y, fades ? gradient.x : 0, fades ? gradient.y : 0)
    let pad = 1 / self.pixelsPerPoint
    let minY = min(min(top.x, top.y), min(bottom.x, bottom.y))
    let maxY = max(max(top.x, top.y), max(bottom.x, bottom.y))
    item.clip = float4(x0, minY - pad, x1, maxY + pad)
    item.color = color
    if let bottomColor { item.stroke = self.resolve(bottomColor) }
    self.draw(vector: item)
  }

  /// A sector's bounds relative to its center: the arc's ends at both radii, and every axis
  /// extreme the sweep passes. min x, min y, max x, max y.
  static func sectorBounds(innerRadius: Float, outerRadius: Float, start: Float, end: Float) -> float4 {
    // Angle a, clockwise from 12 o'clock, y down: (sin a, -cos a).
    func point(_ a: Float, _ r: Float) -> float2 { float2(sin(a), -cos(a)) * r }
    var lo = simd_min(point(start, outerRadius), point(end, outerRadius))
    var hi = simd_max(point(start, outerRadius), point(end, outerRadius))
    lo = simd_min(lo, simd_min(point(start, innerRadius), point(end, innerRadius)))
    hi = simd_max(hi, simd_max(point(start, innerRadius), point(end, innerRadius)))
    if end - start >= 2 * .pi { return float4(-outerRadius, -outerRadius, outerRadius, outerRadius) }
    // The quarter turns inside the sweep: up, right, down, left.
    var k = (start / (.pi / 2)).rounded(.up)
    while k * (.pi / 2) <= end {
      let p = point(k * (.pi / 2), outerRadius)
      lo = simd_min(lo, p)
      hi = simd_max(hi, p)
      k += 1
    }
    return float4(lo.x, lo.y, hi.x, hi.y)
  }
}
