import Foundation
import simd

/// Where each of many copies of one thing stands, how it is turned and how large it is. The loops are here, where they are fast in
/// debug builds too.
public struct CopyPlaces: Codable, Equatable, Sendable {
  public private(set) var positions: [SIMD3<Float>]
  /// A quaternion as long as the root of the size: x, y, z, then the real part.
  public private(set) var turns: [SIMD4<Float>]
  /// What each copy is called, which stays with it when others are added or go. Empty when they are called 0, 1, 2 … by their order. It does not count when two are compared:
  /// where nothing asks for the names, a file leaves them out.
  public private(set) var names: [UInt32]

  public init(positions: [SIMD3<Float>] = [], turns: [SIMD4<Float>] = [], names: [UInt32] = []) {
    precondition(positions.count == turns.count)
    precondition(names.isEmpty || names.count == positions.count)
    self.positions = positions
    self.turns = turns
    self.names = names
  }

  public static func == (a: Self, b: Self) -> Bool { a.positions == b.positions && a.turns == b.turns }
  public var count: Int { positions.count }
  public var isEmpty: Bool { positions.isEmpty }
  public var isFinite: Bool { positions.allSatisfy { $0 * 0 == .zero } && turns.allSatisfy { $0 * 0 == .zero && length_squared($0) > 0 } }

  /// Either every copy is added with a name or none is.
  public mutating func add(_ position: SIMD3<Float>, _ turn: simd_quatf, size: Float, name: UInt32? = nil) {
    precondition(name == nil ? names.isEmpty : names.count == count)
    if let name { names.append(name) }
    positions.append(position)
    turns.append(turn.vector * size.squareRoot())
  }

  public func name(_ i: Int) -> UInt32 { names.isEmpty ? UInt32(i) : names[i] }
  /// Every name changed by `salt`, and written out: twice gives the names from before.
  public func renamed(by salt: UInt32) -> CopyPlaces { CopyPlaces(positions: positions, turns: turns, names: (0..<count).map { name($0) ^ salt }) }
  public func size(_ i: Int) -> Float { length_squared(turns[i]) }
  public func turn(_ i: Int) -> simd_quatf { simd_quatf(vector: normalize(turns[i])) }
  public func matrix(_ i: Int) -> simd_float4x4 { Self.matrix(positions[i], turns[i]) }

  /// A bijection that spreads numbers (the last step of MurmurHash3).
  public static func spread(_ n: UInt32) -> UInt32 {
    var h = n
    h ^= h >> 16
    h &*= 0x85eb_ca6b
    h ^= h >> 13
    h &*= 0xc2b2_ae35
    h ^= h >> 16
    return h
  }

  /// Copies of copies: every one of `inner` at every one of these. Number i * inner.count + j is `matrix(i) * inner.matrix(j)`, and is called `name(i) ^ spread(inner.name(j))`.
  public func with(_ inner: CopyPlaces) -> CopyPlaces {
    var called = [UInt32]()
    if !names.isEmpty || !inner.names.isEmpty || inner.count != 1 {
      called.reserveCapacity(count * inner.count)
      for i in positions.indices { for j in inner.positions.indices { called.append(name(i) ^ Self.spread(inner.name(j))) } }
    }
    // One at zero without a turn changes nothing, not even the sign of a zero.
    if inner.count == 1, inner.positions[0] == .zero, inner.turns[0] == SIMD4(0, 0, 0, 1) { return CopyPlaces(positions: positions, turns: turns, names: called) }
    var at = [SIMD3<Float>](), turned = [SIMD4<Float>]()
    at.reserveCapacity(count * inner.count)
    turned.reserveCapacity(count * inner.count)
    for i in positions.indices {
      let p = positions[i], a = turns[i]
      for j in inner.positions.indices {
        at.append(p + Self.spun(a, inner.positions[j]))
        turned.append(Self.product(a, inner.turns[j]))
      }
    }
    return CopyPlaces(positions: at, turns: turned, names: called)
  }

  /// The first `count` of them, and all others.
  public func split(at count: Int) -> (first: CopyPlaces, rest: CopyPlaces) {
    let n = max(0, min(count, self.count))
    // The rest goes on with its own names, so they are written out when there were none.
    let called = names.isEmpty ? (n..<self.count).map { UInt32($0) } : Array(names[n...])
    return (CopyPlaces(positions: Array(positions[..<n]), turns: Array(turns[..<n]), names: names.isEmpty ? [] : Array(names[..<n])),
            CopyPlaces(positions: Array(positions[n...]), turns: Array(turns[n...]), names: called))
  }

