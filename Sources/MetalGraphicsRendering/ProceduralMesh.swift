import Foundation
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

/// One place of a ball: its center, where it touches a solid, and the normal there.
private typealias Touch = (center: Point, point: Point, normal: Point)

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

  /// The edges that faces have inside this solid, where they pass through its own. Each end is the place
  /// of a ball that touches the face's origin.
  func edges(of faces: [Face], budget: inout Int) throws -> [(Touch, Touch)] {
    var result = [(Touch, Touch)]()
    for face in faces {
      guard let (part, _, near) = try clip(face, budget: &budget, outside: { _ in }), near, let origin = part.origin
      else { continue }
      for (i, a) in part.points.enumerated() {
        let j = (i + 1) % part.points.count
        let b = part.points[j]
        guard simd_distance(a, b) > 1e-7,
          planes.contains(where: {
            abs(dot($0, SIMD4(a, -1))) < 1e-7 && abs(dot($0, SIMD4(b, -1))) < 1e-7
              && abs(dot($0, SIMD4(face.normal, 0))) < 1 - 1e-9
          })
        else { continue }
        func touch(_ t: Double) -> Touch {
          func mix(_ a: [Point]) -> Point { t == 0 ? a[i] : t == 1 ? a[j] : a[i] + (a[j] - a[i]) * t }
          return (mix(part.points), mix(origin), normalize(part.curved.map(mix) ?? part.normal))
        }
        let stops = seams(a, b)
        for (from, to) in zip(stops, stops.dropFirst()) { result.append((touch(from), touch(to))) }
      }
    }
    return result
  }

  /// Where a ball touches the solid that this one was grown from by its radius, with its center at both
  /// ends of a line on one face.
  func touches(_ a: Point, _ b: Point, _ radius: Double) -> (Touch, Touch)? {
    let middle = (a + b) / 2
    for (i, plane) in planes.enumerated()
    where abs(dot(plane, SIMD4(a, -1))) < 1e-7 && abs(dot(plane, SIMD4(b, -1))) < 1e-7 {
      let face = faces[i], n = face.points.count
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
      return (touch(a), touch(b))
    }
    return nil
  }

  /// The part of a line inside, from 0 to 1.
  func span(_ a: Point, _ b: Point) -> (Double, Double)? { Solid.span(planes, a, b) }

  static func span(_ planes: [SIMD4<Double>], _ a: Point, _ b: Point) -> (Double, Double)? {
    var (from, to) = (0.0, 1.0)
    for plane in planes {
      let (u, v) = (dot(plane, SIMD4(a, -1)), dot(plane, SIMD4(b, -1)))
      if u > 0 && v > 0 { return nil }
      if u > 0 { from = max(from, u / (u - v)) } else if v > 0 { to = min(to, u / (u - v)) }
    }
    return from <= to ? (from, to) : nil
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

/// The way from one direction to another. Straight opposite, any way around would do.
private func turn(_ a: Point, _ b: Point, _ t: Double) -> Point {
  let angle = acos(min(max(dot(a, b), -1), 1))
  let way = a * sin(angle * (1 - t)) + b * sin(angle * t)
  return angle < 1e-6 || length(way) < 1e-12 ? a : normalize(way)
}

/// A point behind all planes and in the groove that a ball leaves on its path, close to one. Nil when there is none within the limit.
private func nearest(
  to point: Point, behind planes: [SIMD4<Double>], in groove: [(from: Point, to: Point, radius: Double)] = [], _ margin: Double,
  within limit: Double, of center: Point
) -> Point? {
  var p = point
  for _ in 0..<400 {
    var worst = (out: -Double.infinity, plane: SIMD4<Double>.zero)
    for plane in planes {
      let out = dot(plane, SIMD4(p, -1))
      if out > worst.out { worst = (out, plane) }
    }
    var least = (out: Double.infinity, way: Point.zero)
    for (a, b, radius) in groove {
      let along = b - a, t = min(max(dot(p - a, along) / max(length_squared(along), 1e-30), 0), 1), way = p - a - along * t
      if case let out = length(way) - radius, out < least.out { least = (out, way) }
    }
    if !groove.isEmpty, least.out > worst.out { worst = (least.out, SIMD4(normalize(least.way), 0)) }
    if worst.out < 1e-9 { return p }
    p -= Point(worst.plane.x, worst.plane.y, worst.plane.z) * (worst.out + margin)
    guard simd_distance(p, center) < limit else { return nil }
  }
  return nil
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
  let rows: Int
  let filling: Bool
  /// The rounded edge. Its faces' normals leave the material.
  private(set) var faces = [Face]()
  private var sides: Sides?
  /// Whether the ball rolls past sharp edges or around creases, where it may not fit.
  var turnsSharply: Bool {
    firstMoved.creased || secondMoved.creased || sides?.planes.contains { !$0.isEmpty } == true
  }
  /// The sides where the ball rolls all along the path, and those where it does along a part of it.
  private var rolls = Set<Int>(), partly = Set<Int>()
  /// What the rounding of each side takes away, by pieces of the path: tetrahedra with the ball's
  /// shape, and fewer that only end where it touches.
  private var cuts = [(side: Int, fine: [Cell], coarse: [Cell], lower: Point, upper: Point)]()
  private typealias Cell = (corners: [Point], planes: [Face], lower: Point, upper: Point)

  /// Nil when the solids do not touch.
  init?(
    _ steps: [Extrude], _ solids: [Solid], _ i: Int, _ k: Int, radius: Double, _ values: [String: Double],
    budget: inout Int
  ) throws {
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
      firstMoved = try Solid(steps[i], values, grow: firstMove)
      secondMoved = try Solid(steps[k], values, grow: radius)
    } catch { throw StudioError.invalid("The fillet is too large for the solids it joins.") }
    if firstMove < 0 {
      sides = try Sides(first, cutBy: second, radius, budget: &budget)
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

  /// The segments of the path, each the edge that one moved face has inside the other moved solid.
  private func path(_ faces: [Face], _ move: Double, in other: Solid, budget: inout Int) throws -> [(Touch, Touch)] {
    // From the moved solid back to the solid itself, carried along by the cuts.
    let faces = faces.map { Face($0.points, normal: $0.normal, curved: $0.curved, origin: $0.moved(-move).points) }
    return try other.edges(of: faces, budget: &budget)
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
        let key = key(first.center)
        let rim = rims[key] ?? rim((first, second), solid, facets[key] ?? [])
        rims[key] = .some(rim)
        return rim.map { (first, $0) }
      }
      let real = all.compactMap { from, to -> Piece? in
        guard let (a, b) = secondMoved.touches(from.center, to.center, radius), let from = end(from, a, in: second),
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
    firstMoved = Solid(first, clipping: first.faces.compactMap { moved($0, first: true) })
    let places = try partly.isEmpty ? places(budget: &budget) : { _ in nil }
    var strips = [(piece: Int, face: Face)]()
    for (side, (from, p), (to, q), _, _) in pieces {
      guard let touches = secondMoved.touches(from.center, to.center, radius) else { continue }
      let (a, b) = (places(from.center) ?? touches.0, places(to.center) ?? touches.1)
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
      faces += try trimmed(part, budget: &budget) {
        sides.joined(cuts[$0].side, cuts[piece].side) ? nil : cuts[$0].fine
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

  /// A point past the corner that the ball leaves: outside the facets of the first solid's side that
  /// the ball touches there, and in the second solid. Nil when that side does not reach it.
  private func rim(_ at: (Touch, Touch), _ second: Solid, _ facets: [Point]) -> Point? {
    let c = at.0.center, a = normalize(at.0.point - c), b = normalize(at.1.point - c)
    guard 1 + dot(a, b) > 0.02 else { return nil }
    let corner = c + (a + b) * radius / (1 + dot(a, b)), margin = 0.01 * radius
    return nearest(
      to: corner + a * margin, behind: second.planes + facets.map { SIMD4(-$0, -dot($0, at.0.point) - 0.1 * margin) }, margin,
      within: 2 * radius + 4 * simd_distance(corner, at.0.point), of: corner)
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
        guard zip(planes, [t[3], t[2], t[1], t[0]]).allSatisfy({ dot($1 - $0.points[0], $0.normal) < -epsilon })
        else { continue }
        cells.append((t, planes, t.reduce(t[0], simd_min), t.reduce(t[0], simd_max)))
      }
    }
    return cells
  }

  /// What is left of a face outside the cells picked for each piece of the path.
  private func trimmed(_ face: Face, budget: inout Int, _ pick: (Int) -> [Cell]?) throws -> [Face] {
    var parts = [face]
    let lower = face.points.reduce(face.points[0], simd_min), upper = face.points.reduce(face.points[0], simd_max)
    func near(_ a: Point, _ b: Point) -> Bool { all(a .<= upper) && all(lower .<= b) }
    for i in cuts.indices where near(cuts[i].lower, cuts[i].upper) {
      guard !parts.isEmpty else { return [] }
      for cell in pick(i) ?? [] where near(cell.lower, cell.upper) {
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
          for plane in cell.planes {
            guard let part = inside else { break }
            let split = part.split(by: plane)
            if let outside = split.outside { rest.append(outside) }
            inside = split.inside
          }
          left += inside == nil ? [part] : rest
        }
        parts = left
      }
    }
    return parts
  }

  /// What the rounding of sharp edges leaves of a face, but for what `moved(_:first:)` cuts from it.
  func trimmed(_ face: Face, first: Bool, budget: inout Int) throws -> [Face] {
    guard let sides, first || !partly.isEmpty else { return [face] }
    let side = first ? sides.side(of: face.normal) : -1
    return try trimmed(face, budget: &budget) {
      let same = first && sides.joined(cuts[$0].side, side)
      return !first || same && partly.contains(side) ? cuts[$0].coarse : same ? nil : cuts[$0].fine
    }
  }

  /// Move a solid's face to where the ball's center touches it. Nil when it needs no cut like that.
  func moved(_ face: Face, first: Bool) -> Face? {
    guard let sides else { return face.moved(first ? firstMove : radius) }
    guard first else { return partly.isEmpty ? face.moved(radius) : nil }
    let side = sides.side(of: face.normal)
    return rolls.contains(side) && !partly.contains(side) ? face.moved(firstMove, along: sides.directions(face)) : nil
  }

  private func arc(_ at: (Touch, Touch)) -> Arc {
    let (first, second) = at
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

/// A recipe's solids and the rounded edges between them, as convex pieces that are added and cut one
/// after the other. What is left is closed however they overlap: each piece's faces stay wherever no
/// other piece lies on their far side.
///
/// A ball rolls along the edges that a solid makes with what was there before: outside the material
/// where it is added, and inside where it is cut. It touches the new solid and one of these:
/// - an earlier solid that was joined the same way, which it rolls around;
/// - a flat face of one that was not. The ball cannot follow a sharp edge, so each face is rounded as if
///   it went on without end;
/// - an earlier rounded edge, unless the ball is too large for it. One of its own size stops there and
///   leaves a round corner.
/// What the ball cannot reach lies between its surface and a point past the edge, in tetrahedra.
private struct Rounding {
  private struct Contact {
    var point: Point
    /// Leaves the material.
    var normal: Point
    func mixed(_ b: Contact, _ t: Double) -> Contact {
      Contact(point: point + (b.point - point) * t, normal: normalize(normal + (b.normal - normal) * t))
    }
  }

  /// The ball at one place, where it touches what was there before and the new solid.
  private struct Place {
    var center: Point
    var old, new: Contact
    func mixed(_ b: Place, _ t: Double) -> Place {
      t == 0 ? self : t == 1 ? b
        : Place(center: center + (b.center - center) * t, old: old.mixed(b.old, t), new: new.mixed(b.new, t))
    }
  }

  /// What the ball touches: a solid, or a flat face of one.
  private enum Source: Hashable { case solid(Int), facet(Int, Int) }

  /// The ball's way from one place to the next, and a point past the edge at both.
  private struct Strip {
    var from, to: Place
    var rims: (Point, Point)
    let sources: [Source]
    /// The endless face it runs along.
    var plane: SIMD4<Double>?
    /// The step whose rounded edge it runs along from the other side.
    var hollow: Int?

    func part(_ a: Double, _ b: Double) -> Strip {
      func rim(_ t: Double) -> Point { rims.0 + (rims.1 - rims.0) * t }
      return Strip(from: from.mixed(to, a), to: from.mixed(to, b), rims: (rim(a), rim(b)), sources: sources, plane: plane, hollow: hollow)
    }
  }

  /// The round corner where the ball stops at an edge as round as itself: rows of points on it, from
  /// that edge to the new solid.
  private struct Corner {
    let center, rim: Point
    let rows: [[Contact]]
    let sources: [Source]
  }

  private struct Cell {
    let planes: [Face]
    let lower, upper: Point
  }

  private struct Step {
    let solid: Solid
    var radius = 0.0
    var rows = 0
    /// The edge stays sharp. Its strips only tell a later ball where to turn about it.
    var sharp = true
    var strips = [Strip]()
    var corners = [Corner]()
    /// Where two strips meet whose points past the edge differ.
    var seams = [(place: Place, rims: (Point, Point))]()
    /// What the strips and corners fill or take away. Nil until it is needed, or after they change.
    var cells: [Cell]?
    /// The cells of each strip, and the strips along each face.
    var chunks = [(cells: Range<Int>, lower: Point, upper: Point)]()
    var groups = [(chunks: Range<Int>, plane: SIMD4<Double>?, lower: Point, upper: Point)]()
    /// The cells' faces, but for those between two cells.
    var skins = [(cell: Int, face: Face)]()
    var filling: Bool { solid.operation == .union }
  }

  private var steps = [Step]()
  /// Cells thinner than this are left out.
  private let least: Double
  /// The smallest radius.
  private(set) var radius = Double.infinity

  init(
    _ recipe: [Extrude], _ solids: [Solid], _ values: [String: Double], least: Double, scale: Double,
    budget: inout Int
  ) throws {
    self.least = least
    for (k, step) in recipe.enumerated() {
      steps.append(Step(solid: solids[k]))
      let given = (step.fillet.map { fillet in fillet.name.flatMap { values[$0] } ?? fillet.value } ?? 0) * scale
      let sharp = given <= 0.00001
      let turned = recipe[(k + 1)...].contains { $0.fillet != nil && $0.operation != step.operation }
      guard k > 0, step.operation != .intersect, !sharp || turned else { continue }
      steps[k].sharp = sharp
      steps[k].radius = sharp ? 0.0001 : given
      steps[k].rows = max(2, ((step.rounded ?? 8) + 2) / 3)
      if !sharp { radius = min(radius, given) }
      do { try roll(recipe, values, k, budget: &budget) } catch StudioError.invalid(let reason) where reason != Self.complex {
        throw StudioError.invalid("The fillet is too large for the solids it joins.")
      }
    }
    for k in steps.indices { try fill(k, budget: &budget) }
  }

  private static let complex = tooComplex.localizedDescription

  // MARK: The ball's path

  private mutating func roll(
    _ recipe: [Extrude], _ values: [String: Double], _ k: Int, budget: inout Int
  ) throws {
    let solid = steps[k].solid, radius = steps[k].radius, filling = steps[k].filling
    let grown = try Solid(recipe[k], values, grow: radius, hair: 0.0000001)
    /// Whether everything before was joined the same way. The ball then has only convex solids and
    /// endless faces around it, and all it cannot reach is in sight of any point that they share.
    let alike = steps[1..<k].allSatisfy { $0.solid.operation == solid.operation }
    if !alike { for j in 1..<k { try fill(j, budget: &budget) } }
    var tracks = [(faces: [Face], sources: [Source], apex: Point?, plane: SIMD4<Double>?, facets: [Face], hollow: Int?)]()
    for i in 0..<k {
      let old = steps[i].solid
      guard all(old.lower .<= solid.upper + epsilon), all(solid.lower .<= old.upper + epsilon) else { continue }
      if (old.operation == .subtract) == !filling {
        guard let middle = try shared(old, solid, budget: &budget) else { continue }
        let faces = try Solid(recipe[i], values, grow: radius, hair: 0.0000001).faces.map {
          Face($0.points, normal: $0.normal, curved: $0.curved, origin: $0.moved(-radius).points)
        }
        tracks.append((faces, [.solid(i), .solid(k)], middle, nil, [], nil))
      } else {
        for (index, face, apex, facets) in try sides(old, cutBy: solid, radius, budget: &budget) {
          let plane = SIMD4(face.normal, dot(face.origin![0], face.normal))
          tracks.append(([face], [.facet(i, index), .solid(k)], apex, plane, facets, nil))
        }
      }
    }
    var apexes = [[Source]: Point?]()
    for j in 1..<k where !steps[j].strips.isEmpty {
      let same = steps[j].filling == filling, size = steps[j].radius
      guard !same || size > radius * (1 + 1e-6) else { continue }
      // Over the edge from inside, or around it from outside.
      var last = [Source]()
      for (ring, sources) in sheet(steps[j]) {
        let points = ring.map { $0.contact.point - $0.out * (same ? radius : -radius) }
        guard all(points.reduce(points[0], simd_min) .<= grown.upper), all(grown.lower .<= points.reduce(points[0], simd_max)),
          length(cross(points[1] - points[0], points[2] - points[0])) > 1e-14
        else { continue }
        let face = Face(points, curved: ring.map(\.contact.normal), origin: ring.map(\.contact.point))
        if sources == last { tracks[tracks.count - 1].faces.append(face) } else {
          last = sources
          tracks.append(([face], sources + [.solid(k)], nil, nil, [], same ? nil : j))
        }
      }
    }
    // Normals leave the material: a cut's face the other way than its solid's.
    let turn = filling ? 1.0 : -1
    let strips = try share(tracks, budget: &budget) { track, budget -> [Strip] in
      var strips = [Strip]()
      var sign = 1.0
      switch track.sources[0] {
      case .solid(let i), .facet(let i, _):
        if track.sources.count == 2, steps[i].solid.operation == .subtract { sign = -1 }
      }
      let old = behind(track.sources, track.plane)
      for (from, to) in try grown.edges(of: track.faces, budget: &budget) {
        guard let (a, b) = grown.touches(from.center, to.center, radius) else { continue }
        func place(_ old: Touch, _ new: Touch) -> Place {
          // The curve that a facet stands for shades the ball's surface where it leaves the facet.
          let shades = track.facets.compactMap { $0.shade(at: old.point) }
          let normal = shades.max { $0.inside < $1.inside }?.normal ?? old.normal
          return Place(
            center: old.center, old: Contact(point: old.point, normal: normal * sign),
            new: Contact(point: new.point, normal: new.normal * turn))
        }
        let places = (place(from, a), place(to, b))
        var rims = track.apex.map { ($0, $0) }
        let alone = alike || filling || track.plane == nil ? alike : self.alone(places, track.apex!, k, track.sources[0])
        if !alone || rims == nil, let p = rim([places.0], solid, radius, behind: old, hollow: track.hollow.map { [$0] } ?? []),
          let q = rim([places.1], solid, radius, behind: old, hollow: track.hollow.map { [$0] } ?? [])
        { rims = (p, q) }
        guard let rims else { continue }
        let strip = Strip(from: places.0, to: places.1, rims: rims, sources: track.sources, plane: track.plane, hollow: track.hollow)
        guard matters(strip, before: k, budget: &budget) else { continue }
        if budget < 0 { throw tooComplex }
        if alike { strips.append(strip) } else {
          strips += clear(places.0, places.1, before: k, budget: &budget).map { strip.part($0.0, $0.1) }
        }
      }
      return strips
    }
    steps[k].strips = strips
    if alike {
      steps[k].strips = strips.compactMap { strip in
        guard strip.sources.count > 2 else { return strip }
        let apex = apexes[strip.sources] ?? inner(strip.sources, near: strip.rims.0, 0.01 * radius)
        apexes[strip.sources] = .some(apex)
        guard let apex else { return nil }
        var strip = strip
        strip.rims = (apex, apex)
        return strip
      }
    }
    // An edge as round as the ball itself.
    for j in 1..<k where steps[j].filling == filling && !steps[j].sharp && abs(steps[j].radius - radius) <= radius * 1e-6 {
      var stops = [Int: [Double]]()
      for (i, strip) in steps[j].strips.enumerated() {
        let (a, b) = (strip.from.center, strip.to.center)
        budget -= grown.planes.count
        guard let (t, u) = grown.span(a, b) else { continue }
        for t in Set([t, u]) where t > 0 && t < 1 {
          let place = strip.from.mixed(strip.to, t)
          guard let new = grown.touches(place.center, place.center, radius)?.0 else { continue }
          let contact = Contact(point: new.point, normal: new.normal * turn)
          let ways = [place.old, place.new, contact].map { normalize($0.point - place.center) }
          let matrix = simd_double3x3(rows: ways)
          guard abs(matrix.determinant) > 1e-4 else { continue }
          // Where the planes that touch the ball there meet.
          let way = matrix.inverse * Point(repeating: 1)
          guard length(way) < 20 else { continue }
          let sources = strip.sources + [.solid(k)]
          var rim = place.center + way * radius * 1.01
          if alike {
            let apex = apexes[sources] ?? inner(sources, near: rim, 0.01 * radius)
            apexes[sources] = .some(apex)
            // Around what is left between three cuts without a common point, there is no corner.
            guard let apex else { continue }
            rim = apex
          } else if ![place.old, place.new, contact].allSatisfy({ c in
            let place = Place(center: place.center, old: c, new: contact)
            return !clear(place, place, before: k, budget: &budget).isEmpty
          }) { continue }
          let rows = arc(place, steps[j].rows, filling).map { start in
            arc(Place(center: place.center, old: start, new: contact), steps[k].rows, filling)
          }
          steps[k].corners.append(Corner(center: place.center, rim: rim, rows: rows, sources: sources))
          stops[i, default: []].append(t)
        }
      }
      guard !stops.isEmpty else { continue }
      // The strips that meet at a corner end on its outline.
      steps[j].strips = steps[j].strips.enumerated().flatMap { i, strip in
        let at = [0] + (stops[i] ?? []).sorted() + [1]
        return zip(at, at.dropFirst()).map { strip.part($0, $1) }
      }
      steps[j].cells = nil
    }
    if !alike { try weld(k, budget: &budget) }
    let centers = steps[k].corners.map(\.center)
    guard !centers.isEmpty else { return }
    steps[k].strips = steps[k].strips.flatMap { strip -> [Strip] in
      let (a, way) = (strip.from.center, strip.to.center - strip.from.center)
      let size = length(way)
      let at = centers.compactMap { c -> Double? in
        let t = dot(c - a, way) / (size * size)
        return min(t, 1 - t) * size > 1e-6 && simd_distance(a + way * t, c) < 1e-6 ? t : nil
      }
      let stops = [0] + at.sorted() + [1]
      return zip(stops, stops.dropFirst()).filter { $1 > $0 }.map { strip.part($0, $1) }
    }
  }

  /// Whether a face's strip and its apex are away from all other material. Only then is all past the face air.
  private func alone(_ places: (Place, Place), _ apex: Point, _ k: Int, _ source: Source) -> Bool {
    guard case .facet(let own, _) = source else { return false }
    let points = [apex] + [places.0, places.1].flatMap { [$0.old.point, $0.new.point, $0.center] }
    let lower = points.reduce(apex, simd_min), upper = points.reduce(apex, simd_max)
    return !steps[..<k].enumerated().contains { i, step in
      step.filling
        && (step.chunks.contains { all($0.lower .<= upper) && all(lower .<= $0.upper) }
          || i != own && !step.solid.planes.contains { plane in points.allSatisfy { dot(plane, SIMD4($0, -1)) > -epsilon } })
    }
  }

  /// Whether a strip changes anything. An endless face runs far past its solid, and a cut's rim past
  /// all material.
  private func matters(_ strip: Strip, before k: Int, budget: inout Int) -> Bool {
    let outline = arc(strip.from, steps[k].rows, false) + arc(strip.to, steps[k].rows, false)
    func meets(_ solid: Solid, _ points: [Point]) -> Bool {
      budget -= solid.planes.count / 4
      return !solid.planes.contains { plane in points.allSatisfy { dot(plane, SIMD4($0, -1)) > -epsilon } }
    }
    if let plane = strip.plane, case .facet(let i, _) = strip.sources[0] {
      // Only what is behind the face, in its own solid.
      return meets(steps[i].solid, outline.flatMap { contact -> [Point] in
        let p = contact.point, rim = strip.rims.0
        let depth = -dot(plane, SIMD4(p, -1)), height = dot(plane, SIMD4(rim, -1))
        return depth < epsilon ? [p] : [p, p + (rim - p) * (depth / (depth + max(height, 0)))]
      })
    }
    guard !steps[k].filling else { return true }
    let points = outline.map(\.point) + [strip.rims.0, strip.rims.1]
    let lower = points.reduce(points[0], simd_min), upper = points.reduce(points[0], simd_max)
    return steps[..<k].contains { step in
      step.filling
        && (step.chunks.contains { all($0.lower .<= upper) && all(lower .<= $0.upper) } || meets(step.solid, points))
    }
  }

  /// What an earlier solid adds to what a point past the edge has to be behind.
  private func behind(_ sources: [Source], _ plane: SIMD4<Double>?) -> [SIMD4<Double>] {
    guard sources.count == 2, plane == nil, case .solid(let i) = sources[0] else { return [] }
    return steps[i].solid.planes
  }

  /// Give strips that meet the same place there, and the same point past the edge.
  private mutating func weld(_ k: Int, budget: inout Int) throws {
    let near = 0.00002, step = steps[k]
    var strips = step.strips
    func place(_ end: Int) -> Place { end % 2 == 0 ? strips[end / 2].from : strips[end / 2].to }
    func rim(_ end: Int) -> Point { end % 2 == 0 ? strips[end / 2].rims.0 : strips[end / 2].rims.1 }
    var found = [SIMD3<Int>: [Int]](), groups = [[Int]]()
    for end in 0..<(2 * strips.count) {
      let here = place(end), low = SIMD3<Int>((here.center - near) / 0.001, rounding: .down)
      let high = SIMD3<Int>((here.center + near) / 0.001, rounding: .down)
      var group: Int?
      search: for x in low.x...high.x {
        for y in low.y...high.y {
          for z in low.z...high.z {
            group = found[SIMD3(x, y, z)]?.first {
              let other = place(groups[$0][0])
              return simd_distance(other.center, here.center) < near && simd_distance(other.old.point, here.old.point) < near
                && simd_distance(other.new.point, here.new.point) < near
            }
            if group != nil { break search }
          }
        }
      }
      if let group { groups[group].append(end) } else {
        found[SIMD3<Int>(here.center / 0.001, rounding: .down), default: []].append(groups.count)
        groups.append([end])
      }
    }
    let fixed = try share(groups.filter { $0.count > 1 }, budget: &budget) { group, budget -> [(ends: [Int], place: Place, rim: Point?)] in
      let ends = group.filter { strips[$0 / 2].plane != nil } + group.filter { strips[$0 / 2].plane == nil }
      let first = place(ends[0]), all = ends.map { strips[$0 / 2] }
      if ends.allSatisfy({ simd_distance(rim($0), rim(ends[0])) < 1e-9 }) { return [(ends, first, rim(ends[0]))] }
      budget -= 200
      let rim = self.rim(
        ends.map(place), step.solid, step.radius, behind: all.enumerated().flatMap { i, strip in
          all[..<i].contains { $0.sources == strip.sources } ? [] : behind(strip.sources, strip.plane)
        }, hollow: Set(all.compactMap(\.hollow)).sorted())
      return [(ends, first, rim)]
    }
    steps[k].seams = []
    for (ends, place, rim) in fixed {
      for end in ends {
        if rim == nil, end != ends[0] { steps[k].seams.append((place, (self.rim(strips, ends[0]), self.rim(strips, end)))) }
        if end % 2 == 0 {
          strips[end / 2].from = place
          if let rim { strips[end / 2].rims.0 = rim }
        } else {
          strips[end / 2].to = place
          if let rim { strips[end / 2].rims.1 = rim }
        }
      }
    }
    steps[k].strips = strips
  }

  private func rim(_ strips: [Strip], _ end: Int) -> Point { end % 2 == 0 ? strips[end / 2].rims.0 : strips[end / 2].rims.1 }

  /// The middle of what two solids share. Nil when they do not touch.
  private func shared(_ a: Solid, _ b: Solid, budget: inout Int) throws -> Point? {
    var points = [Point]()
    for (one, other) in [(a, b), (b, a)] {
      for face in one.faces {
        if let part = try other.clip(face, budget: &budget, outside: { _ in }) { points += part.inside.points }
      }
    }
    return points.isEmpty ? nil : points.reduce(.zero, +) / Double(points.count)
  }

  /// The flat faces that another solid cuts through, each moved in by the radius and carried on without
  /// end. The ball's path along one is a loop. The apex is a point of the other solid out past the face,
  /// or on it. It sees all of the loop, so what the rounding changes lies between the two.
  private func sides(
    _ solid: Solid, cutBy other: Solid, _ radius: Double, budget: inout Int
  ) throws -> [(index: Int, face: Face, apex: Point, facets: [Face])] {
    let middle = (other.lower + other.upper) / 2, size = length(other.upper - other.lower) + 4 * radius
    var ways = [Point]()
    var sides = [(index: Int, face: Face, apex: Point, facets: [Face])]()
    for (index, face) in solid.faces.enumerated() where !ways.contains(where: { simd_distance($0, face.normal) < 1e-7 }) {
      let n = face.normal, start = face.points[0]
      ways.append(n)
      let facets = solid.faces.filter { simd_distance($0.normal, n) < 1e-7 }
      guard try facets.contains(where: {
        guard let part = try other.clip($0, budget: &budget, outside: { _ in }) else { return false }
        // The other solid may lie against this face from outside.
        return part.aligned != false
      }) else { continue }
      // The other's surface out past the face, and where it meets it.
      let beyond = other.faces.compactMap { $0.split(by: Face([start], normal: -n)).inside }.flatMap(\.points)
      guard !beyond.isEmpty else { continue }
      let level = beyond.filter { dot($0 - start, n) < 1e-7 }
      let out = beyond.reduce(.zero, +) / Double(beyond.count)
      let on = level.isEmpty ? out : level.reduce(.zero, +) / Double(level.count)
      let height = dot(out - on, n)
      let apex = on + (out - on) * (height > radius ? radius / height : 1)
      let along = normalize(cross(n, abs(n.y) < 0.9 ? Point(0, 1, 0) : Point(1, 0, 0))), across = cross(n, along)
      let foot = middle - n * dot(middle - start, n)
      let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { foot + (along * $0.0 + across * $0.1) * size }
      let moved = Face(corners.map { $0 - n * radius }, normal: n, origin: corners)
      sides.append((index, moved, apex, facets.filter { $0.curved != nil }))
    }
    return sides
  }

  /// A point past the edge that the ball rolls along: in the new solid, and out past what was there
  /// before. That is the plane where the ball touches it, more planes, and where another ball rolled on
  /// the far side, the groove that it left.
  private func rim(
    _ places: [Place], _ solid: Solid, _ radius: Double, behind planes: [SIMD4<Double>], hollow: [Int]
  ) -> Point? {
    let place = places[0], c = place.center, a = normalize(place.old.point - c), b = normalize(place.new.point - c)
    guard 1 + dot(a, b) > 0.02 else { return nil }
    let corner = c + (a + b) * radius / (1 + dot(a, b)), margin = 0.01 * radius
    let limit = 2 * radius + 4 * simd_distance(corner, place.old.point)
    var groove = [(Point, Point, Double)]()
    for j in hollow {
      let size = steps[j].radius, reach = limit + size
      groove += steps[j].strips.map { ($0.from.center, $0.to.center, size - 0.1 * margin) }
        .filter { simd_distance(($0.0 + $0.1) / 2, corner) < reach + simd_distance($0.0, $0.1) / 2 }
    }
    let ways = places.map { place -> SIMD4<Double> in
      let a = normalize(place.old.point - place.center)
      return SIMD4(-a, -dot(a, place.old.point) - 0.1 * margin)
    }
    return nearest(to: corner + a * margin, behind: solid.planes + planes + ways, in: groove, margin, within: limit, of: corner)
  }

  /// A point that all these share. Nil when there is none.
  private func inner(_ sources: [Source], near point: Point, _ margin: Double) -> Point? {
    let planes = sources.flatMap { source in
      switch source {
      case .solid(let i): steps[i].solid.planes
      case .facet(let i, let face): [-steps[i].solid.planes[face]]
      }
    }
    for part in [1, 0.1, 0.01] {
      if let found = nearest(to: point, behind: planes, margin * part, within: .infinity, of: point) { return found }
    }
    return nil
  }

  /// The parts of the ball's way where it touches something from the right side: past what was there
  /// before is air when it rolls inside the material, and material when outside.
  private func clear(_ from: Place, _ to: Place, before k: Int, budget: inout Int) -> [(Double, Double)] {
    func past(_ place: Place) -> Point {
      place.old.point + normalize(place.old.point - place.center) * 1e-6
    }
    let (a, b) = (past(from), past(to))
    let lower = simd_min(a, b), upper = simd_max(a, b)
    func near(_ low: Point, _ high: Point) -> Bool { all(low .<= upper) && all(lower .<= high) }
    var spans = [[(Double, Double)]](), stops = [0.0, 1]
    for step in steps[..<k] {
      var inside = [(Double, Double)]()
      if near(step.solid.lower, step.solid.upper), let span = step.solid.span(a, b) { inside.append(span) }
      for group in step.groups where near(group.lower, group.upper) {
        for chunk in step.chunks[group.chunks] where near(chunk.lower, chunk.upper) {
          for cell in step.cells![chunk.cells] where near(cell.lower, cell.upper) {
            budget -= 1
            if let span = Solid.span(cell.planes.map { SIMD4($0.normal, dot($0.points[0], $0.normal)) }, a, b) { inside.append(span) }
          }
        }
      }
      spans.append(inside)
      stops += inside.flatMap { [$0.0, $0.1] }
    }
    stops.sort()
    var parts = [(Double, Double)]()
    let size = simd_distance(from.center, to.center), whole = size < 1e-7
    for (t, u) in whole ? [(0, 1)] : Array(zip(stops, stops.dropFirst())) where whole || (u - t) * size > 1e-7 {
      let middle = (t + u) / 2
      var material = false
      for (step, spans) in zip(steps, spans) {
        material = step.solid.operation.combine(material, spans.contains { $0.0 <= middle && middle <= $0.1 })
      }
      guard material == steps[k].filling else { continue }
      if let last = parts.last, (t - last.1) * size < 1e-7 { parts[parts.count - 1].1 = u } else { parts.append((t, u)) }
    }
    return parts
  }

  // MARK: The ball's surface

  /// The ball's surface at one place, from what was there before to the new solid.
  private func arc(_ place: Place, _ rows: Int, _ filling: Bool) -> [Contact] {
    let c = place.center, (na, nb) = (place.old.normal, place.new.normal)
    let (la, lb) = (simd_distance(place.old.point, c), simd_distance(place.new.point, c))
    let (a, b) = ((place.old.point - c) / la, (place.new.point - c) / lb)
    return (0...rows).map { i in
      let t = Double(i) / Double(rows), way = turn(a, b, t)
      // Between opposite normals there is no way to turn, but for the ball's.
      let normal = dot(na, nb) < -0.99 ? way * (filling ? -1 : 1) : turn(na, nb, t)
      let point = i == 0 ? place.old.point : i == rows ? place.new.point : c + way * (la + (lb - la) * t)
      return Contact(point: point, normal: normal)
    }
  }

  /// The triangles of the ball's surface, with the way out from its center.
  private func sheet(_ step: Step) -> [(ring: [(contact: Contact, out: Point)], sources: [Source])] {
    var result = [(ring: [(contact: Contact, out: Point)], sources: [Source])]()
    for strip in step.strips {
      let (a, b) = [strip.from, strip.to].map { place in
        arc(place, step.rows, step.filling).map { (contact: $0, out: normalize($0.point - place.center)) }
      }.pair
      for i in 0..<step.rows {
        result.append(([a[i], a[i + 1], b[i + 1]], strip.sources))
        result.append(([a[i], b[i + 1], b[i]], strip.sources))
      }
    }
    for corner in step.corners {
      for (a, b) in zip(corner.rows, corner.rows.dropFirst()) {
        for i in 0..<(a.count - 1) {
          for ring in [[a[i], a[i + 1], b[i + 1]], [a[i], b[i + 1], b[i]]] {
            result.append((ring.map { ($0, normalize($0.point - corner.center)) }, corner.sources))
          }
        }
      }
    }
    return result
  }

  private func key(_ p: Point) -> SIMD3<Int> { SIMD3<Int>(p * 1e6, rounding: .toNearestOrEven) }

  /// Make the cells that a step's strips and corners stand for.
  private mutating func fill(_ k: Int, budget: inout Int) throws {
    guard steps[k].cells == nil else { return }
    let step = steps[k]
    var made = step
    var cells = [Cell]()
    (made.chunks, made.groups, made.skins) = ([], [], [])
    var walls = [[SIMD3<Int>]: [(cell: Int, face: Face)]]()
    /// A tetrahedron, whose first three points are on the ball when they have normals.
    func add(_ t: [Point], _ normals: [Point]? = nil) {
      guard abs(dot(cross(t[1] - t[0], t[2] - t[0]), t[3] - t[0])) > 1e-18 else { return }
      let faces = [(0, 1, 2, 3), (0, 1, 3, 2), (0, 2, 3, 1), (1, 2, 3, 0)].map { i, j, l, other -> Face in
        let n = normalize(cross(t[j] - t[i], t[l] - t[i])), out = dot(n, t[other] - t[i]) < 0
        let curved = other == 3 ? normals.map { $0.map { step.filling ? $0 : -$0 } } : nil
        return Face(out ? [t[i], t[j], t[l]] : [t[l], t[j], t[i]], normal: out ? n : -n, curved: out ? curved : curved?.reversed())
      }
      // One hardly thicker than what counts as touching has no sure inside.
      guard zip(faces, [t[3], t[2], t[1], t[0]]).allSatisfy({ dot($1 - $0.points[0], $0.normal) < -least }) else { return }
      for (i, face) in faces.enumerated() {
        if i == 0, normals != nil {
          made.skins.append((cells.count, face))
          continue
        }
        let corners = face.points.map(key).sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }
        // Two cells on both sides of a wall leave nothing of it.
        if let i = walls[corners]?.firstIndex(where: { dot($0.face.normal, face.normal) < 0 }) {
          walls[corners]?.remove(at: i)
        } else {
          walls[corners, default: []].append((cells.count, face))
        }
      }
      cells.append(Cell(planes: faces, lower: t.reduce(t[0], simd_min), upper: t.reduce(t[0], simd_max)))
    }
    func close(_ from: Int, _ plane: SIMD4<Double>?, joins: Bool) {
      guard cells.count > from else { return }
      let lower = cells[from...].reduce(cells[from].lower) { simd_min($0, $1.lower) }
      let upper = cells[from...].reduce(cells[from].upper) { simd_max($0, $1.upper) }
      made.chunks.append((from..<cells.count, lower, upper))
      if joins, let last = made.groups.last {
        made.groups[made.groups.count - 1] = (
          last.chunks.lowerBound..<made.chunks.count, plane, simd_min(last.lower, lower), simd_max(last.upper, upper))
      } else {
        made.groups.append(((made.chunks.count - 1)..<made.chunks.count, plane, lower, upper))
      }
    }
    var last: [Source]?
    for strip in step.sharp ? [] : step.strips {
      let from = cells.count
      let (a, b) = (arc(strip.from, step.rows, step.filling), arc(strip.to, step.rows, step.filling))
      budget -= 10 * step.rows
      if budget < 0 { throw tooComplex }
      let (p, q) = strip.rims
      for i in 0..<step.rows {
        add([a[i].point, a[i + 1].point, p, q])
        for ring in [[a[i], a[i + 1], b[i + 1]], [a[i], b[i + 1], b[i]]] { add(ring.map(\.point) + [q], ring.map(\.normal)) }
      }
      close(from, strip.plane, joins: strip.sources == last)
      if cells.count > from { last = strip.sources }
    }
    for (place, rims) in step.sharp ? [] : step.seams {
      let from = cells.count, arc = arc(place, step.rows, step.filling)
      for i in 0..<step.rows { add([arc[i].point, arc[i + 1].point, rims.0, rims.1]) }
      close(from, nil, joins: false)
    }
    for corner in step.corners {
      let from = cells.count
      for (a, b) in zip(corner.rows, corner.rows.dropFirst()) {
        for i in 0..<(a.count - 1) {
          for ring in [[a[i], a[i + 1], b[i + 1]], [a[i], b[i + 1], b[i]]] { add(ring.map(\.point) + [corner.rim], ring.map(\.normal)) }
        }
      }
      close(from, nil, joins: false)
    }
    made.skins += walls.values.joined().sorted { $0.cell < $1.cell }
    made.cells = cells
    steps[k] = made
  }

  // MARK: The surface

  /// What bounds the material, and whether each face looks into it.
  func faces(budget: inout Int) throws -> [(face: Face, flip: Bool)] {
    var all = [(step: Int, cell: Int, face: Face)]()
    for (k, step) in steps.enumerated() {
      all += step.solid.faces.map { (k, -1, $0) } + step.skins.map { (k, $0.cell, $0.face) }
    }
    return try share(all, budget: &budget) { item, budget in
      var parts = [(face: item.face, minus: false, plus: false)]
      for (k, step) in steps.enumerated() {
        var next = [(face: Face, minus: Bool, plus: Bool)]()
        for part in parts {
          for (face, back, front) in try split(part.face, by: step, own: k == item.step ? item.cell : nil, budget: &budget) {
            // The last of several faces on one place is what stays there.
            if k > item.step && back != front { continue }
            let operation = step.solid.operation
            let (minus, plus) = (operation.combine(part.minus, back), operation.combine(part.plus, front))
            if k < item.step || minus != plus { next.append((face, minus, plus)) }
          }
        }
        parts = next
        if parts.isEmpty { return [] }
      }
      return parts.map { ($0.face, $0.plus) }
    }
  }

  /// Divide a face by what a step adds or cuts: whether that lies behind each part, and in front.
  /// `own` is the cell the face is from, or -1 for the step.solid. Of several faces on one place, one stays.
  private func split(
    _ face: Face, by step: Step, own: Int?, budget: inout Int
  ) throws -> [(face: Face, back: Bool, front: Bool)] {
    var open = [(face: face, back: own != nil, front: false)]
    var done = [(face: Face, back: Bool, front: Bool)]()
    let lower = face.points.reduce(face.points[0], simd_min) - epsilon
    let upper = face.points.reduce(face.points[0], simd_max) + epsilon
    func near(_ a: Point, _ b: Point) -> Bool { all(a .<= upper) && all(lower .<= b) }
    if own != -1, near(step.solid.lower, step.solid.upper) {
      open = []
      if let (inside, aligned, _) = try step.solid.clip(face, budget: &budget, outside: { open.append(($0, own != nil, false)) }) {
        switch aligned {
        case nil: if own == nil { done.append((inside, true, true)) }
        case true?: if own == nil { open.append((inside, true, false)) }
        case false?: if own == nil { open.append((inside, false, true)) }
        }
      }
    }
    guard let cells = step.cells, !cells.isEmpty else { return open + done }
    // The strip along the nearest face is likely to take all of it, which ends the search.
    let middle = SIMD4(face.points.reduce(.zero, +) / Double(face.points.count), -1)
    budget -= step.groups.count / 8
    let order = step.groups.filter { near($0.lower, $0.upper) }
      .map { ($0.chunks, $0.plane.map { dot($0, middle) } ?? 0) }.sorted { $0.1 > $1.1 }
    for (range, _) in order {
      for chunk in step.chunks[range] where near(chunk.lower, chunk.upper) {
        for i in chunk.cells where i != own && near(cells[i].lower, cells[i].upper) {
          guard !open.isEmpty else { return done }
          let cell = cells[i]
          var left = [(face: Face, back: Bool, front: Bool)]()
          for part in open {
            budget -= 1
            if cell.planes.contains(where: { plane in
              var past = false
              for p in part.face.points {
                let out = dot(p - plane.points[0], plane.normal)
                if out < -epsilon { return false }
                if out > epsilon { past = true }
              }
              return past
            }) {
              left.append(part)
              continue
            }
            budget -= 4 * part.face.points.count
            if budget < 0 { throw tooComplex }
            var inside: Face? = part.face
            var rest = [Face]()
            var aligned: Bool?
            for plane in cell.planes {
              guard let face = inside else { break }
              let split = face.split(by: plane)
              if let outside = split.outside { rest.append(outside) }
              inside = split.inside
              if let same = split.aligned { aligned = same }
            }
            guard let inside else {
              left.append(part)
              continue
            }
            let twin = aligned == true && part.back, first = own.map { $0 < i } ?? true
            if twin, first {
              left.append(part)
              continue
            }
            left += rest.map { ($0, part.back, part.front) }
            if twin { continue }
            let (back, front) = (part.back || aligned != false, part.front || aligned != true)
            if !back || !front { left.append((inside, back, front)) } else if own == nil { done.append((inside, true, true)) }
          }
          open = left
        }
      }
    }
    return open + done
  }
}

extension Array {
  fileprivate var pair: (Element, Element) { (self[0], self[1]) }
}

/// A solid's surface as triangles.
private struct Skin {
  private var positions = [SIMD3<Float>]()
  private var normals = [SIMD3<Float>]()
  private var uv = [SIMD2<Float>]()
  private var ids = [UInt32]()
  private let center: Point
  /// How large the solids are at most.
  let size: Double
  /// The faces' areas, each along its normal, and those times where the face is. In a closed surface
  /// the first cancel out, and the second leave the volume on the diagonal.
  private var opening = Point.zero
  private var moment = simd_double3x3()

  init(_ solids: [Solid]) {
    let middle = solids[0].center
    center = middle
    size = 2 * solids.map { reduce_max($0.half + abs($0.center - middle)) }.max()!
  }

  /// The area of what is missing.
  var open: Double {
    let rest = moment - simd_double3x3(diagonal: Point(repeating: moment[0][0]))
    return max(length(opening), (0..<3).map { length(rest[$0]) }.max()! / size)
  }

  func mesh(copies: PointCloud?) throws -> SceneMesh {
    guard !ids.isEmpty else { throw StudioError.invalid("The generator produced an empty solid.") }
    return try SceneMesh(positions: positions, normals: normals, uv: uv, indices: ids, copies: copies)
  }

  mutating func add(_ face: Face, flip: Bool) throws {
    for i in 2..<face.points.count {
      let (a, b, c) = (face.points[0], face.points[i - 1], face.points[i])
      let area = cross(b - a, c - a) * (flip ? -0.5 : 0.5), middle = (a + b + c) / 3 - center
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
}

extension Geometry {
  /// Clip the boundary of each convex extrusion against the other volumes.
  /// Keep exactly those fragments for which the two sides disagree on occupancy.
  func restMesh(overrides: [String: Double] = [:]) throws -> SceneMesh {
    _ = try parameters(overrides)
    if let surface { return try surface.triangulate(copies: copies, modeled: modelData != nil) }
    guard steps.contains(where: { $0.fillet != nil }) else { return try solidMesh(overrides).mesh }
    let first = Result { try solidMesh(overrides) }
    if case .success(let made) = first, made.closed { return made.mesh }
    // The ball does not fit somewhere, or rolls over another rounded edge, or the surface has a crack.
    // The second way may too, where the ball only just fits: not with a radius a hair off.
    var complex = false
    for (least, scale) in [(10 * epsilon, 1), (epsilon, 1.00001), (100 * epsilon, 0.99999)] where !complex {
      do {
        let made = try roundedMesh(overrides, least: least, scale: scale)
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

  /// All rounded edges as cells, which takes longer: up to 3 s. `least` is how thin a cell may be, and
  /// `scale` is for the radius. `closed` is false when a crack is left.
  private func roundedMesh(
    _ overrides: [String: Double], least: Double, scale: Double
  ) throws -> (mesh: SceneMesh, closed: Bool) {
    let solids = try steps.map { try Solid($0, overrides) }
    var budget = 400_000_000
    let rounding = try Rounding(steps, solids, overrides, least: least, scale: scale, budget: &budget)
    var skin = Skin(solids)
    for (face, flip) in try rounding.faces(budget: &budget) { try skin.add(face, flip: flip) }
    return (try skin.mesh(copies: copies), skin.open < 0.001 * rounding.radius * rounding.radius + 1e-9)
  }

  /// `closed` is false when a fillet leaves a crack, and `turnsSharply` tells whether one has edges to
  /// pass where it may not fit.
  private func solidMesh(_ overrides: [String: Double]) throws -> (mesh: SceneMesh, closed: Bool, turnsSharply: Bool) {
    let solids = try steps.map { try Solid($0, overrides) }
    // About 0.1 s. A rounded rim over many small facets needs more.
    var budget = 4_000_000 + 12_000_000 * min(steps.count { $0.fillet != nil }, 4)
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
    var skin = Skin(solids)
    for (face, flip) in kept { try skin.add(face, flip: flip) }
    var closed = true
    let turnsSharply = fillets.values.contains(where: \.turnsSharply)
    if let radius = fillets.values.map(\.radius).min() {
      // Where nothing turns sharply, a corner's hair may leave a crack too fine to see.
      closed = skin.open < 0.001 * radius * radius + (turnsSharply ? 1e-9 : 0.00004 * skin.size)
    }
    return (try skin.mesh(copies: copies), closed, turnsSharply)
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
