import Foundation
import MetalGraphicsSimulation
import os
import simd

/// A thing as other bodies meet it when nothing simpler stands in for it: with its holes and hollows. It is made once from triangles, and never changes, so all bodies of the same form share it.
///
/// What stands or moves by itself is met by its triangles, which may be open like a sheet: those are met from both sides. What is loose is met by how far places are from its surface, and that
/// has to be closed, or there would be no telling what is inside.
public final class ExactShape: Hashable, Sendable {
  /// Whether a body with this shape can have a mass.
  public let isLoose: Bool
  /// Where the middle of a body with this shape is among the points that it was made from, and how its axes lie there: the middle of its mass, and those axes around which it turns without
  /// pulling to a side. What stands has the middle of its box, and its own axes. `body` and `thing` go from one to the other.
  public let center: SIMD3<Float>, turn: simd_quatf
  /// Triangles that count, or places on the surface that are looked at.
  public let detail: Int
  /// The side of a cell of the grid of what is loose, in metres. Parts thinner than two of them can slip through each other.
  public let cell: Float
  /// About how far the places on its surface lie from each other that are looked at. 0 for what stands.
  let apart: Float
  /// Half of the box around it in the axes of the body.
  public let half: SIMD3<Float>
  /// The farthest that it reaches from its middle.
  let reach: Float
  /// What it has against being turned around the axes of the body, for each kilogram.
  let inertia: R3
  /// As the shaders have it (Shaders/Exact.h).
  let rows: [R4]
  private let mark: Int
  /// What it was made from.
  private let positions: [SIMD3<Float>], indices: [UInt32]
  /// Its triangles as a body with this shape has them, for whoever else meets it.
  public var triangles: (corners: [SIMD3<Float>], indices: [UInt32]) { (positions.map { turn.inverse.act($0 - center) }, indices) }
  /// Its triangles as the shaders of cloth have them, in the axes of the body. Cloth meets loose things by these too: it is so thin that distances in a grid, which are blurred at edges, are too
  /// coarse for it. They are made when they are first asked for.
  func surface() throws -> [R4] {
    try outside.withLock { made in
      if let made { return made }
      guard indices.count / 3 <= Self.mostTriangles else { throw SimulationError("Something that touches cloth can have \(Self.mostTriangles) triangles at most.") }
      let own = try ExactTriangles(Welded(triangles.corners, indices), about: .zero, forCloth: true).rows
      made = own
      return own
    }
  }
  private let outside = OSAllocatedUnfairLock(initialState: [R4]?.none)

  /// The most triangles that something that stands may have.
  public static let mostTriangles = 1_000_000
  /// The most places in the grid of something loose.
  private static let mostPlaces = 1 << 20

