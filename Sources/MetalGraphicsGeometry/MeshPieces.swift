import simd

/// What a drawn mesh is made of: the bricks of a wall that is one mesh, the pieces of something broken. A piece is all that hangs together by the sides of its triangles, also where another one lies
/// against it so exactly that both have the same corners there.
public struct MeshPieces: Equatable, Sendable {
  public struct Piece: Equatable, Sendable {
    /// Each place once.
    public var positions: [SIMD3<Float>]
    public var indices: [UInt32]
    /// How much its triangles enclose. About 0 when it is open.
    public var volume: Float
  }
  /// In the order of their first triangles.
  public private(set) var list = [Piece]()
  /// For each vertex of the mesh, and then for each of `doubled`, the number of its piece. One that no triangle uses counts to the first.
  public private(set) var ofVertex: [UInt32]
  /// Vertices that several pieces use, once more for each but the first: so that every piece can move by itself, the mesh needs these behind its own, and then `indices` in place of its own.
  public private(set) var doubled = [UInt32]()
  public private(set) var indices: [UInt32]
  public var count: Int { list.count }

  /// What is that much smaller than most is a crumb: it stays on what it lies against.
  private static let crumb = 0.01

  public init(positions: [SIMD3<Float>], indices: [UInt32]) {
    ofVertex = [UInt32](repeating: 0, count: positions.count)
    self.indices = indices
    let count = indices.count / 3
    guard count > 0 else { return }

    // Vertices at the same place are one corner.
    var seen = [SIMD3<UInt32>: UInt32](minimumCapacity: positions.count), corner = [UInt32](repeating: 0, count: positions.count), places = [SIMD3<Float>]()
    for (i, p) in positions.enumerated() {
      // −0 and 0 are one place.
      let q = p + 0, key = SIMD3(q.x.bitPattern, q.y.bitPattern, q.z.bitPattern)
      if let old = seen[key] { corner[i] = old; continue }
      corner[i] = UInt32(places.count)
      seen[key] = corner[i]
      places.append(p)
    }
    let corners = indices.map { corner[Int($0)] }

    // The sides of all triangles, those along the same line one after another.
    var sides = [Side]()
    sides.reserveCapacity(3 * count)
    for at in 0..<3 * count {
      let a = corners[at], b = corners[at % 3 == 2 ? at - 2 : at + 1]
      if a != b { sides.append(Side(line: UInt64(min(a, b)) << 32 | UInt64(max(a, b)), at: UInt32(at) << 1 | (a < b ? 0 : 1))) }
    }
    sides.sort { ($0.line, $0.at) < ($1.line, $1.at) }

    var links = Links(count)
    Self.join(&links, sides, corners, places)
    var (piece, found) = links.numbers()
    let volumes = Self.volumes(piece, found, corners, places)
    if Self.gather(&links, piece, volumes, sides, corners, places) { (piece, found) = links.numbers() }

    part(piece)
    let (starts, order) = Self.sorted(piece, found)
    let whole = Self.volumes(piece, found, corners, places)
    var number = [UInt32](repeating: 0, count: places.count), last = [Int32](repeating: -1, count: places.count)
    list.reserveCapacity(found)
    for k in 0..<found {
      var one = Piece(positions: [], indices: [], volume: Float(whole[k]))
      one.indices.reserveCapacity(3 * (starts[k + 1] - starts[k]))
      for f in order[starts[k]..<starts[k + 1]] {
        for at in 3 * f..<3 * f + 3 {
          let c = Int(corners[at])
          if last[c] != Int32(k) {
            last[c] = Int32(k)
            number[c] = UInt32(one.positions.count)
            one.positions.append(places[c])
          }
          one.indices.append(number[c])
        }
      }
      list.append(one)
    }
  }

  /// Gives every vertex to the piece of its triangles, and doubles those that belong to several.
  private mutating func part(_ piece: [UInt32]) {
    var isTaken = [Bool](repeating: false, count: ofVertex.count), others = [SIMD2<UInt32>: UInt32]()
    for at in 0..<3 * piece.count {
      let v = indices[at], p = piece[at / 3]
      if !isTaken[Int(v)] { (isTaken[Int(v)], ofVertex[Int(v)]) = (true, p) }
      if ofVertex[Int(v)] == p { continue }
      if let known = others[[v, p]] { indices[at] = known; continue }
      let new = UInt32(ofVertex.count)
      others[[v, p]] = new
      indices[at] = new
      doubled.append(v)
      ofVertex.append(p)
    }
  }

