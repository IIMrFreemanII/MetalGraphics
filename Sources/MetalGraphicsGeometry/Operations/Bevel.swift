import simd

extension PolyMesh {
  func beveled(_ x: OperationInput) throws -> PolyMesh {
    let topology = PolyTopology(self)
    let picked = x.picks["only"].map { $0.to(.edge, in: self, topology).members } ?? shownEdges(topology)
    let (mesh, width) = try beveled(picked, topology, width: x.float("width"), segments: x.int("segments"), profile: x.float("profile"),
                                    isRound: x.text("corners") != "sharp", by: x.operation, goOn: x.goOn)
    if let width { x.note(Self.stops(at: width)) }
    return mesh
  }

  /// The edges that are drawn as edges.
  func shownEdges(_ topology: PolyTopology) -> [Bool] {
    if let hard = columns[Self.hard]?.values { return hard.map { $0 > 0.5 } }
    guard sharpAngle < 180 else { return Array(repeating: false, count: topology.edges.count) }
    let limit = cos(sharpAngle * .pi / 180), area = (0..<faceCount).map(areaVector)
    return topology.edges.indices.map { e in
      let c = Int(topology.cornerOf[e]), t = Int(topology.twin[c])
      guard t >= 0 else { return false }
      let a = area[Int(topology.faceOf[c])], b = area[Int(topology.faceOf[t])]
      return dot(a, b) < limit * sqrt(length_squared(a) * length_squared(b))
    }
  }

  /// Edges cut off or rounded: `width` is measured on the faces beside them. Gives the width it stopped at, when edges would have
  /// crossed. Where three of the edges meet at right angles the corner is a piece of a ball.
  func beveled(_ picked: [Bool], _ topology: PolyTopology, width: Float, segments: Int, profile: Float, isRound: Bool, by operation: UInt64,
               goOn: () throws -> Void = {}) throws -> (PolyMesh, Float?) {
    let isOn = topology.edges.indices.map { picked[$0] && topology.twin[Int(topology.cornerOf[$0])] >= 0 }
    guard width > 0, isOn.contains(true) else { return (self, nil) }
    let count = isOn.count { $0 }
    try Self.checkSize(pointCount + count * 2 * (segments + 1))
    var bevel = Bevel(mesh: self, topology: topology, isOn: isOn, segments: segments, profile: profile, isRound: isRound, operation: operation)
    bevel.lay()
    let used = bevel.fitting(min(width, bevel.most()))
    guard used > 0 else { throw GeometryFault("There is no room for a bevel here.") }
    try goOn()
    return (try bevel.finished(used, goOn), used < width ? used : nil)
  }
}

private struct Bevel {
  let mesh: PolyMesh, topology: PolyTopology
  let isOn: [Bool]
  let segments: Int, profile: Float, isRound: Bool
  let operation: UInt64

  /// Where a point goes: from its old place along `way`, once the width; and the old corners whose values it has: `share` of the
  /// next corner and the one before, once the width.
  private struct Spot { var way: SIMD3<Float>, corner: Int, share: SIMD2<Float> }
  /// What takes the place of a corner of an old face.
  private enum Part { case old, spot(Int32), arc(Int32) }
  /// The faces around a point from one of its open edges to the other, or all the way round, against the clock.
  private struct Fan { var corners: [Int], isClosed: Bool }
  /// The end of a bevelled edge at a point: from the spot in the face before it to the one in the face after it.
  /// `lift` is how far along the edge its middle lies, once the width; `other` is the arc that it is, seen from the other side.
  private struct Arc { let before: Int32, after: Int32; var bend: Float; let corner: Int, point: Int32; var lift: Float = 0, other: Int32 = -1 }

  private var spots: [Spot] = [], spotPoint: [Int32] = [], arcs: [Arc] = []
  /// For each corner of an old face what is there now; nothing means the old point.
  private var parts: [[Part]?]
  /// For each corner whose way to the next one is bevelled, the arc at it.
  private var arcOf: [Int32]
  /// What fills the middle at a point: arcs one after the other, with what lies between each and the next.
  private struct Patch { let point: Int32; var arcs: [Int32], between: [[Part]] }
  private var patches: [Patch] = []
  private var before: [Int32]

