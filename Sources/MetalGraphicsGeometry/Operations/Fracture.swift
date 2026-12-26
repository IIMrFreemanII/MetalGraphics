import Dispatch
import simd

extension PolyMesh {
  /// For each face the number of the piece it belongs to, from 0.
  public static let piece = "piece"
  /// The shading of a shape from before it was cut, for each corner, so that cuts do not show in it. Where it is 0, the faces say it.
  static let shading = "corner.shading"
  /// The values that a person sees and can use, in order. How a corner shades is no value of theirs.
  public var namedColumns: [String] { columns.keys.filter { $0 != Self.shading }.sorted() }
  private static let wall = "fracture.wall"

  /// Broken in pieces that fit together again: each closed, and in the same place. Nothing shows from outside.
  func fractured(_ x: OperationInput, marks: [String] = []) throws -> PolyMesh {
    let count = x.int("pieces"), seed = PolyID.spread(UInt64(max(0, x.int("seed"))) &+ 0xF7AC)
    guard columns[Self.piece] == nil else { throw GeometryFault("It is in pieces already.") }
    try checkClosed(isOther: false)
    var whole = self
    whole.columns[Self.shading] = PolyColumn(.corner, .vector, cornerNormals().flatMap { [$0.x, $0.y, $0.z] })
    whole = try whole.united(x.goOn)

    let seeds = try whole.placesInside(count, near: SIMD3<Double>(x.vector("center")), denser: x.double("denser"), seed, x.goOn)
    let box = bounds, low = SIMD3<Double>(box.min), high = SIMD3<Double>(box.max), size = high - low
    // About as wide as a piece is: as much room as each has in the shape, or as much of a thin wall.
    let wide = Self.width(seeds, size), rough = x.double("rough")
    let room = max(size.max() * 0.05, wide * 0.2)
    var cells = FractureCells(seeds, low: low - room, high: high + room, grain: rough > 0 ? wide / 7 : nil)
    if rough > 0 {
      let ways = (0..<3).map { PolyID.spread(seed &+ UInt64($0) &+ 1) }
      cells.bend { p in
        let q = p / wide + 0.37
        return SIMD3((0..<3).map { k in Self.gradientNoise(q * 1.3, ways[k]) + Self.gradientNoise(q * 3.1, ways[k] ^ 0xFF) * 0.45 }) * (wide * 0.14 * rough)
      }
    }
    try x.goOn()

    var parts = try whole.cut(by: cells, x)
    guard !parts.isEmpty else { throw BooleanCut.broken }
    let number = Self.joined(parts, count)
    // A face that lies in several pieces stays itself in the one that has most of it.
    var most = [UInt64: (part: Int, area: Float)]()
    for (k, part) in parts.enumerated() {
      for f in 0..<part.mesh.faceCount {
        let area = simd_length(part.mesh.areaVector(f)), id = part.mesh.faceIDs[f]
        if area > most[id]?.area ?? -1 { most[id] = (k, area) }
      }
    }
    for k in parts.indices {
      for f in 0..<parts[k].mesh.faceCount where most[parts[k].mesh.faceIDs[f]]!.part != k {
        parts[k].mesh.faceIDs[f] = PolyID.made(by: x.operation, from: parts[k].mesh.faceIDs[f], k + 1)
      }
    }
    var out = Self.beside(parts.map(\.mesh))
    let walls = out.columns.removeValue(forKey: Self.wall)!.values
    out.columns[Self.piece] = PolyColumn(.face, .number, parts.indices.flatMap { Array(repeating: Float(number[$0]), count: parts[$0].mesh.faceCount) })
    if marks.contains("inside") { out.groups[x.node.mark("inside")] = PolyPick(.face, walls.map { $0 != 0 }) }
    let made = (number.max() ?? 0) + 1
    if made != count { x.note("\(made) pieces came out.") }
    return out
  }

  /// The pieces that Fracture has made, by their numbers; without any the whole mesh.
  public func pieces() -> [PolyMesh] {
    guard let numbers = columns[Self.piece]?.values, numbers.count == faceCount else { return [self] }
    var faces = [Float: [Int]]()
    for (f, n) in numbers.enumerated() { faces[n, default: []].append(f) }
    let topology = columns.values.contains { $0.domain == .edge } || groups.values.contains { $0.domain == .edge } ? PolyTopology(self) : nil
    return faces.sorted { $0.key < $1.key }.map {
      var piece = only($0.value, topology)
      piece.columns[Self.piece] = nil
      return piece
    }
  }
  /// How many of them there are.
  public var pieceCount: Int { columns[Self.piece].map { Set($0.values).count } ?? 1 }

  // MARK: Where they lie

  /// How wide a piece is, from the way that seeds have to their nearest neighbours.
  private static func width(_ seeds: [SIMD3<Double>], _ size: SIMD3<Double>) -> Double {
    guard seeds.count > 1 else { return size.max() }
    let near = seeds.indices.map { i in seeds.indices.reduce(Double.infinity) { $1 == i ? $0 : min($0, simd_distance(seeds[i], seeds[$1])) } }.sorted()
    return max(near[near.count / 2] * 1.15, size.max() * 1e-4)
  }

