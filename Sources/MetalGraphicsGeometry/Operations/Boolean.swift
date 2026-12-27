import Dispatch
import MetalGraphicsNodes
import simd

/// What two shapes make together.
public enum BooleanWay: String, Sendable { case union, subtract, intersect }

public struct BooleanResult: Sendable {
  public let mesh: PolyMesh
  /// The new edges, where the two shapes met.
  public let seam: PolyPick
}

extension PolyMesh {
  /// One closed shape with, without, or only where it is within another. Always closed again. Faces stay whole polygons, cut where the
  /// shapes meet; what lies in one plane or touches is inside or outside by one rule, never left open.
  public func boolean(_ way: BooleanWay, with other: PolyMesh, by operation: UInt64 = 0,
                      goOn: () throws -> Void = {}) throws -> BooleanResult {
    let first = try united(goOn), second = try other.united(goOn)
    return try first.cut(way, second, operation, goOn)
  }

  /// `room` is the box whose grid the places are rounded to, for cuts that have to give the same places; by default the two shapes' own.
  func cut(_ way: BooleanWay, _ other: PolyMesh, _ operation: UInt64?, _ goOn: () throws -> Void,
           room: (min: SIMD3<Float>, max: SIMD3<Float>)? = nil) throws -> BooleanResult {
    let cut = try BooleanCut(self, way, other, operation, room: room)
    do {
      var work = cut
      return try work.result(goOn)
    } catch let fault as GeometryFault {
      // A shape that touches itself goes through itself when it is moved a little one way, but not the other way.
      var work = cut
      work.isTurned = true
      do { return try work.result(goOn) } catch is GeometryFault { throw fault }
    }
  }

  /// Parts of a shape that lie over each other become one; the others are left alone.
  func united(_ goOn: () throws -> Void) throws -> PolyMesh {
    let parts = solids()
    guard parts.count > 1 else { return self }
    // Those whose boxes meet, along x.
    let boxes = parts.map(\.bounds), order = parts.indices.sorted { boxes[$0].min.x < boxes[$1].min.x }
    var owner = Array(parts.indices)
    func find(_ i: Int) -> Int {
      var i = i
      while owner[i] != i { i = owner[i] }
      return i
    }
    for (k, i) in order.enumerated() {
      for j in order[(k + 1)...] {
        if boxes[j].min.x >= boxes[i].max.x { break }
        if all(boxes[i].min .< boxes[j].max) && all(boxes[j].min .< boxes[i].max) { owner[find(max(i, j))] = find(min(i, j)) }
      }
    }
    let groups = Dictionary(grouping: parts.indices, by: find).sorted { $0.key < $1.key }.map(\.value)
    guard groups.count < parts.count else { return self }
    var out: PolyMesh?
    for group in groups {
      var left = group.map { parts[$0] }
      while left.count > 1 {
        left = try stride(from: 0, to: left.count, by: 2).map { i in
          try goOn()
          guard i + 1 < left.count else { return left[i] }
          return try left[i].cut(.union, left[i + 1], nil, goOn).mesh
        }
      }
      out = out?.beside(left[0]) ?? left[0]
    }
    return out!
  }

  /// Every piece that hangs together, hollows with the piece they are in.
  func solids() -> [PolyMesh] {
    var owner = positions.indices.map { Int32($0) }
    func find(_ i: Int32) -> Int32 {
      var i = i
      while owner[Int(i)] != i {
        owner[Int(i)] = owner[Int(owner[Int(i)])]
        i = owner[Int(i)]
      }
      return i
    }
    for f in 0..<faceCount {
      let range = face(f), a = find(corners[range.lowerBound])
      for c in range.dropFirst() { owner[Int(find(corners[c]))] = a }
    }
    var number = [Int32: Int](), faces = [[Int]]()
    for f in 0..<faceCount {
      let root = find(corners[Int(starts[f])])
      if number[root] == nil {
        number[root] = faces.count
        faces.append([])
      }
      faces[number[root]!].append(f)
    }
    guard faces.count > 1 else { return [self] }
    let shells = faces.map(only)
    let volumes = shells.map(\.volume), boxes = shells.map(\.bounds)
    let solid = shells.indices.filter { volumes[$0] > 0 }
    var with = Dictionary(uniqueKeysWithValues: solid.map { ($0, faces[$0]) })
    for h in shells.indices where volumes[h] <= 0 {
      let around = solid.filter { all(boxes[$0].min .<= boxes[h].min) && all(boxes[$0].max .>= boxes[h].max) && volumes[$0] >= -volumes[h] }
        .min { volumes[$0] < volumes[$1] }
      if let around { with[around]! += faces[h] }
    }
    return solid.map { only(with[$0]!) }
  }