  init(mesh: PolyMesh, topology: PolyTopology, isOn: [Bool], segments: Int, profile: Float, isRound: Bool, operation: UInt64) {
    self.mesh = mesh
    self.topology = topology
    self.isOn = isOn
    self.segments = segments
    self.profile = profile
    self.isRound = isRound
    self.operation = operation
    parts = Array(repeating: nil, count: mesh.corners.count)
    arcOf = Array(repeating: -1, count: mesh.corners.count)
    before = arcOf
    for c in mesh.corners.indices { before[Int(topology.next[c])] = Int32(c) }
  }

  private func at(_ c: Int) -> SIMD3<Float> { mesh.positions[Int(mesh.corners[c])] }
  private func out(_ c: Int) -> Int { Int(topology.edgeOf[c]) }
  private func into(_ c: Int) -> Int { Int(topology.edgeOf[Int(before[c])]) }

  mutating func lay() {
    var ends = [Bool](repeating: false, count: mesh.pointCount)
    for (e, edge) in topology.edges.enumerated() where isOn[e] { ends[Int(edge.x)] = true; ends[Int(edge.y)] = true }
    var seen = [Bool](repeating: false, count: mesh.corners.count)
    for c in mesh.corners.indices where ends[Int(mesh.corners[c])] && !seen[c] {
      // Back to an open edge, if there is one.
      var start = c, isClosed = false
      while true {
        let t = Int(topology.twin[start])
        guard t >= 0 else { break }
        start = Int(topology.next[t])
        if start == c { isClosed = true; break }
      }
      var fan = Fan(corners: [], isClosed: isClosed), here = start
      while true {
        fan.corners.append(here)
        seen[here] = true
        let t = Int(topology.twin[Int(before[here])])
        guard t >= 0, t != start else { break }
        here = t
      }
      lay(fan)
    }
  }

  private mutating func spot(_ way: SIMD3<Float>, _ corner: Int, _ share: SIMD2<Float>) -> Int32 {
    spots.append(Spot(way: way, corner: corner, share: share))
    return Int32(spots.count - 1)
  }

