import Foundation
import simd

/// Nonuniform tensor grid in the local, pre-trim unit square. Whole grid
/// lines split together so the resulting triangles share every edge.
public struct SurfaceSampling: Sendable {
  public let u: [Float]
  public let v: [Float]
  public let tolerance: Float
  public let measuredError: Float
  public var reachedTolerance: Bool { measuredError <= tolerance }

  fileprivate func parameter(_ a: Float, _ b: Float) -> SIMD2<Float> {
    let x = min(u.count - 1, max(0, Int((a * Float(u.count - 1)).rounded())))
    let y = min(v.count - 1, max(0, Int((b * Float(v.count - 1)).rounded())))
    return [u[x], v[y]]
  }
}

extension SurfacePanel {
  /// Measure edge and diagonal midpoint deviation from their chords, in
  /// model units, *after* mapping the trim. The finite sample tests only
  /// estimate error on the design surface. Supply a starting grid fine
  /// enough to resolve repeated features. Inspect reachedTolerance when
  /// the subdivision limit matters. Rim tessellation is independent.
  public func sampling(
    _ columns: Int, _ rows: Int, tolerance: Float, maxDepth: Int = 3,
    trim: (Float, Float) -> UV = { [$0, $1] }
  ) throws -> SurfaceSampling {
    guard (1...4096).contains(columns), (1...4096).contains(rows),
      tolerance.isFinite, tolerance > 0, (0...12).contains(maxDepth)
    else { throw GeometryInputError.points }
    var u = (0...columns).map { Float($0) / Float(columns) }
    var v = (0...rows).map { Float($0) / Float(rows) }
    func sample(_ a: Float, _ b: Float) throws -> Point {
      let uv = trim(a, b)
      guard uv.x.isFinite, uv.y.isFinite else { throw GeometryInputError.points }
      let p = point(uv.x, uv.y)
      guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw GeometryInputError.points }
      return p
    }
    func split(_ input: [Float], _ flags: [Bool]) -> [Float] {
      var output = [input[0]]
      output.reserveCapacity(2 * input.count)
      for i in flags.indices {
        if flags[i] { output.append((input[i] + input[i + 1]) / 2) }
        output.append(input[i + 1])
      }
      return output
    }
    func error(_ p: Point, _ q: Point, _ middle: Point) -> Float {
      simd_distance(middle, (p + q) * 0.5)
    }
    var depth = 0
    while true {
      guard u.count <= 4097, v.count <= 4097, u.count * v.count <= 500_000
      else { throw GeometryInputError.points }
      var xs = [Bool](repeating: false, count: u.count - 1)
      var ys = [Bool](repeating: false, count: v.count - 1)
      var peak: Float = 0
      // Keep one strip of samples, reusing all shared corners and edge
      // midpoints. Memory here is proportional to the grid width.
      let x = split(u, Array(repeating: true, count: xs.count))
      var start = try x.map { try sample($0, v[0]) }
      for j in ys.indices {
        let midV = (v[j] + v[j + 1]) / 2
        let mid = try x.map { try sample($0, midV) }
        let end = try x.map { try sample($0, v[j + 1]) }
        for i in xs.indices {
          let a = 2 * i
          let b = a + 2
          let center = mid[a + 1]
          let dx = max(
            error(start[a], start[b], start[a + 1]),
            error(mid[a], mid[b], center), error(end[a], end[b], end[a + 1]))
          let dy = max(
            error(start[a], end[a], mid[a]),
            error(start[a + 1], end[a + 1], center), error(start[b], end[b], mid[b]))
          let diagonal = error(start[a], end[b], center)
          peak = max(peak, dx, dy, diagonal)
          // On a ruled saddle both principal chords may be straight,
          // though the triangle diagonal still cuts across the skin.
          let both = diagonal > tolerance && max(dx, dy) <= tolerance
          if dx > tolerance || both { xs[i] = true }
          if dy > tolerance || both { ys[j] = true }
        }
        start = end
      }
      guard peak.isFinite else { throw GeometryInputError.points }
      if peak <= tolerance || depth == maxDepth {
        return SurfaceSampling(u: u, v: v, tolerance: tolerance, measuredError: peak)
      }
      u = split(u, xs)
      v = split(v, ys)
      depth += 1
    }
  }

  /// Refine the trimmed design surface, then build the same welded, closed
  /// panel with variable edge radii as shell. The refinement budget is
  /// bounded by maxDepth. A fold in an offset or bevel remains an error.
  public func adaptiveShell(
    _ columns: Int, _ rows: Int, tolerance: Float, maxDepth: Int = 3,
    wrapped: Bool = false, flipped: Bool = false, thickness: Float, gap: Float = 0,
    segments: Int = 3, trim: (Float, Float) -> UV = { [$0, $1] },
    radius: (Float, Float) -> Float = { _, _ in 0 }
  ) throws -> Geometry {
    guard !wrapped || columns >= 3, thickness.isFinite, thickness > 0, gap.isFinite,
      gap >= 0, (1...32).contains(segments)
    else { throw GeometryInputError.points }
    let grid = try sampling(columns, rows, tolerance: tolerance, maxDepth: maxDepth, trim: trim)
    return try shell(
      grid.u.count - 1, grid.v.count - 1, wrapped: wrapped, flipped: flipped,
      thickness: thickness, gap: gap, segments: segments,
      trim: { u, v in
        let p = grid.parameter(u, v)
        return trim(p.x, p.y)
      },
      radius: { u, v in
        let p = grid.parameter(u, v)
        return radius(p.x, p.y)
      })
  }
}