  /// The same copies, each where the solid body that stands for it is: number i has its middle at the first three numbers of `middles[i]` and is turned by the quaternion `turns[i]`, both in the
  /// world. `middle` is the body's in the thing that is copied, and `axes` is how the body is turned in it. They are seen from `place` and `turn`, where what they stand on is by then.
  public func moved(to middles: [SIMD4<Float>], _ turns: [SIMD4<Float>], middle: SIMD3<Float>, axes: simd_quatf, from place: SIMD3<Float>, _ turn: simd_quatf) -> CopyPlaces {
    precondition(middles.count == count && turns.count == count)
    let undo = axes.inverse.vector, back = turn.inverse.vector
    var at = [SIMD3<Float>](), turned = [SIMD4<Float>]()
    at.reserveCapacity(count)
    turned.reserveCapacity(count)
    for i in positions.indices {
      let size = length_squared(self.turns[i]), q = Self.product(turns[i], undo), m = middles[i]
      at.append(Self.spun(back, SIMD3(m.x, m.y, m.z) - size * Self.spun(q, middle) - place))
      turned.append(Self.product(back, q) * size.squareRoot())
    }
    return CopyPlaces(positions: at, turns: turned, names: names)
  }

  /// The same copies on their way from here to where `there` has them, of which `part` is behind them. They go straight and turn the shorter way round.
  public func toward(_ there: CopyPlaces, _ part: Float) -> CopyPlaces {
    precondition(there.count == count)
    guard part > 0 else { return self }
    var at = [SIMD3<Float>](), turned = [SIMD4<Float>]()
    at.reserveCapacity(count)
    turned.reserveCapacity(count)
    for i in positions.indices {
      let a = turns[i], b = dot(a, there.turns[i]) < 0 ? -there.turns[i] : there.turns[i], q = a + (b - a) * part
      at.append(positions[i] + (there.positions[i] - positions[i]) * part)
      turned.append(a == b ? a : q * (length(a) / max(length(q), 1e-20)))
    }
    return CopyPlaces(positions: at, turns: turned, names: names)
  }

  /// Whether no copy is farther than `most` metres from where `there` has it, nor turned by more than what moves a point one or two metres off as far.
  public func isNear(_ there: CopyPlaces, _ most: Float) -> Bool {
    guard there.count == count else { return false }
    for i in positions.indices {
      // A turn and the one with the other sign are the same.
      guard distance(positions[i], there.positions[i]) <= most, min(distance(turns[i], there.turns[i]), distance(turns[i], -there.turns[i])) <= most else { return false }
    }
    return true
  }

  /// First `b`, then `a`.
  static func product(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    let u = SIMD3(a.x, a.y, a.z), v = SIMD3(b.x, b.y, b.z)
    return SIMD4(a.w * v + b.w * u + cross(u, v), a.w * b.w - dot(u, v))
  }

  /// The box around the points under each of the matrices, added to `box`. Start from an empty box: low at infinity and high at minus infinity.
  public static func add(_ points: [SIMD3<Float>], under matrices: [simd_float4x4], to box: inout (low: SIMD3<Float>, high: SIMD3<Float>)) {
    var low = box.low, high = box.high
    for m in matrices {
      let x = m.columns.0, y = m.columns.1, z = m.columns.2, t = m.columns.3
      for p in points {
        let q = x * p.x + y * p.y + z * p.z + t, at = SIMD3(q.x, q.y, q.z)
        low = simd_min(low, at)
        high = simd_max(high, at)
      }
    }
    box = (low, high)
  }

  static func matrix(_ p: SIMD3<Float>, _ q: SIMD4<Float>) -> simd_float4x4 {
    simd_float4x4(SIMD4(spun(q, [1, 0, 0]), 0), SIMD4(spun(q, [0, 1, 0]), 0), SIMD4(spun(q, [0, 0, 1]), 0), SIMD4(p, 1))
  }
  /// `v` turned and made as large as the quaternion says.
  static func spun(_ q: SIMD4<Float>, _ v: SIMD3<Float>) -> SIMD3<Float> {
    let u = SIMD3(q.x, q.y, q.z)
    return (q.w * q.w - dot(u, u)) * v + 2 * dot(u, v) * u + 2 * q.w * cross(u, v)
  }