  private mutating func lay(_ given: Fan) {
    // Begin at a bevelled edge.
    var fan = given
    let first = fan.corners.firstIndex { isOn[out($0)] }
    if fan.isClosed {
      guard let first else { return }
      fan.corners = Array(fan.corners[first...] + fan.corners[..<first])
    } else if first == nil { return }
    let corners = fan.corners, n = corners.count, p = mesh.corners[corners[0]], v = mesh.positions[Int(p)]
    let normals = corners.map { c -> SIMD3<Float> in
      let a = mesh.areaVector(Int(topology.faceOf[c])), l = simd_length(a)
      return l > 0 ? a / l : [0, 1, 0]
    }
    func way(_ to: SIMD3<Float>) -> (SIMD3<Float>, Float) {
      let d = to - v, l = simd_length(d)
      return l > 0 ? (d / l, l) : ([1, 0, 0], 1)
    }
    let next = corners.map { way(at(Int(topology.next[$0]))) }, last = corners.map { way(at(Int(before[$0]))) }
    /// Into face i, straight away from its edge that leads out, and from the one that leads in.
    func fromOut(_ i: Int) -> SIMD3<Float> { simd_normalize(cross(normals[i], next[i].0)) }
    func fromIn(_ i: Int) -> SIMD3<Float> { simd_normalize(cross(last[i].0, normals[i])) }
    func share(_ i: Int, _ way: SIMD3<Float>) -> SIMD2<Float> {
      let a = next[i].0, b = last[i].0, k = dot(a, b), size = 1 - k * k
      guard size > 1e-6 else { return .zero }
      let x = dot(way, a), y = dot(way, b)
      return [(x - k * y) / size / next[i].1, (y - k * x) / size / last[i].1]
    }

    // Where each bevelled edge meets the faces beside it.
    let on = corners.indices.filter { isOn[out(corners[$0])] }
    var spotAfter = [Int: Int32](), spotBefore = [Int: Int32](), between = [Int: [Part]]()
    let gaps: [(from: Int?, to: Int?, faces: [Int])] = fan.isClosed
      ? on.indices.map { k in
        let from = on[k], to = k + 1 < on.count ? on[k + 1] : on[0] + n
        return (from, to % n, (from..<to).map { $0 % n })
      }
      : [(nil, on[0], Array(0..<on[0]))] + on.indices.map { k in (on[k], k + 1 < on.count ? on[k + 1] : nil, Array(on[k]..<(k + 1 < on.count ? on[k + 1] : n))) }
    for gap in gaps {
      let f = gap.faces
      guard !f.isEmpty else { continue }
      if gap.from != nil, gap.to != nil, f.count == 1 {
        // Both edges of the face: as far from the one as from the other.
        let i = f[0], a = fromOut(i), b = fromIn(i), w = (a + b) / max(1 + dot(a, b), 0.01)
        let s = spot(w, corners[i], share(i, w))
        spotAfter[i] = s
        spotBefore[gap.to!] = s
        parts[corners[i]] = [.spot(s)]
        between[gap.from!] = [.spot(s)]
        continue
      }
      let i = f.first!, j = f.last!
      // Lines across a flat place, such as those that lead to a hole, do not matter: their ends go along.
      if gap.from != nil, gap.to != nil, gap.from != gap.to, f.dropFirst().allSatisfy({ dot(normals[i], normals[$0]) > 0.99999 }) {
        let a = fromOut(i), b = fromIn(j), size = 1 + dot(a, b)
        if size > 0.1 {
          let w = (a + b) / size, s = spot(w, corners[i], share(i, w))
          spotAfter[i] = s
          spotBefore[gap.to!] = s
          for k in f { parts[corners[k]] = [.spot(s)] }
          between[gap.from!] = [.spot(s)]
          continue
        }
      }
      // Along the next edge that stays, unless that runs on in the same direction.
      let up = gap.from != nil ? dot(fromOut(i), last[i].0) : 1, down = gap.to != nil ? dot(fromIn(j), next[j].0) : 1
      let one = f.count == 2 && gap.from != nil && gap.to != nil && gap.from != gap.to
      if up > 0.15, down > 0.15, one {
        let far = (1 / up + 1 / down) / 2, w = last[i].0 * far
        let s = spot(w, corners[i], [0, far / last[i].1])
        spotAfter[i] = s
        spotBefore[gap.to!] = s
        parts[corners[i]] = [.spot(s)]
        parts[corners[j]] = [.spot(s)]
        between[gap.from!] = [.spot(s)]
        continue
      }
      let isTight = f.count == 2 && gap.from != nil && gap.to != nil
      let slidesUp = up > 0.15 && !isTight, slidesDown = down > 0.15 && !isTight
      var a: Int32?, b: Int32?
      if gap.from != nil {
        let w = slidesUp ? last[i].0 / up : fromOut(i)
        a = spot(w, corners[i], slidesUp ? [0, 1 / up / last[i].1] : share(i, w))
        spotAfter[i] = a
      }
      if let to = gap.to {
        let w = slidesDown ? next[j].0 / down : fromIn(j)
        b = spot(w, corners[j], slidesDown ? [1 / down / next[j].1, 0] : share(j, w))
        spotBefore[to] = b
      }
      if a != nil, b != nil, slidesUp, slidesDown, f.count == 3 {
        // The one face between loses its corner; the end of a single edge shows its form there.
        parts[corners[i]] = [.spot(a!)]
        parts[corners[j]] = [.spot(b!)]
        parts[corners[f[1]]] = [.spot(b!), .spot(a!)]
        between[gap.from!] = [.spot(a!), .spot(b!)]
        continue
      }
      // The old point stays.
      if let a {
        parts[corners[i]] = slidesUp ? [.spot(a)] : [.old, .spot(a)]
        if slidesUp, f.count > 1 { parts[corners[f[1]]] = [.old, .spot(a)] }
      }
      if let b {
        let own: [Part] = slidesDown ? [.spot(b)] : [.spot(b), .old]
        if f.count > 1 || a == nil {
          parts[corners[j]] = own
          if slidesDown, f.count > 1 {
            let k = f[f.count - 2]
            parts[corners[k]] = [.spot(b)] + (parts[corners[k]] ?? [.old])
          }
        }
      }
      // An open end on an open edge needs no old point.
      let isShort = f.count == 1 && (a == nil || b == nil) && (slidesUp || slidesDown)
      let list: [Part] = (a.map { [.spot($0)] } ?? []) + (isShort ? [] : [.old]) + (b.map { [.spot($0)] } ?? [])
      if let from = gap.from { between[from] = list } else { between[-1] = list }
    }

    // The ends of the edges.
    var bends = on.map { i -> Float in
      let k = fan.isClosed ? (i + n - 1) % n : i - 1
      let a = fromIn(k), b = fromOut(i)
      return atan2(simd_length(cross(a, b)), dot(a, b))
    }
    let isPlain = fan.isClosed && on.count == 2 && on.allSatisfy { between[$0]!.count == 1 }
    if isPlain { bends = Array(repeating: (bends[0] + bends[1]) / 2, count: 2) }
    var own = [Int32]()
    for (k, i) in on.enumerated() {
      arcs.append(Arc(before: spotBefore[i]!, after: spotAfter[i]!, bend: bends[k], corner: corners[i], point: p))
      arcOf[corners[i]] = Int32(arcs.count - 1)
      own.append(Int32(arcs.count - 1))
    }
    if isPlain { arcs[Int(own[1])].other = own[0]; return }
    if fan.isClosed, on.count == 1, between[on[0]]!.count == 2, case .spot = between[on[0]]![0], case .spot = between[on[0]]![1] {
      let face = corners[(on[0] + 1) % n]
      parts[face] = [.arc(own[0])]
      return
    }
    // Where more edges meet, each ends straight across.
    if on.count > 1 {
      for (k, i) in on.enumerated() {
        let a = arcs[Int(own[k])]
        arcs[Int(own[k])].lift = dot(spots[Int(a.before)].way + spots[Int(a.after)].way, next[i].0) / 2
      }
    }
    if fan.isClosed {
      patches.append(Patch(point: p, arcs: own, between: on.map { between[$0]! }))
    } else {
      // Along the open side everything is in one line.
      let start = between[-1] ?? [], end = between[on.last!] ?? []
      let isBare = on.count == 1 && start.count == 1 && end.count == 1
      if !isBare {
        var rest = end + start
        // The old point once, when both ends have it.
        let olds = rest.indices.filter { if case .old = rest[$0] { true } else { false } }
        if olds.count == 2 { rest.remove(at: olds[1]) }
        patches.append(Patch(point: p, arcs: own, between: on.dropLast().map { between[$0]! } + [rest]))
      }
    }
  }

