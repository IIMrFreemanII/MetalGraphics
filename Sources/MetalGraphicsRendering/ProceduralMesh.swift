import Foundation
import MetalGraphicsGeometry
import os
import simd

private typealias Point = SIMD3<Double>
private let epsilon = 1e-8
private let tooComplex = StudioError.invalid("Boolean complexity limit exceeded.")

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
  func moved(_ distance: Double, along directions: [Point]? = nil) -> Face {
    Face(
      points.indices.map { points[$0] + (directions?[$0] ?? curved?[$0] ?? normal) * distance },
      normal: normal, curved: curved, origin: points)
  }
  func movedBack() -> Face { origin.map { Face($0, normal: normal, curved: curved) } ?? self }

  /// Split one convex polygon by a plane. Shared intersections are computed just once.
  /// The curve's normal at a point of the face's plane, or at the nearest it has past an outline.
  /// `inside` is negative there.
  func shade(at point: Point) -> (inside: Double, normal: Point)? {
    guard let curved else { return nil }
    var best: (inside: Double, normal: Point)?
    for i in 2..<points.count {
      let (p, q, r) = (points[0], points[i - 1], points[i])
      let area = dot(cross(q - p, r - p), normal)
      guard area > 1e-16 else { continue }
      let v = dot(cross(point - p, r - p), normal) / area, w = dot(cross(q - p, point - p), normal) / area
      let inside = min(v, w, 1 - v - w)
      guard inside > best?.inside ?? -.infinity else { continue }
      let parts = simd_max(Point(1 - v - w, v, w), .zero)
      best = (inside, normalize(curved[0] * parts.x + curved[i - 1] * parts.y + curved[i] * parts.z))
    }
    return best
  }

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

/// Work on every item, on several cores when there are many, and keep the results in order. All share
/// one budget, so whether it is enough does not depend on which goes first.
private func share<Item, Output>(
  _ items: [Item], budget: inout Int, _ work: (Item, inout Int) throws -> [Output]
) throws -> [Output] {
  let lanes = min(ProcessInfo.processInfo.activeProcessorCount, items.count / 32 + 1)
  guard lanes > 1 else { return try items.flatMap { try work($0, &budget) } }
  let state = OSAllocatedUnfairLock(uncheckedState: (next: 0, budget: budget, failure: Error?.none))
  let results = UnsafeMutableBufferPointer<[Output]>.allocate(capacity: items.count)
  results.initialize(repeating: [])
  defer {
    results.deinitialize()
    results.deallocate()
  }
  nonisolated(unsafe) let (items, work, slots) = (items, work, results)
  DispatchQueue.concurrentPerform(iterations: lanes) { _ in
    while true {
      let (first, remaining) = state.withLockUnchecked { state -> (Int, Int) in
        defer { state.next += 8 }
        return (state.failure == nil ? state.next : items.count, state.budget)
      }
      guard first < items.count else { return }
      var budget = remaining
      do {
        for i in first..<min(first + 8, items.count) { slots[i] = try work(items[i], &budget) }
        let spent = remaining - budget
        state.withLockUnchecked { $0.budget -= spent }
      } catch {
        state.withLockUnchecked { $0.failure = error }
      }
    }
  }
  let end = state.withLockUnchecked { $0 }
  if let failure = end.failure { throw failure }
  budget = end.budget
  guard budget >= 0 else { throw tooComplex }
  return Array(results.joined())
}

private struct Solid {
  let faces: [Face]
  /// Each face's normal, and its distance from the origin.
  let planes: [SIMD4<Double>]
  let operation: BooleanOperation
  let lower, upper: Point
  let center, half: Point
  let corner, edge: Double
  /// Faces a quarter turn of a corner, and of an edge, is drawn with.
  let columns, rows: Int
  /// How far the flat faces lie inside the curved surface at most. Nil when `distance` does not
  /// describe this solid: its curves are drawn flat, or its bevel meets in sharp corners.
  let sag: Double?
  /// Grown around creases, which leaves some faces side by side in one plane.
  let creased: Bool