  /// A side of a triangle: the numbers of its ends, the lower one first, then which side of which triangle, and whether it goes from the higher to the lower.
  private struct Side {
    var line: UInt64, at: UInt32
    var face: Int { Int(at >> 1) / 3 }
    var corner: Int { Int(at >> 1) }
    var isBack: Bool { at & 1 != 0 }
  }

  /// The triangles of each piece, one piece after another: piece k has those from `starts[k]` to `starts[k + 1]`.
  private static func sorted(_ piece: [UInt32], _ count: Int) -> (starts: [Int], order: [Int]) {
    var starts = [Int](repeating: 0, count: count + 1)
    for p in piece { starts[Int(p) + 1] += 1 }
    for k in 0..<count { starts[k + 1] += starts[k] }
    var order = [Int](repeating: 0, count: piece.count), next = starts
    for f in piece.indices {
      let p = Int(piece[f])
      order[next[p]] = f
      next[p] += 1
    }
    return (starts, order)
  }

  private static func eachLine(_ sides: [Side], _ body: (ArraySlice<Side>) -> Void) {
    var first = 0
    while first < sides.count {
      var end = first + 1
      while end < sides.count, sides[end].line == sides[first].line { end += 1 }
      body(sides[first..<end])
      first = end
    }
  }

  /// Tells which two patches are the two sides of one wall between neighbours, however rough it is: they have the same outline, the other way round, the same points, and nothing between them.
  private struct Walls {
    private struct Patch {
      /// Of its outline as it runs, of the same the other way round, and of its points.
      var along: UInt64 = 0, back: UInt64 = 0, points: UInt64 = 0
      var area = 0.0, volume = 0.0
    }
    private var patches: [Patch]

    init(_ patch: (of: [UInt32], count: Int), _ sides: [Side], _ corners: [UInt32], _ places: [SIMD3<Float>]) {
      var patches = [Patch](repeating: Patch(), count: patch.count)
      eachLine(sides) { line in
        guard line.count != 2 else { return }
        for side in line {
          let there = PolyID.spread(side.line), back = PolyID.spread(~side.line), k = Int(patch.of[side.face])
          patches[k].along &+= side.isBack ? back : there
          patches[k].back &+= side.isBack ? there : back
        }
      }
      let (starts, order) = sorted(patch.of, patch.count)
      var last = [Int32](repeating: -1, count: places.count)
      for k in 0..<patch.count {
        let own = order[starts[k]..<starts[k + 1]]
        // Seen from one of its points, or the numbers were too large for what is tiny: the first one, which is the same for both sides of a wall.
        var first = UInt32.max
        for f in own {
          for c in corners[3 * f..<3 * f + 3] where last[Int(c)] != Int32(k) {
            last[Int(c)] = Int32(k)
            patches[k].points &+= PolyID.spread(UInt64(c))
            first = min(first, c)
          }
        }
        let o = SIMD3<Double>(places[Int(first)])
        for f in own {
          let a = SIMD3<Double>(places[Int(corners[3 * f])]) - o, b = SIMD3<Double>(places[Int(corners[3 * f + 1])]) - o, c = SIMD3<Double>(places[Int(corners[3 * f + 2])]) - o
          patches[k].area += length(cross(b - a, c - a)) / 2
          patches[k].volume += dot(a, cross(b, c)) / 6
        }
      }
      self.patches = patches
    }

    func isOther(side a: Int, of b: Int) -> Bool {
      let one = patches[a], two = patches[b]
      return one.along == two.back && one.points == two.points && abs(one.volume + two.volume) <= 0.05 * pow(min(one.area, two.area), 1.5)
    }
  }