  /// What stands or moves by itself. `positions` in metres, three of `indices` for each triangle, which are seen from where they go round against the clock.
  public init(standing positions: [SIMD3<Float>], _ indices: [UInt32]) throws {
    guard indices.count >= 3, indices.count % 3 == 0, indices.allSatisfy({ $0 < positions.count }), positions.allSatisfy({ length($0) < 10_000 }) else {
      throw SimulationError("That is nothing that others could lie on.")
    }
    guard indices.count / 3 <= Self.mostTriangles else { throw SimulationError("That has more than \(Self.mostTriangles) triangles.") }
    let mesh = try ExactTriangles(Welded(positions, indices))
    (isLoose, center, turn, cell, apart) = (false, mesh.center, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), 0, 0)
    (detail, half, reach, inertia, rows) = (mesh.count, mesh.half, mesh.reach, .one, mesh.rows)
    (mark, self.positions, self.indices) = (Self.mark(rows), positions, indices)
  }

  /// What is loose: its surface has to be closed. `cell` is how fine its grid is in metres; without one its longest side has 80 cells. Thinner parts than two of them can slip through each other.
  public init(loose positions: [SIMD3<Float>], _ indices: [UInt32], cell: Float? = nil) throws {
    var low = R3(repeating: .infinity), high = -low
    for i in indices where Int(i) < positions.count { (low, high) = (simd_min(low, positions[Int(i)]), simd_max(high, positions[Int(i)])) }
    guard all(low .<= high), length(low) < 10_000, length(high) < 10_000 else { throw SimulationError("That is no solid thing.") }
    let field = try SolidField(positions: positions, indices: indices, cell: cell ?? (high - low).max() / 80, most: Self.mostPlaces)
    let mass = Self.weigh(field), places = try ExactPlaces(Welded(positions, indices), field)
    (isLoose, center, turn, inertia, self.cell, apart) = (true, mass.center, mass.turn, mass.inertia, field.cell, places.apart)
    let into = mass.turn.inverse
    var half = R3.zero, reach: Float = 0
    for i in indices {
      let p = positions[Int(i)] - mass.center
      (half, reach) = (simd_max(half, simd_abs(into.act(p))), max(reach, length(p)))
    }
    (self.half, self.reach, detail) = (half, reach, places.points.count)
    rows = Self.rows(field.moved(by: -mass.center), places, -mass.center, mass.turn)
    (mark, self.positions, self.indices) = (Self.mark(rows), positions, indices)
  }

  /// Where the body is when the points that it was made from have their origin at `position` and are turned by `rotation`.
  public func body(_ position: SIMD3<Float>, _ rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) -> (position: SIMD3<Float>, rotation: simd_quatf) {
    (position + rotation.act(center), rotation * turn)
  }
  /// Where that origin is, and how the points are turned, when the body is at `position`, turned by `rotation`.
  public func thing(_ position: SIMD3<Float>, _ rotation: simd_quatf) -> (position: SIMD3<Float>, rotation: simd_quatf) {
    let own = rotation * turn.inverse
    return (position - own.act(center), own)
  }

  public static func == (a: ExactShape, b: ExactShape) -> Bool {
    // By their bits: much in the rows is no number, and such a one is not even equal to itself.
    a === b || a.mark == b.mark && a.center == b.center && a.rows.count == b.rows.count
      && a.rows.withUnsafeBytes { one in b.rows.withUnsafeBytes { memcmp(one.baseAddress!, $0.baseAddress!, one.count) == 0 } }
  }
  public func hash(into hasher: inout Hasher) { hasher.combine(mark) }

  private static func mark(_ rows: [R4]) -> Int {
    var hash = Hasher()
    rows.withUnsafeBytes { hash.combine(bytes: $0) }
    return hash.finalize()
  }

  /// The middle of its mass, the axes in which it turns evenly, and what it has against that for each kilogram. A cell at the surface counts by how much of it is inside.
  private static func weigh(_ field: SolidField) -> (center: R3, turn: simd_quatf, inertia: R3) {
    typealias D3 = SIMD3<Double>
    var sum = 0.0, first = D3.zero, square = D3.zero, skew = D3.zero
    let from = D3(field.origin), cell = Double(field.cell)
    for z in 0..<field.count.z { for y in 0..<field.count.y { for x in 0..<field.count.x {
      let far = field.distances[field.index(x, y, z)] / field.cell
      guard far < 0.5 else { continue }
      let part = Double(min(1, 0.5 - far)), p = from + cell * D3(Double(x), Double(y), Double(z))
      sum += part
      first += part * p
      square += part * (p * p + cell * cell / 12)
      skew += part * D3(p.x * p.y, p.y * p.z, p.z * p.x)
    } } }
    let center = first / sum, s = square / sum - center * center
    let k = skew / sum - D3(center.x * center.y, center.y * center.z, center.z * center.x)
    let tensor = simd_double3x3(D3(s.y + s.z, -k.x, -k.z), D3(-k.x, s.z + s.x, -k.y), D3(-k.z, -k.y, s.x + s.y))
    let (sizes, axes) = RigidInput.principal(tensor), q = simd_quatd(axes).normalized
    return (R3(center), simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real)).normalized, R3(simd_max(sizes, D3(repeating: 1e-14))))
  }

  /// For what is loose: how many places on the surface, how many bunches of 32 of them and how many lists of ways there are, and how far these places lie from each other; how the points lie
  /// in the axes of the body; where the grid begins and its cell; how many places it has and how much one of its steps is; the bunches, each with its middle and how far it reaches; the
  /// places, each with the way that the surface looks there, or 65,536 times the number of its list; the lists, four ways in a row; the grid, eight distances of 16 bits in a row; and a bit for
  /// each of its cells that has a sharp edge in it or beside it.
  private static func rows(_ field: SolidField, _ places: ExactPlaces, _ way: R3, _ turn: simd_quatf) -> [R4] {
    var rows = [R4(bits: U4(UInt32(places.points.count), UInt32(places.bunches.count), UInt32(places.lists.count), places.apart.bitPattern)), turn.vector, R4(field.origin, field.cell)]
    let most = field.distances.reduce(Float(1e-9)) { max($0, abs($1)) }, step = most / 32767
    rows.append(R4(bits: U4(UInt32(field.count.x), UInt32(field.count.y), UInt32(field.count.z), step.bitPattern)))
    rows += places.bunches.map { $0 + R4(way, 0) }
    rows += places.points.map { R4($0.place + way, Float(bitPattern: $0.look)) }
    rows += places.lists
    let all = field.distances
    rows.reserveCapacity(rows.count + all.count / 8 + 1)
    for k in stride(from: 0, to: all.count, by: 8) {
      var four = U4.zero
      for i in 0..<min(8, all.count - k) {
        let value = UInt32(UInt16(bitPattern: Int16((all[k + i] / step).rounded())))
        four[i >> 1] |= i & 1 == 0 ? value : value << 16
      }
      rows.append(R4(bits: four))
    }
    return rows + stride(from: 0, to: places.creased.count, by: 4).map { k in R4(bits: U4(places.creased[k], places.creased[k + 1], places.creased[k + 2], places.creased[k + 3])) }
  }
}

