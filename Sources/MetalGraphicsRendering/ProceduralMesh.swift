import Foundation
import simd

private typealias Point = SIMD3<Double>
private let epsilon = 1e-8

private struct Face {
  let points: [Point]
  let normal: Point

  init(_ points: [Point], normal: Point? = nil) {
    self.points = points
    self.normal = normal ?? normalize(cross(points[1] - points[0], points[2] - points[0]))
  }

  /// Split one convex polygon by a plane. Shared intersections are computed just once.
  func split(by plane: Face) -> (inside: Face?, outside: Face?, aligned: Bool?) {
    let distances = points.map { dot($0 - plane.points[0], plane.normal) }
    let positive = distances.contains { $0 > epsilon }
    let negative = distances.contains { $0 < -epsilon }
    if !positive { return (self, nil, negative ? nil : dot(normal, plane.normal) > 0) }
    if !negative { return (nil, self, nil) }
    var inside = [Point]()
    var outside = [Point]()
    for i in points.indices {
      let j = (i + 1) % points.count
      let a = distances[i]
      let b = distances[j]
      if a <= epsilon { inside.append(points[i]) }
      if a >= -epsilon { outside.append(points[i]) }
      if (a > epsilon && b < -epsilon) || (a < -epsilon && b > epsilon) {
        let p = points[i] + (points[j] - points[i]) * (a / (a - b))
        inside.append(p)
        outside.append(p)
      }
    }
    return (Face(inside, normal: normal), Face(outside, normal: normal), nil)
  }
}

private struct Solid {
  let faces: [Face]
  let operation: BooleanOperation
  let lower, upper: Point

  init(_ extrusion: Extrude, _ values: [String: Double]) throws {
    func resolve(_ d: Dimension) -> Double { d.name.flatMap { values[$0] } ?? d.value }
    let h = resolve(extrusion.height) / 2
    let b = resolve(extrusion.bevel)
    let x: Double
    let z: Double
    let r: Double
    switch extrusion.profile {
    case .circle(let radius):
      x = resolve(radius)
      z = x
      r = x
    case .rectangle(let width, let depth, let corner):
      x = resolve(width) / 2
      z = resolve(depth) / 2
      r = resolve(corner)
      guard r == 0 || r < min(x, z) else {
        throw StudioError.invalid("Corner radius must be smaller than half the short side.")
      }
    }
    guard min(h, x, z) - b > 0.00001, r == 0 || r - b > 0.00001 else {
      throw StudioError.invalid(
        "Check the extrusion size. Bevel must fit within each half-extent and rounded radius.")
    }
    let c = extrusion.center
    lower = c - Point(x, h, z)
    upper = c + Point(x, h, z)
    operation = extrusion.operation
    func ring(_ y: Double, inset: Double) -> [Point] {
      if r == 0 {
        let w = x - inset
        let d = z - inset
        return [Point(w, y, d), Point(-w, y, d), Point(-w, y, -d), Point(w, y, -d)].map { $0 + c }
      }
      var points = [Point]()
      let segments = 8
      for (i, sign) in [Point(1, 0, 1), Point(-1, 0, 1), Point(-1, 0, -1), Point(1, 0, -1)]
        .enumerated()
      {
        let base = c + sign * Point(x - r, 0, z - r)
        for j in 0..<(segments + (r == x && r == z ? 0 : 1)) {
          let a = Double(i * segments + j) * .pi / Double(segments * 2)
          points.append(base + Point((r - inset) * cos(a), y, (r - inset) * sin(a)))
        }
      }
      return points
    }
    let bottom = ring(-h, inset: b)
    let top = ring(h, inset: b)
    let rings =
      b == 0 ? [bottom, top] : [bottom, ring(-h + b, inset: 0), ring(h - b, inset: 0), top]
    var faces = [Face(bottom), Face(top.reversed())]
    for (lo, hi) in zip(rings, rings.dropFirst()) {
      for i in lo.indices {
        let j = (i + 1) % lo.count
        faces.append(Face([lo[i], hi[i], hi[j], lo[j]]))
      }
    }
    self.faces = faces
  }

  /// Partition into an interior fragment and disjoint exterior fragments.
  /// A coplanar patch is assigned to its last contributing solid.
  func partition(_ face: Face, budget: inout Int, visit: (Face, Bool, Bool) throws -> Void) throws {
    var part = face
    var aligned: Bool?
    for plane in faces {
      budget -= part.points.count
      if budget < 0 { throw StudioError.invalid("Boolean complexity limit exceeded.") }
      let split = part.split(by: plane)
      if let outside = split.outside { try visit(outside, false, false) }
      guard let inside = split.inside else { return }
      part = inside
      if let same = split.aligned { aligned = same }
    }
    try visit(part, aligned ?? true, aligned.map { !$0 } ?? true)
  }
}

extension BooleanOperation {
  fileprivate func combine(_ a: Bool, _ b: Bool) -> Bool {
    switch self {
    case .union: a || b
    case .subtract: a && !b
    case .intersect: a && b
    }
  }
}