  /// The box around all the copies of something in a box.
  public func bounds(of low: SIMD3<Float>, _ high: SIMD3<Float>) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
    var from = SIMD3<Float>(repeating: .infinity), to = -from
    for i in positions.indices {
      let (a, b) = box(i, low, high)
      from = simd_min(from, a)
      to = simd_max(to, b)
    }
    return (from, to)
  }

  func box(_ i: Int, _ low: SIMD3<Float>, _ high: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
    let q = turns[i], middle = positions[i] + Self.spun(q, (low + high) / 2), half = (high - low) / 2
    let reach = simd_abs(Self.spun(q, [half.x, 0, 0])) + simd_abs(Self.spun(q, [0, half.y, 0])) + simd_abs(Self.spun(q, [0, 0, half.z]))
    return (middle - reach, middle + reach)
  }

  /// For the renderer: the place with `owner` behind it, then the turn, one after the other for each copy.
  public func append(owner: Float, to out: inout [SIMD4<Float>]) {
    out.reserveCapacity(out.count + 2 * count)
    for i in positions.indices {
      out.append(SIMD4(positions[i], owner))
      out.append(turns[i])
    }
  }

  /// The same into memory that has room for them.
  public func write(owner: Float, to out: UnsafeMutablePointer<SIMD4<Float>>) {
    for i in positions.indices {
      out[2 * i] = SIMD4(positions[i], owner)
      out[2 * i + 1] = turns[i]
    }
  }

  /// For rays: the transform of each copy, moved by `model`, as twelve numbers at the start of a record of `stride` bytes, and at `name`
  /// a number that grows by one from `first` on.
  public func write(_ model: simd_float4x4, to records: UnsafeMutableRawBufferPointer, stride: Int, name: Int, first: UInt32) {
    precondition(records.count >= count * stride && name + 4 <= stride && stride >= 48)
    for i in positions.indices {
      let m = model * matrix(i), at = i * stride
      for k in 0..<4 {
        let c = m[k]
        for j in 0..<3 { records.storeBytes(of: c[j], toByteOffset: at + 4 * (3 * k + j), as: Float.self) }
      }
      records.storeBytes(of: first + UInt32(i), toByteOffset: at + name, as: UInt32.self)
    }
  }

  /// How far along `d` from `o` the ray first meets a copy, with a look at each: for copies that will be somewhere else before `CopyRays` pay off. `low` and `high` are the corners of the box around
  /// the thing that is copied, and `meets` answers for the thing itself, with the ray in its own measure.
  public func hit(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ low: SIMD3<Float>, _ high: SIMD3<Float>, _ meets: (SIMD3<Float>, SIMD3<Float>) -> Float?) -> Float? {
    var nearest = Float.infinity
    // Rounding must not let a ray slip past.
    let room = simd_max(simd_abs(low), simd_abs(high)) * 1e-5
    for i in positions.indices {
      let (from, along) = seen(from: i, o, d), a = (low - room - from) / along, b = (high + room - from) / along
      let into = simd_min(a, b).max(), out = simd_max(a, b).min()
      if into <= out, out >= 0, into < nearest, let t = meets(from, along) { nearest = min(nearest, t) }
    }
    return nearest.isFinite ? nearest : nil
  }
  /// A ray in the measure of copy i.
  func seen(from i: Int, _ o: SIMD3<Float>, _ d: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
    let q = turns[i], back = SIMD4(-q.x, -q.y, -q.z, q.w) / length_squared(q)
    return (Self.spun(back, o - positions[i]), Self.spun(back, d))
  }

  // MARK: Files

  /// In a coder's `userInfo`, leaves the names out of what is written, for what does not ask for them.
  public static let leavesNamesOut = CodingUserInfoKey(rawValue: "MetalGraphics.leavesNamesOut")!
  private enum Key: String, CodingKey { case count, data, names }

  /// Seven numbers for each copy, little-endian: written out they would take five times the room.
  public var data: Data {
    var words = [UInt32]()
    words.reserveCapacity(7 * count)
    for i in positions.indices {
      for k in 0..<3 { words.append(positions[i][k].bitPattern.littleEndian) }
      for k in 0..<4 { words.append(turns[i][k].bitPattern.littleEndian) }
    }
    return words.withUnsafeBytes { Data($0) }
  }
  /// From what `data` gave. Nil when that is damaged.
  public init?(_ data: Data, names: [UInt32] = []) {
    let count = data.count / 28
    guard data.count == 28 * count, names.isEmpty || names.count == count else { return nil }
    (positions, turns, self.names) = ([], [], names)
    positions.reserveCapacity(count)
    turns.reserveCapacity(count)
    data.withUnsafeBytes { raw in
      func value(_ i: Int) -> Float { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self))) }
      for i in stride(from: 0, to: 7 * count, by: 7) {
        positions.append([value(i), value(i + 1), value(i + 2)])
        turns.append([value(i + 3), value(i + 4), value(i + 5), value(i + 6)])
      }
    }
    guard isFinite else { return nil }
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    let count = try c.decode(Int.self, forKey: .count), data = try c.decode(Data.self, forKey: .data), called = try c.decodeIfPresent(Data.self, forKey: .names)
    func damaged(_ key: Key) -> any Error { DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "The places of the copies are damaged.") }
    guard count >= 0, count <= data.count, data.count == 28 * count else { throw damaged(.data) }
    guard called.map({ $0.count == 4 * count }) ?? true else { throw damaged(.names) }
    let names = called.map { $0.withUnsafeBytes { raw in (0..<count).map { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self)) } } } ?? []
    guard let made = CopyPlaces(data, names: names) else { throw damaged(.data) }
    self = made
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Key.self)
    try c.encode(count, forKey: .count)
    try c.encode(data, forKey: .data)
    if !names.isEmpty, encoder.userInfo[Self.leavesNamesOut] == nil { try c.encode(names.map(\.littleEndian).withUnsafeBytes { Data($0) }, forKey: .names) }
  }
}