  /// `grow` moves every face out by that much, or in when negative. Rounded corners keep their centers.
  /// A sharp corner grows into a round one, kept `hair` larger than its edge.
  init(_ extrusion: Extrude, _ values: [String: Double], grow: Double = 0, hair: Double = 0.00002) throws {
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
    // A rounded edge that meets the next in a crease, and a ball going around it.
    creased = r == 0 && b > 0 && grow > 0
    if creased {
      (h, x, z, b) = (h + grow, x + grow, z + grow, b + grow)
    } else if grow != 0 {
      let circle = r == x && r == z
      (h, x, z) = (h + grow, x + grow, z + grow)
      b = max(b + grow, 0)
      r = circle ? x : r == 0 ? max(grow + hair, 0) : r + grow < 0.00002 ? 0 : r + grow
    }
    (center, half, corner, edge) = (extrusion.center, Point(x, h, z), r, b)
    guard min(h, x, z) - b > 0.00001, r == 0 || r - b > hair / 2 else {
      throw StudioError.invalid(
        "Check the extrusion size. Bevel must fit within each half-extent and rounded radius.")
    }
    let c = extrusion.center
    lower = c - Point(x, h, z)
    upper = c + Point(x, h, z)
    operation = extrusion.operation
    let segments = extrusion.rounded ?? 8
    (columns, rows) = (segments, max(2, (segments + 2) / 3))
    if creased {
      faces = Solid.around(extrusion.center, Point(x, h, z) - grow, edge: b - grow, grow, columns, rows)
      planes = faces.map { SIMD4($0.normal, dot($0.points[0], $0.normal)) }
      sag = nil
      return
    }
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

  /// A box with rounded rims and square corners, grown by `radius`: every point of a ball added to
  /// every point of the box. At each corner that leaves the ball's facets, each on the point of the
  /// crease furthest out its way, and between two on different points a facet's edge swept from one to
  /// the other.
  private static func around(
    _ center: Point, _ half: Point, edge: Double, _ radius: Double, _ columns: Int, _ rows: Int
  ) -> [Face] {
    typealias Place = (point: Point, normal: Point)
    let ways = [Point(1, 0, 0), Point(0, 0, 1), Point(-1, 0, 0), Point(0, 0, -1)]
    let up = Point(0, 1, 0), step = Double.pi / 2 / Double(rows)
    var faces = [Face]()
    func add(_ ring: [Place]) {
      var area = Point.zero
      for i in 2..<ring.count { area += cross(ring[i - 1].point - ring[0].point, ring[i].point - ring[0].point) }
      guard length(area) > 1e-16 else { return }
      let turned = dot(area, ring.reduce(.zero) { $0 + $1.normal }) < 0, ring = turned ? ring.reversed() : ring
      faces.append(Face(ring.map(\.point), normal: normalize(turned ? -area : area), curved: ring.map(\.normal)))
    }
    /// The crease at each corner, from the bottom to the top. The upright edge joins its two middles.
    let creases = (0..<4).map { i in
      (0..<(2 * rows + 2)).map { k -> Point in
        let tilt = Double(k <= rows ? k - rows : k - rows - 1) * step
        let across = (ways[i] + ways[(i + 1) % 4]) * (half - edge * (1 - cos(tilt)))
        return center + across + up * ((half.y - edge) * (k <= rows ? -1 : 1) + edge * sin(tilt))
      }
    }
    func way(_ i: Int, _ column: Int, _ ring: Int) -> Point {
      let turn = Double(column) / Double(columns) * .pi / 2, tilt = Double(ring - rows) * step
      let side = column == 0 ? ways[i] : column == columns ? ways[(i + 1) % 4] : ways[i] * cos(turn) + ways[(i + 1) % 4] * sin(turn)
      return ring == 0 ? -up : ring == 2 * rows ? up : side * cos(tilt) + up * sin(tilt)
    }
    for (i, crease) in creases.enumerated() {
      func at(_ k: Int, _ normal: Point) -> Place { (crease[k] + normal * radius, normal) }
      func sweep(_ a: Point, _ b: Point, _ from: Int, _ to: Int) {
        for k in min(from, to)..<max(from, to) { add([at(k, a), at(k, b), at(k + 1, b), at(k + 1, a)]) }
      }
      var below = [Int]()
      for ring in 0..<(2 * rows) {
        // The crease's points furthest out along the facets of this ring.
        let outer = (0..<columns).map { column -> Int in
          let turn = (Double(column) + 0.5) / Double(columns) * .pi / 2, tilt = (Double(ring - rows) + 0.5) * step
          let n = (ways[i] * cos(turn) + ways[(i + 1) % 4] * sin(turn)) * cos(tilt) + up * sin(tilt)
          return crease.indices.max { dot(crease[$0], n) < dot(crease[$1], n) }!
        }
        for column in 0..<columns {
          let corners = [(column, ring), (column + 1, ring), (column + 1, ring + 1), (column, ring + 1)].map { way(i, $0, $1) }
          let k = outer[column]
          let points = ring == 0 ? Array(corners[1...]) : ring == 2 * rows - 1 ? Array(corners[..<3]) : corners
          add(points.map { at(k, $0) })
          // Up from the facet below, and on from the one before. The first and last meet the flat sides.
          if ring > 0 { sweep(corners[0], corners[1], below[column], k) }
          sweep(corners[0], corners[3], column == 0 ? ring + 1 : outer[column - 1], k)
          if column == columns - 1 { sweep(corners[1], corners[2], k, ring + 1) }
        }
        below = outer
      }
    }
    for i in 0..<4 {
      let ends = [creases[(i + 3) % 4], creases[i]]
      func at(_ end: Int, _ k: Int, _ normal: Point) -> Place { (ends[end][k] + normal * radius, normal) }
      func strip(_ k: Int, _ a: Point, _ b: Point) { add([at(0, k, a), at(1, k, a), at(1, k + 1, b), at(0, k + 1, b)]) }
      strip(rows, ways[i], ways[i])
      for ring in 0..<(2 * rows) {
        let (a, b) = (way(i, 0, ring), way(i, 0, ring + 1)), k = ring < rows ? ring : ring + 1
        strip(k, a, b)
        // Beside the flat side, where the ball touches just the crease.
        for end in 0..<2 { add([at(end, k, a), at(end, k + 1, b), ring < rows ? at(end, k + 1, a) : at(end, k, b)]) }
      }
    }
    for (k, n) in [(0, -up), (2 * rows + 1, up)] { add(creases.map { ($0[k] + n * radius, n) }) }
    return faces
  }

  /// Planes in place of a solid's faces, only for clipping: a point is inside when it is behind them all.
  init(_ solid: Solid, clipping faces: [Face]) {
    self.faces = faces
    planes = faces.map { SIMD4($0.normal, dot($0.points[0], $0.normal)) }
    (operation, center, half) = (solid.operation, solid.center, solid.half)
    (lower, upper) = (Point(repeating: -.infinity), Point(repeating: .infinity))
    (corner, edge, columns, rows, sag, creased) = (solid.corner, solid.edge, solid.columns, solid.rows, nil, false)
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
      if budget < 0 { throw tooComplex }
      let split = part.split(by: faces[i])
      if let rest = split.outside { try outside(rest) }
      guard let inside = split.inside else { return nil }
      part = inside
      if let same = split.aligned { aligned = same }
    }
    return (part, aligned, near)
  }