  /// Some of the faces, and their points.
  func only(_ faces: [Int]) -> PolyMesh {
    only(faces, columns.values.contains { $0.domain == .edge } || groups.values.contains { $0.domain == .edge } ? PolyTopology(self) : nil)
  }
  func only(_ faces: [Int], _ topology: PolyTopology?) -> PolyMesh {
    var builder = PolyBuilder(self), number = [Int32](repeating: -1, count: pointCount)
    for f in faces {
      for c in face(f) {
        let p = Int(corners[c])
        if number[p] < 0 { number[p] = builder.point(p) }
        builder.corner(number[p], c, edge: topology?.edgeOf[c] ?? -1)
      }
      builder.endFace(f)
    }
    return builder.finished()
  }
}

extension PolyMesh {
  /// Throws when an edge has no face on one side, and says which do.
  func checkClosed(isOther: Bool) throws {
    let topology = PolyTopology(self)
    guard topology.twin.contains(-1) else { return }
    let edges = Set(topology.twin.indices.lazy.filter { topology.twin[$0] < 0 }.map { topology.edgeOf[$0] }).sorted()
    let many = edges.allSatisfy { topology.faces[Int($0)] > 1 }
    let ends = edges.flatMap { [positions[Int(topology.edges[Int($0)].x)], positions[Int(topology.edges[Int($0)].y)]] }
    throw GeometryFault("\(isOther ? "The other object" : "The shape") is not closed: \(edges.count) \(edges.count == 1 ? "edge" : "edges") "
      + (many ? "where the faces do not fit together." : "without a face on one side. Fill closes it."), at: ends[0], open: many ? [] : ends, isOther: isOther)
  }
}

/// The cut itself. Which edges go through which faces is settled first, by exact signs; places are only worked out from that. So the
/// result is closed however the numbers are rounded.
struct BooleanCut {
  static let broken = GeometryFault("The two shapes could not be cut here. Move one of them a little.")

  let mesh: PolyMesh, topology: PolyTopology
  let way: BooleanWay
  let operation: UInt64
  /// Where the second shape begins.
  let secondPoint: Int, secondFace: Int
  /// Moves the points of the first shape the other way.
  var isTurned = false
  private var exact: [ExactPoint] = []
  private let unit: Double, center: SIMD3<Double>

  // The faces in triangles.
  private var points: [SIMD3<Int32>] = [], cornersOf: [SIMD3<Int32>] = [], sides: [SIMD3<Int32>] = [], faceOf: [Int32] = [], firstOf: [Int32] = []
  private var secondTriangle = 0
  /// The mesh's edges, then the cuts inside its faces.
  private var ends: [SIMD2<Int32>]

  // Where edges go through triangles.
  struct Crossing { let edge: Int32, triangle: Int32, sign: Int32; var part: Double; var place: SIMD3<Double> }
  private var crossings: [Crossing] = []
  private struct Segment { let first: Int32, second: Int32; var from: UInt64, to: UInt64 }
  private var winding: [Int32] = []

  init(_ first: PolyMesh, _ way: BooleanWay, _ second: PolyMesh, _ operation: UInt64?, room: (min: SIMD3<Float>, max: SIMD3<Float>)? = nil) throws {
    try first.checkClosed(isOther: false)
    try second.checkClosed(isOther: true)
    mesh = operation.map { first.joined(second, by: $0) } ?? first.beside(second)
    try PolyMesh.checkSize(mesh.pointCount)
    topology = PolyTopology(mesh)
    self.way = way
    self.operation = operation ?? 0
    secondPoint = first.pointCount
    secondFace = first.faceCount
    ends = topology.edges
    // Whole numbers up to 2²⁷, by a power of two, so that most places are exactly what they were.
    let box = room ?? mesh.bounds, low = SIMD3<Double>(box.min), high = SIMD3<Double>(box.max)
    let most = max((high - low).max() / 2, 1e-30)
    var exponent = Int(floor(log2(134_000_000 / most)))
    let coarse = pow(2, Double(exponent - 24))
    center = ((low + high) / 2 * coarse).rounded(.toNearestOrEven) / coarse
    let far = simd_max(abs(low - center), abs(high - center)).max()
    while far * pow(2, Double(exponent)) > 134_217_000 { exponent -= 1 }
    unit = pow(2, Double(exponent))
  }