/// Finds which copies a ray can meet, without a look at each.
public final class CopyRays: Sendable {
  private let places: CopyPlaces
  private let order: [Int32]
  /// Node 1 has all of `order`; the children of node i, 2i and 2i + 1, have half of its part each.
  private let nodes: [(low: SIMD3<Float>, high: SIMD3<Float>)]
  private static let leaf = 4

  /// `low` and `high` are the corners of the box around the thing that is copied.
  public init(_ places: CopyPlaces, _ low: SIMD3<Float>, _ high: SIMD3<Float>) {
    self.places = places
    let boxes = places.positions.indices.map { places.box($0, low, high) }
    var order = boxes.indices.map(Int32.init), levels = 1
    while boxes.count >> (levels - 1) > Self.leaf { levels += 1 }
    var nodes = Array(repeating: (low: SIMD3<Float>(repeating: .infinity), high: SIMD3<Float>(repeating: -.infinity)), count: 1 << levels)
    func fill(_ node: Int, _ from: Int, _ to: Int) {
      var low = SIMD3<Float>(repeating: .infinity), high = -low
      for i in from..<to {
        low = simd_min(low, boxes[Int(order[i])].0)
        high = simd_max(high, boxes[Int(order[i])].1)
      }
      // Rounding must not let a ray slip past.
      let room = simd_max(simd_abs(low), simd_abs(high)) * 1e-5
      nodes[node] = (low - room, high + room)
      guard 2 * node < nodes.count, from < to else { return }
      let size = high - low, axis = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2
      order[from..<to].sort {
        let a = places.positions[Int($0)][axis], b = places.positions[Int($1)][axis]
        return a != b ? a < b : $0 < $1
      }
      let middle = (from + to) / 2
      fill(2 * node, from, middle)
      fill(2 * node + 1, middle, to)
    }
    fill(1, 0, order.count)
    (self.order, self.nodes) = (order, nodes)
  }

  /// How far along `d` from `o` the ray first meets a copy. `meets` answers for the thing itself, with the ray in its own measure.
  public func hit(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ meets: (SIMD3<Float>, SIMD3<Float>) -> Float?) -> Float? {
    var nearest = Float.infinity
    func enters(_ node: Int) -> Float {
      let box = nodes[node]
      guard box.low.x <= box.high.x else { return .infinity }
      let a = (box.low - o) / d, b = (box.high - o) / d
      let into = simd_min(a, b).max(), out = simd_max(a, b).min()
      return into <= out && out >= 0 ? max(into, 0) : .infinity
    }
    func visit(_ node: Int, _ from: Int, _ to: Int) {
      if 2 * node >= nodes.count {
        for i in from..<to {
          let (from, along) = places.seen(from: Int(order[i]), o, d)
          if let t = meets(from, along) { nearest = min(nearest, t) }
        }
        return
      }
      let middle = (from + to) / 2, a = enters(2 * node), b = enters(2 * node + 1)
      if a <= b {
        if a < nearest { visit(2 * node, from, middle) }
        if b < nearest { visit(2 * node + 1, middle, to) }
      } else {
        if b < nearest { visit(2 * node + 1, middle, to) }
        if a < nearest { visit(2 * node, from, middle) }
      }
    }
    if enters(1) < .infinity { visit(1, 0, order.count) }
    return nearest.isFinite ? nearest : nil
  }
}