  /// Where a line on a face passes from one face to the next in the same plane, as parts of the way.
  func seams(_ a: Point, _ b: Point) -> [Double] {
    guard creased else { return [0, 1] }
    let size = simd_distance(a, b)
    var stops = [0.0, 1]
    for (plane, face) in zip(planes, faces)
    where abs(dot(plane, SIMD4(a, -1))) < 1e-7 && abs(dot(plane, SIMD4(b, -1))) < 1e-7 {
      var (from, to) = (0.0, 1.0)
      for (i, p) in face.points.enumerated() {
        let out = normalize(cross(face.points[(i + 1) % face.points.count] - p, face.normal))
        let (u, v) = (dot(a - p, out), dot(b - p, out))
        if max(u, v) < 1e-7 { continue }
        if min(u, v) > -1e-7 { (from, to) = (1, 0) }
        if u < v { to = min(to, u / (u - v)) } else if u > v { from = max(from, u / (u - v)) }
      }
      if to > from { stops += [from, to].filter { min($0, 1 - $0) * size > 1e-6 } }
    }
    stops.sort()
    return stops.enumerated().filter { $0 == 0 || ($1 - stops[$0 - 1]) * size > 1e-6 }.map(\.element)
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
///
/// Inside a solid the ball cannot follow an edge sharper than itself. There each side of that edge
/// is rounded as if it ran on past it, and what one side's rounding removes is cut from the others.
private struct Fillet {
  /// The two solids, resized by the radius.
  private(set) var firstMoved: Solid
  let secondMoved: Solid
  let radius, firstMove: Double
  /// Cells thinner than this are left out.
  private let least: Double
  let rows: Int
  let filling: Bool
  /// The rounded edge. Its faces' normals leave the material.
  private(set) var faces = [Face]()
  private var sides: Sides?
  /// Whether every flat face of the first solid is a side of its own.
  private var apart: Bool { sides?.flat == true }
  /// Whether the ball rolls past sharp edges or around creases, where it may not fit.
  var turnsSharply: Bool {
    firstMoved.creased || secondMoved.creased || sides?.planes.contains { !$0.isEmpty } == true
  }
  /// The sides where the ball rolls all along the path, and those where it does along a part of it.
  private var rolls = Set<Int>(), partly = Set<Int>()
  /// What the rounding of each side takes away, by pieces of the path: tetrahedra with the ball's
  /// shape, and fewer that only end where it touches.
  private var cuts = [(side: Int, fine: [Cell], coarse: [Cell], lower: Point, upper: Point)]()
  /// The cuts of each flat side, and its plane.
  private var groups = [(cuts: Range<Int>, plane: SIMD4<Double>, lower: Point, upper: Point)]()
  private typealias Cell = (corners: [Point], planes: [Face], lower: Point, upper: Point)

  /// Nil when the solids do not touch.
  /// `flat` rounds each flat face of the first solid apart, which works wherever the ball is squeezed.
  init?(
    _ steps: [Extrude], _ solids: [Solid], _ i: Int, _ k: Int, radius: Double, _ values: [String: Double],
    flat: Double?, budget: inout Int
  ) throws {
    least = flat ?? epsilon
    let (first, second) = (solids[i], solids[k])
    guard all(first.lower .<= second.upper + epsilon), all(second.lower .<= first.upper + epsilon) else { return nil }
    var touching = false
    for face in first.faces where !touching {
      try second.partition(face, budget: &budget) { _, back, front in if back || front { touching = true } }
    }
    guard touching else { return nil }
    self.radius = radius
    filling = second.operation == .union
    firstMove = filling == (first.operation != .subtract) ? radius : -radius
    rows = max(2, ((steps[k].rounded ?? 8) + 2) / 3)
    do {
      let hair = flat != nil ? 0.0000001 : 0.00002
      firstMoved = flat != nil && firstMove < 0 ? first : try Solid(steps[i], values, grow: firstMove, hair: hair)
      secondMoved = try Solid(steps[k], values, grow: radius, hair: hair)
    } catch { throw StudioError.invalid("The fillet is too large for the solids it joins.") }
    if firstMove < 0 {
      sides = flat != nil ? try Sides(flat: first, cutBy: second, radius, budget: &budget)
        : try Sides(first, cutBy: second, radius, budget: &budget)
    }
    try build(first, second, budget: &budget)
    if sides?.creased == true, !partly.isEmpty {
      // The ball does not fit between the cut and a side. Round each facet of the rims apart.
      sides = try Sides(first, cutBy: second, radius, apart: true, budget: &budget)
      (rolls, partly, cuts, faces) = ([], [], [], [])
      try build(first, second, budget: &budget)
    }
  }

  /// The ball's surface with its center at one place, from the first solid to the second: points,
  /// and normals that leave the material.
  private typealias Arc = [(Point, Point)]

  /// One place on the path: the ball's center, where it touches a solid, and the normal there.
  private typealias Touch = (center: Point, point: Point, normal: Point)

  /// The segments of the path, each the edge that one moved face has inside the other moved solid.
  private func path(_ faces: [Face], _ move: Double, in other: Solid, budget: inout Int) throws -> [(Touch, Touch)] {
    var result = [(Touch, Touch)]()
    for face in faces {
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
        func touch(_ t: Double) -> Touch {
          func mix(_ a: [Point]) -> Point { t == 0 ? a[i] : t == 1 ? a[j] : a[i] + (a[j] - a[i]) * t }
          return (mix(part.points), mix(origin), normalize(part.curved.map(mix) ?? part.normal))
        }
        let stops = other.seams(a, b)
        for (from, to) in zip(stops, stops.dropFirst()) { result.append((touch(from), touch(to))) }
      }
    }
    return result
  }

  private func key(_ p: Point) -> SIMD3<Int> { SIMD3<Int>(p * 1e6, rounding: .toNearestOrEven) }

  private mutating func build(_ first: Solid, _ second: Solid, budget: inout Int) throws {
    guard let sides else {
      // Both solids' faces give the same places on the path, but for rounding.
      let places = try places(budget: &budget)
      for (from, to) in try path(firstMoved.faces, firstMove, in: secondMoved, budget: &budget) {
        guard let a = places(from.center), let b = places(to.center) else { continue }
        strip(arc((from, a)), arc((to, b))) { faces.append($0) }
      }
      return
    }
    // A wall thinner than the ball has places where it touches both sides but there is no rim.
    typealias End = (touch: Touch, rim: Point)
    typealias Piece = (side: Int, from: End, to: End, a: Touch, b: Touch)
    let loops = try share(Array(sides.planes.enumerated()), budget: &budget) { item, budget in
      let (side, planes) = item
      var all = [(Touch, Touch)](), facets = [SIMD3<Int>: [Point]](), rims = [SIMD3<Int>: Point?]()
      for plane in planes {
        for (from, to) in try path([plane], firstMove, in: secondMoved, budget: &budget) {
          func shaded(_ a: Touch) -> Touch { (a.center, a.point, sides.shading(side, a.point) ?? a.normal) }
          all.append((shaded(from), shaded(to)))
          for end in [from, to] { facets[key(end.center), default: []].append(plane.normal) }
        }
      }
      func end(_ first: Touch, _ second: Touch, in solid: Solid) -> End? {
        if let apex = sides.apexes[side] { return (first, apex) }
        let key = key(first.center)
        let rim = rims[key] ?? rim((first, second), solid, facets[key] ?? [])
        rims[key] = .some(rim)
        return rim.map { (first, $0) }
      }
      let real = all.compactMap { from, to -> Piece? in
        guard let (a, b) = touches(from, to, { _ in nil }), let from = end(from, a, in: second),
          let to = end(to, b, in: second)
        else { return nil }
        return (side, from, to, a, b)
      }
      return [(side: side, pieces: real, whole: real.count == all.count)]
    }
    let pieces = loops.flatMap(\.pieces)
    rolls = Set(loops.filter { !$0.pieces.isEmpty }.map(\.side))
    partly = Set(loops.filter { !$0.whole }.map(\.side))
    if sides.creased, !partly.isEmpty { return }
    if apart {
      try cut(pieces.map { ($0.side, $0.from.touch, $0.to.touch, $0.a, $0.b) }, from: first, second, budget: &budget)
      return
    }
    firstMoved = Solid(first, clipping: first.faces.compactMap { moved($0, first: true) })
    let places = try partly.isEmpty ? places(budget: &budget) : { _ in nil }
    var strips = [(piece: Int, face: Face)]()
    for (side, (from, p), (to, q), _, _) in pieces {
      guard let (a, b) = touches(from, to, places) else { continue }
      let (from, to) = ((from, a), (to, b))
      let (start, end) = (arc(from).map(\.0) + [p], arc(to).map(\.0) + [q])
      let fine = cells(start, end)
      strip(arc(from), arc(to), exact: true) { strips.append((cuts.count, $0)) }
      let coarse = cells([from.0.point, a.point, p], [to.0.point, b.point, q])
      cuts.append((
        side, fine, coarse, fine.reduce(p) { simd_min($0, $1.lower) }, fine.reduce(p) { simd_max($0, $1.upper) }))
    }
    // A strip stays inside its own side, but for the side's flat facets that cut the curve short.
    let owners = first.faces.map { sides.side(of: $0.normal) }
    var others = [Int: Solid]()
    for (piece, face) in strips {
      let side = cuts[piece].side
      let rest = others[side] ?? Solid(first, clipping: zip(first.faces, owners).filter { !sides.joined($1, side) }.map(\.0))
      others[side] = rest
      guard let (part, _, _) = try rest.clip(face, budget: &budget, outside: { _ in }) else { continue }
      faces += try trimmed(part, along: filling, budget: &budget) {
        sides.joined(cuts[$0].side, cuts[piece].side) ? nil : cuts[$0].fine
      }
    }
  }

  /// Round flat sides: cut from the first solid, outside the second, every tetrahedron between a face
  /// of the ball's surface and the side's apex. What is left is closed however small the ball's room
  /// is, for each cell's faces stay wherever no other cell lies on their other side.
  private mutating func cut(
    _ pieces: [(side: Int, from: Touch, to: Touch, a: Touch, b: Touch)], from first: Solid, _ second: Solid,
    budget: inout Int
  ) throws {
    guard let sides else { return }
    let facets = Dictionary(grouping: first.faces.filter { $0.curved != nil }) { sides.side(of: $0.normal) }
    typealias Edge = [SIMD3<Int>]
    var strips = [(cell: SIMD2<Int>, face: Face)]()
    var walls = [Edge: [(cell: SIMD2<Int>, face: Face)]]()
    for (side, from, to, a, b) in pieces {
      guard let apex = sides.apexes[side] else { continue }
      // The curve that a facet stands for shades the ball's surface where it leaves the facet.
      func shaded(_ touch: Touch) -> Touch {
        let shades = facets[side, default: []].compactMap { $0.shade(at: touch.point) }
        return (touch.center, touch.point, shades.max { $0.inside < $1.inside }?.normal ?? touch.normal)
      }
      let (start, end) = (arc((shaded(from), a)), arc((shaded(to), b)))
      // The path may run far past the solid. Whatever else borders on a cell there is out there too.
      let hull = (start + end).map(\.0) + [apex]
      let top = sides.level(side), below = (start + end).flatMap { p, _ -> [Point] in
        let depth = top - dot(p, sides.facing[side].normal!), height = dot(apex, sides.facing[side].normal!) - top
        return depth < epsilon ? [p] : [p, p + (apex - p) * (depth / (depth + max(height, 0)))]
      }
      budget -= first.planes.count / 4 + 10 * rows
      if budget < 0 { throw tooComplex }
      if first.planes.contains(where: { plane in below.allSatisfy { dot(plane, SIMD4($0, -1)) > -epsilon } }) {
        continue
      }
      let fine = cells(start.map(\.0) + [apex], end.map(\.0) + [apex])
      let shades = Dictionary((start + end).map { (key($0.0), $0.1) }) { a, _ in a }
      let piece = SIMD2(cuts.count, 0)
      for (i, cell) in fine.enumerated() {
        let t = cell.corners
        // Into the cell, which is where a cut's material ends.
        func face(_ ring: [Point], _ other: Point, curved: [Point]? = nil) -> Face {
          let n = cross(ring[1] - ring[0], ring[2] - ring[0])
          let turned = (dot(n, other - ring[0]) < 0) != filling
          return Face(turned ? ring.reversed() : ring, curved: turned ? curved?.reversed() : curved)
        }
        let ball = face(Array(t[..<3]), t[3], curved: t[..<3].map { shades[key($0)] ?? .zero })
        strips.append((piece &+ SIMD2(0, i), ball))
        for (u, v, w) in [(0, 1, 2), (1, 2, 0), (2, 0, 1)] {
          let edge = [key(t[u]), key(t[v])].sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }
          let wall = face([t[u], t[v], apex], t[w])
          // Two cells on both sides of a wall leave nothing of it.
          if let i = walls[edge]?.firstIndex(where: { dot($0.face.normal, wall.normal) < 0 }) {
            walls[edge]?.remove(at: i)
          } else {
            walls[edge, default: []].append((piece &+ SIMD2(0, i), wall))
          }
        }
      }
      cuts.append((side, fine, [], hull.reduce(apex, simd_min), hull.reduce(apex, simd_max)))
    }
    for (i, cut) in cuts.enumerated() {
      if i > 0, cuts[i - 1].side == cut.side {
        let last = groups.count - 1
        groups[last].cuts = groups[last].cuts.lowerBound..<(i + 1)
        groups[last].lower = simd_min(groups[last].lower, cut.lower)
        groups[last].upper = simd_max(groups[last].upper, cut.upper)
      } else {
        let plane = sides.planes[cut.side][0]
        groups.append((i..<(i + 1), SIMD4(plane.normal, dot(plane.points[0], plane.normal)), cut.lower, cut.upper))
      }
    }
    let all = strips + walls.values.joined().sorted { ($0.cell.x, $0.cell.y) < ($1.cell.x, $1.cell.y) }
    faces = try share(all, budget: &budget) { item, budget in
      // Where it lies on a face of a solid, that face is what bounds the rest.
      guard let (part, aligned, _) = try first.clip(item.face, budget: &budget, outside: { _ in }), aligned == nil
      else { return [] }
      var parts = [Face]()
      _ = try second.clip(part, budget: &budget) { parts.append($0) }
      return try parts.flatMap { part in
        try trimmed(part, along: filling, cell: item.cell, budget: &budget) { cuts[$0].fine }
      }
    }
  }