  /// Joins the triangles that are neighbours on the surface of one thing.
  private static func join(_ links: inout Links, _ sides: [Side], _ corners: [UInt32], _ places: [SIMD3<Float>]) {
    // Behind each side of a triangle the side of the next one, −1 while it is not known.
    var next = [Int32](repeating: -1, count: corners.count), isClear = true
    func pair(_ a: Side, _ b: Side) {
      (next[a.corner], next[b.corner]) = (Int32(b.corner), Int32(a.corner))
      links.join(a.face, b.face)
    }
    // Where only two triangles meet, they belong together. That gives patches: whole things, or parts of their surface up to where another one touches them.
    eachLine(sides) { if $0.count == 2 { pair($0.first!, $0.last!) } else { isClear = false } }
    if isClear { return }
    let patch = links.numbers(), walls = Walls(patch, sides, corners, places)
    func isWall(_ a: Side, _ b: Side) -> Bool { walls.isOther(side: Int(patch.of[a.face]), of: Int(patch.of[b.face])) }
    // Then where all but one of the others are walls of a neighbour.
    var hard = [ArraySlice<Side>]()
    eachLine(sides) { line in
      guard line.count != 2 else { return }
      let back = line.filter(\.isBack)
      var pairs = [(Side, Side)](), taken = Set<UInt32>()
      for one in line where !one.isBack {
        let others = back.filter { !isWall($0, one) }
        if others.count == 1, taken.insert(others[0].at).inserted { pairs.append((one, others[0])) }
      }
      if pairs.count == back.count, 2 * pairs.count == line.count { for (a, b) in pairs { pair(a, b) } } else { hard.append(line) }
    }
    // Then by the angle between them, through what they enclose: none of the things there reaches into another one, so together the angles are at most one turn.
    let doubtful = hard.map { line -> (there: [Side], back: [Side], angles: [[Float]], least: Float) in
      let along = ways(line.first!, next, corners, places).along
      let there = line.filter { !$0.isBack }, back = line.filter(\.isBack), across = back.map { ways($0, next, corners, places).across }
      let angles = there.map { one in
        let way = ways(one, next, corners, places).across, inward = cross(way, line.first!.isBack ? -along : along)
        return back.indices.map { k in
          // The other side of the same wall is no answer, unless nothing else is left.
          if isWall(back[k], one) { return Float(1000) }
          let angle = atan2(dot(across[k], inward), dot(across[k], way))
          // What lies right on it, but faces the other way, is a wall of its neighbour.
          return angle < 1e-3 ? angle + 2 * .pi : angle
        }
      }
      return (there, back, angles, matched(angles, back.count).map { angles[$0.0][$0.1] }.min() ?? 0)
    }
    // Very rough walls fold over each other here and there. What looks like a thin edge may be that, so it comes last: by then the rest has mostly said what belongs together.
    for i in doubtful.indices.sorted(by: { (-doubtful[$0].least, $0) < (-doubtful[$1].least, $1) }) {
      let (there, back, angles, _) = doubtful[i]
      let costs = there.indices.map { i in back.indices.map { k in links.areJoined(there[i].face, back[k].face) ? 0 : 10 + angles[i][k] } }
      for (i, k) in matched(costs, back.count) { links.join(there[i].face, back[k].face) }
    }
  }

  /// Which goes with which, so that all numbers together are the least: few are tried in all ways, of many the smallest ones go first.
  private static func matched(_ costs: [[Float]], _ count: Int) -> [(Int, Int)] {
    guard costs.count == count, count <= 5 else {
      var out = [(Int, Int)](), taken = Set<Int>(), done = Set<Int>()
      let all = costs.indices.flatMap { i in (0..<count).map { (costs[i][$0], i, $0) } }.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
      for (_, i, k) in all where !done.contains(i) && !taken.contains(k) {
        done.insert(i)
        taken.insert(k)
        out.append((i, k))
      }
      return out
    }
    var best = [Int](), least = Float.infinity, order = [Int]()
    func go(_ sum: Float) {
      if sum >= least { return }
      if order.count == count { return (best, least) = (order, sum) }
      for k in 0..<count where !order.contains(k) {
        order.append(k)
        go(sum + costs[order.count - 1][k])
        order.removeLast()
      }
    }
    go(0)
    return best.enumerated().map { ($0.offset, $0.element) }
  }

  /// The way along a side, and the one from it across its triangle. A triangle that is hardly wider than its corners are exact says nothing about that: then the next one on the same surface does.
  private static func ways(_ s: Side, _ next: [Int32], _ corners: [UInt32], _ places: [SIMD3<Float>]) -> (along: SIMD3<Float>, across: SIMD3<Float>) {
    func place(_ f: Int, _ k: Int) -> SIMD3<Float> { places[Int(corners[3 * f + k % 3])] }
    var f = s.corner / 3, k = s.corner % 3
    let a = place(f, k), along = simd_normalize(place(f, k + 1) - a)
    var across = SIMD3<Float>.zero
    for _ in 0..<64 {
      let c = place(f, k + 2), way = c - a
      across = way - along * dot(way, along)
      if simd_length(across) > 1e-5 * simd_max(simd_abs(a), simd_abs(c)).max() { break }
      // It goes on behind the longer one of the other two sides.
      let behind = simd_distance(place(f, k + 1), c) > simd_distance(place(f, k), c) ? 3 * f + (k + 1) % 3 : 3 * f + (k + 2) % 3
      guard next[behind] >= 0 else { break }
      (f, k) = (Int(next[behind]) / 3, Int(next[behind]) % 3)
    }
    return (along, across)
  }

