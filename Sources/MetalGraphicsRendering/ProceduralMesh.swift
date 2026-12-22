import Foundation
import simd

private typealias Point = SIMD3<Double>
private let epsilon = 1e-8

private struct Face {
  let points: [Point]
  let normal: Point
  /// The normals of the curve this face stands for, one a point. Nil shades it flat.
  let curved: [Point]?
  /// Where the points were before `moved(_:)`. Cuts divide both alike.
  let origin: [Point]?

  init(_ points: [Point], normal: Point? = nil, curved: [Point]? = nil, origin: [Point]? = nil) {
    self.points = points
    self.curved = curved
    self.origin = origin
    self.normal = normal ?? normalize(cross(points[1] - points[0], points[2] - points[0]))
  }

  /// Every point moves along the normal of its curve, so faces that share an edge still do.
  func moved(_ distance: Double) -> Face {
    Face(
      points.indices.map { points[$0] + (curved?[$0] ?? normal) * distance }, normal: normal,
      curved: curved, origin: points)
  }
  func movedBack() -> Face { origin.map { Face($0, normal: normal, curved: curved) } ?? self }

  /// Split one convex polygon by a plane. Shared intersections are computed just once.
  func split(by plane: Face) -> (inside: Face?, outside: Face?, aligned: Bool?) {
    let distances = points.map { dot($0 - plane.points[0], plane.normal) }
    let positive = distances.contains { $0 > epsilon }
    let negative = distances.contains { $0 < -epsilon }
    if !positive { return (self, nil, negative ? nil : dot(normal, plane.normal) > 0) }
    if !negative { return (nil, self, nil) }
    var inside = [Point]()
    var outside = [Point]()
    var insideCurved = [Point]()
    var outsideCurved = [Point]()
    var insideOrigin = [Point]()
    var outsideOrigin = [Point]()
    for i in points.indices {
      let j = (i + 1) % points.count
      let a = distances[i]
      let b = distances[j]
      if a <= epsilon {
        inside.append(points[i])
        if let curved { insideCurved.append(curved[i]) }
        if let origin { insideOrigin.append(origin[i]) }
      }
      if a >= -epsilon {
        outside.append(points[i])
        if let curved { outsideCurved.append(curved[i]) }
        if let origin { outsideOrigin.append(origin[i]) }
      }
      if (a > epsilon && b < -epsilon) || (a < -epsilon && b > epsilon) {
        let p = points[i] + (points[j] - points[i]) * (a / (a - b))
        inside.append(p)
        outside.append(p)
        if let curved {
          let n = curved[i] + (curved[j] - curved[i]) * (a / (a - b))
          insideCurved.append(n)
          outsideCurved.append(n)
        }
        if let origin {
          let o = origin[i] + (origin[j] - origin[i]) * (a / (a - b))
          insideOrigin.append(o)
          outsideOrigin.append(o)
        }
      }
    }
    return (
      Face(
        inside, normal: normal, curved: curved == nil ? nil : insideCurved,
        origin: origin == nil ? nil : insideOrigin),
      Face(
        outside, normal: normal, curved: curved == nil ? nil : outsideCurved,
        origin: origin == nil ? nil : outsideOrigin), nil
    )
  }
}

private struct Solid {
  let faces: [Face]
  /// Each face's normal, and its distance from the origin.
  let planes: [SIMD4<Double>]
  let operation: BooleanOperation
  let lower, upper: Point
  let center, half: Point
  let corner, edge: Double
  /// How far the flat faces lie inside the curved surface at most. Nil when `distance` does not
  /// describe this solid: its curves are drawn flat, or its bevel meets in sharp corners.
  let sag: Double?