  /// Where the ball touches the second solid, by its center, from that solid's own faces.
  private func places(budget: inout Int) throws -> (Point) -> Touch? {
    let far = try path(secondMoved.faces, radius, in: firstMoved, budget: &budget).flatMap { [$0.0, $0.1] }
    let places = Dictionary(far.map { (key($0.center), $0) }) { a, _ in a }
    let exact = sides != nil
    return { c in places[key(c)] ?? (exact ? nil : far.first { simd_distance($0.center, c) < 1e-6 }) }
  }

  /// Where the ball touches the second solid past a sharp edge, at both ends of a piece of the path.
  private func touches(_ a: Touch, _ b: Touch, _ known: (Point) -> Touch?) -> (Touch, Touch)? {
    let middle = (a.center + b.center) / 2
    for (i, plane) in secondMoved.planes.enumerated()
    where [a, b].allSatisfy({ abs(dot(plane, SIMD4($0.center, -1))) < 1e-7 }) {
      let face = secondMoved.faces[i], n = face.points.count
      guard (0..<n).allSatisfy({ i in
        let p = face.points[i], q = face.points[(i + 1) % n]
        return dot(cross(q - p, middle - p), face.normal) > -1e-7 * simd_distance(p, q)
      }) else { continue }
      let back = face.moved(-radius).points
      func touch(_ c: Point) -> Touch {
        var best = (-Double.infinity, Point.zero, Point.zero)
        for i in 2..<n {
          let (p, q, r) = (face.points[0], face.points[i - 1], face.points[i])
          let area = dot(cross(q - p, r - p), face.normal)
          guard area > 1e-16 else { continue }
          let v = dot(cross(c - p, r - p), face.normal) / area, w = dot(cross(q - p, c - p), face.normal) / area
          let inside = min(v, w, 1 - v - w)
          guard inside > best.0 else { continue }
          func mix(_ a: [Point]) -> Point { a[0] * (1 - v - w) + a[i - 1] * v + a[i] * w }
          best = (inside, mix(back), face.curved.map(mix) ?? face.normal)
        }
        return (c, best.1, normalize(best.2))
      }
      return (known(a.center) ?? touch(a.center), known(b.center) ?? touch(b.center))
    }
    return nil
  }

  /// A point past the corner that the ball leaves: outside the facets of the first solid's side that
  /// the ball touches there, and in the second solid. Nil when that side does not reach it.
  private func rim(_ at: (Touch, Touch), _ second: Solid, _ facets: [Point]) -> Point? {
    let c = at.0.center, a = normalize(at.0.point - c), b = normalize(at.1.point - c)
    guard 1 + dot(a, b) > 0.02 else { return nil }
    let corner = c + (a + b) * radius / (1 + dot(a, b)), margin = 0.01 * radius
    let limit = 2 * radius + 4 * simd_distance(corner, at.0.point)
    var p = corner + a * margin
    for _ in 0..<400 {
      var worst = (out: -Double.infinity, way: Point.zero, aim: 0.0)
      for (plane, face) in zip(second.planes, second.faces) {
        let out = dot(plane, SIMD4(p, -1))
        if out > worst.out { worst = (out, -face.normal, out + margin) }
      }
      for n in facets {
        let out = 0.1 * margin - dot(p - at.0.point, n)
        if out > worst.out { worst = (out, n, out + margin) }
      }
      if worst.out < 1e-9 { return p }
      p += worst.way * worst.aim
      guard simd_distance(p, corner) < limit else { return nil }
    }
    return nil
  }

  /// Tetrahedra between two sections of what is cut off, each given by its outline. The last point is
  /// the rim.
  private func cells(_ from: [Point], _ to: [Point]) -> [Cell] {
    let (a, b) = (firstMove > 0) == filling ? (to, from) : (from, to)
    var cells = [Cell]()
    for i in 0..<(a.count - 2) {
      let (x, y) = ([a[i], a[i + 1], a[a.count - 1]], [b[i], b[i + 1], b[b.count - 1]])
      for t in [[x[0], x[1], x[2], y[2]], [x[0], x[1], y[1], y[2]], [x[0], y[0], y[1], y[2]]] {
        let volume = dot(cross(t[1] - t[0], t[2] - t[0]), t[3] - t[0])
        guard abs(volume) > 1e-18 else { continue }
        let planes = [(0, 1, 2, 3), (0, 1, 3, 2), (0, 2, 3, 1), (1, 2, 3, 0)].map { i, j, k, other in
          let n = normalize(cross(t[j] - t[i], t[k] - t[i]))
          return Face([t[i]], normal: dot(n, t[other] - t[i]) > 0 ? -n : n)
        }
        // One hardly thicker than what counts as touching has no sure inside.
        guard zip(planes, [t[3], t[2], t[1], t[0]]).allSatisfy({ dot($1 - $0.points[0], $0.normal) < -least })
        else { continue }
        cells.append((t, planes, t.reduce(t[0], simd_min), t.reduce(t[0], simd_max)))
      }
    }
    return cells
  }