extension SIMD4 where Scalar == Float {
  /// Numbers of 32 bits that travel among others.
  init(bits: SIMD4<UInt32>) { self.init(Float(bitPattern: bits.x), Float(bitPattern: bits.y), Float(bitPattern: bits.z), Float(bitPattern: bits.w)) }
}

/// A way in 32 bits, never 0: on the eight sides of an octahedron, laid flat.
func packed(_ n: R3) -> UInt32 {
  let s = abs(n.x) + abs(n.y) + abs(n.z)
  var x = n.x / s, y = n.y / s
  if n.z < 0 { (x, y) = ((1 - abs(y)) * (x < 0 ? -1 : 1), (1 - abs(x)) * (y < 0 ? -1 : 1)) }
  func bits(_ a: Float) -> UInt32 { UInt32((a * 0.5 + 0.5) * 65534 + 0.5) + 1 }
  return bits(x) | bits(y) << 16
}

/// Triangles whose corners at the same place are one, whatever else tells them apart. One without an area is left out: it touches nothing that its neighbours do not.
struct Welded {
  private(set) var places = [R3](), triangles = [SIMD3<Int32>](), looks = [R3](), areas = [Float]()
  /// Corners at a place `v` are `corners[first[v]..<first[v + 1]]`: each is three times its triangle and which of its three.
  private(set) var first = [Int](), corners = [Int32]()

  init(_ positions: [R3], _ indices: [UInt32]) {
    var numbers = [R3: Int32](minimumCapacity: positions.count)
    let welded = positions.map { (p: R3) -> Int32 in
      // −0 is 0.
      let p = p + 0
      if let known = numbers[p] { return known }
      numbers[p] = Int32(places.count)
      places.append(p)
      return Int32(places.count - 1)
    }
    triangles.reserveCapacity(indices.count / 3)
    var volume = 0.0
    for t in stride(from: 0, to: indices.count, by: 3) {
      let v = SIMD3(welded[Int(indices[t])], welded[Int(indices[t + 1])], welded[Int(indices[t + 2])])
      let a = SIMD3<Double>(places[Int(v.x)]), b = SIMD3<Double>(places[Int(v.y)]), c = SIMD3<Double>(places[Int(v.z)]), n = simd_cross(b - a, c - a), size = length(n)
      guard size > 1e-14 else { continue }
      triangles.append(v)
      looks.append(R3(n / size))
      areas.append(Float(0.5 * size))
      volume += simd_dot(a, simd_cross(b, c))
    }
    // What is closed and looks inward everywhere is turned round. That its volume is below 0 says nothing when it is open.
    index()
    if volume < 0, isClosed {
      for t in triangles.indices { (triangles[t], looks[t]) = ([triangles[t].x, triangles[t].z, triangles[t].y], -looks[t]) }
      index()
    }
  }
  private mutating func index() {
    first = Array(repeating: 0, count: places.count + 1)
    for v in triangles { for k in 0..<3 { first[Int(v[k]) + 1] += 1 } }
    for v in places.indices { first[v + 1] += first[v] }
    var next = first
    corners = Array(repeating: 0, count: 3 * triangles.count)
    for (t, v) in triangles.enumerated() { for k in 0..<3 { corners[next[Int(v[k])]] = Int32(3 * t + k); next[Int(v[k])] += 1 } }
  }
  /// Whether each edge has another triangle that goes along it the other way.
  var isClosed: Bool { triangles.indices.allSatisfy { t in (0..<3).allSatisfy { k in other(t, k) { $0 == $1.next } != nil } } }