  /// The width at which the first side of a face is used up.
  func most() -> Float {
    var most = Float.infinity
    func end(_ c: Int, isLast: Bool) -> SIMD3<Float> {
      guard let parts = parts[c], let part = isLast ? parts.last : parts.first else { return .zero }
      return switch part { case .spot(let s): spots[Int(s)].way; case .arc(let a): spots[Int(isLast ? arcs[Int(a)].after : arcs[Int(a)].before)].way; case .old: .zero }
    }
    for c in mesh.corners.indices {
      let n = Int(topology.next[c])
      guard parts[c] != nil || parts[n] != nil else { continue }
      let way = at(n) - at(c), l = simd_length(way)
      guard l > 0 else { continue }
      let used = dot(end(c, isLast: true) - end(n, isLast: false), way / l)
      if used > 0 { most = min(most, l / used) }
    }
    return most * 0.999
  }

  /// The width, or less where the outline of a face would run over itself: two holes in it, or a hole and its side.
  func fitting(_ width: Float) -> Float {
    var width = width
    for f in 0..<mesh.faceCount {
      let range = mesh.face(f)
      guard range.count > 3, range.contains(where: { parts[$0] != nil }) else { continue }
      let n = SIMD3<Double>(mesh.areaVector(f)), axis = abs(n.x) > max(abs(n.y), abs(n.z)) ? 0 : abs(n.y) > abs(n.z) ? 1 : 2
      func flat(_ p: SIMD3<Float>) -> SIMD2<Double> { [Double(p[(axis + 1) % 3]), Double(p[(axis + 2) % 3])] }
      var places = [SIMD2<Double>](), ways = [SIMD2<Double>]()
      for c in range {
        let p = flat(at(c))
        func add(_ way: SIMD3<Float>) { places.append(p); ways.append(flat(way)) }
        guard let parts = parts[c] else { add(.zero); continue }
        for part in parts {
          switch part {
          case .old: add(.zero)
          case .spot(let s): add(spots[Int(s)].way)
          case .arc(let a): add(spots[Int(arcs[Int(a)].before)].way); add(spots[Int(arcs[Int(a)].after)].way)
          }
        }
      }
      func crosses(_ width: Float) -> Bool {
        let ring = places.indices.map { places[$0] + ways[$0] * Double(width) }, count = ring.count
        func turn(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double { cross(b - a, c - a).z }
        for i in 0..<count {
          let a = ring[i], b = ring[(i + 1) % count], low = simd_min(a, b), high = simd_max(a, b)
          for j in stride(from: i + 2, to: i == 0 ? count - 1 : count, by: 1) {
            let c = ring[j], d = ring[(j + 1) % count]
            if max(c.x, d.x) < low.x || min(c.x, d.x) > high.x || max(c.y, d.y) < low.y || min(c.y, d.y) > high.y { continue }
            if turn(a, b, c) * turn(a, b, d) < 0, turn(c, d, a) * turn(c, d, b) < 0 { return true }
          }
        }
        return false
      }
      guard crosses(width), !crosses(0) else { continue }
      var fits: Float = 0, not = width
      for _ in 0..<12 {
        let middle = (fits + not) / 2
        if crosses(middle) { not = middle } else { fits = middle }
      }
      width = fits
    }
    return width
  }

  /// How much of the way to the one side and to the other each point of an arc has. `bend` is the angle between the two ways.
  private func curve(_ bend: Float) -> [SIMD2<Float>] {
    (0...segments).map { j in
      if j == 0 { return [1, 0] }
      if j == segments { return [0, 1] }
      let t = Float(j) / Float(segments), s = sin(t * .pi / 2), c = cos(t * .pi / 2)
      let flat = SIMD2(c, s) / (c + s), sharp = SIMD2(1 - s / max(s, c), 1 - c / max(s, c))
      var round = flat
      if bend < 3.12 {
        // An arc that leaves both faces straight on.
        let half = max(bend, 0.02) / 2, r = tan(half), middle = 1 / cos(half), turn = (.pi - 2 * half) * (t - 0.5)
        // Along the line halfway, and across it from the first to the second.
        let up = middle - r * cos(turn), over = r * sin(turn)
        let sum = up / cos(half), difference = over / sin(half)
        round = [(sum - difference) / 2, (sum + difference) / 2]
      }
      return profile <= 0.5 ? flat + (round - flat) * (profile * 2) : round + (sharp - round) * (profile * 2 - 1)
    }
  }

  mutating func finished(_ width: Float, _ goOn: () throws -> Void) throws -> PolyMesh {
    var builder = PolyBuilder(mesh)
    var isUsed = [Bool](repeating: false, count: mesh.pointCount)
    func hasOld(_ parts: [Part]) -> Bool { parts.contains { if case .old = $0 { true } else { false } } }
    for c in mesh.corners.indices where parts[c].map(hasOld) ?? true { isUsed[Int(mesh.corners[c])] = true }
    var old = [Int32](repeating: -1, count: mesh.pointCount)
    for i in mesh.positions.indices where isUsed[i] { old[i] = builder.point(i) }
    var made = [Int32](repeating: 0, count: mesh.pointCount)
    func id(_ p: Int32) -> UInt64 {
      made[Int(p)] += 1
      return PolyID.made(by: operation, from: mesh.pointIDs[Int(p)], Int(made[Int(p)]))
    }
    func way(_ s: Int32) -> SIMD3<Float> { spots[Int(s)].way * width }
    let spotPoint = spots.map { s -> Int32 in
      let p = mesh.corners[s.corner]
      return builder.point(Int(p), at: mesh.positions[Int(p)] + s.way * width, id: id(p))
    }
    var forms = [Float: [SIMD2<Float>]]()
    func form(_ a: Arc) -> [SIMD2<Float>] {
      if let known = forms[a.bend] { return known }
      let new = curve(a.bend)
      forms[a.bend] = new
      return new
    }
    var rows = [[Int32]]()
    for a in arcs {
      if a.other >= 0 { rows.append(rows[Int(a.other)].reversed()); continue }
      let along = simd_normalize(at(Int(topology.next[a.corner])) - at(a.corner)) * (a.lift * width), v = at(a.corner) + along, form = form(a)
      rows.append([spotPoint[Int(a.before)]] + (1..<max(segments, 1)).map { j in
        builder.point(Int(a.point), at: v + (way(a.before) - along) * form[j].x + (way(a.after) - along) * form[j].y, id: id(a.point))
      } + [spotPoint[Int(a.after)]])
    }
    try goOn()

    // The strips' corners have the values that their face would have there, straight below.
    func add(_ point: Int32, _ arc: Arc, isBefore: Bool, _ much: Float) {
      let spot = spots[Int(isBefore ? arc.before : arc.after)], c = spot.corner, n = Int(topology.next[c]), b = Int(before[c])
      let lift = arc.lift * width * (1 - much) / max(simd_distance(at(isBefore ? b : n), at(c)), 1e-20)
      let share = spot.share * (width * much) + (isBefore ? SIMD2(0, lift) : SIMD2(lift, 0))
      builder.corner(point, in: [c, n, b], share: [1 - share.x - share.y, share.x, share.y])
    }
    // The old faces, smaller.
    for f in 0..<mesh.faceCount {
      let range = mesh.face(f)
      for c in range {
        let edge = isOn[out(c)] ? -1 : topology.edgeOf[c]
        guard let parts = parts[c] else { builder.corner(old[Int(mesh.corners[c])], c, edge: edge); continue }
        // Against the clock the edge that leads in comes first.
        for (k, part) in parts.enumerated() {
          let on = k == parts.count - 1 ? edge : -1
          switch part {
          case .old: builder.corner(old[Int(mesh.corners[c])], c, edge: on)
          case .spot(let s): value(of: s, in: c, &builder, spotPoint[Int(s)], width, edge: on)
          case .arc(let a):
            // In this face it lies between the edges that lead in and out.
            let row = rows[Int(a)], arc = arcs[Int(a)], form = form(arc), n = Int(topology.next[c]), b = Int(before[c])
            let next = simd_length(way(arc.after)) / max(simd_distance(at(n), at(c)), 1e-20)
            let last = simd_length(way(arc.before)) / max(simd_distance(at(b), at(c)), 1e-20)
            for j in row.indices {
              let share = SIMD2(form[j].y * next, form[j].x * last)
              builder.corner(row[j], in: [c, n, b], share: [1 - share.x - share.y, share.x, share.y], edge: j == segments ? on : -1)
            }
          }
        }
      }
      builder.endFace(f)
    }
    try goOn()

    // The strips along the edges.
    for e in topology.edges.indices where isOn[e] {
      let c = Int(topology.cornerOf[e]), t = Int(topology.twin[c]), one = arcs[Int(arcOf[c])], two = arcs[Int(arcOf[t])]
      let near = rows[Int(arcOf[c])], far = Array(rows[Int(arcOf[t])].reversed()), a = form(one), b = Array(form(two).reversed())
      let parent = PolyID.edge(mesh.pointIDs[Int(topology.edges[e].x)], mesh.pointIDs[Int(topology.edges[e].y)])
      for j in 0..<segments {
        // Each half has the picture of the face on its side.
        let isBefore = 2 * j + 1 < segments, face = Int(topology.faceOf[isBefore ? t : c])
        func corner(_ point: Int32, _ arc: Arc, _ form: SIMD2<Float>, _ isNear: Bool) {
          add(point, arc, isBefore: isBefore == isNear, isBefore == isNear ? form.x : form.y)
        }
        corner(near[j], one, a[j], true)
        corner(far[j], two, b[j], false)
        corner(far[j + 1], two, b[j + 1], false)
        corner(near[j + 1], one, a[j + 1], true)
        builder.endFace(face, id: PolyID.made(by: operation, from: parent, j))
      }
    }
    for patch in patches { fill(patch, rows, spotPoint, old, width, &builder, id) }
    return builder.finished(sharpening: true)
  }

  /// A spot as a corner of the old face at `c`: with that face's values, also when it was found in the one beside it.
  private func value(of s: Int32, in c: Int, _ builder: inout PolyBuilder, _ point: Int32, _ width: Float, edge: Int32) {
    let spot = spots[Int(s)], n = Int(topology.next[c]), b = Int(before[c])
    if spot.corner == c {
      builder.corner(point, in: [c, n, b], share: [1 - (spot.share.x + spot.share.y) * width, spot.share.x * width, spot.share.y * width], edge: edge)
      return
    }
    let way = spot.way * width, toNext = at(n) - at(c), toLast = at(b) - at(c)
    let xx = length_squared(toNext), yy = length_squared(toLast), xy = dot(toNext, toLast), size = xx * yy - xy * xy
    var share = SIMD2<Float>.zero
    if size > 1e-6 * xx * yy {
      let x = dot(way, toNext), y = dot(way, toLast)
      share = [(x * yy - y * xy) / size, (y * xx - x * xy) / size]
    } else {
      let isNext = dot(way, toNext) * sqrt(yy) > dot(way, toLast) * sqrt(xx), part = simd_length(way) / max(sqrt(isNext ? xx : yy), 1e-20)
      share = isNext ? [part, 0] : [0, part]
    }
    builder.corner(point, in: [c, n, b], share: [1 - share.x - share.y, share.x, share.y], edge: edge)
  }

  private func fill(_ patch: Patch, _ rows: [[Int32]], _ spotPoint: [Int32], _ old: [Int32], _ width: Float, _ builder: inout PolyBuilder,
                    _ id: (Int32) -> UInt64) {
    let v = mesh.positions[Int(patch.point)], k = patch.arcs.count, n = segments
    let parent = mesh.pointIDs[Int(patch.point)] ^ 0xB5
    var count = 0
    func end(_ corner: Int) {
      builder.endFace(Int(topology.faceOf[corner]), id: PolyID.made(by: operation, from: parent, count))
      count += 1
    }
    let isSimple = k >= 3 && patch.between.allSatisfy { $0.count == 1 }
    guard isSimple, n > 1 else {
      // One face, or a fan when there is an arc in it and more than one edge.
      var ring = [(Int32, Int)]()
      for (i, a) in patch.arcs.enumerated() {
        let corner = arcs[Int(a)].corner
        ring += rows[Int(a)].map { ($0, corner) }
        for (m, part) in patch.between[i].enumerated() {
          switch part {
          case .old: ring.append((old[Int(patch.point)], corner))
          // The first and the last are the ends of the arcs.
          case .spot(let s): if m > 0, m < patch.between[i].count - 1 { ring.append((spotPoint[Int(s)], corner)) }
          case .arc: break
          }
        }
        if patch.between[i].count == 1 { ring.removeLast() }
      }
      if n == 1 || k == 1 {
        for (point, corner) in ring { builder.corner(point, corner) }
        end(ring[0].1)
        return
      }
      var middle = SIMD3<Float>.zero
      for a in patch.arcs { middle += builder.positions[Int(rows[Int(a)][n / 2])] / Float(k) }
      let center = builder.point(Int(patch.point), at: middle, id: id(patch.point))
      for i in ring.indices {
        let (point, corner) = ring[i]
        builder.corner(center, corner)
        builder.corner(point, corner)
        builder.corner(ring[(i + 1) % ring.count].0, corner)
        end(corner)
      }
      return
    }

    // Around each corner of the patch a square of faces, half as many as an arc has; with an odd number a middle remains.
    let half = n / 2, isOdd = n % 2 == 1
    let ways = patch.arcs.map { spots[Int(arcs[Int($0)].after)].way * width }
    /// Point (a, b) of corner i, which lies after arc i: a along arc i + 1, b back along arc i.
    var grid = [[Int32]](repeating: [], count: k)
    func key(_ a: Int, _ b: Int) -> Int { a * (half + 1) + b }
    let sum = ways.reduce(.zero, +), size = ways.reduce(0) { $0 + simd_length($1) }
    let axis = simd_length(sum) > size * 1e-3 ? simd_normalize(sum) : .zero
    var middle: Int32 = -1
    /// Where it lies on the piece of a ball in a right corner, as parts of the three ways.
    func ball(_ x: Float, _ y: Float) -> SIMD3<Float> {
      let d = SIMD3<Float>(1, tan(x), tan(y))
      let most = max(d.x, max(d.y, d.z))
      let cube = d / most, low = d.min()
      let one = simd_length(d)
      let round = isRound ? d / one : d / sqrt(max(one * one - low * low, 1e-20))
      func parts(_ d: SIMD3<Float>) -> SIMD3<Float> { let x = 1 - d; return x.sum() / 2 - x }
      let r = parts(round), flat = d / d.sum(), sharp = parts(cube)
      return profile <= 0.5 ? flat + (r - flat) * (profile * 2) : r + (sharp - r) * (profile * 2 - 1)
    }
    func row(_ i: Int, _ j: Int) -> SIMD3<Float> { builder.positions[Int(rows[Int(patch.arcs[i])][j])] }
    let step = Float.pi / 2 / Float(n)
    var center = v
    if k == 3 {
      let c = ball(.pi / 4, .pi / 4)
      center = v + ways[0] * c.x + ways[1] * c.y + ways[2] * c.z
    } else {
      // As high over the middles of the arcs as they are over their ends, about.
      var mid = SIMD3<Float>.zero, low = SIMD3<Float>.zero
      for i in 0..<k {
        mid += (row(i, half) + row(i, n - half)) / 2 / Float(k)
        low += (v + ways[i]) / Float(k)
      }
      center = mid + (mid - low) * 0.77
    }
    func place(_ i: Int, _ a: Int, _ b: Int) -> SIMD3<Float> {
      let next = (i + 1) % k, last = (i + k - 1) % k
      if k == 3 {
        let x = Float(a) * step, y = Float(b) * step
        func on(_ p: SIMD3<Float>) -> SIMD3<Float> { v + ways[i] * p.x + ways[next] * p.y + ways[last] * p.z }
        // Where the arcs are others than in a right corner, the faces beside them follow.
        let s = x / (.pi / 4), t = y / (.pi / 4)
        func ease(_ t: Float) -> Float { let u = 1 - min(1, t); return u * u * (3 - 2 * u) }
        return on(ball(x, y)) + (row(next, a) - on(ball(x, 0))) * ease(t) + (row(i, n - b) - on(ball(0, y))) * ease(s)
      }
      // Between the halves of the two arcs and curves that go up from their middles to the centre.
      let whole = Float(n) / 2, s = Float(a) / whole, t = Float(b) / whole
      func mid(_ i: Int) -> SIMD3<Float> { (row(i, half) + row(i, n - half)) / 2 }
      func up(_ i: Int, _ t: Float) -> SIMD3<Float> {
        let from = mid(i), way = center - from
        let c = arcs[Int(patch.arcs[i])].corner, inward = -simd_normalize(at(Int(topology.next[c])) - v) * simd_length(way)
        let flat = way - axis * dot(way, axis), t2 = t * t, t3 = t2 * t
        return from * (2 * t3 - 3 * t2 + 1) + inward * (t3 - 2 * t2 + t) + center * (3 * t2 - 2 * t3) + flat * (t3 - t2)
      }
      let p = v + ways[i], q = mid(next), r = mid(i)
      let along = row(next, a) * (1 - t) + up(i, s) * t, across = row(i, n - b) * (1 - s) + up(next, t) * s
      return along + across - (p * (1 - s) * (1 - t) + q * s * (1 - t) + r * (1 - s) * t + center * s * t)
    }
    for i in 0..<k {
      let next = (i + 1) % k
      grid[i] = Array(repeating: -1, count: (half + 1) * (half + 1))
      for a in 0...half {
        for b in 0...half {
          if b == 0 { grid[i][key(a, 0)] = rows[Int(patch.arcs[next])][a]; continue }
          if a == 0 { grid[i][key(0, b)] = rows[Int(patch.arcs[i])][n - b]; continue }
          if !isOdd, a == half, b == half {
            if middle < 0 { middle = builder.point(Int(patch.point), at: center, id: id(patch.point)) }
            grid[i][key(a, b)] = middle
            continue
          }
          // On the line between two corners the one before has made it.
          if !isOdd, b == half, i > 0 { grid[i][key(a, b)] = grid[i - 1][key(half, a)]; continue }
          if !isOdd, a == half, i == k - 1 { grid[i][key(a, b)] = grid[0][key(b, half)]; continue }
          grid[i][key(a, b)] = builder.point(Int(patch.point), at: place(i, a, b), id: id(patch.point))
        }
      }
    }
    for i in 0..<k {
      let spot = arcs[Int(patch.arcs[i])].after, corner = spots[Int(spot)].corner, next = (i + 1) % k
      func add(_ points: [Int32]) {
        for p in points { builder.corner(p, corner) }
        end(corner)
      }
      for a in 0..<half {
        for b in 0..<half {
          let ring = [grid[i][key(a, b)], grid[i][key(a, b + 1)], grid[i][key(a + 1, b + 1)], grid[i][key(a + 1, b)]].reversed() as [Int32]
          if !isRound, k == 3, a == b {
            // The fold between two edges runs along here.
            add([ring[3], ring[0], ring[1]])
            add([ring[3], ring[1], ring[2]])
          } else { add(ring) }
        }
      }
      if isOdd {
        for b in 0..<half {
          add([grid[i][key(half, b)], grid[next][key(b, half)], grid[next][key(b + 1, half)], grid[i][key(half, b + 1)]])
        }
      }
    }
    if isOdd {
      let corner = spots[Int(arcs[Int(patch.arcs[0])].after)].corner
      for i in 0..<k { builder.corner(grid[i][key(half, half)], corner) }
      end(corner)
    }
  }
}
