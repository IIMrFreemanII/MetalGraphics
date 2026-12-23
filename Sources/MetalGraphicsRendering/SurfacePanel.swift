import Foundation
import simd

/// A parametric skin, sampled only while building a recipe. The resulting
/// geometry is a regular PolygonSurface with no runtime closures.
public struct SurfacePanel {
  public enum SamplingError: LocalizedError, Sendable {
    case folded(columns: Int, rows: Int, column: Int, row: Int, inner: Bool)
    case collapsed(columns: Int, rows: Int, triangle: Int)
    public var errorDescription: String? {
      switch self {
      case .folded(let w, let h, let x, let y, let inside):
        "The \(inside ? "inner" : "outer") skin of the \(w) × \(h) panel folds near (\(x), \(y)). Check the trim, thickness and edge clearance."
      case .collapsed(let w, let h, let face):
        "Triangle \(face) of the \(w) × \(h) panel collapsed. Check the trim and radius."
      }
    }
  }

  public typealias Point = SIMD3<Float>
  public typealias UV = SIMD2<Float>
  private let evaluate: (Float, Float) -> Point

  public init(_ point: @escaping (Float, Float) -> Point) { evaluate = point }

  /// Evaluate in the original parameter space, before trimming or offset.
  public func point(_ u: Float, _ v: Float) -> Point { evaluate(u, v) }

  /// A strip bounded by two arbitrary trim curves in the source domain.
  /// Use closed nested contours with wrapped U for a panel with an opening.
  public func between(_ start: @escaping (Float) -> UV, _ end: @escaping (Float) -> UV)
    -> SurfacePanel
  {
    SurfacePanel { u, v in
      let uv = start(u) * (1 - v) + end(u) * v
      return evaluate(uv.x, uv.y)
    }
  }