  /// The triangle beyond the edge from a corner to the next, by which of its corners is at the end of that edge.
  private func other(_ t: Int, _ k: Int, _ goes: (Int32, (next: Int32, last: Int32)) -> Bool) -> Int? {
    let from = triangles[t][k], end = Int(triangles[t][(k + 1) % 3])
    for i in first[end]..<first[end + 1] {
      let o = Int(corners[i]) / 3, j = Int(corners[i]) % 3
      if o != t, goes(from, (triangles[o][(j + 1) % 3], triangles[o][(j + 2) % 3])) { return o }
    }
    return nil
  }
  /// The way the surface looks beyond the edge from a corner to the next, and whether it goes on the right way round there. Of several that is the one that comes first when one turns from the
  /// triangle through the open around the edge.
  func across(_ t: Int, _ k: Int) -> (look: R3, isEven: Bool)? {
    let from = triangles[t][k], end = triangles[t][(k + 1) % 3], n = looks[t]
    let e = normalize(places[Int(end)] - places[Int(from)]), out = cross(e, n)
    var best: (angle: Float, look: R3)?, turned: R3?
    for i in first[Int(end)]..<first[Int(end) + 1] {
      let o = Int(corners[i]) / 3, j = Int(corners[i]) % 3
      guard o != t else { continue }
      if triangles[o][(j + 1) % 3] == from {
        // How far it rises beyond the edge: 0 when it goes on flat, more in a hollow, and −π for the back of a sheet that has one of its own.
        let into = cross(looks[o], -e), angle = atan2(dot(into, n), dot(into, out)), turn = angle > .pi - 1e-4 ? -.pi : angle
        if best.map({ turn > $0.angle }) ?? true { best = (turn, looks[o]) }
      } else if triangles[o][(j + 2) % 3] == from { turned = -looks[o] }
    }
    return best.map { ($0.look, true) } ?? turned.map { ($0, false) }
  }
  /// The way out beside the edge from a corner to the next.
  func beside(_ t: Int, _ k: Int) -> R3 { normalize(cross(places[Int(triangles[t][(k + 1) % 3])] - places[Int(triangles[t][k])], looks[t])) }
  /// Whether an edge at a place has no neighbour.
  func isOpen(at v: Int) -> Bool {
    (first[v]..<first[v + 1]).contains { i in let t = Int(corners[i]) / 3, k = Int(corners[i]) % 3; return across(t, k) == nil || across(t, (k + 2) % 3) == nil }
  }
  /// Where all edges lead that begin at a place.
  func ways(from v: Int) -> [R3] {
    var ends = [Int32]()
    for i in first[v]..<first[v + 1] {
      let o = Int(corners[i]) / 3, j = Int(corners[i]) % 3
      for end in [triangles[o][(j + 1) % 3], triangles[o][(j + 2) % 3]] where !ends.contains(end) { ends.append(end) }
    }
    return ends.map { normalize(places[Int($0)] - places[v]) }
  }
}

/// Triangles in a tree of boxes, each with the way its three neighbours look, and for each corner where its edges lead: by that a body that slides over a floor of many triangles does not catch
/// at the edges between them.
struct ExactTriangles {
  let count: Int, center: R3, half: R3, reach: Float
  /// How many boxes there are, how many triangles, and whether the surface is closed; for each box its lowest corner with the number of the box that comes after all in it, and its highest
  /// with its first triangle and how many it has (8 times the first and the count, or 0 when it holds other boxes); for each triangle three corners, each with the way that the neighbour
  /// looks across the edge to the next corner, or the way out beside that edge when there is none, and then for each corner where its list of edges is (16 times the first row and how many
  /// rows), with a bit for each edge that has no neighbour; and these lists, four ways in a row.
  ///
  /// For cloth there are bits, from the third on, for the corners and then for the edges that stand out, each in one of the triangles that have it alone. And before each list is the way from the
  /// corner to where all faces that meet there are a metre farther out, with how thick the thing is behind it: 0 for a sheet.
  let rows: [R4]
  /// The most rows in such a list.
  private static let longest = 15
  /// What rises less than this over what is beside it, as a share of how far away that is, does not stand out.
  private static let flat: Float = 5e-4

