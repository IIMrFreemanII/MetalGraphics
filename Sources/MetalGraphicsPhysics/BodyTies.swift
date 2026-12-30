import Foundation
import simd

/// Holds two bodies together by a face that they share, until that has to bear more than it can: then it is gone for good. What hangs together by ties moves as one body (docs/Physics.md ▸ Ties).
public struct BodyTie: Equatable, Sendable {
  /// The numbers of the two bodies. One of them may stand or move by itself.
  public var one, two: Int
  /// The middle of the face, where the bodies are at tick 0, and its normal out of the first toward the second.
  public var middle, normal: SIMD3<Float>
  /// In m².
  public var area: Float
  /// How the face spreads about its middle: the integrals of x², y², z² and of xy, yz, zx over it, in m⁴.
  public var spread, skew: SIMD3<Float>
  /// The most tension that it bears, in Pa. It bears as much shear, and more of that where it is pressed, and ten times as much pressure.
  public var strength: Float
  public init(_ one: Int, _ two: Int, middle: SIMD3<Float>, normal: SIMD3<Float>, area: Float, spread: SIMD3<Float>, skew: SIMD3<Float> = .zero, strength: Float) {
    (self.one, self.two, self.middle, self.normal, self.area, self.spread, self.skew, self.strength) = (one, two, middle, normal, area, spread, skew, strength)
  }
  fileprivate var isValid: Bool {
    let numbers = [middle.x, middle.y, middle.z, normal.x, normal.y, normal.z, spread.x, spread.y, spread.z, skew.x, skew.y, skew.z]
    return one != two && one >= 0 && two >= 0 && (1e-12...1e8).contains(area) && (1...1e12).contains(strength) && numbers.allSatisfy { abs($0) < 1e8 } && spread.min() >= 0 && spread.max() > 0
  }
}

/// Ties as the shaders take them (Shaders/Ties.metal). Bodies with a mass that are tied are its knots, in the order of their numbers.
final class TieInput: Sendable {
  /// A body that is tied, as it is at tick 0.
  struct Knot { let body: Int, mass: Double, place: SIMD3<Double>, turn: simd_quatd, inertia: SIMD3<Double> }
  let knots: [Knot]
  /// The ties, in the order in which they were given. Those with fewer than two bodies that they can hold never do.
  let ties: [BodyTie]
  let holds: [Bool]
  /// The two ends of each tie: the first is a knot, the second another or, below 0, 1 less than minus the number of a body that stands.
  let ends: [(Int32, Int32)]
  /// Which ties each knot has: those from `first[k]` to `first[k + 1]`.
  let first: [Int32], links: [Int32]
  /// What they are tied to that stands or moves by itself, with where it is at tick 0.
  let anchors: [Int32: (place: SIMD3<Float>, turn: simd_quatf)]
  /// The first of the places in which one stands for what hangs together, and how many of these there are: as many as can be needed at once.
  let base: Int
  var places: Int { knots.count / 2 }
  let knotRows, linkRows, tieRows: [R4]

  /// How much stiffer than its face alone a tie is against turning. A thin plate of many pieces would otherwise bend so easily that hours went by before it is known what it bears.
  private static let stiffer: Float = 1

  /// How many of `bodies` ties can hold: all that have a mass but those that `free` has.
  static func knots(_ ties: [BodyTie], _ bodies: [RigidBody], free: Set<Int>) throws -> [Int] {
    guard ties.allSatisfy({ $0.isValid && $0.one < bodies.count && $0.two < bodies.count }) else { throw ComputeError.invalidBatch }
    let some = ties.filter { !free.contains($0.one) && !free.contains($0.two) }
    return Set(some.flatMap { [$0.one, $0.two] }.filter { bodies[$0].settings.mass > 0 }).sorted()
  }