  /// What is left of a face outside the cells picked for each piece of the path.
  /// Beside flat sides, a face that lies on a cell stays when the cell is not on the side of it where
  /// something is cut, which `along` says is where its normal points. `cell` is the face's own, and of
  /// two on one place the first one's stays.
  private func trimmed(
    _ face: Face, along: Bool, cell own: SIMD2<Int>? = nil, budget: inout Int, _ pick: (Int) -> [Cell]?
  ) throws -> [Face] {
    var parts = [face]
    let lower = face.points.reduce(face.points[0], simd_min) - (apart ? epsilon : 0)
    let upper = face.points.reduce(face.points[0], simd_max) + (apart ? epsilon : 0)
    func near(_ a: Point, _ b: Point) -> Bool { all(a .<= upper) && all(lower .<= b) }
    // The side whose face is nearest is likely to take all of it, which ends the search.
    let middle = SIMD4(face.points.reduce(.zero, +) / Double(face.points.count), -1)
    budget -= groups.count / 8
    let order = groups.filter { near($0.lower, $0.upper) }
      .map { ($0.cuts, dot($0.plane, middle)) }.sorted { $0.1 > $1.1 }
    let picked = apart ? order.flatMap { Array($0.0) } : Array(cuts.indices)
    for i in picked where near(cuts[i].lower, cuts[i].upper) {
      guard !parts.isEmpty else { return [] }
      for (j, cell) in (pick(i) ?? []).enumerated() where near(cell.lower, cell.upper) && own != SIMD2(i, j) {
        var left = [Face]()
        for part in parts {
          budget -= 1
          if cell.planes.contains(where: { plane in
            var past = false
            for p in part.points {
              let out = dot(p - plane.points[0], plane.normal)
              if out < -epsilon { return false }
              if out > epsilon { past = true }
            }
            return past
          }) {
            left.append(part)
            continue
          }
          budget -= 4 * part.points.count
          if budget < 0 { throw tooComplex }
          var inside: Face? = part
          var rest = [Face]()
          var stays = false
          for plane in cell.planes {
            guard let part = inside else { break }
            let split = part.split(by: plane)
            if let outside = split.outside { rest.append(outside) }
            inside = split.inside
            if apart, split.aligned == along, own.map({ ($0.x, $0.y) < (i, j) }) ?? true { stays = true }
          }
          left += inside == nil || stays ? [part] : rest
        }
        parts = left
      }
    }
    return parts
  }

  /// What the rounding of sharp edges leaves of a face, but for what `moved(_:first:)` cuts from it.
  func trimmed(_ face: Face, first: Bool, budget: inout Int) throws -> [Face] {
    guard let sides, first || apart || !partly.isEmpty else { return [face] }
    let side = first ? sides.side(of: face.normal) : -1
    return try trimmed(face, along: !first, budget: &budget) {
      if apart { return cuts[$0].fine }
      let same = first && sides.joined(cuts[$0].side, side)
      return !first || same && partly.contains(side) ? cuts[$0].coarse : same ? nil : cuts[$0].fine
    }
  }

  /// Move a solid's face to where the ball's center touches it. Nil when it needs no cut like that.
  func moved(_ face: Face, first: Bool) -> Face? {
    guard let sides else { return face.moved(first ? firstMove : radius) }
    if apart { return nil }
    guard first else { return partly.isEmpty ? face.moved(radius) : nil }
    let side = sides.side(of: face.normal)
    return rolls.contains(side) && !partly.contains(side) ? face.moved(firstMove, along: sides.directions(face)) : nil
  }

  private func arc(_ at: (Touch, Touch)) -> Arc {
    let (first, second) = at
    func turn(_ a: Point, _ b: Point, _ t: Double) -> Point {
      let angle = acos(min(max(dot(a, b), -1), 1))
      let way = a * sin(angle * (1 - t)) + b * sin(angle * t)
      // Straight opposite, any way around would do.
      return angle < 1e-6 || length(way) < 1e-12 ? a : normalize(way)
    }
    let c = first.center
    let (la, lb) = (simd_distance(first.point, c), simd_distance(second.point, c))
    let (a, b) = ((first.point - c) / la, (second.point - c) / lb)
    // The normals leave the material: from an added solid outward, and from a cut into it.
    let side = filling ? 1.0 : -1
    let (na, nb) = (first.normal * (firstMove > 0 ? side : -side), second.normal * side)
    return (0...rows).map { i in
      let t = Double(i) / Double(rows)
      // Between opposite normals there is no way to turn, but for the ball's.
      let normal = apart && dot(na, nb) < -0.99 ? turn(a, b, t) * -side : turn(na, nb, t)
      return (c + turn(a, b, t) * (la + (lb - la) * t), normal)
    }
  }

  /// The path keeps the second solid on its left, so the order of the arcs gives the faces' side.
  /// Where the ball turns back a little, a face comes out turned over. It stays, to keep the edge closed.
  private func strip(_ a: Arc, _ b: Arc, exact: Bool = false, _ visit: (Face) -> Void) {
    for i in 0..<rows {
      var ring = [a[i], a[i + 1], b[i + 1], b[i]]
      if (firstMove > 0) == filling { ring.reverse() }
      let flat = abs(dot(ring[3].0 - ring[0].0, normalize(cross(ring[1].0 - ring[0].0, ring[2].0 - ring[0].0))))
      let whole = flat < (exact ? 1e-7 : 0.01) * simd_distance(ring[0].0, ring[2].0)
      for part in whole ? [ring] : [[ring[0], ring[1], ring[2]], [ring[0], ring[2], ring[3]]] {
        let n = cross(part[1].0 - part[0].0, part[2].0 - part[0].0)
        let m = part.count == 4 ? cross(part[2].0 - part[0].0, part[3].0 - part[1].0) : n
        guard length(m) > 1e-14 else { continue }
        visit(Face(part.map(\.0), normal: normalize(m), curved: part.map(\.1)))
      }
    }
  }
}

/// The sides of a solid that meet in edges sharper than a ball inside it: each end, the wall around
/// or its four faces, and every facet of an edge or a corner too small for the ball. In a box with
/// square corners whose rims are large enough, each side is a face with both its rims, up to the crease.
private struct Sides {
  /// Where the ball's center can go, by side: the solid's faces moved in by the radius, and carried on
  /// past its sharp edges.
  private(set) var planes = [[Face]]()

  /// Which way each side faces: its normal, or only its tilt when it goes all around.
  private(set) var facing = [(normal: Point?, tilt: Double)]()
  private let turn: Double
  /// The four faces with their rims, then both ends, which all four run into smoothly.
  let creased: Bool
  /// Facets of a rim that the ball could follow, but does not fit: a point in the middle, the way up
  /// the facet, how far from the middle the ball meets the next one, and how much the rim turns there.
  private var bends = [Int: (middle: Point, slope: Point, half: Double, step: Double)]()