  /// They are kept as seen from `about`, or from the middle of their box.
  init(_ all: Welded, about: R3? = nil, forCloth: Bool = false) throws {
    guard !all.triangles.isEmpty else { throw SimulationError("That is nothing that others could lie on.") }
    var low = R3(repeating: .infinity), high = -low
    for v in all.triangles { for k in 0..<3 { (low, high) = (simd_min(low, all.places[Int(v[k])]), simd_max(high, all.places[Int(v[k])])) } }
    let center = about ?? 0.5 * (low + high), n = all.triangles.count
    (count, self.center, half) = (n, center, 0.5 * (high - low))
    reach = all.triangles.reduce(Float(0)) { far, v in (0..<3).reduce(far) { max($0, length(all.places[Int(v[$1])] - center)) } }
    var isClosed = true, sides = [SIMD3<UInt32>](), open = [UInt32](), rises = [SIMD3<Float>](), isAlone = [SIMD3<UInt32>]()
    for t in 0..<n {
      var side = SIMD3<UInt32>.zero, bits: UInt32 = 0, rise = SIMD3<Float>.zero, alone = SIMD3<UInt32>.zero
      for k in 0..<3 {
        let other = all.across(t, k)
        if other == nil { bits |= 1 << UInt32(k) }
        if !(other?.isEven ?? false) { isClosed = false }
        side[k] = packed(other?.look ?? all.beside(t, k))
        if forCloth {
          // How far the surface falls away beyond the edge; and whether this is the one of its two triangles that tells of it.
          rise[k] = other.map { dot($0.look, all.beside(t, k)) } ?? 1
          alone[k] = other?.isEven != true || all.triangles[t][k] < all.triangles[t][(k + 1) % 3] ? 1 : 0
        }
      }
      if forCloth {
        rises.append(rise)
        isAlone.append(alone)
      }
      sides.append(side)
      open.append(bits)
    }

    // The tree: each box is cut in two halves of its triangles along the axis on which their middles lie farthest apart, until there are four or fewer.
    let boxes = all.triangles.map { v -> (low: R3, high: R3, middle: R3) in
      let (a, b, c) = (all.places[Int(v.x)] - center, all.places[Int(v.y)] - center, all.places[Int(v.z)] - center)
      return (simd_min(a, simd_min(b, c)), simd_max(a, simd_max(b, c)), (a + b + c) / 3)
    }
    var order = (0..<n).map { Int32($0) }, nodes = [R4]()
    nodes.reserveCapacity(n)
    /// Puts those before `middle` that lie lowest along an axis.
    func part(_ range: Range<Int>, _ middle: Int, _ axis: Int) {
      func isBefore(_ a: Int32, _ b: Int32) -> Bool {
        let (x, y) = (boxes[Int(a)].middle[axis], boxes[Int(b)].middle[axis])
        return x == y ? a < b : x < y
      }
      var (from, to) = (range.lowerBound, range.upperBound - 1)
      while from < to {
        let pivot = order[(from + to) / 2]
        var (i, j) = (from, to)
        while i <= j {
          while isBefore(order[i], pivot) { i += 1 }
          while isBefore(pivot, order[j]) { j -= 1 }
          if i <= j { order.swapAt(i, j); i += 1; j -= 1 }
        }
        if middle <= j { to = j } else if middle >= i { from = i } else { return }
      }
    }
    func build(_ range: Range<Int>) {
      var low = R3(repeating: .infinity), high = -low, from = low, to = high
      for i in range {
        let b = boxes[Int(order[i])]
        (low, high, from, to) = (simd_min(low, b.low), simd_max(high, b.high), simd_min(from, b.middle), simd_max(to, b.middle))
      }
      let at = nodes.count
      if range.count <= 4 {
        nodes += [R4(low, 0), R4(high, Float(bitPattern: UInt32(range.lowerBound) << 3 | UInt32(range.count)))]
      } else {
        nodes += [R4(low, 0), R4(high, 0)]
        let size = to - from, axis = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2, middle = range.lowerBound + range.count / 2
        part(range, middle, axis)
        build(range.lowerBound..<middle)
        build(middle..<range.upperBound)
      }
      nodes[at].w = Float(bitPattern: UInt32(nodes.count / 2))
    }
    build(0..<n)

    let begin = 1 + nodes.count + 4 * n, corners = forCloth ? Self.corners(all, center, nodes, order, isClosed: isClosed) : []
    var lists = [R4](), where_ = [UInt32](repeating: 0, count: all.places.count)
    for v in all.places.indices where all.first[v] < all.first[v + 1] {
      if forCloth { lists.append(corners[v].look) }
      var ways = all.ways(from: v).map(packed)
      let most = 4 * Self.longest
      if ways.count > most { ways = (0..<most).map { ways[$0 * ways.count / most] } }
      while ways.count % 4 != 0 { ways.append(ways[0]) }
      where_[v] = UInt32(begin + lists.count) << 4 | UInt32(ways.count / 4)
      for k in stride(from: 0, to: ways.count, by: 4) { lists.append(R4(bits: U4(ways[k], ways[k + 1], ways[k + 2], ways[k + 3]))) }
    }
    var rows = [R4(bits: U4(UInt32(nodes.count / 2), UInt32(n), isClosed ? 1 : 0, 0))] + nodes, isKnown = [Bool](repeating: false, count: all.places.count)
    rows.reserveCapacity(begin + lists.count)
    for i in order {
      let t = Int(i), v = all.triangles[t]
      if forCloth {
        for k in 0..<3 {
          if !isKnown[Int(v[k])], corners[Int(v[k])].standsOut { open[t] |= 8 << UInt32(k) }
          isKnown[Int(v[k])] = true
          if isAlone[t][k] == 1, isClosed ? rises[t][k] > Self.flat : abs(rises[t][k]) > Self.flat { open[t] |= 64 << UInt32(k) }
        }
      }
      for k in 0..<3 { rows.append(R4(all.places[Int(v[k])] - center, Float(bitPattern: sides[t][k]))) }
      rows.append(R4(bits: U4(where_[Int(v.x)], where_[Int(v.y)], where_[Int(v.z)], open[t])))
    }
    self.rows = rows + lists
  }