  /// What is kept of each shape: what is inside the other one, or what is outside.
  private func keepsInside(_ isSecond: Bool) -> Bool { way == .intersect || (way == .subtract && isSecond) }
  private func isKept(_ point: Int32) -> Bool { (winding[Int(point)] > 0) == keepsInside(point >= secondPoint) }

  mutating func result(_ goOn: () throws -> Void) throws -> BooleanResult {
    makeExact()
    makeTriangles()
    try goOn()
    let segments = try findCrossings()
    try goOn()
    try wind()
    try goOn()
    var faces = BooleanFaces(mesh, topology, secondFace: secondFace, flipsSecond: way == .subtract, crossings.map(\.place), exact.map { SIMD3<Double>($0.at) })
    var isCut = [Bool](repeating: false, count: mesh.faceCount)
    for s in segments {
      isCut[Int(faceOf[Int(s.first)])] = true
      isCut[Int(faceOf[Int(s.second)])] = true
    }
    // The kept pieces of the edges that are cut.
    var order = crossings.indices.map { Int32($0) }
    order.sort {
      let a = crossings[Int($0)], b = crossings[Int($1)]
      return a.edge != b.edge ? a.edge < b.edge : a.part != b.part ? a.part < b.part : a.triangle < b.triangle
    }
    var pieces = [Int32: [SIMD2<Int32>]](), i = 0
    let made = Int32(mesh.pointCount)
    while i < order.count {
      let edge = crossings[Int(order[i])].edge, (a, b) = (ends[Int(edge)].x, ends[Int(edge)].y), inside = keepsInside(a >= secondPoint)
      var from = isKept(a) ? [a] : [], to = [Int32]()
      while i < order.count, crossings[Int(order[i])].edge == edge {
        if (crossings[Int(order[i])].sign > 0) == inside { from.append(made + order[i]) } else { to.append(made + order[i]) }
        i += 1
      }
      if isKept(b) { to.append(b) }
      guard from.count == to.count else { throw Self.broken }
      pieces[edge] = zip(from, to).map { [$0, $1] }
    }
    for f in 0..<mesh.faceCount {
      guard isCut[f] else {
        if isKept(mesh.corners[Int(mesh.starts[f])]) { faces.keep(f) }
        continue
      }
      faces.begin(f)
      for c in mesh.face(f) {
        let e = topology.edgeOf[c], a = mesh.corners[c], b = mesh.corners[Int(topology.next[c])]
        if let pieces = pieces[e] {
          for piece in pieces { a < b ? faces.add(f, piece.x, piece.y, e) : faces.add(f, piece.y, piece.x, e) }
        } else if isKept(a) { faces.add(f, a, b, e) }
      }
    }
    var number = [UInt64: Int32](minimumCapacity: crossings.count)
    for (i, c) in crossings.enumerated() { number[Self.key(c.edge, c.triangle)] = made + Int32(i) }
    for s in segments {
      let from = number[s.from]!, to = number[s.to]!
      let first = !keepsInside(false), second = keepsInside(true)
      faces.add(Int(faceOf[Int(s.first)]), first ? from : to, first ? to : from, -1)
      faces.add(Int(faceOf[Int(s.second)]), second ? from : to, second ? to : from, -1)
    }
    try goOn()
    let origins = crossings.map { c -> BooleanFaces.Origin in
      let e = ends[Int(c.edge)], t = Int(c.triangle), f = Int(faceOf[t])
      let id = PolyID.made(by: PolyID.made(by: operation, from: PolyID.edge(mesh.pointIDs[Int(e.x)], mesh.pointIDs[Int(e.y)])),
                           from: mesh.faceIDs[f], t - Int(firstOf[f]))
      return .init(from: Int(e.x), to: Int(e.y), part: Float(c.part), id: id)
    }
    return try faces.finished(origins, operation: operation) { p in SIMD3<Float>(p / unit + center) }
  }

