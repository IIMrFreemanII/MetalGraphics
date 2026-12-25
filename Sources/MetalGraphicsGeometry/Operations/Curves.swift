import Foundation
import simd

/// Curves, and the surfaces that are made of them: along a curve, around an axis, from one curve to the next.
extension PolyMesh {
  // MARK: The curve

  static func curve(_ x: OperationInput) throws -> PolyMesh {
    guard case .numbers(let numbers) = x.node.value("points") else { throw GeometryFault("The curve has no points.") }
    let places = stride(from: 0, to: numbers.count - 2, by: 3).map { SIMD3(numbers[$0], numbers[$0 + 1], numbers[$0 + 2]) }
    let isClosed = x.flag("closed"), pieces = x.text("way") == "smooth" ? x.int("segments") : 1
    guard places.count >= (isClosed ? 3 : 2) else { throw GeometryFault("A closed curve needs three points.") }
    let line = curve(through: places, isClosed: isClosed, pieces: pieces)
    let ids = line.indices.map { i -> UInt64 in
      let from = PolyID.made(by: x.operation, from: PolyID.number(i / pieces))
      return i % pieces == 0 ? from : PolyID.made(by: x.operation, from: from, i % pieces)
    }
    var mesh = PolyMesh(positions: line.map { SIMD3<Float>($0) }, corners: [], starts: [0], pointIDs: ids)
    mesh.lines = [PolyLine(line.indices.map { Int32($0) }, isClosed: isClosed)]
    return mesh
  }

  /// A line through places, round and in so many pieces from each to the next; with one piece it is straight. Place i is point
  /// `i * pieces` of it.
  public static func curve(through places: [SIMD3<Double>], isClosed: Bool, pieces: Int) -> [SIMD3<Double>] {
    let n = places.count
    guard pieces > 1, n > 1 else { return places }
    var out = [SIMD3<Double>]()
    out.reserveCapacity(n * pieces + 1)
    for i in 0..<(isClosed ? n : n - 1) {
      let b = places[i], c = places[(i + 1) % n]
      let a = i > 0 || isClosed ? places[(i + n - 1) % n] : b * 2 - c, d = i + 2 < n || isClosed ? places[(i + 2) % n] : c * 2 - b
      out.append(b)
      // Catmull and Rom's, with steps by the root of the distance: it makes no loops where places lie close together.
      func step(_ p: SIMD3<Double>, _ q: SIMD3<Double>) -> Double { max(simd_distance(p, q).squareRoot(), 1e-9) }
      let t1 = step(a, b), t2 = t1 + step(b, c), t3 = t2 + step(c, d)
      for k in 1..<pieces {
        let t = t1 + (t2 - t1) * Double(k) / Double(pieces)
        let ab = a * ((t1 - t) / t1) + b * (t / t1), bc = b * ((t2 - t) / (t2 - t1)) + c * ((t - t1) / (t2 - t1))
        let cd = c * ((t3 - t) / (t3 - t2)) + d * ((t - t2) / (t3 - t2))
        let abc = ab * ((t2 - t) / t2) + bc * (t / t2), bcd = bc * ((t3 - t) / (t3 - t1)) + cd * ((t - t1) / (t3 - t1))
        out.append(abc * ((t2 - t) / (t2 - t1)) + bcd * ((t - t1) / (t2 - t1)))
      }
    }
    if !isClosed { out.append(places[n - 1]) }
    return out
  }

  /// A curve as the steps go along it: without points that lie on the one before.
  struct Path {
    var points: [Int]
    var places: [SIMD3<Double>]
    var isClosed: Bool

    init?(_ line: PolyLine, _ mesh: PolyMesh) {
      points = []
      places = []
      isClosed = line.isClosed
      for i in line.points.map(Int.init) {
        let p = SIMD3<Double>(mesh.positions[i])
        if places.last != p { points.append(i); places.append(p) }
      }
      if isClosed, places.count > 1, places.first == places.last { points.removeLast(); places.removeLast() }
      if isClosed, places.count < 3 { isClosed = false }
      guard places.count > 1 else { return nil }
    }