extension Geometry {
  /// Clip the boundary of each convex extrusion against the other volumes.
  /// Keep exactly those fragments for which the two sides disagree on occupancy.
  func restMesh(overrides: [String: Double] = [:]) throws -> SceneMesh {
    _ = try parameters(overrides)
    if let surface { return try surface.triangulate(copies: copies, modeled: modelData != nil) }
    let solids = try steps.map { try Solid($0, overrides) }
    var positions = [SIMD3<Float>]()
    var normals = [SIMD3<Float>]()
    var uv = [SIMD2<Float>]()
    var ids = [UInt32]()
    var budget = 4_000_000
    func emit(_ face: Face, flip: Bool) throws {
      guard positions.count < 250_000 else {
        throw StudioError.invalid("Generator mesh too large.")
      }
      let start = UInt32(positions.count)
      let normal = flip ? -face.normal : face.normal
      let axis = abs(normal.y) > 0.95 ? Point(1, 0, 0) : normalize(cross(Point(0, 1, 0), normal))
      let other = cross(normal, axis)
      for p in face.points {
        positions.append(SIMD3<Float>(p))
        normals.append(SIMD3<Float>(normal))
        uv.append([Float(dot(p, axis)), Float(dot(p, other))])
      }
      for i in 2..<face.points.count {
        let end = start + UInt32(i)
        let a = positions[Int(start)]
        let n = cross(positions[Int(end - 1)] - a, positions[Int(end)] - a)
        guard length_squared(n) > 1e-20 else { continue }
        ids += flip ? [start, end, end - 1] : [start, end - 1, end]
      }
    }
    func classify(_ face: Face, owner: Int, index: Int, minus: Bool, plus: Bool) throws {
      if index > owner && minus == plus { return }
      if index == solids.count {
        try emit(face, flip: plus)
        return
      }
      let solid = solids[index]
      let op = solid.operation
      if index == owner {
        try classify(
          face, owner: owner, index: index + 1, minus: op.combine(minus, true),
          plus: op.combine(plus, false))
        return
      }
      let lo = face.points.reduce(Point(repeating: .infinity), simd_min)
      let hi = face.points.reduce(Point(repeating: -.infinity), simd_max)
      if (0..<3).contains(where: {
        hi[$0] < solid.lower[$0] - epsilon || lo[$0] > solid.upper[$0] + epsilon
      }) {
        try classify(
          face, owner: owner, index: index + 1, minus: op.combine(minus, false),
          plus: op.combine(plus, false))
        return
      }
      // Do not hold an inout access across recursive calls.
      var remaining = budget
      var pieces = [(Face, Bool, Bool)]()
      try solid.partition(face, budget: &remaining) { pieces.append(($0, $1, $2)) }
      budget = remaining
      for (piece, back, front) in pieces {
        // The last coplanar operand owns the patch. It sees both occupancies
        // of the prior result, even when intervening differences removed it.
        if index > owner && back != front { continue }
        try classify(
          piece, owner: owner, index: index + 1, minus: op.combine(minus, back),
          plus: op.combine(plus, front))
      }
    }
    for (i, solid) in solids.enumerated() {
      for face in solid.faces { try classify(face, owner: i, index: 0, minus: false, plus: false) }
    }
    guard !ids.isEmpty else { throw StudioError.invalid("The generator produced an empty solid.") }
    return try SceneMesh(
      positions: positions, normals: normals, uv: uv, indices: ids, copies: copies)
  }
}

extension PolygonSurface {
  /// Ear clipping preserves the original polygon winding, including concave planar faces.
  func triangulate(copies: PointCloud?, modeled: Bool = false) throws -> SceneMesh {
    _ = try halfEdges()
    var triangles = [UInt32]()
    var budget = 8_000_000
    for var face in primitives {
      // Twisted sweep sections produce non-planar quads. Keep a fixed diagonal.
      if modeled && face.count == 4 {
        for (a,b,c) in [(face[0],face[1],face[2]),(face[0],face[2],face[3])] {
          guard length_squared(cross(points[b]-points[a],points[c]-points[a])) > 1e-20 else {
            throw GeometryInputError.topology
          }
          triangles += [UInt32(a),UInt32(b),UInt32(c)]
        }
        continue
      }
      let origin = points[face[0]]
      var n = SIMD3<Float>.zero
      for i in 1..<(face.count - 1) {
        n += cross(points[face[i]] - origin, points[face[i + 1]] - origin)
      }
      guard length_squared(n) > 1e-20 else { throw GeometryInputError.topology }
      n = normalize(n)
      guard face.allSatisfy({ abs(dot(n, points[$0] - origin)) < 1e-4 }) else {
        throw GeometryInputError.topology
      }
      func side(_ a: Int, _ b: Int, _ c: Int) -> Float {
        dot(n, cross(points[b] - points[a], points[c] - points[a]))
      }
      while face.count > 2 {
        var found = false
        for i in face.indices {
          budget -= face.count
          guard budget > 0 else {
            throw StudioError.invalid("Triangulation complexity limit exceeded.")
          }
          let a = face[(i + face.count - 1) % face.count]
          let b = face[i]
          let c = face[(i + 1) % face.count]
          guard side(a, b, c) > 0,
            !face.contains(where: { p in
              p != a && p != b && p != c && side(a, b, p) >= 0 && side(b, c, p) >= 0
                && side(c, a, p) >= 0
            })
          else { continue }
          triangles += [UInt32(a), UInt32(b), UInt32(c)]
          face.remove(at: i)
          found = true
          break
        }
        if !found { throw GeometryInputError.topology }
      }
    }
    return try SceneMesh(positions: points, indices: triangles, copies: copies)
  }
}