  /// `tied` are the bodies that `knots` gave, and `base` the first place behind all bodies and groups.
  init(_ ties: [BodyTie], _ bodies: [RigidBody], _ tied: [Int], base: Int, turning: (Int) -> R4) {
    (self.ties, self.base) = (ties, base)
    knots = tied.map { i in
      let b = bodies[i], q = b.rotation.normalized, own = turning(i)
      return Knot(body: i, mass: Double(b.settings.mass), place: SIMD3<Double>(b.position), turn: simd_quatd(ix: Double(q.imag.x), iy: Double(q.imag.y), iz: Double(q.imag.z), r: Double(q.real)),
                  inertia: 1 / SIMD3<Double>(R3(own.x, own.y, own.z)))
    }
    var number = [Int32](repeating: -1, count: bodies.count)
    for (k, i) in tied.enumerated() { number[i] = Int32(k) }
    var holds = [Bool](), ends = [(Int32, Int32)](), many = [Int32](repeating: 0, count: tied.count + 1), anchors = [Int32: (place: SIMD3<Float>, turn: simd_quatf)]()
    for t in ties {
      let a = number[t.one], b = number[t.two], stands = (bodies[t.one].settings.mass == 0, bodies[t.two].settings.mass == 0)
      func anchor(_ i: Int) -> Int32 {
        anchors[Int32(i)] = (bodies[i].position, bodies[i].rotation.normalized)
        return -1 - Int32(i)
      }
      let end: (Int32, Int32)? = a >= 0 && b >= 0 ? (a, b) : a >= 0 && stands.1 ? (a, anchor(t.two)) : b >= 0 && stands.0 ? (b, anchor(t.one)) : nil
      holds.append(end != nil)
      ends.append(end ?? (0, 0))
      for e in end.map({ [$0.0, $0.1] }) ?? [] where e >= 0 { many[Int(e) + 1] += 1 }
    }
    for k in 0..<tied.count { many[k + 1] += many[k] }
    (self.holds, self.ends, self.anchors, first) = (holds, ends, anchors, many)
    var at = many, links = [Int32](repeating: 0, count: Int(many.last!))
    for (t, e) in ends.enumerated() where holds[t] {
      for k in [e.0, e.1] where k >= 0 {
        links[Int(at[Int(k)])] = Int32(t)
        at[Int(k)] += 1
      }
    }
    self.links = links

    func bits(_ i: Int) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: i)) }
    let none = Float(bitPattern: UInt32.max)
    /// From a body to the middle of the face.
    func arm(_ t: BodyTie, _ k: Int32) -> R3 { t.middle - (k >= 0 ? bodies[tied[Int(k)]].position : bodies[Int(-1 - k)].position) }
    var tieRows = [R4](), stiff = [(turns: R3, more: Float)]()
    for (i, t) in ties.enumerated() {
      let e = ends[i], one = arm(t, e.0), two = e.1 >= 0 ? arm(t, e.1) : one, all = t.spread.sum()
      // A face that winds around something has no one way out: then that from one body to the other has to do.
      var normal = length(t.normal) > 0.01 ? t.normal : bodies[t.two].position - bodies[t.one].position
      normal = length(normal) > 1e-9 ? normalize(normal) : [0, 1, 0]
      if e.0 != number[t.one] { normal = -normal }
      let more = Self.stiffer * t.area * min(length_squared(one), length_squared(two))
      stiff.append((R3(repeating: all + more) - t.spread, more))
      tieRows += [R4(one, t.area), R4(two, t.strength), R4(normal, bits(Int(e.0))), R4(t.spread, e.1 >= 0 ? bits(Int(e.1)) : none), R4(t.skew, more)]
    }
    var knotRows = [R4](), linkRows = [R4]()
    let areas = tied.indices.map { k in links[Int(many[k])..<Int(many[k + 1])].reduce(Float(0)) { $0 + ties[Int($1)].area } / Float(max(1, many[k + 1] - many[k])) }
    let area = max(areas.reduce(0, +) / Float(max(1, areas.count)), 1e-12)
    for (k, i) in tied.enumerated() {
      let own = links[Int(many[k])..<Int(many[k + 1])]
      // What would tear it off in a tick, how far away its faces are, and how large on an average: in m², and beside those of the others.
      let bears = own.reduce(Float(0)) { $0 + ties[Int($1)].strength * ties[Int($1)].area } * BodySolver.tick
      let far = own.map { length(arm(ties[Int($0)], Int32(k))) }.max() ?? 1
      knotRows += [R4(bits(i), bits(Int(many[k])), bits(own.count), 0), R4(bears, max(far, 1e-4), areas[k], areas[k] / area)]
      for t in own.map({ Int($0) }) {
        let e = ends[t], other = e.0 == Int32(k) ? e.1 : e.0, s = other >= 0 ? arm(ties[t], other) : .zero
        linkRows += [R4(arm(ties[t], Int32(k)), ties[t].area), R4(s, other >= 0 ? bits(Int(other)) : none), R4(stiff[t].turns, 0), R4(ties[t].skew, bits(t))]
      }
    }
    (self.knotRows, self.linkRows, self.tieRows) = (knotRows, linkRows, tieRows)
  }
  /// Which ties a knot has.
  func ties(of knot: Int32) -> ArraySlice<Int32> { links[Int(first[Int(knot)])..<Int(first[Int(knot) + 1])] }
}