    /// From each point to the next; a closed one has as many as points.
    var ways: [SIMD3<Double>] {
      (0..<(isClosed ? places.count : places.count - 1)).map { places[($0 + 1) % places.count] - places[$0] }
    }
    /// How far along each point is; the last is the whole length.
    var along: [Double] { ways.reduce(into: [0]) { $0.append($0.last! + simd_length($1)) } }
  }

  /// Everything but the curves, with the points that only they used.
  private func withoutCurves() -> PolyMesh {
    lines.isEmpty ? self : without(Array(repeating: false, count: faceCount), PolyTopology(self))
  }

  // MARK: Along a curve

  /// What is drawn along a curve, against the clock seen from its far end.
  private struct Profile {
    var points: [SIMD2<Double>]
    var isClosed: Bool
    /// Where it has a corner.
    var hard: [Bool]
    /// It looks the same after so many degrees.
    var turn: Double
    var length: Double { Self.length(points, isClosed) }

    static func length(_ p: [SIMD2<Double>], _ isClosed: Bool) -> Double {
      (0..<(isClosed ? p.count : p.count - 1)).reduce(0) { $0 + simd_distance(p[$1], p[($1 + 1) % p.count]) }
    }

    init(_ x: OperationInput) throws {
      isClosed = true
      switch x.text("profile") {
      case "round":
        let sides = x.int("sides"), radius = x.double("radius")
        points = (0..<sides).map { let a = 2 * Double.pi * Double($0) / Double(sides); return SIMD2(cos(a), sin(a)) * radius }
        hard = Array(repeating: false, count: sides)
        turn = 360 / Double(sides)
      case "box":
        let w = x.double("width") / 2, h = x.double("height") / 2
        points = [[-w, -h], [w, -h], [w, h], [-w, h]]
        hard = Array(repeating: true, count: 4)
        turn = w == h ? 90 : 180
      default:
        guard let other = x.other else { throw GeometryFault("Choose the object with the profile.") }
        guard let path = other.lines.lazy.compactMap({ Path($0, other) }).first else {
          throw GeometryFault("The profile has no curve: it has to be an object that starts with Curve and has no surface yet.", isOther: true)
        }
        isClosed = path.isClosed
        // Seen along the axis that it is flattest in, drawn on the ground as seen from above.
        let low = path.places.reduce(path.places[0], simd_min), high = path.places.reduce(path.places[0], simd_max), size = high - low
        let across = size.z <= size.x && size.z <= size.y ? 2 : size.y <= size.x ? 1 : 0
        var p = path.places.map { p -> SIMD2<Double> in
          let q = (p - (low + high) / 2) * x.double("scale")
          return across == 2 ? [q.x, q.y] : across == 1 ? [q.x, -q.z] : [-q.z, q.y]
        }
        let n = p.count, closed = path.isClosed
        let area = (0..<n).reduce(0.0) { $0 + p[$1].x * p[($1 + 1) % n].y - p[$1].y * p[($1 + 1) % n].x }
        if closed, area < 0 { p.reverse() }
        hard = (0..<n).map { i in
          guard closed || (i > 0 && i < n - 1) else { return false }
          let a = p[i] - p[(i + n - 1) % n], b = p[(i + 1) % n] - p[i]
          return simd_dot(a, b) < PolyMesh.corner * simd_length(a) * simd_length(b)
        }
        points = p
        turn = 360
      }
    }
  }
  /// The cosine of the least turn that shows as an edge.
  private static let corner = cos(Double.pi / 6)