  /// What each encloses.
  private static func volumes(_ piece: [UInt32], _ count: Int, _ corners: [UInt32], _ places: [SIMD3<Float>]) -> [Double] {
    var middle = [SIMD3<Double>?](repeating: nil, count: count), sum = [Double](repeating: 0, count: count)
    for f in piece.indices {
      let k = Int(piece[f]), a = SIMD3<Double>(places[Int(corners[3 * f])]), b = SIMD3<Double>(places[Int(corners[3 * f + 1])]), c = SIMD3<Double>(places[Int(corners[3 * f + 2])])
      let o = middle[k] ?? a
      middle[k] = o
      sum[k] += dot(a - o, cross(b - o, c - o)) / 6
    }
    return sum
  }

  /// Puts crumbs to what they lie against, and hollows to what they are in. Says whether there were any.
  private static func gather(_ links: inout Links, _ piece: [UInt32], _ volumes: [Double], _ sides: [Side], _ corners: [UInt32], _ places: [SIMD3<Float>]) -> Bool {
    let solid = volumes.filter { $0 > 0 }.sorted()
    guard !solid.isEmpty, volumes.count > 1 else { return false }
    let least = solid[solid.count / 2] * crumb, hollow = volumes.indices.filter { volumes[$0] < 0 }, small = volumes.map { $0 >= 0 && $0 < least }
    guard !hollow.isEmpty || small.contains(true) else { return false }
    var first = [Int](repeating: -1, count: volumes.count), any = false
    for f in piece.indices.reversed() { first[Int(piece[f])] = f }
    if small.contains(true) {
      // With whom each shares how much of its sides.
      var shared = [SIMD2<UInt32>: Float]()
      eachLine(sides) { line in
        let around = Set(line.map { piece[$0.face] })
        guard around.count > 1 else { return }
        let long = simd_distance(places[Int(line.first!.line >> 32)], places[Int(line.first!.line & 0xffff_ffff)])
        for a in around where small[Int(a)] { for b in around where a != b { shared[[a, b], default: 0] += long } }
      }
      for a in small.indices where small[a] {
        let near = shared.filter { $0.key.x == UInt32(a) }.max { ($0.value, volumes[Int($0.key.y)], $1.key.y) < ($1.value, volumes[Int($1.key.y)], $0.key.y) }
        if let near {
          links.join(first[a], first[Int(near.key.y)])
          any = true
        }
      }
    }
    if !hollow.isEmpty {
      var low = [SIMD3<Float>](repeating: .init(repeating: .infinity), count: volumes.count), high = low.map { -$0 }
      for f in piece.indices {
        for c in 3 * f..<3 * f + 3 {
          let k = Int(piece[f]), p = places[Int(corners[c])]
          low[k] = simd_min(low[k], p)
          high[k] = simd_max(high[k], p)
        }
      }
      for a in hollow {
        let around = volumes.indices.filter { volumes[$0] > -volumes[a] && all(low[$0] .<= low[a]) && all(high[$0] .>= high[a]) }.min { (volumes[$0], $0) < (volumes[$1], $1) }
        if let around {
          links.join(first[a], first[around])
          any = true
        }
      }
    }
    return any
  }

  /// Which triangles hang together.
  private struct Links {
    private var owner: [UInt32]
    init(_ count: Int) { owner = (0..<UInt32(count)).map { $0 } }
    private mutating func root(_ i: Int) -> UInt32 {
      var i = UInt32(i)
      while owner[Int(i)] != i {
        owner[Int(i)] = owner[Int(owner[Int(i)])]
        i = owner[Int(i)]
      }
      return i
    }
    mutating func areJoined(_ a: Int, _ b: Int) -> Bool { root(a) == root(b) }
    mutating func join(_ a: Int, _ b: Int) {
      let x = root(a), y = root(b)
      if x < y { owner[Int(y)] = x } else { owner[Int(x)] = y }
    }
    /// For each triangle the number of its piece, by the order in which they come, and how many there are.
    mutating func numbers() -> (of: [UInt32], count: Int) {
      var number = [UInt32](repeating: .max, count: owner.count), of = number, count: UInt32 = 0
      for i in owner.indices {
        let r = Int(root(i))
        if number[r] == .max {
          number[r] = count
          count += 1
        }
        of[i] = number[r]
      }
      return (of, Int(count))
    }
  }
}