extension SurfacePanel {
  /// Map the unit square to four trim curves in the panel's original
  /// parameter domain by Coons interpolation. Both horizontal curves run
  /// left to right, and both vertical curves run bottom to top. Use a
  /// nonfolding boundary and align corresponding landmarks along each pair.
  public func trimmed(
    bottom: @escaping (Float) -> UV, top: @escaping (Float) -> UV,
    left: @escaping (Float) -> UV, right: @escaping (Float) -> UV
  ) throws -> SurfacePanel {
    let p00 = bottom(0)
    let p10 = bottom(1)
    let p01 = top(0)
    let p11 = top(1)
    for (a, b) in [(p00, left(0)), (p10, right(0)), (p01, left(1)), (p11, right(1))] {
      guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite,
        simd_distance(a, b) <= 1e-6
      else { throw GeometryInputError.curve }
    }
    return SurfacePanel { u, v in
      let bottomEdge = p00 * (1 - u) + p10 * u
      let topEdge = p01 * (1 - u) + p11 * u
      let vertical = (bottom(u) - bottomEdge) * (1 - v) + (top(u) - topEdge) * v
      let uv = left(v) * (1 - u) + right(v) * u + vertical
      guard uv.x.isFinite, uv.y.isFinite else { return Point(repeating: .nan) }
      return self.point(uv.x, uv.y)
    }
  }

  /// Offset in model units along the unit normal du × dv. Step is in
  /// the source parameter space, which may be radians or station indices.
  public func offset(_ distance: Float, step: UV = [0.001, 0.001]) throws -> SurfacePanel {
    guard distance.isFinite else { throw GeometryInputError.points }
    return try displaced(step: step) { _, _ in distance }
  }

  /// Raise or recess a feature by a signed distance field. Centered
  /// differences also sample just outside the trim. Wrap or clamp the
  /// underlying evaluator there. Singular normals yield nonfinite points
  /// rejected by sampling and shell construction.
  public func displaced(
    step: UV = [0.001, 0.001], by distance: @escaping (Float, Float) -> Float
  ) throws -> SurfacePanel {
    guard step.x.isFinite, step.x > 0, step.y.isFinite, step.y > 0 else {
      throw GeometryInputError.points
    }
    return SurfacePanel { u, v in
      let p = self.point(u, v)
      let amount = distance(u, v)
      if amount == 0 { return p }
      let du = self.point(u + step.x, v) - self.point(u - step.x, v)
      let dv = self.point(u, v + step.y) - self.point(u, v - step.y)
      let n = cross(du, dv)
      let squared = length_squared(n)
      guard amount.isFinite, squared.isFinite, squared > 0 else { return Point(repeating: .nan) }
      return p + normalize(n) * amount
    }
  }
}