  func swept(_ x: OperationInput) throws -> PolyMesh {
    var paths = lines
    if let pick = x.picks["only"] {
      let points = pick.to(.point, in: self, PolyTopology(self)).members
      paths = paths.filter { $0.points.allSatisfy { points[Int($0)] } }
      if !isEmpty {
        let topology = PolyTopology(self), edges = pick.to(.edge, in: self, topology).members
        paths += PolyOutline.chained(topology.edges.indices.filter { edges[$0] }.map { topology.edges[$0] }).map { chain in
          chain.count > 3 && chain.first == chain.last ? PolyLine(Array(chain.dropLast()), isClosed: true) : PolyLine(chain)
        }
      }
    }
    guard !paths.isEmpty else {
      throw GeometryFault(x.picks["only"] == nil ? "There is no curve here. Start with a Curve, or pick the edges to go along." : "The pick has no edge to go along.")
    }
    let profile = try Profile(x), m = profile.points.count, sides = profile.isClosed ? m : m - 1
    try Self.checkSize(pointCount + paths.reduce(0) { $0 + $1.points.count } * m)
    let mask = x.mask(on: .point, PolyTopology(self)), length = max(profile.length, 1e-12)
    var skin = Skin(), folds = false, turned: Double?
    for line in paths {
      guard let path = Path(line, self) else { continue }
      let ways = path.ways.map { simd_normalize($0) }, along = path.along, whole = along.last!, n = path.places.count
      let operation = PolyID.made(by: x.operation, from: PolyID.edge(pointIDs[path.points[0]], pointIDs[path.points[1]]))
      // The way across it turns as little as it can from one piece to the next.
      let first = ways[0], up: SIMD3<Double> = abs(first.y) < 0.95 ? [0, 1, 0] : [0, 0, 1]
      var v = simd_normalize(up - first * simd_dot(up, first)), u = simd_cross(v, first), frames = [(u, v)]
      func turn(_ a: SIMD3<Double>, _ b: SIMD3<Double>) {
        if simd_dot(a, b) > -0.99999 { u = simd_quatd(from: a, to: b).act(u) }
        u = simd_normalize(u - b * simd_dot(u, b))
        v = simd_cross(b, u)
      }
      for i in 1..<max(ways.count, 1) { turn(ways[i - 1], ways[i]); frames.append((u, v)) }
      var twist = x.double("twist") * .pi / 180
      if path.isClosed {
        // The end has to meet the start.
        let step = profile.turn * .pi / 180, fits = (twist / step).rounded() * step
        if abs(fits - twist) > 1e-6 { turned = fits * 180 / .pi }
        turn(ways[n - 1], first)
        twist = fits - atan2(simd_dot(u, frames[0].1), simd_dot(u, frames[0].0))
      }
      let end = path.isClosed ? 1 : x.double("end"), start = skin.points.count
      var hard = [Bool]()
      for i in 0..<n {
        if i & 255 == 0 { try x.goOn() }
        let after = ways[min(i, ways.count - 1)], before = i > 0 ? ways[i - 1] : path.isClosed ? ways[n - 1] : after
        let (u, v) = frames[min(i, frames.count - 1)], sum = before + after
        let across = simd_length(sum) > 1e-6 ? simd_normalize(sum) : after, slope = max(simd_dot(after, across), 0.2)
        hard.append(simd_dot(before, after) < Self.corner)
        let part = along[i] / whole, wide = max((1 + (end - 1) * part) * Double(mask?[path.points[i]] ?? 1), 1e-4), a = twist * part
        for (k, p) in profile.points.enumerated() {
          let q = SIMD2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)) * wide
          var off = u * q.x + v * q.y
          off -= after * (simd_dot(off, across) / slope)
          skin.point(path.places[i] + off, PolyID.made(by: operation, from: pointIDs[path.points[i]], k), from: path.points[i])
        }
      }
      func at(_ i: Int, _ k: Int) -> Int { start + (i % n) * m + k % m }
      for i in 0..<ways.count {
        if i & 255 == 0 { try x.goOn() }
        for k in 0..<sides {
          let a = at(i, k), b = at(i, k + 1), c = at(i + 1, k + 1), d = at(i + 1, k)
          if simd_dot(skin.points[d] - skin.points[a], ways[i]) <= 0 { folds = true }
          let u0 = Double(k) / Double(sides), u1 = Double(k + 1) / Double(sides), v0 = along[i] / length, v1 = along[i + 1] / length
          skin.face([a, b, c, d], [[u0, v0], [u1, v0], [u1, v1], [u0, v1]], PolyID.made(by: operation, from: pointIDs[path.points[i]], -1 - k))
          if profile.hard[k] { skin.hard(a, d) }
          if profile.hard[(k + 1) % m] { skin.hard(b, c) }
          if hard[i] { skin.hard(a, b) }
        }
      }
      if x.flag("caps"), profile.isClosed, !path.isClosed {
        let size = profile.points.reduce(0) { max($0, abs($1.x), abs($1.y)) }, flat = profile.points.map { $0 / (2 * size) + 0.5 }
        for (i, isEnd) in [(0, false), (n - 1, true)] {
          let ring = isEnd ? Array(0..<m) : (0..<m).reversed()
          skin.face(ring.map { at(i, $0) }, ring.map { isEnd ? flat[$0] : [1 - flat[$0].x, flat[$0].y] }, PolyID.made(by: operation, from: isEnd ? 2 : 1))
          for k in 0..<m { skin.hard(at(i, k), at(i, k + 1)) }
        }
      }
    }
    guard !skin.points.isEmpty else { throw GeometryFault("The curve has no length.") }
    if folds { x.note("The curve turns more tightly than the profile is wide: it folds there.") }
    if let turned { x.note("Twist is \(turned.formatted(.number.precision(.fractionLength(0...1)).locale(.init(identifier: "en_US"))))°, so that the ends meet.") }
    let made = skin.finished(self)
    return isEmpty ? made : withoutCurves().beside(made)
  }

  // MARK: Around an axis

  func revolved(_ x: OperationInput) throws -> PolyMesh {
    guard !lines.isEmpty else { throw GeometryFault("There is no curve here. Revolve needs a Curve before it.") }
    let axis = x.axis(), center = SIMD3<Double>(x.vector("center")), angle = x.double("angle"), segments = x.int("segments")
    guard angle != 0 else { throw GeometryFault("With an angle of 0 there is nothing to see.") }
    let isFull = abs(angle) >= 360 - 1e-6, rings = isFull ? segments : segments + 1
    try Self.checkSize(pointCount + lines.reduce(0) { $0 + $1.points.count + 2 } * rings)
    let size = Double((bounds.max - bounds.min).max()) + simd_length(center), near = max(size, 1e-20) * 1e-6
    func onAxis(_ p: SIMD3<Double>) -> SIMD3<Double> { var q = center; q[axis] = p[axis]; return q }
    var skin = Skin()
    for line in lines {
      guard let path = Path(line, self) else { continue }
      let operation = PolyID.made(by: x.operation, from: PolyID.edge(pointIDs[path.points[0]], pointIDs[path.points[1]]))
      var places = path.places.map { simd_distance($0, onAxis($0)) <= near ? onAxis($0) : $0 }, from = path.points
      var ids = from.map { pointIDs[$0] }
      if x.flag("caps"), !path.isClosed {
        // The ends go straight to the axis.
        if places[0] != onAxis(places[0]) {
          ids.insert(PolyID.made(by: operation, from: ids[0], -1), at: 0)
          places.insert(onAxis(places[0]), at: 0)
          from.insert(from[0], at: 0)
        }
        if let last = places.last, last != onAxis(last) {
          ids.append(PolyID.made(by: operation, from: ids.last!, -2))
          places.append(onAxis(last))
          from.append(from.last!)
        }
      }
      // Out is away from the axis for a surface, and out of the body for one that is closed.
      let n = places.count, pairs = (0..<(path.isClosed ? n : n - 1)).map { ($0, ($0 + 1) % n) }
      let u = (axis + 1) % 3, v = (axis + 2) % 3
      func far(_ i: Int) -> Double { simd_distance(places[i], onAxis(places[i])) }
      let isBody = path.isClosed || (far(0) == 0 && far(n - 1) == 0)
      let sum = pairs.reduce(0.0) { sum, pair in
        let (i, j) = pair, rise = places[j][axis] - places[i][axis]
        return sum + rise * (isBody ? far(i) * far(i) + far(i) * far(j) + far(j) * far(j) : far(i) + far(j))
      }
      let turnsBack = (sum < 0) != (angle < 0), step = angle / Double(segments) * .pi / 180
      var number = [[Int]]()
      for i in 0..<n {
        try x.goOn()
        let p = places[i]
        if far(i) == 0 {
          number.append(Array(repeating: skin.point(p, PolyID.made(by: operation, from: ids[i]), from: from[i]), count: rings))
          continue
        }
        number.append((0..<rings).map { k in
          let a = step * Double(k), way = p - center
          var q = p
          if k > 0 {
            q[u] = center[u] + way[u] * cos(a) - way[v] * sin(a)
            q[v] = center[v] + way[u] * sin(a) + way[v] * cos(a)
          }
          return skin.point(q, PolyID.made(by: operation, from: ids[i], k), from: from[i])
        })
      }
      let lengths = pairs.reduce(into: [0.0]) { $0.append($0.last! + simd_distance(places[$1.0], places[$1.1])) }, whole = max(lengths.last!, 1e-20)
      let isHard = (0..<n).map { i -> Bool in
        guard path.isClosed || (i > 0 && i < n - 1) else { return false }
        let a = places[i] - places[(i + n - 1) % n], b = places[(i + 1) % n] - places[i]
        return simd_dot(a, b) < Self.corner * simd_length(a) * simd_length(b)
      }
      func face(_ points: [Int], _ uv: [SIMD2<Double>], _ id: UInt64) {
        var ring = [Int](), places = [SIMD2<Double>]()
        for (p, at) in zip(points, uv) where !ring.contains(p) { ring.append(p); places.append(at) }
        guard ring.count > 2 else { return }
        skin.face(turnsBack ? ring.reversed() : ring, turnsBack ? places.reversed() : places, id)
      }
      for (row, pair) in pairs.enumerated() where far(pair.0) > 0 || far(pair.1) > 0 {
        try x.goOn()
        let (i, j) = pair, v0 = lengths[row] / whole, v1 = lengths[row + 1] / whole
        for k in 0..<segments {
          let l = (k + 1) % rings, u0 = Double(k) / Double(segments), u1 = Double(k + 1) / Double(segments)
          face([number[i][k], number[i][l], number[j][l], number[j][k]], [[u0, v0], [u1, v0], [u1, v1], [u0, v1]], PolyID.made(by: operation, from: ids[i], -10 - k))
          if isHard[i] { skin.hard(number[i][k], number[i][l]) }
          if isHard[j] { skin.hard(number[j][k], number[j][l]) }
        }
      }
      if !isFull, x.flag("caps"), n > 2 {
        for (k, isEnd) in [(0, false), (rings - 1, true)] {
          let ring = isEnd ? (0..<n).reversed() : Array(0..<n)
          let low = places.reduce(places[0], simd_min), high = places.reduce(places[0], simd_max), size = max((high - low).max(), 1e-20)
          face(ring.map { number[$0][k] }, ring.map { [far($0) / size, (places[$0][axis] - low[axis]) / size] }, PolyID.made(by: operation, from: isEnd ? 2 : 1))
          for (i, j) in pairs { skin.hard(number[i][k], number[j][k]) }
        }
      }
    }
    guard !skin.isEmpty else { throw GeometryFault("The curve lies on the axis: there is nothing to turn.") }
    let made = skin.finished(self)
    return isEmpty ? made : withoutCurves().beside(made)
  }

  // MARK: From curve to curve

  func lofted(_ x: OperationInput) throws -> PolyMesh {
    var all = PolyMesh(positions: positions, corners: [], starts: [0], pointIDs: pointIDs)
    all.lines = lines
    if let other = x.other {
      guard !other.lines.isEmpty else { throw GeometryFault("The other object has no curve.", isOther: true) }
      var next = PolyMesh(positions: other.positions, corners: [], starts: [0], pointIDs: other.pointIDs)
      next.lines = other.lines
      all = all.joined(next, by: x.operation)
    }
    let paths = all.lines.compactMap { Path($0, all) }
    let isLoop = x.flag("loop") && paths.count > 2
    guard paths.count > 1 else { throw GeometryFault("Loft needs two curves. Choose another object with a curve, or put Array or Merge before it.") }
    let isClosed = paths[0].isClosed
    guard paths.allSatisfy({ $0.isClosed == isClosed }) else { throw GeometryFault("Loft needs curves that are all closed or all open.") }
    let m = paths.map(\.points.count).max()!, rows = x.int("segments"), count = isLoop ? paths.count : paths.count - 1
    try Self.checkSize(m * (count * rows + 1))

    // As many points on each: more on its longest sides, so that its corners stay. Then the turn that brings them nearest.
    var sections = [[(place: SIMD3<Double>, id: UInt64, from: Int)]]()
    for path in paths {
      var section = Self.filled(path, to: m, all.pointIDs, x.operation)
      if let last = sections.last {
        let to = last.map(\.place), here = section.map(\.place)
        let a = to.reduce(.zero, +) / Double(m), b = here.reduce(.zero, +) / Double(m)
        var best = (Double.infinity, 0, false)
        let step = isClosed ? max(1, m / 1024) : m
        for back in [false, true] {
          for turn in stride(from: 0, to: m, by: step) {
            if turn & 63 == 0 { try x.goOn() }
            var sum = 0.0
            for i in 0..<m where sum < best.0 {
              let j = back ? (turn + m - 1 - i) % m : (turn + i) % m
              sum += simd_distance_squared(to[i] - a, here[j] - b)
            }
            // The other way round has to be clearly better.
            if sum < best.0 * (back && !best.2 ? 0.999 : 1) { best = (sum, turn, back) }
          }
        }
        section = (0..<m).map { section[best.2 ? (best.1 + m - 1 - $0) % m : (best.1 + $0) % m] }
      }
      sections.append(section)
    }

    var skin = Skin()
    let isSmooth = x.text("way") == "smooth" && paths.count > 2, n = sections.count
    let lengths = (0..<count).reduce(into: [0.0]) { sum, s in
      sum.append(sum.last! + (0..<m).reduce(0) { $0 + simd_distance(sections[s][$1].place, sections[(s + 1) % n][$1].place) } / Double(m))
    }
    for s in 0..<count {
      try x.goOn()
      for i in 0..<m { skin.point(sections[s][i].place, sections[s][i].id, from: sections[s][i].from) }
      for k in 1..<max(rows, 1) {
        let t = Double(k) / Double(rows)
        for i in 0..<m {
          let b = sections[s][i].place, c = sections[(s + 1) % n][i].place
          var p = b + (c - b) * t
          if isSmooth {
            let a = s > 0 || isLoop ? sections[(s + n - 1) % n][i].place : b * 2 - c, d = s + 2 < n || isLoop ? sections[(s + 2) % n][i].place : c * 2 - b
            // The ways through the curves fit the distances on either side, so uneven ones do not overshoot.
            let ab = max(simd_distance(a, b), 1e-12), bc = max(simd_distance(b, c), 1e-12), cd = max(simd_distance(c, d), 1e-12)
            let out = ((b - a) / ab * bc + (c - b) / bc * ab) / (ab + bc) * bc, into = ((c - b) / bc * cd + (d - c) / cd * bc) / (bc + cd) * bc
            let t2 = t * t, t3 = t2 * t
            p = b * (2 * t3 - 3 * t2 + 1) + out * (t3 - 2 * t2 + t) + c * (3 * t2 - 2 * t3) + into * (t3 - t2)
          }
          skin.point(p, PolyID.made(by: x.operation, from: sections[s][i].id, k), from: sections[s][i].from)
        }
      }
    }
    if !isLoop { for p in sections[n - 1] { skin.point(p.place, p.id, from: p.from) } }
    let high = isLoop ? count * rows : count * rows + 1, whole = max(lengths.last!, 1e-20), sides = isClosed ? m : m - 1
    func at(_ row: Int, _ i: Int) -> Int { (row % high) * m + i % m }
    for row in 0..<count * rows {
      let s = row / rows, part = Double(row % rows) / Double(rows), next = Double(row % rows + 1) / Double(rows)
      let v0 = (lengths[s] + (lengths[s + 1] - lengths[s]) * part) / whole, v1 = (lengths[s] + (lengths[s + 1] - lengths[s]) * next) / whole
      for i in 0..<sides {
        let u0 = Double(i) / Double(sides), u1 = Double(i + 1) / Double(sides)
        skin.face([at(row, i), at(row, i + 1), at(row + 1, i + 1), at(row + 1, i)], [[u0, v0], [u1, v0], [u1, v1], [u0, v1]],
                  PolyID.made(by: x.operation, from: skin.ids[at(row, i)], -1))
      }
    }
    if isClosed, !isLoop, x.flag("caps") {
      for (row, isEnd) in [(0, false), (high - 1, true)] {
        let ring = isEnd ? Array(0..<m) : (0..<m).reversed()
        let places = (0..<m).map { skin.points[at(row, $0)] }, low = places.reduce(places[0], simd_min), size = places.reduce(places[0], simd_max) - low
        let flat = [0, 1, 2].sorted { size[$0] > size[$1] }
        skin.face(ring.map { at(row, $0) }, ring.map { SIMD2(places[$0][flat[0]] - low[flat[0]], places[$0][flat[1]] - low[flat[1]]) / max(size.max(), 1e-20) },
                  PolyID.made(by: x.operation, from: isEnd ? 2 : 1))
      }
    }
    // The angles say where the skin has edges.
    var made = skin.finished(all, saysEdges: false)
    if made.volume < 0, isClosed { made = made.flipped() }
    return isEmpty ? made : withoutCurves().beside(made)
  }

  /// A curve's points and so many more, each in the middle of what is then the longest side.
  private static func filled(_ path: Path, to count: Int, _ ids: [UInt64], _ operation: UInt64) -> [(place: SIMD3<Double>, id: UInt64, from: Int)] {
    let n = path.points.count, lengths = path.ways.map { simd_length($0) }
    var pieces = [Int](repeating: 1, count: lengths.count)
    for _ in 0..<count - n {
      let longest = pieces.indices.max { lengths[$0] / Double(pieces[$0]) < lengths[$1] / Double(pieces[$1]) }!
      pieces[longest] += 1
    }
    var out = [(place: SIMD3<Double>, id: UInt64, from: Int)]()
    for i in 0..<n {
      let p = path.places[i], from = path.points[i]
      out.append((p, ids[from], from))
      guard i < pieces.count else { break }
      let q = path.places[(i + 1) % n]
      for k in 1..<pieces[i] { out.append((p + (q - p) * (Double(k) / Double(pieces[i])), PolyID.made(by: operation, from: ids[from], -k), from)) }
    }
    return out
  }

  // MARK: A face in a closed curve

  func filledCurves(_ x: OperationInput) throws -> PolyMesh {
    let loops = lines.filter(\.isClosed).filter { Set($0.points).count == $0.points.count }
    guard !loops.isEmpty else { throw GeometryFault("The curve is open. Turn on Closed, then it can be filled.") }
    // Curves in one plane belong together: one inside another is a hole.
    struct Sheet { var axis: Int, at: Float, loops: [[Int32]] }
    let near = max((bounds.max - bounds.min).max(), 1e-20) * 1e-3
    var sheets = [Sheet]()
    for loop in loops.map(\.points) {
      let first = positions[Int(loop[0])]
      let area = loop.indices.reduce(SIMD3<Float>.zero) { $0 + cross(positions[Int(loop[$1])] - first, positions[Int(loop[($1 + 1) % loop.count])] - first) }
      let size = abs(area), axis = size.y >= size.x && size.y >= size.z ? 1 : size.z >= size.x ? 2 : 0
      let at = loop.reduce(0) { $0 + positions[Int($1)][axis] } / Float(loop.count)
      if let i = sheets.firstIndex(where: { $0.axis == axis && abs($0.at - at) <= near }) { sheets[i].loops.append(loop) }
      else { sheets.append(Sheet(axis: axis, at: at, loops: [loop])) }
    }
    var corners = [Int32](), starts: [Int32] = [0], faces = [UInt64]()
    for sheet in sheets {
      try x.goOn()
      let u = (sheet.axis + 1) % 3, v = (sheet.axis + 2) % 3
      var flat = [Int32: SIMD2<Double>]()
      for p in sheet.loops.joined() { flat[p] = [Double(positions[Int(p)][u]), Double(positions[Int(p)][v])] }
      func isInside(_ p: SIMD2<Double>, _ loop: [Int32]) -> Bool {
        loop.indices.reduce(false) { inside, i in
          let a = flat[loop[i]]!, b = flat[loop[(i + 1) % loop.count]]!
          return (a.y > p.y) != (b.y > p.y) && p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) ? !inside : inside
        }
      }
      let turned = sheet.loops.enumerated().map { i, loop -> [Int32] in
        let depth = sheet.loops.indices.count { $0 != i && isInside(flat[loop[0]]!, sheet.loops[$0]) }
        let area = loop.indices.reduce(0.0) { let a = flat[loop[$1]]!, b = flat[loop[($1 + 1) % loop.count]]!; return $0 + a.x * b.y - a.y * b.x }
        return (area > 0) == (depth % 2 == 0) ? loop : loop.reversed()
      }
      for ring in PolygonCutter(at: flat).polygons(turned) {
        corners += ring
        starts.append(Int32(corners.count))
        faces.append(PolyID.made(by: x.operation, from: ring.map { pointIDs[Int($0)] }.min()!, faces.count))
      }
    }
    var out = PolyMesh(positions: positions, corners: corners, starts: starts, pointIDs: pointIDs, faceIDs: faces)
    out.sharpAngle = sharpAngle
    out.columns = columns.filter { $0.value.domain == .point }
    out.groups = groups.filter { $0.value.domain == .point }
    return out.without(Array(repeating: false, count: out.faceCount), PolyTopology(out))
  }
}