  /// The way out at each corner, as far as all its faces are a metre farther out there (as well as may be, when they are more than three), with how thick the thing is behind it, and whether it stands
  /// out there at all.
  private static func corners(_ all: Welded, _ center: R3, _ nodes: [R4], _ order: [Int32], isClosed: Bool) -> [(look: R4, standsOut: Bool)] {
    let many = all.places.count, part = 1024
    var made = [(look: R4, standsOut: Bool)](repeating: (.zero, false), count: many)
    made.withUnsafeMutableBufferPointer { buffer in
      nonisolated(unsafe) let to = buffer
      DispatchQueue.concurrentPerform(iterations: (many + part - 1) / part) { p in
        for v in p * part..<min(many, (p + 1) * part) where all.first[v] < all.first[v + 1] {
          var look = R3.zero, sum = SIMD3<Double>.zero, x = SIMD3<Double>(1e-3, 0, 0), y = SIMD3<Double>(0, 1e-3, 0), z = SIMD3<Double>(0, 0, 1e-3)
          for i in all.first[v]..<all.first[v + 1] {
            let t = Int(all.corners[Int(i)]) / 3, k = Int(all.corners[Int(i)]) % 3, own = all.triangles[t], at = all.places[v]
            let a = normalize(all.places[Int(own[(k + 1) % 3])] - at), b = normalize(all.places[Int(own[(k + 2) % 3])] - at)
            let angle = acos(max(-1, min(1, dot(a, b)))), n = SIMD3<Double>(all.looks[t]), share = Double(angle) * n
            look += all.looks[t] * angle
            sum += share
            x += n.x * share
            y += n.y * share
            z += n.z * share
          }
          let size = length(look)
          look = size > 1e-6 ? look / size : all.looks[Int(all.corners[Int(all.first[v])]) / 3]
          let falls = all.ways(from: v).map { dot($0, look) }, standsOut = isClosed ? falls.min()! < -flat : falls.contains { abs($0) > flat } || all.isOpen(at: v)
          let out = R3(simd_double3x3(x, y, z).inverse * sum), far = length(out)
          to[v] = (R4(far > 4 ? out * (4 / far) : out, isClosed && standsOut ? thickness(all, v, look, center, nodes, order) : 0), standsOut)
        }
      }
    }
    return made
  }
  /// How far it is from a corner through the thing to its other side, against the way that the surface looks. At most a metre.
  private static func thickness(_ all: Welded, _ v: Int, _ look: R3, _ center: R3, _ nodes: [R4], _ order: [Int32]) -> Float {
    let from = all.places[v] - center, way = -look, over = 1 / R3(way.x == 0 ? 1e-20 : way.x, way.y == 0 ? 1e-20 : way.y, way.z == 0 ? 1e-20 : way.z)
    var least: Float = 1, at = 0
    while at < nodes.count {
      let low = nodes[at], high = nodes[at + 1], a = (R3(low.x, low.y, low.z) - from) * over, b = (R3(high.x, high.y, high.z) - from) * over
      let enters = max(0, simd_reduce_max(simd_min(a, b))), leaves = min(least, simd_reduce_min(simd_max(a, b)))
      guard enters <= leaves else { at = 2 * Int(low.w.bitPattern); continue }
      at += 2
      let leaf = high.w.bitPattern
      for i in Int(leaf >> 3)..<Int(leaf >> 3) + Int(leaf & 7) {
        let own = all.triangles[Int(order[i])]
        guard own.x != Int32(v), own.y != Int32(v), own.z != Int32(v) else { continue }
        let p = all.places[Int(own.x)] - center, u = all.places[Int(own.y)] - center - p, w = all.places[Int(own.z)] - center - p, h = cross(way, w), d = dot(u, h)
        guard abs(d) > 1e-20 else { continue }
        let r = from - p, x = dot(r, h) / d, k = cross(r, u), y = dot(way, k) / d, far = dot(w, k) / d
        if x >= -1e-5, y >= -1e-5, x + y <= 1 + 1e-5, far > 1e-6, far < least { least = far }
      }
    }
    return least
  }
}