  /// For each side that is flat all over: a point of the cut out past it, or on it. It sees all of the
  /// ball's path around the cut, so what the rounding removes lies between the two.
  private(set) var apexes = [Int: Point]()
  private(set) var flat = false
  private var levels = [Double]()
  func level(_ side: Int) -> Double { levels[side] }

  /// Each flat face as a side of its own, carried on without end. The ball's path on it is one loop.
  init(flat solid: Solid, cutBy other: Solid, _ radius: Double, budget: inout Int) throws {
    (turn, creased, flat) = (1, false, true)
    let middle = (other.lower + other.upper) / 2, size = length(other.upper - other.lower) + 4 * radius
    for face in solid.faces where !facing.contains(where: { simd_distance($0.normal!, face.normal) < 1e-7 }) {
      let n = face.normal, start = face.points[0]
      facing.append((n, 0))
      levels.append(dot(start, n))
      planes.append([])
      guard try solid.faces.contains(where: {
        guard simd_distance($0.normal, n) < 1e-7, let part = try other.clip($0, budget: &budget, outside: { _ in })
        else { return false }
        // The other solid may lie against this face from outside.
        return part.aligned != false
      }) else { continue }
      // The cut's surface out past the face, and where it meets it.
      let beyond = other.faces.compactMap { $0.split(by: Face([start], normal: -n)).inside }.flatMap(\.points)
      guard !beyond.isEmpty else { continue }
      let level = beyond.filter { dot($0 - start, n) < 1e-7 }
      let out = beyond.reduce(.zero, +) / Double(beyond.count)
      let on = level.isEmpty ? out : level.reduce(.zero, +) / Double(level.count)
      let height = dot(out - on, n)
      apexes[facing.count - 1] = on + (out - on) * (height > radius ? radius / height : 1)
      let along = normalize(cross(n, abs(n.y) < 0.9 ? Point(0, 1, 0) : Point(1, 0, 0))), across = cross(n, along)
      let foot = middle - n * (dot(middle - start, n) + radius)
      let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { foot + (along * $0.0 + across * $0.1) * size }
      planes[facing.count - 1] = [Face(corners, normal: n)]
    }
  }

  /// Nil when the ball fits every edge.
  init?(_ solid: Solid, cutBy other: Solid, _ radius: Double, apart separate: Bool = false, budget: inout Int) throws {
    let (h, x, z) = (solid.half.y, solid.half.x, solid.half.z)
    let (r, b, center) = (solid.corner, solid.edge, solid.center)
    creased = r == 0 && b - radius >= 0.00002 && !separate
    guard b < radius || r == 0 && b > 0 else { return nil }
    let around = r - radius >= 0.00002
    turn = cos(.pi / 4 / Double(solid.columns))
    let reach = 2.1 * radius, up = Point(0, 1, 0)
    /// Out past both ends of a face, in one piece when the ball does not fit between them.
    func span(_ half: Double) -> [Double] {
      half > radius ? [-half - reach + radius, radius - half, half - radius, half + reach - radius]
        : [-half - reach + radius, half + reach - radius]
    }

    /// One stretch of the wall: points it turns about, and its direction at each.
    struct Run {
      var points: [(base: Point, normal: Point)]
      var closed = false
      var out: Double
      var bend = 1.0
    }
    /// The four faces and each facet of the corners, all apart.
    var apart = [Run]()
    var whole: Run?
    let corners = [Point(1, 0, 1), Point(-1, 0, 1), Point(-1, 0, -1), Point(1, 0, -1)]
    func direction(_ a: Double) -> Point { Point(cos(a), 0, sin(a)) }
    if around {
      var points = [(base: Point, normal: Point)]()
      for (i, sign) in corners.enumerated() {
        for j in 0..<(solid.columns + (r == x && r == z ? 0 : 1)) {
          let a = (Double(i) + Double(j) / Double(solid.columns)) * Double.pi / 2
          points.append((center + sign * Point(x - r, 0, z - r), direction(a)))
        }
      }
      whole = Run(points: points, closed: true, out: r)
    }
    do {
      for i in 0..<4 {
        let n = [Point(1, 0, 0), Point(0, 0, 1), Point(-1, 0, 0), Point(0, 0, -1)][i]
        let along = Point(abs(n.z), 0, abs(n.x))
        let base = center + n * (dot(abs(n), Point(x, 0, z)) - r)
        if !(r == x && r == z) { apart.append(Run(points: span(dot(along, Point(x, 0, z))).map { (base + along * $0, n) }, out: r)) }
        guard r > 0.00001 else { continue }
        for j in 0..<solid.columns {
          let n = direction((Double(i) + (Double(j) + 0.5) / Double(solid.columns)) * .pi / 2)
          let base = center + corners[i] * Point(x - r, 0, z - r), along = Point(-n.z, 0, n.x)
          apart.append(Run(
            points: [(base - along * reach, n), (base + along * reach, n)],
            out: r * turn, bend: turn))
        }
      }
    }
    func add(_ quads: [([Point], [Point])], _ normal: Point?, tilt: Double = 0) {
      planes.append(quads.compactMap { points, curved in
        let area = cross(points[2] - points[0], points[3] - points[1])
        guard length(area) > 1e-14 else { return nil }
        let turned = dot(area, curved.reduce(.zero, +)) < 0
        return Face(
          turned ? points.reversed() : points, normal: normalize(turned ? -area : area),
          curved: turned ? curved.reversed() : curved)
      })
      facing.append((normal, tilt))
    }
    func quads(_ run: Run, _ levels: [Double], _ at: (Int, Double) -> (Point, Point)) -> [([Point], [Point])] {
      var result = [([Point], [Point])]()
      for i in 0..<(run.points.count - (run.closed ? 0 : 1)) {
        let j = (i + 1) % run.points.count
        for level in 0..<(levels.count - 1) {
          let ring = [at(i, levels[level]), at(j, levels[level]), at(j, levels[level + 1]), at(i, levels[level + 1])]
          result.append((ring.map(\.0), ring.map(\.1)))
        }
      }
      return result
    }
    for run in whole.map({ [$0] }) ?? apart {
      add(quads(run, span(h)) { i, y in
        let (base, n) = run.points[i]
        return (base + n * (run.out - radius) + up * y, n)
      }, whole == nil ? run.points[0].normal : nil)
    }
    if creased {
      for i in 0..<4 {
        let (n, side) = (apart[i].points[0].normal, apart[i].points)
        var quads = [([Point], [Point])]()
        for end in [-1.0, 1] {
          for row in 0..<solid.rows {
            let ring = [(0, 0), (1, 0), (1, 1), (0, 1)].map { along, up -> (Point, Point) in
              let t = Double(row + up) / Double(solid.rows) * .pi / 2
              let normal = n * cos(t) + Point(0, sin(t) * end, 0)
              let base = side[along * (side.count - 1)].base - n * b + Point(0, (h - b) * end, 0)
              return (base + normal * (b - radius), normal)
            }
            quads.append((ring.map(\.0), ring.map(\.1)))
          }
        }
        let wall = quads[0].0[0...1] + quads[solid.rows].0[0...1].reversed()
        add(quads + [(Array(wall), wall.map { _ in n })], n)
        (planes[i], facing[i]) = (planes.removeLast(), facing.removeLast())
      }
    }
    let step = Double.pi / 4 / Double(solid.rows)
    for row in 0..<(b > 0.00001 && !creased ? solid.rows : 0) {
      let t = Double(2 * row + 1) * step
      // The middle of the facet, which lies a little inside its curve.
      let across = r - b + b * cos(step) * cos(t), level = h - b + b * cos(step) * sin(t)
      // Around small corners the facets' planes would meet: take them apart.
      let far = reach + b * sin(step)
      let all = across - radius * cos(t) > far * sin(t) ? whole : nil
      for run in all.map({ [$0] }) ?? apart {
        for end in [-1.0, 1] {
          let tilt = normalize(SIMD2(cos(t), sin(t) * run.bend))
          if separate, b > radius {
            let n = run.points[0].normal, half = b * sin(step) - radius * tan(step)
            bends[planes.count] = (
              run.points[0].base + n * across + up * level * end, up * tilt.x * end - n * tilt.y, max(half, 1e-4 * b), step)
          }
          add(quads(run, [-far, -b * sin(step), b * sin(step), far]) { i, s in
            let (base, n) = run.points[i]
            let normal = n * tilt.x + up * tilt.y * end
            let slope = up * tilt.x * end - n * tilt.y
            return (base + n * run.bend * across + up * level * end - normal * radius + slope * s, normal)
          }, all == nil ? run.points[0].normal * tilt.x + up * tilt.y * end : nil, tilt: end * t)
        }
      }
    }
    // The ends, out from their outline.
    for end in [-1.0, 1] {
      let level = center + up * end * (h - radius)
      let outline: [(Point, Point)] = whole.map { $0.points.map { ($0.base - center + $0.normal * (r - radius), $0.normal) } }
        ?? corners.map { ($0 * Point(x - max(b, radius), 0, z - max(b, radius)), $0) }
      let end = Array(repeating: up * end, count: 4), middle = outline.map { level + $0.0 }
      // Past a rim that the ball follows, the end goes no further.
      add([(middle, outline.map { _ in end[0] })] + (creased ? [] : Array(outline.indices)).map { i in
        let (p, m) = outline[i], (q, n) = outline[(i + 1) % outline.count]
        return ([level + p, level + q, level + q + n * reach, level + p + m * reach], end)
      }, end[0])
    }
    // Keep the sides that the other solid cuts through. The two have no edge at the rest.
    var cut = Set<Int>()
    for face in solid.faces {
      let side = side(of: face.normal)
      if !cut.contains(side), try other.clip(face, budget: &budget, outside: { _ in }) != nil { cut.insert(side) }
    }
    for side in planes.indices where !cut.contains(where: { joined($0, side) }) { planes[side] = [] }
  }