  /// Trim maps the unit square to source parameters. The outer normal is
  /// du × dv, reversed by flipped. Offsets and radii are in model units.
  /// Two adjacent panels each yield half of gap. At sharp corners a miter
  /// joins the two edge profiles. Radius takes local (u,v) along the rim.
  /// Use regular, non-folding trims and keep offsets below the local feature
  /// radius. This does not perform global self-intersection repair.
  public func shell(
    _ columns: Int, _ rows: Int, wrapped: Bool = false, flipped: Bool = false,
    thickness: Float, gap: Float = 0, segments: Int = 3,
    trim: (Float, Float) -> UV = { [$0, $1] }, radius: (Float, Float) -> Float = { _, _ in 0 }
  ) throws -> Geometry {
    guard (1...4096).contains(columns), (1...4096).contains(rows),
      !wrapped || columns >= 3, (1...32).contains(segments),
      thickness.isFinite, thickness > 0, gap.isFinite, gap >= 0
    else { throw GeometryInputError.points }
    let width = wrapped ? columns : columns + 1
    let count = width * (rows + 1)
    let perimeter = 2 * (columns + (wrapped ? 0 : rows))
    guard 2 * (count + segments * perimeter) <= 1_000_000 else { throw GeometryInputError.points }
    var outer = [Point]()
    outer.reserveCapacity(count)
    func uvAt(_ i: Int) -> UV {
      [Float(i % width) / Float(columns), Float(i / width) / Float(rows)]
    }
    func finite(_ p: Point) -> Bool { p.x.isFinite && p.y.isFinite && p.z.isFinite }
    func unit(_ v: Point) throws -> Point {
      let d = length_squared(v)
      guard d.isFinite && d > 1e-20 else { throw GeometryInputError.topology }
      return v / sqrt(d)
    }
    for i in 0..<count {
      let local = uvAt(i)
      let uv = trim(local.x, local.y)
      guard uv.x.isFinite && uv.y.isFinite else { throw GeometryInputError.points }
      let p = evaluate(uv.x, uv.y)
      guard finite(p) else { throw GeometryInputError.points }
      outer.append(p)
    }
    var normals = [Point]()
    normals.reserveCapacity(count)
    for i in 0..<count {
      let u = i % width
      let prev = u == 0 ? (wrapped ? i + width - 1 : i) : i - 1
      let next = u + 1 == width ? (wrapped ? i - width + 1 : i) : i + 1
      let du = outer[next] - outer[prev]
      let dv = outer[i + width < count ? i + width : i] - outer[i >= width ? i - width : i]
      let n = try unit(cross(du, dv))
      normals.append(flipped ? -n : n)
    }

    // Keep both skins indexed. Wrapped grids share the same column at the seam.
    var points = outer
    points.reserveCapacity(2 * count + 2 * segments * perimeter)
    for i in 0..<count { points.append(outer[i] - thickness * normals[i]) }
    var faces = [[Int]]()
    faces.reserveCapacity(4 * columns * rows + 2 * perimeter)
    func tri(_ a: Int, _ b: Int, _ c: Int) {
      if a == b || b == c || c == a { return }
      faces.append(flipped ? [a, c, b] : [a, b, c])
    }
    for y in 0..<rows {
      for x in 0..<columns {
        let a = y * width + x
        let b = y * width + (x + 1) % width
        let c = b + width
        let d = a + width
        tri(a, b, c)
        tri(a, c, d)
        tri(a + count, c + count, b + count)
        tri(a + count, d + count, c + count)
      }
    }
    var bottom = Array(0..<width)
    let top = bottom.reversed().map { $0 + rows * width }
    let loops: [[Int]]
    if wrapped {
      loops = [bottom, top]
    } else {
      for j in 1..<rows { bottom.append(j * width + columns) }
      bottom += top
      for j in (1..<rows).reversed() { bottom.append(j * width) }
      loops = [bottom]
    }

    for loop in loops {
      let size = loop.count
      var offsets = [Point]()
      var radii = [Float]()
      for (j, i) in loop.enumerated() {
        let p = outer[i]
        let n = normals[i]
        let coord = uvAt(i)
        let r = radius(coord.x, coord.y)
        guard r.isFinite, r >= 0, r * 2 < thickness else { throw GeometryInputError.points }
        radii.append(r)
        let before = outer[loop[(j + size - 1) % size]]
        let after = outer[loop[(j + 1) % size]]
        let outside = flipped ? -n : n
        let left = try unit(cross(outside, p - before))
        let right = try unit(cross(outside, after - p))
        let k = 1 + dot(left, right)
        guard k > 1e-5 else { throw GeometryInputError.topology }
        let miter = (left + right) / k
        offsets.append(miter)
        points[i] = p + (gap * 0.5 + r) * miter
        points[i + count] = points[i] - n * thickness
      }
      // March around two tangent quarter-circles. A zero-radius sample
      // collapses to one shared vertex so a fillet can run out cleanly.
      func rim(_ inner: Bool, _ step: Int) -> [Int] {
        var indices = [Int]()
        let angle = Float(step) * (.pi / 2) / Float(segments)
        for (j, i) in loop.enumerated() {
          let r = radii[j]
          let base = i + (inner ? count : 0)
          if step == 0 || r == 0 {
            indices.append(base)
            continue
          }
          let tangent = offsets[j] * (r * sin(angle))
          let depth = normals[i] * (r * (1 - cos(angle)))
          indices.append(points.count)
          points.append(points[base] - tangent + (inner ? depth : -depth))
        }
        return indices
      }
      func bridge(_ outer: [Int], _ inner: [Int]) {
        for j in 0..<size {
          let k = (j + 1) % size
          tri(outer[k], outer[j], inner[j])
          tri(outer[k], inner[j], inner[k])
        }
      }
      var front = loop
      var back = loop.map { $0 + count }
      if radii.contains(where: { $0 > 0 }) {
        for step in 1...segments {
          let next = rim(false, step)
          let reverse = rim(true, step)
          bridge(front, next)
          bridge(reverse, back)
          front = next
          back = reverse
        }
      }
      bridge(front, back)
    }
    // Reject locally collapsed or reversed offsets before baking a mesh.
    for (index, f) in faces.enumerated() {
      let n = cross(points[f[1]] - points[f[0]], points[f[2]] - points[f[0]])
      guard finite(n), length_squared(n) > 1e-20 else {
        throw SamplingError.collapsed(columns: columns, rows: rows, triangle: index)
      }
      if index < 4 * columns * rows {
        let i = f[0]
        let orient: Float = i < count ? 1 : -1
        if dot(n, normals[i % count]) * orient <= 0 {
          throw SamplingError.folded(
            columns: columns, rows: rows, column: i % width, row: (i % count) / width,
            inner: i >= count)
        }
      }
    }
    return Geometry(surface: PolygonSurface(points: points, primitives: faces))
  }
}