/// A surface that is laid down point by point, each made of one of a curve's.
private struct Skin {
  private(set) var points = [SIMD3<Double>](), ids = [UInt64]()
  private var from = [Int](), corners = [Int32](), starts: [Int32] = [0], uv = [Float](), faces = [UInt64]()
  private var edges = Set<SIMD2<Int32>>()
  var isEmpty: Bool { faces.isEmpty }

  @discardableResult mutating func point(_ place: SIMD3<Double>, _ id: UInt64, from: Int) -> Int {
    points.append(place)
    ids.append(id)
    self.from.append(from)
    return points.count - 1
  }

  mutating func face(_ ring: [Int], _ at: [SIMD2<Double>], _ id: UInt64) {
    for (p, at) in zip(ring, at) {
      corners.append(Int32(p))
      uv.append(Float(at.x))
      uv.append(Float(at.y))
    }
    starts.append(Int32(corners.count))
    faces.append(id)
  }

  /// The edge between two points shows.
  mutating func hard(_ a: Int, _ b: Int) { edges.insert([Int32(min(a, b)), Int32(max(a, b))]) }

  /// The points keep the values of those they were made of. Without `saysEdges` the angle decides which edges show.
  func finished(_ mesh: PolyMesh, saysEdges: Bool = true) -> PolyMesh {
    var out = PolyMesh(positions: points.map { SIMD3<Float>($0) }, corners: corners, starts: starts, pointIDs: ids, faceIDs: faces)
    for (name, column) in mesh.columns where column.domain == .point {
      let w = column.kind.width
      out.columns[name] = PolyColumn(.point, column.kind, from.flatMap { column.values[$0 * w..<($0 + 1) * w] })
    }
    for (name, group) in mesh.groups where group.domain == .point { out.groups[name] = PolyPick(.point, from.map { group.members[$0] }) }
    out.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, uv)
    if saysEdges { out.columns[PolyMesh.hard] = PolyColumn(.edge, .number, PolyTopology(out).edges.map { edges.contains($0) ? 1 : 0 }) }
    return out
  }
}