  /// The side a face belongs to.
  func side(of normal: Point) -> Int {
    let flat = Point(normal.x, 0, normal.z)
    let normal = creased && length(flat) > 1e-6 ? normalize(flat) : normal
    let tilt = asin(min(max(normal.y, -1), 1))
    var best = (0, Double.infinity)
    for (i, side) in facing.enumerated() {
      let off = side.normal.map { simd_distance($0, normal) } ?? abs(side.tilt - tilt)
      if off < best.1 { best = (i, off) }
    }
    return best.0
  }

  /// The normal of the curve that a facet stands for, where the ball touches it. Nil for its own.
  func shading(_ side: Int, _ point: Point) -> Point? {
    guard let bend = bends[side], let normal = facing[side].normal else { return nil }
    let turn = bend.step * min(max(dot(point - bend.middle, bend.slope) / bend.half, -1), 1)
    return normal * cos(turn) + bend.slope * sin(turn)
  }

  /// Whether a ball rolls from one side onto the other, or stays on one.
  func joined(_ a: Int, _ b: Int) -> Bool { a == b || creased && max(a, b) >= 4 }

  /// The ways a face's points move to the ball's center: all of a facet too small for it, alike.
  func directions(_ face: Face) -> [Point] {
    if creased, let curved = face.curved { return curved }
    let side = facing[side(of: face.normal)]
    guard side.normal == nil, let curved = face.curved else {
      return face.points.map { _ in side.normal ?? face.normal }
    }
    let tilt = side.tilt, middle = normalize(Point(face.normal.x, 0, face.normal.z))
    return curved.map { n in
      let flat = Point(n.x, 0, n.z), across = dot(flat, middle)
      // A corner's facets turn a little about the axis, the flat ones do not.
      let turn = across > length(flat) - 1e-9 && curved.allSatisfy { length(cross(Point($0.x, 0, $0.z), middle)) < 1e-9 } ? 1 : turn
      return flat * (turn / across * cos(tilt)) + Point(0, sin(tilt), 0)
    }
  }
}

extension Geometry {
  /// Clip the boundary of each convex extrusion against the other volumes.
  /// Keep exactly those fragments for which the two sides disagree on occupancy.
  func restMesh(overrides: [String: Double] = [:]) throws -> SceneMesh {
    _ = try parameters(overrides)
    if operated != nil {
      let drawn = try operatedFaces(overrides, asSurface: true).drawn()
      return try SceneMesh(positions: drawn.positions, normals: drawn.normals, uv: drawn.uv, indices: drawn.indices, copies: copies, inner: drawn.inner)
    }
    if let surface { return try surface.triangulate(copies: copies, modeled: modelData != nil, loose: modelData?.isLoose == true) }
    guard steps.contains(where: { $0.fillet != nil }) else { return try solidMesh(overrides).mesh }
    let first = Result { try solidMesh(overrides) }
    if case .success(let made) = first, made.closed { return made.mesh }
    // The ball does not fit somewhere, or the surface has a crack.
    // The second way may too, where the ball only just fits: not with a radius a hair off.
    var complex = false
    for (least, scale) in [(10 * epsilon, 1), (epsilon, 1.00001), (100 * epsilon, 0.99999)] where !complex {
      do {
        let made = try solidMesh(overrides, flat: (least, scale))
        if made.closed { return made.mesh }
      } catch {
        complex = error.localizedDescription == tooComplex.localizedDescription
      }
    }
    if case .success(let made) = first, !made.turnsSharply { return made.mesh }
    if complex {
      throw StudioError.invalid(
        "The fillet passes too many small faces here. Use fewer segments, or cut deeper and leave a thicker wall.")
    }
    _ = try first.get()
    throw StudioError.invalid(
      "The fillet does not fit at a sharp edge. Make it smaller, or cut deeper and leave a thicker wall.")
  }