  private mutating func makeExact() {
    var normals = [SIMD3<Float>](repeating: .zero, count: secondPoint)
    for f in 0..<secondFace {
      let n = mesh.areaVector(f), length = simd_length(n)
      guard length > 0 else { continue }
      for c in mesh.face(f) { normals[Int(mesh.corners[c])] += n / length }
    }
    // What lies in one plane is one when the shapes are joined and is gone when one is taken away.
    let out: Float = (way == .union) != isTurned ? 1000 : -1000
    exact = mesh.positions.indices.map { i in
      let p = ((SIMD3<Double>(mesh.positions[i]) - center) * unit).rounded(.toNearestOrEven)
      guard i < secondPoint else { return ExactPoint(at: SIMD3<Int32>(p)) }
      let length = simd_length(normals[i])
      return ExactPoint(at: SIMD3<Int32>(p), nudge: length > 0 ? SIMD3<Int32>((normals[i] / length * out).rounded(.toNearestOrEven)) : .zero)
    }
  }

  private mutating func makeTriangles() {
    let count = mesh.corners.count - 2 * mesh.faceCount
    points.reserveCapacity(count); cornersOf.reserveCapacity(count); sides.reserveCapacity(count); faceOf.reserveCapacity(count)
    firstOf.reserveCapacity(mesh.faceCount)
    var inner = [SIMD2<Int>: Int32]()
    for f in 0..<mesh.faceCount {
      if f == secondFace { secondTriangle = points.count }
      firstOf.append(Int32(points.count))
      let range = mesh.face(f)
      func add(_ t: SIMD3<Int>) {
        var side = SIMD3<Int32>.zero
        for k in 0..<3 {
          let a = t[k], b = t[(k + 1) % 3]
          if Int(topology.next[a]) == b {
            side[k] = topology.edgeOf[a]
          } else if let old = inner[[b, a]] {
            side[k] = old
          } else {
            side[k] = Int32(ends.count)
            inner[[a, b]] = side[k]
            let p = mesh.corners[a], q = mesh.corners[b]
            ends.append([min(p, q), max(p, q)])
          }
        }
        points.append([mesh.corners[t.x], mesh.corners[t.y], mesh.corners[t.z]])
        cornersOf.append(SIMD3<Int32>(truncatingIfNeeded: t))
        sides.append(side)
        faceOf.append(Int32(f))
      }
      if range.count == 3 { add([range.lowerBound, range.lowerBound + 1, range.lowerBound + 2]); continue }
      inner.removeAll(keepingCapacity: true)
      for t in mesh.triangles(of: f) { add(t) }
    }
    if secondFace == mesh.faceCount { secondTriangle = points.count }
  }

  private static func key(_ edge: Int32, _ triangle: Int32) -> UInt64 { UInt64(UInt32(bitPattern: edge)) << 32 | UInt64(UInt32(bitPattern: triangle)) }