extension Geometry {
  /// A solid turned on a lathe: `outline` gives (distance from the axis, place along it) around
  /// the material. An outline that starts and ends on the axis makes a solid, any other closes on
  /// itself and makes a ring. Corners are rounded by `rounding`, as far as their sides allow.
  public static func turned(
    _ outline: [SIMD2<Float>], rounding: Float = 0, sides: Int = 64, segments: Int = 4,
    axis: SIMD3<Float> = [0, 1, 0], at center: SIMD3<Float> = .zero
  ) throws -> Geometry {
    typealias UV = SIMD2<Float>
    typealias Point = SIMD3<Float>
    guard (3...512).contains(sides), (1...32).contains(segments), rounding >= 0,
      rounding.isFinite, (2...4096).contains(outline.count), length_squared(axis) > 0,
      outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.x >= 0 })
    else { throw GeometryInputError.points }
    var path = outline
    let solid = path[0].x == 0 && path[path.count - 1].x == 0
    if !solid, path[0] == path[path.count - 1] { path.removeLast() }
    guard path.count >= 3, !zip(path, path.dropFirst()).contains(where: { $0 == $1 }),
      !path[(solid ? 1 : 0)..<(solid ? path.count - 1 : path.count)].contains(where: { $0.x <= 0 })
    else { throw SurfaceConstructionError.contour }
    // Counterclockwise in (distance, along), so that the outside is on the right.
    let area = path.indices.reduce(Float(0)) {
      let a = path[$1]
      let b = path[($1 + 1) % path.count]
      return $0 + a.x * b.y - a.y * b.x
    }
    guard area != 0 else { throw SurfaceConstructionError.contour }
    if area < 0 { path.reverse() }
    var profile = [UV]()
    for i in path.indices {
      let p = path[i]
      if rounding == 0 || solid && (i == 0 || i == path.count - 1) {
        profile.append(p)
        continue
      }
      let before = path[(i + path.count - 1) % path.count] - p
      let after = path[(i + 1) % path.count] - p
      let u = normalize(before)
      let v = normalize(after)
      let half = acos(max(-1, min(1, dot(u, v)))) / 2
      guard half < 1.5, half > 0.05 else {
        profile.append(p)
        continue
      }
      // Two corners share a side, an end on the axis leaves all of it.
      func room(_ side: UV, _ other: Int) -> Float {
        length(side) * (solid && (other == 0 || other == path.count - 1) ? 0.98 : 0.49)
      }
      let reach = min(
        rounding / tan(half), room(before, (i + path.count - 1) % path.count),
        room(after, (i + 1) % path.count))
      let radius = reach * tan(half)
      let middle = p + normalize(u + v) * (radius / sin(half))
      let from = p + u * reach - middle
      let to = p + v * reach - middle
      let sweep = .pi - 2 * half
      for s in 0...segments {
        let t = Float(s) / Float(segments)
        profile.append(
          middle + (from * sin((1 - t) * sweep) + to * sin(t * sweep)) / sin(sweep))
      }
    }
    let z = normalize(axis)
    let x = normalize(cross(abs(z.y) < 0.9 ? [0, 1, 0] : [1, 0, 0], z))
    let y = cross(z, x)
    var points = [Point]()
    var rings = [[Int]]()
    for p in profile {
      if p.x == 0 {
        rings.append([points.count])
        points.append(center + z * p.y)
        continue
      }
      rings.append((0..<sides).map { points.count + $0 })
      for i in 0..<sides {
        let a = Float(i) / Float(sides) * 2 * .pi
        points.append(center + z * p.y + (x * cos(a) + y * sin(a)) * p.x)
      }
    }
    var faces = [[Int]]()
    for k in rings.indices.dropLast(solid ? 1 : 0) {
      let a = rings[k]
      let b = rings[(k + 1) % rings.count]
      for i in 0..<sides {
        let j = (i + 1) % sides
        if a.count > 1 { faces.append([a[i], a[j], b[b.count > 1 ? j : 0]]) }
        if b.count > 1 { faces.append([a[a.count > 1 ? i : 0], b[j], b[i]]) }
      }
    }
    return Geometry(surface: PolygonSurface(points: points, primitives: faces))
  }
}