  /// `flat` rounds each flat face apart, which takes longer. It says how thin a cell may be, and what to
  /// scale the radius by. `closed` is false when a fillet leaves a crack, and `turnsSharply` tells whether
  /// one has edges to pass where it may not fit.
  private func solidMesh(
    _ overrides: [String: Double], flat: (least: Double, scale: Double)? = nil
  ) throws -> (mesh: SceneMesh, closed: Bool, turnsSharply: Bool) {
    let solids = try steps.map { try Solid($0, overrides) }
    var positions = [SIMD3<Float>]()
    var normals = [SIMD3<Float>]()
    var uv = [SIMD2<Float>]()
    var ids = [UInt32]()
    // About 0.1 s. A rounded rim over many small facets needs more, and up to 3 s with each apart.
    var budget = flat != nil ? 400_000_000 : 4_000_000 + 12_000_000 * min(steps.count { $0.fillet != nil }, 4)
    /// Rounded edges, by the two solids they join: a face's owner, then the solid that clips it.
    var fillets = [SIMD2<Int>: Fillet]()
    for (k, step) in steps.enumerated() {
      guard let fillet = step.fillet else { continue }
      let radius = (fillet.name.flatMap { overrides[$0] } ?? fillet.value) * (flat?.scale ?? 1)
      guard radius > 0.00001 else { continue }
      for i in 0..<k {
        fillets[[i, k]] = try Fillet(steps, solids, i, k, radius: radius, overrides, flat: flat?.least, budget: &budget)
      }
    }
    /// The faces' areas, each along its normal, and those times where the face is. In a closed surface
    /// the first cancel out, and the second leave the volume on the diagonal.
    var opening = Point.zero
    var moment = simd_double3x3()
    func emit(_ face: Face, flip: Bool) throws {
      for i in 2..<face.points.count {
        let (a, b, c) = (face.points[0], face.points[i - 1], face.points[i])
        let area = cross(b - a, c - a) * (flip ? -0.5 : 0.5), middle = (a + b + c) / 3 - solids[0].center
        opening += area
        moment += simd_double3x3(columns: (area * middle.x, area * middle.y, area * middle.z))
      }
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
    func classify(
      _ face: Face, owner: Int, joint: Int? = nil, index: Int, minus: Bool, plus: Bool, trimmed: Bool = false,
      budget: inout Int, into result: inout [(face: Face, flip: Bool)]
    ) throws {
      if index > owner && minus == plus { return }
      if index == solids.count {
        result.append((face, plus))
        return
      }
      var solid = solids[index]
      let op = solid.operation
      if index == owner {
        // A fillet's normals leave the material, and a cut's faces enter it.
        let back = joint == nil || op != .subtract
        try classify(
          face, owner: owner, joint: joint, index: index + 1, minus: op.combine(minus, back),
          plus: op.combine(plus, !back), budget: &budget, into: &result)
        return
      }
      if index == joint {
        try classify(
          face, owner: owner, joint: joint, index: index + 1, minus: true, plus: false, budget: &budget, into: &result)
        return
      }
      var face = face
      if joint == nil, let fillet = fillets[[min(owner, index), max(owner, index)]] {
        if !trimmed {
          for part in try fillet.trimmed(face, first: owner < index, budget: &budget) {
            try classify(
              part, owner: owner, index: index, minus: minus, plus: plus, trimmed: true, budget: &budget, into: &result)
          }
          return
        }
        if let moved = fillet.moved(face, first: owner < index) {
          (solid, face) = (owner < index ? fillet.secondMoved : fillet.firstMoved, moved)
        }
      }
      let lo = face.points.reduce(Point(repeating: .infinity), simd_min)
      let hi = face.points.reduce(Point(repeating: -.infinity), simd_max)
      if (0..<3).contains(where: {
        hi[$0] < solid.lower[$0] - epsilon || lo[$0] > solid.upper[$0] + epsilon
      }) {
        try classify(
          face.movedBack(), owner: owner, joint: joint, index: index + 1,
          minus: op.combine(minus, false),
          plus: op.combine(plus, false), budget: &budget, into: &result)
        return
      }
      var pieces = [(Face, Bool, Bool)]()
      try solid.partition(face, budget: &budget) { pieces.append(($0, $1, $2)) }
      for (piece, back, front) in pieces {
        // The last coplanar operand owns the patch. It sees both occupancies
        // of the prior result, even when intervening differences removed it.
        if index > owner && back != front { continue }
        try classify(
          piece.movedBack(), owner: owner, joint: joint, index: index + 1,
          minus: op.combine(minus, back),
          plus: op.combine(plus, front), budget: &budget, into: &result)
      }
    }
    var all = [(face: Face, owner: Int, joint: Int?)]()
    for (i, solid) in solids.enumerated() { all += solid.faces.map { ($0, i, nil) } }
    for (pair, fillet) in fillets.sorted(by: { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }) {
      all += fillet.faces.map { ($0, pair.x, pair.y) }
    }
    let kept = try share(all, budget: &budget) { item, budget in
      var result = [(face: Face, flip: Bool)]()
      try classify(
        item.face, owner: item.owner, joint: item.joint, index: 0, minus: false, plus: false, budget: &budget,
        into: &result)
      return result
    }
    for (face, flip) in kept { try emit(face, flip: flip) }
    var closed = true
    let turnsSharply = fillets.values.contains(where: \.turnsSharply)
    if let radius = fillets.values.map(\.radius).min() {
      let volume = moment[0][0], size = 2 * solids.map { reduce_max($0.half + abs($0.center - solids[0].center)) }.max()!
      let rest = moment - simd_double3x3(diagonal: Point(repeating: volume))
      let open = max(length(opening), (0..<3).map { length(rest[$0]) }.max()! / size)
      // Where nothing turns sharply, a corner's hair may leave a crack too fine to see.
      closed = open < 0.001 * radius * radius + (turnsSharply ? 1e-9 : 0.00004 * size)
    }
    guard !ids.isEmpty else { throw StudioError.invalid("The generator produced an empty solid.") }
    let mesh = try SceneMesh(positions: positions, normals: normals, uv: uv, indices: ids, copies: copies)
    return (mesh, closed, turnsSharply)
  }
}

extension Geometry {
  /// The faces of a single extrusion, whole: what is drawn is cut into triangles.
  func solidFaces(_ step: Extrude, _ overrides: [String: Double]) throws -> DrawnMesh {
    var out = DrawnMesh()
    for face in try Solid(step, overrides).faces {
      let start = UInt32(out.positions.count), last = face.points.count - 1
      let axis = abs(face.normal.y) > 0.95 ? Point(1, 0, 0) : normalize(cross(Point(0, 1, 0), face.normal)), other = cross(face.normal, axis)
      for (i, p) in face.points.enumerated() {
        out.positions.append(SIMD3<Float>(p))
        out.normals.append(SIMD3<Float>(face.curved.map { normalize($0[i]) } ?? face.normal))
        out.uv.append([Float(dot(p, axis)), Float(dot(p, other))])
      }
      for i in 2...last {
        out.indices += [start, start + UInt32(i - 1), start + UInt32(i)]
        out.inner.append((i > 2 ? 1 : 0) | (i < last ? 4 : 0))
      }
    }
    return out
  }
}

extension PolygonSurface {
  /// Ear clipping preserves the original polygon winding, including concave planar faces.
  /// `loose` cuts faces that are bent or thin as well, however that goes best.
  func triangulate(copies: PointCloud?, modeled: Bool = false, loose: Bool = false) throws -> SceneMesh {
    _ = try halfEdges()
    if loose {
      let mesh = PolyMesh(points: points, faces: primitives)
      let triangles = (0..<mesh.faceCount).flatMap { f in mesh.triangles(of: f).flatMap { t in (0..<3).map { UInt32(mesh.corners[t[$0]]) } } }
      return try SceneMesh(positions: points, indices: triangles, copies: copies, inner: innerSides(triangles) ?? [])
    }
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
    return try SceneMesh(positions: points, indices: triangles, copies: copies, inner: innerSides(triangles) ?? [])
  }

  /// `SceneMesh.inner` for the triangles that this surface's faces were cut into, face after face.
  /// Nil when these are not they.
  func innerSides(_ triangles: [UInt32]) -> [UInt8]? {
    guard primitives.contains(where: { $0.count > 3 }) else { return [] }
    guard triangles.count == primitives.reduce(0, { $0 + 3 * ($1.count - 2) }) else { return nil }
    var place = [Int](repeating: -1, count: points.count)
    var result = [UInt8]()
    result.reserveCapacity(triangles.count / 3)
    var next = 0
    for face in primitives {
      for (i, point) in face.enumerated() { place[point] = i }
      for _ in 2..<face.count {
        var sides: UInt8 = 0
        for k in 0..<3 {
          let a = Int(triangles[next + k]), b = Int(triangles[next + (k + 1) % 3])
          guard a < place.count, b < place.count, place[a] >= 0, place[b] >= 0 else { return nil }
          if (place[a] + 1) % face.count != place[b] { sides |= 1 << k }
        }
        result.append(sides)
        next += 3
      }
      for point in face { place[point] = -1 }
    }
    return result
  }
}