  /// Every two triangles that meet, with the way along which they do.
  private mutating func findCrossings() throws -> [Segment] {
    let exact = exact, points = points, sides = sides, secondTriangle = secondTriangle
    @Sendable func box(_ t: Int) -> WholeBox {
      var box = WholeBox()
      for k in 0..<3 { box.add(exact[Int(points[t][k])].at) }
      return box
    }
    var all = WholeBox()
    for p in exact[..<secondPoint] { all.add(p.at) }
    let near = (secondTriangle..<points.count).filter { box($0).meets(all) }
    guard !near.isEmpty else { return [] }
    var around = WholeBox()
    let boxes = near.map(box)
    for b in boxes { around.add(b) }
    let tree = BoxTree(boxes)
    let mine = (0..<secondTriangle).filter { box($0).meets(around) }
    let size = 512, parts = (mine.count + size - 1) / size
    var found = [[Segment]](repeating: [], count: parts), failed = [Bool](repeating: false, count: parts)
    found.withUnsafeMutableBufferPointer { found in
      failed.withUnsafeMutableBufferPointer { failed in
        nonisolated(unsafe) let found = found, failed = failed
        DispatchQueue.concurrentPerform(iterations: parts) { part in
          var list = [Segment]()
          for s in mine[part * size..<min(mine.count, (part + 1) * size)] {
            let p = points[s], a = exact[Int(p.x)], b = exact[Int(p.y)], c = exact[Int(p.z)]
            tree.each(meeting: box(s)) { n in
              let t = near[n], q = points[t], d = exact[Int(q.x)], e = exact[Int(q.y)], f = exact[Int(q.z)]
              // Nothing meets when one lies on one side of the other.
              let one = SIMD3(ExactSigns.side(a, d, e, f), ExactSigns.side(b, d, e, f), ExactSigns.side(c, d, e, f))
              if one.x == one.y, one.y == one.z { return }
              let two = SIMD3(ExactSigns.side(d, ofFirst: a, b, c), ExactSigns.side(e, ofFirst: a, b, c), ExactSigns.side(f, ofFirst: a, b, c))
              if two.x == two.y, two.y == two.z { return }
              var from: UInt64?, to: UInt64?, count = 0
              func add(_ sign: Int, _ key: UInt64) {
                count += 1
                if sign > 0 { from = key } else { to = key }
              }
              for k in 0..<3 {
                let n = (k + 1) % 3
                if one[k] != one[n] {
                  let sign = ExactSigns.crossing(exact[Int(p[k])], exact[Int(p[n])], d, e, f)
                  if sign != 0 { add(sign, Self.key(sides[s][k], Int32(t))) }
                }
                if two[k] != two[n] {
                  let sign = ExactSigns.crossing(exact[Int(q[k])], exact[Int(q[n])], first: a, b, c)
                  if sign != 0 { add(-sign, Self.key(sides[t][k], Int32(s))) }
                }
              }
              guard count > 0 else { return }
              if count == 2, let from, let to { list.append(Segment(first: Int32(s), second: Int32(t), from: from, to: to)) } else { failed[part] = true }
            }
          }
          found[part] = list
        }
      }
    }
    guard !failed.contains(true) else { throw Self.broken }
    let segments = found.flatMap { $0 }
    var seen = Set<UInt64>(minimumCapacity: segments.count)
    for s in segments {
      for (key, isFrom) in [(s.from, true), (s.to, false)] where seen.insert(key).inserted {
        let edge = Int32(truncatingIfNeeded: key >> 32), triangle = Int32(truncatingIfNeeded: key & 0xFFFF_FFFF)
        // Which way the triangle runs along the edge gives the sign from its lower end to its higher.
        let isFirst = triangle >= secondTriangle, own = Int(isFirst ? s.first : s.second)
        let k = (0..<3).first { sides[own][$0] == edge }!
        let forward = points[own][k] == ends[Int(edge)].x
        let (part, place) = place(edge, triangle)
        crossings.append(Crossing(edge: edge, triangle: triangle, sign: (isFrom == isFirst) == forward ? 1 : -1, part: part, place: place))
      }
    }
    return segments
  }

  private func place(_ edge: Int32, _ triangle: Int32) -> (Double, SIMD3<Double>) {
    var p = exact[Int(ends[Int(edge)].x)], q = exact[Int(ends[Int(edge)].y)]
    let t = points[Int(triangle)]
    var a = exact[Int(t.x)], b = exact[Int(t.y)], c = exact[Int(t.z)]
    // In an order of their own, so that two shapes that share a wall get the very same place from either side of it.
    func isAfter(_ i: SIMD3<Int32>, _ j: SIMD3<Int32>) -> Bool { (i.x, i.y, i.z) > (j.x, j.y, j.z) }
    let isTurned = isAfter(p.at, q.at)
    if isTurned { swap(&p, &q) }
    if isAfter(a.at, b.at) { swap(&a, &b) }
    if isAfter(b.at, c.at) { swap(&b, &c) }
    if isAfter(a.at, b.at) { swap(&a, &b) }
    func wide(_ v: SIMD3<Int32>) -> SIMD3<Double> { SIMD3<Double>(v) }
    let u = wide(b.at &- a.at), v = wide(c.at &- a.at), n = cross(u, v)
    var from = dot(n, wide(p.at &- a.at)), to = dot(n, wide(q.at &- a.at))
    if from == to {
      // In the plane: where the small amounts by which the points are moved let it through.
      let turned = cross(wide(b.nudge &- a.nudge), v) + cross(u, wide(c.nudge &- a.nudge))
      from = dot(turned, wide(p.at &- a.at)) + dot(n, wide(p.nudge &- a.nudge))
      to = dot(turned, wide(q.at &- a.at)) + dot(n, wide(q.nudge &- a.nudge))
    }
    let part = from == to ? 0.5 : min(1, max(0, from / (from - to)))
    return (isTurned ? 1 - part : part, wide(p.at) + wide(q.at &- p.at) * part)
  }