extension MeshPieces.Piece {
  /// The box that this is, when it is one: its middle, its turn and half its sides.
  public var box: (middle: SIMD3<Float>, turn: simd_quatf, half: SIMD3<Float>)? {
    guard volume > 0, indices.count >= 36 else { return nil }
    let corner = (0..<3).map { positions[Int(indices[$0])] }, normal = cross(corner[1] - corner[0], corner[2] - corner[0])
    guard length_squared(normal) > 0 else { return nil }
    let up = normalize(normal)
    // One side of the first triangle goes along a side of the box, whichever way its face is cut.
    for k in 0..<3 {
      let side = corner[(k + 1) % 3] - corner[k]
      guard length_squared(side) > 0 else { continue }
      let along = normalize(side), axes = simd_float3x3(along, cross(up, along), up), back = axes.transpose
      var low = SIMD3<Float>(repeating: .infinity), high = -low
      for p in positions {
        let q = back * p
        low = simd_min(low, q)
        high = simd_max(high, q)
      }
      let size = high - low
      guard abs(size.x * size.y * size.z - volume) <= 1e-3 * volume else { continue }
      // Thinner in one place and thicker in another would fit too, but not with every corner on a side.
      let room = 1e-3 * size.max()
      guard positions.allSatisfy({ let q = back * $0; return simd_min(simd_abs(q - low), simd_abs(high - q)).min() <= room }) else { continue }
      // Already straight: no turn at all, and not a small one by rounding.
      let isStraight = abs(up).max() == 1 && abs(along).max() == 1
      guard isStraight else { return (axes * ((low + high) / 2), simd_quatf(axes), size / 2) }
      let a = positions.reduce(SIMD3(repeating: .infinity), simd_min), b = positions.reduce(SIMD3(repeating: -.infinity), simd_max)
      return ((a + b) / 2, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), (b - a) / 2)
    }
    return nil
  }
}

/// Takes the pieces of a mesh to where the solid bodies are that stand for them.
public struct PieceWays: Sendable {
  /// Of each body: its middle as the mesh has it, and what undoes the turn that it had there.
  private var middles = [SIMD3<Float>](), undo = [SIMD4<Float>]()
  public var count: Int { middles.count }
  public init() {}

  /// The next piece: `turn` is how its body is turned in the object, after `scale`.
  public mutating func add(middle: SIMD3<Float>, turn: simd_quatf) {
    middles.append(middle)
    undo.append(turn.inverse.vector)
  }

  /// For each piece the matrix that takes its points from where the mesh has them to where they are now, still in the object's own space. Its body has its middle at the first three numbers of
  /// `at` and is turned by the quaternion `turns`, both in the world. The object stands at `place` with `turn` and `scale`, which is as large along each axis: it may be a mirror, but no stretch.
  /// The last number of each matrix is 0 and not 1: joints have there how much they swell their points.
  public func joints(_ at: [SIMD4<Float>], _ turns: [SIMD4<Float>], from place: SIMD3<Float>, _ turn: simd_quatf, _ scale: SIMD3<Float>) -> [simd_float4x4] {
    precondition(at.count == count && turns.count == count)
    let back = turn.inverse.vector
    var made = [simd_float4x4]()
    made.reserveCapacity(count)
    for i in middles.indices {
      let q = CopyPlaces.product(CopyPlaces.product(back, turns[i]), undo[i]), m = at[i]
      // Between a stretch and what undoes it a turn stays a turn.
      let x = CopyPlaces.spun(q, [scale.x, 0, 0]) / scale, y = CopyPlaces.spun(q, [0, scale.y, 0]) / scale, z = CopyPlaces.spun(q, [0, 0, scale.z]) / scale
      let c = middles[i], to = CopyPlaces.spun(back, SIMD3(m.x, m.y, m.z) - place) / scale
      made.append(simd_float4x4(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(to - (x * c.x + y * c.y + z * c.z), 0)))
    }
    return made
  }
  /// Whether no number of the matrices differs by more than `most`.
  public static func areNear(_ a: [simd_float4x4], _ b: [simd_float4x4], _ most: Float) -> Bool {
    guard a.count == b.count else { return false }
    for i in a.indices { for k in 0..<4 where simd_abs(a[i][k] - b[i][k]).max() > most { return false } }
    return true
  }
  /// Every point goes straight from where one set of matrices has it to where another has it.
  public static func between(_ a: [simd_float4x4], _ b: [simd_float4x4], _ part: Float) -> [simd_float4x4] {
    precondition(a.count == b.count)
    var made = a
    for i in made.indices { for k in 0..<4 { made[i][k] += (b[i][k] - made[i][k]) * part } }
    return made
  }
}