/// What hangs together by the ties that still hold.
struct BodyWholes {
  /// Bodies that move as one, seen as they were at tick 0: without a shape, at their centre of mass and turned as they turn evenly.
  final class Whole: Sendable {
    let knots: [Int32], mass: Float, place: R3, turn: simd_quatf, inertia: R3
    /// How far it reaches, by how hard it is to turn; in what loads on it are counted, in N·s; and in how many parts the faces are by which it lies on something, of which an average one is 1 large.
    let size, unit, parts: Float
    fileprivate init(_ knots: [Int32], of input: TieInput) {
      let own = knots.map { input.knots[Int($0)] }, (mass, center, sizes, q) = RigidInput.whole(own.map { ($0.mass, $0.place, $0.turn, $0.inertia) })
      (self.knots, self.mass, place, inertia) = (knots, Float(mass), R3(center), R3(sizes))
      turn = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
      size = max(1e-4, Float((sizes.max() / mass).squareRoot()))
      unit = max(Float(mass), knots.map { input.knotRows[2 * Int($0) + 1].x }.max()!)
      parts = 536_870_912 / max(1, knots.reduce(Float(0)) { $0 + input.knotRows[2 * Int($1) + 1].w })
    }
  }
  /// How a body is another whole than before, as the shaders take it (`bodyRegroup`).
  struct Move {
    var place = R4.zero, turn = R4(0, 0, 0, 1), how = R4(0, Float(bitPattern: UInt32.max), 0, 0)
    /// Its mass is another now, 0 when it stands for nothing any more.
    init(_ body: Int, mass: Float) {
      place.w = Float(bitPattern: UInt32(body))
      how.x = mass > 0 ? 1 / mass : 0
    }
    /// It stands for something that came off from what `other` stood for.
    init(_ body: Int, _ whole: Whole, from other: Int, _ was: (place: R3, turn: simd_quatf)) {
      place = R4(was.turn.inverse.act(whole.place - was.place), Float(bitPattern: UInt32(body)))
      turn = (was.turn.inverse * whole.turn).normalized.vector
      how = R4(1 / whole.mass, Float(bitPattern: UInt32(other)), 0, 0)
    }
  }
  let input: TieInput
  /// Another one whenever anything of this is.
  private(set) var version = UUID()
  /// For each knot the body that it goes with: one that stands or moves by itself, one that stands for a whole, or −1 when nothing holds it.
  private(set) var owners: [Int32]
  /// What those stand for that come behind all bodies and groups.
  private(set) var wholes: [Whole?]
  /// Which ties no longer hold.
  private(set) var isCut: [Bool]

  /// Everything still holds.
  init(_ input: TieInput) {
    self.input = input
    owners = Array(repeating: -1, count: input.knots.count)
    wholes = Array(repeating: nil, count: input.places)
    isCut = input.holds.map { !$0 }
    var place = 0
    for group in hanging(input.knots.indices.map { Int32($0) }) {
      var owner = group.anchor
      if owner < 0, group.knots.count > 1 {
        wholes[place] = Whole(group.knots, of: input)
        owner = Int32(input.base + place)
        place += 1
      }
      for k in group.knots { owners[Int(k)] = owner }
    }
  }

  /// Cuts ties, and says what is another whole by that.
  mutating func cut(_ ties: [Int]) -> [Move] {
    var concerned = Set<Int32>(), moves = [Move]()
    version = UUID()
    for t in ties where !isCut[t] {
      isCut[t] = true
      concerned.insert(owners[Int(input.ends[t].0)])
    }
    for owner in concerned.sorted() {
      let slot = Int(owner) - input.base, had = slot >= 0 ? wholes[slot] : nil
      let groups = hanging(had?.knots ?? owners.indices.filter { owners[$0] == owner }.map { Int32($0) })
      // Nothing came off.
      if groups.count == 1, groups[0].anchor == (slot >= 0 ? -1 : owner) { continue }
      let was = had.map { ($0.place, $0.turn) } ?? input.anchors[owner]!
      // The largest whole goes on in the place of the old one.
      let largest = slot < 0 ? nil : groups.indices.filter { groups[$0].anchor < 0 && groups[$0].knots.count > 1 }.max { (groups[$0].knots.count, $1) < (groups[$1].knots.count, $0) }
      for (g, group) in groups.enumerated() where group.anchor != owner {
        var next = group.anchor
        if next < 0, group.knots.count > 1 {
          let place = g == largest ? slot : wholes.indices.first { wholes[$0] == nil }!, new = Whole(group.knots, of: input)
          wholes[place] = new
          next = Int32(input.base + place)
          moves.append(Move(Int(next), new, from: Int(owner), was))
        } else if next < 0 {
          let knot = input.knots[Int(group.knots[0])]
          moves.append(Move(knot.body, mass: Float(knot.mass)))
        }
        for k in group.knots { owners[Int(k)] = next }
      }
      if slot >= 0, largest == nil {
        moves.append(Move(Int(owner), mass: 0))
        wholes[slot] = nil
      }
    }
    return moves
  }