  /// How often each point is inside the other shape: by a ray for one point of each piece, from there along the edges.
  private mutating func wind() throws {
    let exact = exact, points = points
    var change = [Int32](repeating: 0, count: topology.edges.count)
    for c in crossings where Int(c.edge) < change.count { change[Int(c.edge)] += c.sign }
    winding = [Int32](repeating: .min, count: mesh.pointCount)
    let around = topology.edgesOfPoints(mesh.pointCount)
    var queue = [Int32]()
    func spread(_ winding: inout [Int32]) {
      while let p = queue.popLast() {
        for k in around.starts[Int(p)]..<around.starts[Int(p) + 1] {
          let e = Int(around.list[Int(k)]), ends = topology.edges[e], other = ends.x == p ? ends.y : ends.x
          guard winding[Int(other)] == .min else { continue }
          winding[Int(other)] = winding[Int(p)] + (ends.x == p ? change[e] : -change[e])
          queue.append(other)
        }
      }
    }
    for (own, others) in [(0..<secondPoint, secondTriangle..<points.count), (secondPoint..<mesh.pointCount, 0..<secondTriangle)] {
      let isFirst = own.lowerBound == 0
      var box = WholeBox()
      for t in others { for k in 0..<3 { box.add(exact[Int(points[t][k])].at) } }
      for i in own {
        let p = exact[i].at
        if any(p .< box.low) || any(p .> box.high) || others.isEmpty {
          winding[i] = 0
          queue.append(Int32(i))
        }
      }
      spread(&winding)
      for i in own where winding[i] == .min && around.starts[i] < around.starts[i + 1] {
        let p = exact[i]
        var sum: Int32?
        for slope in [[3, 7], [11, -5], [-13, 17], [101, 211]] as [SIMD2<Int32>] where sum == nil {
          let far = ExactPoint(at: [box.high.x + 1000, p.at.y + slope.x, p.at.z + slope.y], nudge: p.nudge)
          var ray = WholeBox(), count: Int32 = 0, isClear = true
          ray.add(p.at)
          ray.add(far.at)
          for t in others where isClear {
            let a = exact[Int(points[t].x)], b = exact[Int(points[t].y)], c = exact[Int(points[t].z)]
            var box = WholeBox()
            box.add(a.at); box.add(b.at); box.add(c.at)
            guard box.meets(ray) else { continue }
            // Going out through a front leaves the shape.
            if isFirst {
              guard ExactSigns.side(p, a, b, c) != ExactSigns.side(far, a, b, c) else { continue }
              if ExactSigns.turn(p, far, a, b) == 0 || ExactSigns.turn(p, far, b, c) == 0 || ExactSigns.turn(p, far, c, a) == 0 { isClear = false }
              count -= Int32(ExactSigns.crossing(p, far, a, b, c))
            } else {
              guard ExactSigns.side(p, ofFirst: a, b, c) != ExactSigns.side(far, ofFirst: a, b, c) else { continue }
              if ExactSigns.turn(a, b, p, far) == 0 || ExactSigns.turn(b, c, p, far) == 0 || ExactSigns.turn(c, a, p, far) == 0 { isClear = false }
              count -= Int32(ExactSigns.crossing(p, far, first: a, b, c))
            }
          }
          if isClear { sum = count }
        }
        guard let sum else { throw Self.broken }
        winding[i] = sum
        queue.append(Int32(i))
        spread(&winding)
      }
    }
    for i in winding.indices where winding[i] != .min && !(0...1).contains(winding[i]) {
      throw GeometryFault("\(i < secondPoint ? "The other object" : "The shape") goes through itself.", at: mesh.positions[i])
    }
  }
}