  /// Places inside a closed shape, well apart from each other: as many in every part of its volume, or more near a point.
  private func placesInside(_ count: Int, near center: SIMD3<Double>, denser: Double, _ seed: UInt64, _ goOn: () throws -> Void) throws -> [SIMD3<Double>] {
    var state = seed
    func random() -> Double {
      state &+= 0x9E37_79B9_7F4A_7C15
      return Double(PolyID.spread(state) >> 11) / Double(1 << 53)
    }
    let box = bounds, low = SIMD3<Double>(box.min), size = simd_max(SIMD3<Double>(box.max) - low, SIMD3(repeating: 1e-30))
    let unit = 1_000_000 / size
    var triangles = [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)](), boxes = [WholeBox]()
    for f in 0..<faceCount {
      for t in self.triangles(of: f) {
        let p = (0..<3).map { (SIMD3<Double>(positions[Int(corners[t[$0]])]) - low) * unit }
        var box = WholeBox()
        for q in p {
          box.add(SIMD3<Int32>(q.rounded(.down)))
          box.add(SIMD3<Int32>(q.rounded(.up)))
        }
        triangles.append((p[0], p[1], p[2]))
        boxes.append(box)
      }
    }
    let tree = BoxTree(boxes)
    // Lines through it by chance, and a place by chance on what of them lies inside. With `denser` more of them go by the point, and
    // each place counts for as much less as it was likelier to be found.
    let eye = simd_clamp((center - low) / size, .zero, .one)
    func chance(_ axis: Int, _ from: Double = 0, _ to: Double = 1) -> (at: Double, likely: Double) {
      guard denser > 0 else { return (from + (to - from) * random(), 1 / (to - from)) }
      let c = eye[axis], e = 0.02
      // Half of them anywhere, half with 1 / distance: `sum` adds up from the point, below 0 to its left.
      func sum(_ u: Double) -> Double { u < c ? -log((c - u) / e + 1) : log((u - c) / e + 1) }
      let all = sum(to) - sum(from)
      var at = from + (to - from) * random()
      if random() < 0.5 {
        let v = sum(from) + all * random()
        at = min(to, max(from, v < 0 ? c - e * (exp(-v) - 1) : c + e * (exp(v) - 1)))
      }
      return (at, 0.5 / (to - from) + 0.5 / (all * (abs(at - c) + e)))
    }
    var spans = [(from: SIMD3<Double>, to: Double, weight: Double)]()
    for i in 0..<65_536 where i < 4096 || spans.count < 4 * count + 64 {
      if i % 1024 == 0 { try goOn() }
      let (v, w) = (chance(1), chance(2)), y = v.at * 1_000_000, z = w.at * 1_000_000
      var hits = [(x: Double, turn: Int)]()
      var line = WholeBox()
      line.add([0, Int32(y), Int32(z)])
      line.add([1_000_000, Int32(y) + 1, Int32(z) + 1])
      tree.each(meeting: line) { n in
        let (a, b, c) = triangles[n]
        func side(_ p: SIMD3<Double>, _ q: SIMD3<Double>) -> Double { (q.y - p.y) * (z - p.z) - (q.z - p.z) * (y - p.y) }
        let u = side(b, c), v = side(c, a), w = side(a, b)
        guard u > 0 && v > 0 && w > 0 || u < 0 && v < 0 && w < 0 else { return }
        hits.append(((a.x * u + b.x * v + c.x * w) / (u + v + w), u > 0 ? 1 : -1))
      }
      // Through an edge it says nothing sure.
      guard hits.count > 1, hits.reduce(0, { $0 + $1.turn }) == 0 else { continue }
      hits.sort { ($0.x, $0.turn) < ($1.x, $1.turn) }
      var depth = 0
      for k in 0..<hits.count - 1 {
        depth -= hits[k].turn
        guard depth != 0, hits[k + 1].x - hits[k].x > 1e-3 else { continue }
        spans.append((SIMD3(hits[k].x, y, z) / 1_000_000, hits[k + 1].x / 1_000_000, 1 / (v.likely * w.likely)))
      }
    }
    guard !spans.isEmpty else { throw GeometryFault("The shape is too thin to break.") }
    // With all of `denser` a piece is about as wide as it is far from the point.
    let half = simd_length(size) / 2
    var places = [SIMD3<Double>](), scale = [Double](), weights = [Double](), weight = 0.0
    for _ in 0..<max(8000, 16 * count) {
      let span = spans[min(spans.count - 1, Int(random() * Double(spans.count)))], x = chance(0, span.from.x, span.to)
      let place = low + SIMD3(x.at, span.from.y, span.from.z) * size, s = pow(simd_distance(place, center) / half + 0.04, denser)
      places.append(place)
      scale.append(s)
      weight += span.weight / (x.likely * s * s * s)
      weights.append(weight)
    }
    var seeds = [SIMD3<Double>]()
    for k in 0..<count {
      if k % 64 == 0 { try goOn() }
      var best = (far: 0.0, place: SIMD3<Double>.zero)
      for turn in 0..<200 where turn < 5 || best.far == 0 {
        let at = random() * weight
        var from = 0, to = weights.count - 1
        while from < to {
          let middle = (from + to) / 2
          if weights[middle] <= at { from = middle + 1 } else { to = middle }
        }
        let far = seeds.reduce(Double.infinity) { min($0, simd_distance_squared($1, places[from])) } / (scale[from] * scale[from])
        if far > best.far { best = (far, places[from]) }
      }
      guard best.far > 0 else { throw GeometryFault("There is no room for so many pieces.") }
      seeds.append(best.place)
    }
    return seeds
  }

  // MARK: Cutting

  private struct Part {
    let cell: Int
    var mesh: PolyMesh
    let volume: Double
    /// Is the largest of its cell.
    var isMain = false
  }

  /// What of the shape lies in each cell, in as many parts as hang together.
  private func cut(by cells: FractureCells, _ x: OperationInput) throws -> [Part] {
    // The same grid for all, so that the pieces have the very same corners where they meet.
    let room = cells.points.reduce((min: SIMD3<Float>(repeating: .infinity), max: SIMD3<Float>(repeating: -.infinity))) {
      (simd_min($0.min, SIMD3<Float>($1)), simd_max($0.max, SIMD3<Float>($1)))
    }
    var found = [Result<[Part], any Error>?](repeating: nil, count: cells.seeds.count)
    let batch = 32, operation = x.operation
    for start in stride(from: 0, to: found.count, by: batch) {
      try x.goOn()
      found.withUnsafeMutableBufferPointer { found in
        nonisolated(unsafe) let found = found
        DispatchQueue.concurrentPerform(iterations: min(batch, found.count - start)) { k in
          let cell = start + k
          found[cell] = Result {
            var tool = cells.mesh(cell, wall: Self.wall)
            tool.sharpAngle = sharpAngle
            let mesh = try cut(.intersect, tool, PolyID.made(by: operation, from: UInt64(cell)), {}, room: room).mesh
            guard !mesh.isEmpty else { return [] }
            var parts = mesh.solids().map { Part(cell: cell, mesh: $0, volume: $0.volume) }.sorted { $0.volume > $1.volume }
            if !parts.isEmpty { parts[0].isMain = true }
            return parts
          }
        }
      }
    }
    return try found.flatMap { try $0!.get() }
  }

  /// The number of the piece that each part belongs to. What is only a crumb, or one too many, stays on the piece beside it.
  private static func joined(_ parts: [Part], _ count: Int) -> [Int] {
    let mean = parts.reduce(0) { $0 + $1.volume } / Double(max(1, min(count, parts.count)))
    var owner = Array(parts.indices), left = parts.count
    func root(_ i: Int) -> Int {
      var i = i
      while owner[i] != i { i = owner[i] }
      return i
    }
    let extras = parts.indices.filter { !parts[$0].isMain }.sorted { (parts[$0].volume, $0) < (parts[$1].volume, $1) }
    for i in extras where left > count || parts[i].volume < mean * 0.02 {
      // Its largest wall, and the part behind that place.
      let mesh = parts[i].mesh, walls = mesh.columns[wall]!.values
      guard let f = (0..<mesh.faceCount).filter({ walls[$0] > 0 }).max(by: { length_squared(mesh.areaVector($0)) < length_squared(mesh.areaVector($1)) }) else { continue }
      let place = mesh.center(f), behind = Int(walls[f]) - 1
      var best = (far: Float.infinity, part: -1)
      for j in parts.indices where parts[j].cell == behind {
        let other = parts[j].mesh, back = other.columns[wall]!.values
        for g in 0..<other.faceCount where Int(back[g]) - 1 == parts[i].cell {
          let far = simd_distance_squared(other.center(g), place)
          if far < best.far { best = (far, j) }
        }
      }
      guard best.part >= 0, root(best.part) != root(i) else { continue }
      owner[root(i)] = root(best.part)
      left -= 1
    }
    var number = [Int: Int]()
    return parts.indices.map { i in
      let r = root(i)
      if number[r] == nil { number[r] = number.count }
      return number[r]!
    }
  }

  /// Many meshes with the same columns and groups in one, side by side.
  private static func beside(_ parts: [PolyMesh]) -> PolyMesh {
    var out = parts[0]
    out.positions.reserveCapacity(parts.reduce(0) { $0 + $1.pointCount })
    out.corners.reserveCapacity(parts.reduce(0) { $0 + $1.corners.count })
    for part in parts.dropFirst() {
      let first = Int32(out.pointCount), start = Int32(out.corners.count)
      out.positions += part.positions
      out.corners += part.corners.map { $0 + first }
      out.starts += part.starts.dropFirst().map { $0 + start }
      out.pointIDs += part.pointIDs
      out.faceIDs += part.faceIDs
      for (name, column) in part.columns { out.columns[name]!.values += column.values }
      for (name, group) in part.groups { out.groups[name]!.members += group.members }
    }
    return out
  }
}