  /// What still hangs together of some knots, given in their order: first what hangs on something that stands, then what hangs on nothing, always in the same order.
  private func hanging(_ knots: [Int32]) -> [(anchor: Int32, knots: [Int32])] {
    var isDone = [Bool](repeating: true, count: input.knots.count), all = [(anchor: Int32, knots: [Int32])](), anchored = [Int32: [Int32]]()
    for k in knots { isDone[Int(k)] = false }
    for k in knots {
      for t in input.ties(of: k) where !isCut[Int(t)] && input.ends[Int(t)].1 < 0 { anchored[-1 - input.ends[Int(t)].1, default: []].append(k) }
    }
    func reach(_ from: [Int32]) -> [Int32] {
      var found = [Int32]()
      for k in from where !isDone[Int(k)] {
        isDone[Int(k)] = true
        found.append(k)
      }
      var at = 0
      while at < found.count {
        let k = found[at]
        at += 1
        for t in input.ties(of: k) where !isCut[Int(t)] {
          let e = input.ends[Int(t)], other = e.0 == k ? e.1 : e.0
          guard other >= 0, !isDone[Int(other)] else { continue }
          isDone[Int(other)] = true
          found.append(other)
        }
      }
      return found.sorted()
    }
    for anchor in anchored.keys.sorted() {
      let found = reach(anchored[anchor]!)
      if !found.isEmpty { all.append((anchor, found)) }
    }
    for k in knots where !isDone[Int(k)] { all.append((-1, reach([k]))) }
    return all
  }

  /// The rows of the state that `n` bodies begin with (Bodies.h) that are others because these hang together: a whole goes on with the momentum of what is in it, and what is held has its mass below 0.
  func begin(_ bodies: [RigidBody], _ n: Int, _ set: (Int, R4) -> Void) {
    var ways = [Int: (place: R3, speed: R3, spin: R3)]()
    for (k, whole) in wholes.enumerated() {
      guard let whole else { continue }
      var speed = SIMD3<Double>.zero, spin = SIMD3<Double>.zero
      for knot in whole.knots.map({ input.knots[Int($0)] }) {
        speed += SIMD3<Double>(bodies[knot.body].settings.velocity) * knot.mass
        spin += SIMD3<Double>(bodies[knot.body].settings.angular) * knot.mass
      }
      let c = input.base + k, way = (place: whole.place, speed: R3(speed / Double(whole.mass)), spin: R3(spin / Double(whole.mass)))
      ways[c] = way
      set(c, R4(way.place, 1 / whole.mass))
      set(n + c, whole.turn.vector)
      set(2 * n + c, R4(way.speed, 0))
      set(3 * n + c, R4(way.spin, 0))
    }
    for (k, knot) in input.knots.enumerated() where owners[k] >= 0 {
      let i = knot.body, b = bodies[i], way = ways[Int(owners[k])]
      set(i, R4(b.position, -1 / b.settings.mass))
      set(2 * n + i, R4(way.map { $0.speed + cross($0.spin, b.position - $0.place) } ?? .zero, b.settings.friction))
      set(3 * n + i, R4(way?.spin ?? .zero, b.settings.restitution))
    }
  }
  /// All rows of `dims` (Bodies.h) that depend on what hangs together, of `n` bodies.
  func rows(_ n: Int, _ set: (Int, R4) -> Void) {
    for (k, knot) in input.knots.enumerated() {
      let i = knot.body, owner = Int(owners[k])
      guard owner >= 0 else {
        set(2 * n + i, R4(0, 0, 0, Float(i)))
        set(3 * n + i, R4(0, 0, 0, 1))
        continue
      }
      let (place, turn) = owner >= input.base ? (wholes[owner - input.base]!.place, wholes[owner - input.base]!.turn) : input.anchors[Int32(owner)]!
      let q = simd_quatf(ix: Float(knot.turn.imag.x), iy: Float(knot.turn.imag.y), iz: Float(knot.turn.imag.z), r: Float(knot.turn.real))
      set(2 * n + i, R4(turn.inverse.act(R3(knot.place) - place), Float(owner)))
      set(3 * n + i, (turn.inverse * q).normalized.vector)
    }
    for (k, whole) in wholes.enumerated() {
      guard let whole else { continue }
      let c = input.base + k
      set(c, R4(whole.size, whole.parts, 0, 1 / whole.mass))
      set(n + c, R4(1 / simd_max(whole.inertia, R3(repeating: 1e-12)), 0))
      // No hit breaks it as a group is broken.
      set(2 * n + c, R4(1e12, whole.mass, whole.unit, Float(c)))
      set(3 * n + c, whole.turn.vector)
    }
    for (body, anchor) in input.anchors { set(3 * n + Int(body), anchor.turn.vector) }
  }
}