  /// `grow` moves every face out by that much, or in when negative. Rounded corners keep their centers.
  init(_ extrusion: Extrude, _ values: [String: Double], grow: Double = 0) throws {
    func resolve(_ d: Dimension) -> Double { d.name.flatMap { values[$0] } ?? d.value }
    var h = resolve(extrusion.height) / 2
    var b = resolve(extrusion.bevel)
    var x: Double
    var z: Double
    var r: Double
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
    if grow != 0 {
      let circle = r == x && r == z
      (h, x, z) = (h + grow, x + grow, z + grow)
      b = max(b + grow, 0)
      // A sharp corner grows into a round one, kept a hair larger than its edge.
      r = circle ? x : r == 0 ? max(grow + 0.00002, 0) : r + grow < 0.00002 ? 0 : r + grow
    }
    (center, half, corner, edge) = (extrusion.center, Point(x, h, z), r, b)
    guard min(h, x, z) - b > 0.00001, r == 0 || r - b > 0.00001 else {
      throw StudioError.invalid(
        "Check the extrusion size. Bevel must fit within each half-extent and rounded radius.")
    }
    let c = extrusion.center
    lower = c - Point(x, h, z)
    upper = c + Point(x, h, z)
    operation = extrusion.operation
    let segments = extrusion.rounded ?? 8
    func ring(_ y: Double, inset: Double) -> [Point] {
      if r == 0 {
        let w = x - inset
        let d = z - inset
        return [Point(w, y, d), Point(-w, y, d), Point(-w, y, -d), Point(w, y, -d)].map { $0 + c }
      }
      var points = [Point]()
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
    /// The outward directions at a ring's points, without the edge's tilt.
    let steps = Double(max(2, (segments + 2) / 3))
    sag = extrusion.rounded == nil || r == 0 && b > 0
      ? nil : r * (1 - cos(.pi / 4 / Double(segments))) + b * (1 - cos(.pi / 4 / steps))
    let columns = r == x && r == z ? segments : segments + 1
    let outward: [Point] = r == 0 ? [] : (0..<(4 * columns)).map { i in
      let a = (Double(i / columns) + Double(i % columns) / Double(segments)) * Double.pi / 2
      return Point(cos(a), 0, sin(a))
    }
    let bottom = ring(-h, inset: b)
    let top = ring(h, inset: b)
    var rings =
      b == 0 ? [bottom, top] : [bottom, ring(-h + b, inset: 0), ring(h - b, inset: 0), top]
    /// How far each ring's normals tilt from the side (0) to the ends (±90°).
    var tilt = [0.0, 0]
    if extrusion.rounded != nil, b > 0 {
      let rows = max(2, (segments + 2) / 3)
      tilt = (0...rows).map { Double($0 - rows) / Double(rows) * .pi / 2 }
      tilt += tilt.reversed().map { -$0 }
      rings = tilt.enumerated().map { i, t in
        ring((i <= rows ? b - h : h - b) + b * sin(t), inset: b * (1 - cos(t)))
      }
    }
    var faces = [Face(bottom), Face(top.reversed())]
    for (row, (lo, hi)) in zip(rings, rings.dropFirst()).enumerated() {
      for i in lo.indices {
        let j = (i + 1) % lo.count
        let points = [lo[i], hi[i], hi[j], lo[j]]
        guard extrusion.rounded != nil else {
          faces.append(Face(points))
          continue
        }
        // A square profile keeps its four upright edges: both ends face the way the side does.
        let side = r == 0 ? normalize(Point(lo[j].z - lo[i].z, 0, lo[i].x - lo[j].x)) : .zero
        func normal(_ i: Int, _ t: Double) -> Point {
          (r == 0 ? side : outward[i]) * cos(t) + Point(0, sin(t), 0)
        }
        let (a, b) = (tilt[row], tilt[row + 1])
        faces.append(Face(points, curved: [normal(i, a), normal(i, b), normal(j, b), normal(j, a)]))
      }
    }
    self.faces = faces
    planes = faces.map { SIMD4($0.normal, dot($0.points[0], $0.normal)) }
  }

  /// The distance to the curved surface this solid stands for, negative inside.
  func distance(_ point: Point) -> Double {
    func join(_ a: Double, _ b: Double) -> Double { a > 0 && b > 0 ? sqrt(a * a + b * b) : max(a, b) }
    let p = abs(point - center) - half
    return join(join(p.x + corner, p.z + corner) - corner + edge, p.y + edge) - edge
  }

  /// Clip a face by every plane that can cut it: a face around `middle` within `size` is inside or
  /// outside the others whole. Stops when nothing is left inside. `near` is false when none can.
  func clip(_ face: Face, budget: inout Int, outside: (Face) throws -> Void) throws -> (inside: Face, aligned: Bool?, near: Bool)? {
    let middle = face.points.reduce(.zero, +) / Double(face.points.count)
    let size = face.points.reduce(0) { max($0, simd_distance($1, middle)) } + 1e-6
    if let sag {
      let distance = distance(middle)
      if distance > size {
        try outside(face)
        return nil
      }
      if distance < -size - sag { return (face, nil, false) }
    }
    var part = face
    var aligned: Bool?
    var near = false
    for i in planes.indices {
      budget -= 1
      let plane = planes[i]
      if dot(SIMD4(middle, -1), plane) < -size { continue }
      near = true
      budget -= part.points.count
      if budget < 0 { throw StudioError.invalid("Boolean complexity limit exceeded.") }
      let split = part.split(by: faces[i])
      if let rest = split.outside { try outside(rest) }
      guard let inside = split.inside else { return nil }
      part = inside
      if let same = split.aligned { aligned = same }
    }
    return (part, aligned, near)
  }

  /// Partition into an interior fragment and disjoint exterior fragments.
  /// A coplanar patch is assigned to its last contributing solid.
  func partition(_ face: Face, budget: inout Int, visit: (Face, Bool, Bool) throws -> Void) throws {
    guard let (part, aligned, _) = try clip(face, budget: &budget, outside: { try visit($0, false, false) })
    else { return }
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

/// The rounded edge between two solids: the path of a ball that rolls along it, touching both.
/// The ball rolls outside the material when solids are joined, and inside it at the rim of a cut.
/// Its center stays where both solids, grown or shrunk by its radius, meet. Trimming a face to where
/// the ball cannot reach is then a cut like any other: move the face by the radius, clip it by the
/// other resized solid, and move it back. The rounded edge starts and ends on the same points.
private struct Fillet {
  /// The two solids, resized by the radius.
  let firstMoved, secondMoved: Solid
  let radius, firstMove: Double
  let rows: Int
  let filling: Bool

  /// Nil when the solids do not touch.
  init?(_ steps: [Extrude], _ solids: [Solid], _ i: Int, _ k: Int, radius: Double, _ values: [String: Double], budget: inout Int) throws {
    let (first, second) = (solids[i], solids[k])
    guard all(first.lower .<= second.upper + epsilon), all(second.lower .<= first.upper + epsilon) else { return nil }
    var touching = false
    for face in first.faces where !touching {
      try second.partition(face, budget: &budget) { _, back, front in if back || front { touching = true } }
    }
    guard touching else { return nil }
    for step in [steps[i], steps[k]] {
      if case .rectangle(_, _, let corner) = step.profile, corner.value == 0, step.bevel.value > 0 {
        throw StudioError.invalid("A fillet needs a corner radius on a solid that has a bevel.")
      }
    }
    self.radius = radius
    filling = second.operation == .union
    firstMove = filling == (first.operation != .subtract) ? radius : -radius
    rows = max(2, ((steps[k].rounded ?? 8) + 2) / 3)
    do {
      firstMoved = try Solid(steps[i], values, grow: firstMove)
      secondMoved = try Solid(steps[k], values, grow: radius)
    } catch { throw StudioError.invalid("The fillet is too large for the solids it joins.") }
  }

  /// The ball's surface with its center at one place, from the first solid to the second: points,
  /// and normals that leave the material.
  private typealias Arc = [(Point, Point)]

  /// One place on the path: the ball's center, where it touches a solid, and the normal there.
  private typealias Touch = (center: Point, point: Point, normal: Point)

  /// The segments of the path, each the edge that one moved face has inside the other moved solid.
  private func path(_ solid: Solid, _ move: Double, in other: Solid, budget: inout Int) throws -> [(Touch, Touch)] {
    var result = [(Touch, Touch)]()
    for face in solid.faces {
      // From the moved solid back to the solid itself, carried along by the cuts.
      let back = face.moved(-move)
      let whole = Face(face.points, normal: face.normal, curved: face.curved, origin: back.points)
      guard let (part, _, near) = try other.clip(whole, budget: &budget, outside: { _ in }), near,
        let origin = part.origin
      else { continue }
      for (i, a) in part.points.enumerated() {
        let j = (i + 1) % part.points.count
        let b = part.points[j]
        guard simd_distance(a, b) > 1e-7,
          other.planes.contains(where: {
            abs(dot($0, SIMD4(a, -1))) < 1e-7 && abs(dot($0, SIMD4(b, -1))) < 1e-7
              && abs(dot($0, SIMD4(face.normal, 0))) < 1 - 1e-9
          })
        else { continue }
        func touch(_ i: Int) -> Touch { (part.points[i], origin[i], normalize(part.curved?[i] ?? part.normal)) }
        result.append((touch(i), touch(j)))
      }
    }
    return result
  }

  /// Visit the faces of the rounded edge, and whether each ends at a sharp edge the ball cannot roll
  /// over. Their normals leave the material.
  func faces(budget: inout Int, visit: (Face, Bool) throws -> Void) throws {
    let near = try path(firstMoved, firstMove, in: secondMoved, budget: &budget)
    let far = try path(secondMoved, radius, in: firstMoved, budget: &budget)
      .flatMap { [$0.0, $0.1] }
    // Both solids' faces give the same places on the path, but for rounding.
    func key(_ p: Point) -> SIMD3<Int> { SIMD3<Int>(p * 1e6, rounding: .toNearestOrEven) }
    let places = Dictionary(far.map { (key($0.center), $0) }) { a, _ in a }
    var starts = [SIMD3<Int>: Point]()
    func arc(_ a: Touch) -> (Arc, Bool)? {
      let key = key(a.center)
      guard let b = places[key] ?? far.first(where: { simd_distance($0.center, a.center) < 1e-6 })
      else { return nil }
      let sharp = simd_distance(starts[key] ?? a.point, a.point) > 0.5 * radius
      starts[key] = a.point
      return (self.arc(a, b), sharp)
    }
    for (from, to) in near {
      guard let a = arc(from), let b = arc(to) else { continue }
      try strip(a.0, b.0) { try visit($0, a.1 || b.1) }
    }
  }

  private func arc(_ first: Touch, _ second: Touch) -> Arc {
    func turn(_ a: Point, _ b: Point, _ t: Double) -> Point {
      let angle = acos(min(max(dot(a, b), -1), 1))
      return angle < 1e-6 ? a : normalize(a * sin(angle * (1 - t)) + b * sin(angle * t))
    }
    let c = first.center
    let (la, lb) = (simd_distance(first.point, c), simd_distance(second.point, c))
    let (a, b) = ((first.point - c) / la, (second.point - c) / lb)
    // The normals leave the material: from an added solid outward, and from a cut into it.
    let side = filling ? 1.0 : -1
    let (na, nb) = (first.normal * (firstMove > 0 ? side : -side), second.normal * side)
    return (0...rows).map { i in
      let t = Double(i) / Double(rows)
      return (c + turn(a, b, t) * (la + (lb - la) * t), turn(na, nb, t))
    }
  }

  /// The path keeps the second solid on its left, so the order of the arcs gives the faces' side.
  /// Faces that come out turned over lie on their neighbours, and are left out.
  private func strip(_ a: Arc, _ b: Arc, _ visit: (Face) throws -> Void) throws {
    for i in 0..<rows {
      var ring = [a[i], a[i + 1], b[i + 1], b[i]]
      if (firstMove > 0) == filling { ring.reverse() }
      let out = ring.reduce(.zero) { $0 + $1.1 }
      let normal = cross(ring[2].0 - ring[0].0, ring[3].0 - ring[1].0)
      guard length(normal) > 1e-14, dot(normal, out) > 0 else { continue }
      let flat = abs(dot(ring[3].0 - ring[0].0, normalize(cross(ring[1].0 - ring[0].0, ring[2].0 - ring[0].0))))
      let whole = flat < 0.01 * simd_distance(ring[0].0, ring[2].0)
      for part in whole ? [ring] : [[ring[0], ring[1], ring[2]], [ring[0], ring[2], ring[3]]] {
        let n = cross(part[1].0 - part[0].0, part[2].0 - part[0].0)
        let m = part.count == 4 ? cross(part[2].0 - part[0].0, part[3].0 - part[1].0) : n
        guard length(m) > 1e-14 else { continue }
        try visit(Face(part.map(\.0), normal: normalize(m), curved: part.map(\.1)))
      }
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
    /// Rounded edges, by the two solids they join: a face's owner, then the solid that clips it.
    var fillets = [SIMD2<Int>: Fillet]()
    for (k, step) in steps.enumerated() {
      guard let fillet = step.fillet else { continue }
      let radius = fillet.name.flatMap { overrides[$0] } ?? fillet.value
      guard radius > 0.00001 else { continue }
      for i in 0..<k {
        fillets[[i, k]] = try Fillet(steps, solids, i, k, radius: radius, overrides, budget: &budget)
      }
    }
    func emit(_ face: Face, flip: Bool) throws {
      guard positions.count < 250_000 else {
        throw StudioError.invalid("Generator mesh too large.")
      }
      let start = UInt32(positions.count)
      let normal = flip ? -face.normal : face.normal
      let axis = abs(normal.y) > 0.95 ? Point(1, 0, 0) : normalize(cross(Point(0, 1, 0), normal))
      let other = cross(normal, axis)
      for (i, p) in face.points.enumerated() {
        positions.append(SIMD3<Float>(p))
        let shaded = face.curved.map { normalize($0[i]) * (flip ? -1 : 1) } ?? normal
        normals.append(SIMD3<Float>(shaded))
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
    /// A face of a fillet has its first solid as the owner and its second as `joint`.
    func classify(_ face: Face, owner: Int, joint: Int? = nil, index: Int, minus: Bool, plus: Bool)
      throws
    {
      if index > owner && minus == plus { return }
      if index == solids.count {
        try emit(face, flip: plus)
        return
      }
      var solid = solids[index]
      let op = solid.operation
      if index == owner {
        // A fillet's normals leave the material, and a cut's faces enter it.
        let back = joint == nil || op != .subtract
        try classify(
          face, owner: owner, joint: joint, index: index + 1, minus: op.combine(minus, back),
          plus: op.combine(plus, !back))
        return
      }
      if index == joint {
        try classify(face, owner: owner, joint: joint, index: index + 1, minus: true, plus: false)
        return
      }
      var face = face
      if joint == nil, let fillet = fillets[[min(owner, index), max(owner, index)]] {
        solid = owner < index ? fillet.secondMoved : fillet.firstMoved
        face = face.moved(owner < index ? fillet.firstMove : fillet.radius)
      }
      let lo = face.points.reduce(Point(repeating: .infinity), simd_min)
      let hi = face.points.reduce(Point(repeating: -.infinity), simd_max)
      if (0..<3).contains(where: {
        hi[$0] < solid.lower[$0] - epsilon || lo[$0] > solid.upper[$0] + epsilon
      }) {
        try classify(
          face.movedBack(), owner: owner, joint: joint, index: index + 1,
          minus: op.combine(minus, false),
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
          piece.movedBack(), owner: owner, joint: joint, index: index + 1,
          minus: op.combine(minus, back),
          plus: op.combine(plus, front))
      }
    }
    for (i, solid) in solids.enumerated() {
      for face in solid.faces { try classify(face, owner: i, index: 0, minus: false, plus: false) }
    }
    for (pair, fillet) in fillets.sorted(by: { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }) {
      var strips = [(Face, Bool)]()
      try fillet.faces(budget: &budget) { strips.append(($0, $1)) }
      for (face, sharp) in strips {
        let count = positions.count
        try classify(face, owner: pair.x, joint: pair.y, index: 0, minus: false, plus: false)
        guard !sharp || positions.count == count else {
          throw StudioError.invalid(
            "A fillet cannot cross a sharp edge. Give that edge a bevel or corner at least as large as the fillet.")
        }
      }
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