/// Places on the surface of something loose, its sharp corners and edges before all others, in bunches of 32 that lie together.
struct ExactPlaces {
  /// The way that the surface looks there. At a corner or an edge, where it looks more than one way, that is 65,536 times the number of a list: the lower half of a way is never 0.
  struct Point { var place: R3, look: UInt32 }
  /// 32 for each bunch.
  let points: [Point]
  /// The middle of each bunch, and how far it reaches.
  let bunches: [R4]
  /// Four ways each, along which the surface goes on from there: to both sides of an edge and along it, or along the edges that meet in a corner. By those it can only push along ways that lead
  /// along none of them.
  let lists: [R4]
  /// About how far they lie from each other.
  let apart: Float
  /// A bit for each cell of the grid that has a sharp edge in it or beside it. Between places that belong to both of its sides distances are blurred, and with them the way out.
  let creased: [UInt32]

  init(_ all: Welded, _ field: SolidField) throws {
    let area = all.areas.reduce(0, +)
    guard area > 0 else { throw SimulationError("That is no solid thing.") }
    // As many as lie two cells apart, but no fewer than show its form and no more than are quickly looked at.
    let wanted = min(max(Int(area / (4 * field.cell * field.cell)), 256), 2048) / 32 * 32, apart = (area / Float(wanted)).squareRoot()

    // Edges where it stands out by more than 20 degrees, and corners where such edges end, or turn.
    struct Found { var place: R3, look: UInt32 = 0, list = -1 }
    var sharp = [(Int32, Int32)](), ways = [Int32: [R3]](), lists = [R4](), creased = [UInt32](repeating: 0, count: (field.distances.count + 127) / 128 * 4)
    for (t, v) in all.triangles.enumerated() {
      for k in 0..<3 {
        let (a, b) = (v[k], v[(k + 1) % 3])
        guard a < b, let look = all.across(t, k)?.look, dot(all.looks[t], look) < 0.94 else { continue }
        let from = (all.places[Int(a)] - field.origin) / field.cell, way = (all.places[Int(b)] - field.origin) / field.cell - from, steps = Int(2 * length(way)) + 1
        for i in 0...steps {
          let at = SIMD3<Int>((from + way * (Float(i) / Float(steps))).rounded(.down)), low = simd_max(at &- 1, .zero), high = simd_min(at &+ 1, field.count &- 2)
          for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x { let n = field.index(x, y, z); creased[n >> 5] |= 1 << UInt32(n & 31) } } }
        }
        // It only stands out, and pushes, where it is no hollow.
        guard dot(look, all.beside(t, k)) > 0 else { continue }
        let e = normalize(all.places[Int(b)] - all.places[Int(a)])
        sharp.append((a, b))
        // Into the triangle, and into its neighbour.
        lists.append(R4(bits: U4(packed(e), packed(-e), packed(cross(all.looks[t], e)), packed(cross(e, look)))))
        ways[a, default: []].append(e)
        ways[b, default: []].append(-e)
      }
    }
    var first = [Found]()
    for (v, out) in ways.sorted(by: { $0.key < $1.key }) where out.count != 2 || dot(out[0], out[1]) > -0.94 {
      // Of many ways those four that lie farthest from each other, the sharp edges before all others.
      var four = [R3](), left = out
      for more in [out, all.ways(from: Int(v))] {
        left = more
        while four.count < 4 {
          let far = left.map { w in four.reduce(Float(-1)) { max($0, dot($1, w)) } }
          guard let k = far.indices.min(by: { far[$0] < far[$1] }), far[k] < 0.94 else { break }
          four.append(left.remove(at: k))
        }
      }
      while four.count < 4 { four.append(four[0]) }
      first.append(Found(place: all.places[Int(v)], list: lists.count))
      lists.append(R4(bits: U4(packed(four[0]), packed(four[1]), packed(four[2]), packed(four[3]))))
    }
    var second = [Found]()
    for (n, (a, b)) in sharp.enumerated() {
      let p = all.places[Int(a)], q = all.places[Int(b)], many = max(1, Int((distance(p, q) / apart).rounded()))
      for i in 0...many { second.append(Found(place: p + (q - p) * (Float(i) / Float(many)), list: n)) }
    }
    // Then all over it, by a row of numbers that fills a square evenly.
    var third = [Found](), sum: Float = 0, u: Double = 0.5, v: Double = 0.5
    let each = area / Float(6 * wanted)
    for (t, corner) in all.triangles.enumerated() {
      sum += all.areas[t]
      let (a, b, c) = (all.places[Int(corner.x)], all.places[Int(corner.y)], all.places[Int(corner.z)]), look = packed(all.looks[t])
      while sum >= each {
        sum -= each
        (u, v) = ((u + 0.7548776662466927).truncatingRemainder(dividingBy: 1), (v + 0.5698402909980532).truncatingRemainder(dividingBy: 1))
        let (x, y) = u + v > 1 ? (1 - u, 1 - v) : (u, v)
        third.append(Found(place: a + (b - a) * Float(x) + (c - a) * Float(y), look: look))
      }
    }

    // Of each of them those that lie farthest from all that were taken before.
    var taken = [Found]()
    func take(_ from: [Found], _ most: Int, _ least: Float) {
      guard !from.isEmpty, taken.count < most else { return }
      var far = from.map { p in taken.reduce(Float.infinity) { min($0, distance_squared($1.place, p.place)) } }
      while taken.count < most {
        var best = 0
        for i in far.indices where far[i] > far[best] { best = i }
        guard far[best] > least * least else { break }
        let p = from[best]
        taken.append(p)
        for i in far.indices { far[i] = min(far[i], distance_squared(from[i].place, p.place)) }
      }
    }
    take(first, wanted / 2, 0.05 * field.cell)
    take(second, wanted * 3 / 4, 0.7 * apart)
    take(third, wanted, 0)
    while taken.count % 32 != 0 { taken.append(taken[taken.count % 32]) }
    // Only the lists that are left.
    var numbers = [Int: UInt32](), kept = [R4]()
    let chosen = taken.map { p -> Point in
      guard p.list >= 0 else { return Point(place: p.place, look: p.look) }
      if numbers[p.list] == nil { numbers[p.list] = UInt32(kept.count); kept.append(lists[p.list]) }
      return Point(place: p.place, look: numbers[p.list]! << 16)
    }
    (self.lists, self.apart, self.creased) = (kept, apart, creased)

    // Bunches: cut in two along the longest side until 32 are left.
    var bunches = [R4](), points = [Point]()
    func split(_ all: [Point]) {
      var low = all[0].place, high = low
      for p in all { (low, high) = (simd_min(low, p.place), simd_max(high, p.place)) }
      if all.count == 32 {
        let middle = 0.5 * (low + high)
        bunches.append(R4(middle, all.reduce(0) { max($0, distance($1.place, middle)) }))
        points += all
        return
      }
      let size = high - low, axis = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2
      let sorted = all.enumerated().sorted { $0.element.place[axis] == $1.element.place[axis] ? $0.offset < $1.offset : $0.element.place[axis] < $1.element.place[axis] }.map(\.element)
      let middle = all.count / 64 * 32
      split(Array(sorted[..<middle]))
      split(Array(sorted[middle...]))
    }
    split(chosen)
    (self.points, self.bunches) = (points, bunches)
  }
}
