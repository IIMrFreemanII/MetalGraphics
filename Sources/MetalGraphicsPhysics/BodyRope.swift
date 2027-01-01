import Foundation
import simd

/// A rope, a cable or a line as solid bodies: short round links one after another, each joined to the one before it by a ball that goes back to how it lay as hard as the rope is stiff.
public struct BodyRope: Sendable {
  /// Where one link meets the next, with both ends. A closed one goes on from the last of them to the first.
  public let joints: [SIMD3<Float>]
  public let isClosed: Bool, radius: Float
  /// The links. Where one is joined to the one before it, that is the first of its joints.
  public private(set) var bodies: [RigidBody]
  /// Half the length of each link, and how it is turned at each of its stations at the beginning.
  private let halves: [Float], first: [SIMD4<Float>]

  /// How heavy a metre of rope is, in kg, by its radius: what rope of nylon or hemp weighs, with the air between its strands. Steel cable weighs six times as much.
  public static func weight(radius: Float) -> Float { 800 * .pi * radius * radius }
  /// What it takes to bend a soft one, in N·m². Its strands slide on each other, so it is some hundred times less than for a rod of what they are made of.
  public static func stiffness(radius: Float) -> Float { 5e6 * bends(radius) }
  /// The second moment of area of a round section.
  private static func bends(_ radius: Float) -> Float { .pi / 4 * radius * radius * radius * radius }
  /// How many links a rope has: each is about five times as long as the rope's radius, and there are no more than 300 unless somebody asks for it. None is shorter than the rope is thick. Those of a string thinner than 4 mm are
  /// longer, so that each weighs a tenth of a gram, as long as there are at least 16: the lighter a link is, the more a load makes the string longer.
  public static func count(length: Float, radius: Float, asked: Int? = nil) -> Int {
    let most = max(4, Int(min(length / (2 * radius), 4096))), each = max(5 * radius, length / 300, min(Self.light / weight(radius: radius), length / 16))
    return min(max(asked ?? Int((length / each).rounded()), 4), most)
  }
  /// In kg: what a link should weigh, and the least that one may.
  private static let light: Float = 1e-4, lightest: Float = 1e-5

  /// `joints` are where links meet, as `RopeLine.even` gives them. `settings.rope` says what it is like and what it weighs; both ends are loose until they are tied.
  public init(through joints: [SIMD3<Float>], isClosed: Bool = false, radius: Float, settings: RigidSettings) {
    let n = isClosed ? joints.count : joints.count - 1
    precondition(n >= 1)
    let ways = (0..<n).map { joints[($0 + 1) % joints.count] - joints[$0] }, lengths = ways.map { max(simd_length($0), 1e-6) }, whole = lengths.reduce(0, +), each = whole / Float(n)
    let rope = settings.rope ?? RigidRope(), weight = rope.weight ?? Self.weight(radius: radius), section = Self.bends(radius), stiffness = rope.stiffness ?? Self.stiffness(radius: radius)
    let middle = (0..<n).reduce(R3.zero) { $0 + (joints[$1] + ways[$1] / 2) * lengths[$1] } / whole
    var own = settings
    (own.proxy, own.rope, own.bond, own.pieces, own.joints, own.impulses) = (.automatic, nil, nil, nil, [], [])
    var bodies = [RigidBody](), way = R3(0, 1, 0), turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    bodies.reserveCapacity(n)
    for i in 0..<n {
      // It turns no more than the line does.
      let next = ways[i] / lengths[i]
      turn = (Self.turn(way, next) * turn).normalized
      way = next
      let share = lengths[i] / whole, place = joints[i] + ways[i] / 2
      own.mass = min(max(weight * lengths[i], Self.lightest), 1e6)
      own.velocity = settings.velocity + simd_cross(settings.angular, place - middle)
      own.impulses = settings.impulses.filter { $0.lever == .zero }.map { RigidImpulse(tick: $0.tick, impulse: $0.impulse * share) }
      bodies.append(RigidBody(shape: .capsule(radius: radius, halfLength: lengths[i] / 2), position: place, rotation: turn, settings: own))
    }
    // One that comes at some point hits the link that is there.
    for hit in settings.impulses where hit.lever != .zero {
      let point = middle + hit.lever, near = bodies.indices.min { simd_distance_squared(bodies[$0].position, point) < simd_distance_squared(bodies[$1].position, point) }!
      bodies[near].settings.impulses.append(RigidImpulse(tick: hit.tick, impulse: hit.impulse, lever: point - bodies[near].position))
    }
    for i in (isClosed ? 0 : 1)..<n {
      let before = (i + n - 1) % n
      var joint = RigidJoint(target: bodies[before].id, kind: .ball, anchor: [0, -lengths[i] / 2, 0], otherAnchor: [0, lengths[before] / 2, 0])
      joint.stiffness = stiffness / each
      // What it loses by bending: so much that short waves die down within a second, and that it does not hang as in honey.
      joint.damping = (Self.drag * section + Self.springs * stiffness) / each
      joint.stretch = min(1, each / (Self.pulls * .pi * radius * radius))
      joint.snapsAt = rope.snapsAt
      bodies[i].settings.joints.append(joint)
    }
    (self.joints, self.isClosed, self.radius, self.bodies) = (joints, isClosed, radius, bodies)
    halves = lengths.map { $0 / 2 }
    first = Self.laid(bodies.map { R4($0.position, 0) }, bodies.map(\.rotation.vector), halves, isClosed, []).turns
  }
  /// In Pa·s, and in s: a stiff one swings back and forth for a while.
  private static let drag: Float = 1.25e5, springs: Float = 0.005
  /// How hard it is to make it longer, in Pa of its section: 1 GPa, as nylon.
  private static let pulls: Float = 1e9

  /// The shortest turn from one way to another.
  private static func turn(_ a: R3, _ b: R3) -> simd_quatf {
    guard simd_dot(a, b) < -0.99999 else { return simd_quatf(from: a, to: b) }
    return simd_quatf(angle: .pi, axis: simd_normalize(simd_cross(a, abs(a.x) < 0.9 ? [1, 0, 0] : [0, 1, 0])))
  }

  public enum End: Sendable { case first, last }
  /// Ties an end to a body, `at` a place in that one's own space.
  public mutating func tie(_ end: End, to target: UUID, at place: SIMD3<Float>) {
    precondition(!isClosed)
    let i = end == .first ? 0 : bodies.count - 1, half = simd_distance(joints[i], joints[i + 1]) / 2
    var joint = RigidJoint(target: target, kind: .ball, anchor: [0, end == .first ? -half : half, 0], otherAnchor: place)
    let like = bodies[1].settings.joints[0]
    (joint.damping, joint.stretch, joint.snapsAt) = (like.damping, like.stretch, like.snapsAt)
    bodies[i].settings.joints.append(joint)
  }
  /// What holds an end in its place: nothing touches it.
  public static func nail(at place: SIMD3<Float>) -> RigidBody {
    var settings = RigidSettings(mass: 0)
    settings.mask = 0
    return RigidBody(shape: .sphere(0.001), position: place, settings: settings)
  }

  /// Which of `joints` one is, by the link that it belongs to and its place among the joints of that: where it holds the next link, or an end what that is tied to.
  public func number(_ joint: BodyJoint) -> Int { joint.index == 0 && (joint.body > 0 || isClosed) ? joint.body : joint.body == 0 ? 0 : bodies.count }

  /// How many places along each link what is drawn of it goes by: both ends, and three between them.
  public static let stations = 5
  /// Those places while the links lie between `joints`, as they do at the beginning. It is the same whether all is turned, moved, mirrored or as large along each axis before or after it.
  public static func stations(through joints: [SIMD3<Float>], isClosed: Bool = false) -> [SIMD3<Float>] {
    let n = isClosed ? joints.count : joints.count - 1
    var turns = [R4](), way = R3(0, 1, 0), turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    let ways = (0..<n).map { joints[($0 + 1) % joints.count] - joints[$0] }, half = ways.map { simd_length($0) / 2 }
    for i in 0..<n {
      let next = half[i] > 0 ? ways[i] / (2 * half[i]) : way
      turn = (Self.turn(way, next) * turn).normalized
      way = next
      turns.append(turn.vector)
    }
    return laid((0..<n).map { R4(joints[$0] + ways[$0] / 2, 0) }, turns, half, isClosed, []).places.map { R3($0.x, $0.y, $0.z) }
  }

  /// For each link its `stations`: where they are now, and what turns there what was turned by `turn` at the beginning. They are on a line through all joints that has no kink where a joint holds,
  /// so the rope is round however few links it has. `middles` and `turns` are those of the links, and `parted` says which `joints` hold no longer.
  public func frames(_ middles: [SIMD4<Float>], _ turns: [SIMD4<Float>], _ turn: simd_quatf, parted: Set<Int> = []) -> (places: [SIMD4<Float>], turns: [SIMD4<Float>]) {
    precondition(middles.count == bodies.count && turns.count == bodies.count)
    var now = Self.laid(middles, turns, halves, isClosed, parted)
    for k in now.turns.indices { now.turns[k] = (simd_quatf(vector: now.turns[k]) * simd_quatf(vector: first[k]).inverse * turn).vector }
    return now
  }
  /// The places of all stations, and turns that take y along the line there and else follow the links.
  private static func laid(_ middles: [R4], _ turns: [R4], _ half: [Float], _ isClosed: Bool, _ parted: Set<Int>) -> (places: [R4], turns: [R4]) {
    let n = middles.count, up = R3(0, 1, 0)
    // `way` is nil where nothing holds it.
    struct Side { var place: R3, turn: simd_quatf, way: R3? = nil }
    var begins = [Side](), ends = [Side](), ways = [R3]()
    for i in 0..<n {
      let q = simd_quatf(vector: turns[i]), way = q.act(up), m = R3(middles[i].x, middles[i].y, middles[i].z)
      begins.append(Side(place: m - way * half[i], turn: q))
      ends.append(Side(place: m + way * half[i], turn: q))
      ways.append(way)
    }
    for i in (isClosed ? 0 : 1)..<n where !parted.contains(i) {
      let before = (i + n - 1) % n, sum = ways[before] + ways[i], size = simd_length(sum)
      // Halfway between the two, but for a rope that is folded back onto itself.
      let place = (ends[before].place + begins[i].place) / 2
      (ends[before].place, begins[i].place) = (place, place)
      guard size > 0.01 else { continue }
      let a = ends[before].turn.vector, b = begins[i].turn.vector, both = a + (simd_dot(a, b) < 0 ? -b : b), way = sum / size
      let turn = along(way, simd_length(both) > 1e-3 ? simd_quatf(vector: simd_normalize(both)) : begins[i].turn)
      ends[before] = Side(place: place, turn: turn, way: way)
      begins[i] = Side(place: place, turn: turn, way: way)
    }
    var places = [R4](), laid = [R4]()
    places.reserveCapacity(stations * n)
    laid.reserveCapacity(stations * n)
    for i in 0..<n {
      let a = begins[i], b = ends[i], chord = b.place - a.place, long = max(simd_length(chord), 1e-9), straight = chord / long
      // So long that links around a circle make that circle.
      func even(_ way: R3) -> R3 { way * (2 / (1 + max(0, simd_dot(way, straight)))) }
      // An end that nothing holds does not bend.
      let from = a.way.map(even) ?? b.way.map { (3 * straight - even($0)) / 2 } ?? straight, to = b.way.map(even) ?? a.way.map { (3 * straight - even($0)) / 2 } ?? straight
      let own = turns[i], first = simd_dot(a.turn.vector, own) < 0 ? -a.turn.vector : a.turn.vector, last = simd_dot(b.turn.vector, own) < 0 ? -b.turn.vector : b.turn.vector
      for k in 0..<stations {
        let s = Float(k) / Float(stations - 1), t = 1 - s
        if k == 0 || k == stations - 1 {
          let side = k == 0 ? a : b
          places.append(R4(side.place, 0))
          laid.append((side.way == nil ? along(simd_normalize(k == 0 ? from : to), side.turn) : side.turn).vector)
          continue
        }
        let bend = from * (t * t * s) - to * (s * s * t), place = a.place * (t * t * (1 + 2 * s)) + b.place * (s * s * (1 + 2 * t)) + bend * long
        let goes = straight * (6 * s * t) + from * (t * (1 - 3 * s)) + to * (s * (3 * s - 2)), size = simd_length(goes)
        let mixed = simd_quatf(vector: simd_normalize(first * (t * t) + own * (2 * s * t) + last * (s * s)))
        places.append(R4(place, 0))
        laid.append(along(size > 1e-3 ? goes / size : straight, mixed).vector)
      }
    }
    return (places, laid)
  }
  /// The turn nearest to `q` that takes y along a way.
  private static func along(_ way: R3, _ q: simd_quatf) -> simd_quatf { (turn(q.act([0, 1, 0]), way) * q).normalized }
}

/// Lines that ropes lie along.
public enum RopeLine {
  public static func length(_ line: [SIMD3<Float>], isClosed: Bool = false) -> Float {
    guard line.count > 1 else { return 0 }
    return (1..<line.count).reduce(isClosed ? simd_distance(line[line.count - 1], line[0]) : 0) { $0 + simd_distance(line[$1 - 1], line[$1]) }
  }

  /// So many places along a line, from its beginning to its end, each as far along it from the last as the next: one more than there are `pieces` between them, or as many for a closed one.
  public static func even(_ line: [SIMD3<Float>], isClosed: Bool = false, pieces: Int) -> [SIMD3<Float>] {
    precondition(line.count > 1 && pieces > 0)
    let all = (isClosed ? line + [line[0]] : line).map { SIMD3<Double>($0) }
    var along = [0.0]
    for i in 1..<all.count { along.append(along[i - 1] + simd_distance(all[i - 1], all[i])) }
    var made = [SIMD3<Float>](), i = 1
    made.reserveCapacity(pieces + 1)
    for k in 0..<(isClosed ? pieces : pieces + 1) {
      if k == pieces { made.append(line[line.count - 1]); continue }
      let s = along[along.count - 1] * Double(k) / Double(pieces)
      while i < all.count - 1, along[i] < s { i += 1 }
      let step = along[i] - along[i - 1]
      made.append(SIMD3<Float>(all[i - 1] + (all[i] - all[i - 1]) * (step > 0 ? min(max((s - along[i - 1]) / step, 0), 1) : 0)))
    }
    return made
  }

  /// The line in which a rope hangs between two places by its weight, when it does not stretch and is easy to bend. Places are closer together where it turns. One that is no longer than the way is
  /// straight. `wide` is how far apart its two halves stay at least when both ends are above each other.
  public static func hanging(from a: SIMD3<Float>, to b: SIMD3<Float>, length: Float, places count: Int = 9, wide: Float = 0) -> [SIMD3<Float>] {
    precondition(count > 2)
    let from = SIMD3<Double>(a), way = SIMD3<Double>(b) - from, L = Double(length), rise = way.y, over = (way.x * way.x + way.z * way.z).squareRoot()
    func done(_ at: (Int) -> SIMD3<Double>) -> [SIMD3<Float>] { (0..<count).map { $0 == 0 ? a : $0 == count - 1 ? b : SIMD3<Float>(at($0)) } }
    let slack = L * L - rise * rise - over * over
    guard slack > 1e-6 * L * L else { return done { from + way * (Double($0) / Double(count - 1)) } }
    let d = max(over, 1e-3 * L), side = over > 1e-9 ? SIMD3(way.x, 0, way.z) / over : [1, 0, 0], ratio = max((L * L - rise * rise).squareRoot() / d, 1 + 1e-9)
    // 2a·sinh(d / 2a) is as long as the rope with its ends on one height: x = d / 2a, by halving, for sinh(x) / x only grows.
    var low = 0.0, high = 1.0
    func grows(_ x: Double) -> Double { x < 1e-4 ? 1 + x * x / 6 : sinh(x) / x }
    while grows(high) < ratio { high *= 2 }
    for _ in 0..<100 { let x = (low + high) / 2; if grows(x) < ratio { low = x } else { high = x } }
    let x = (low + high) / 2, size = d / (2 * x)
    // Counted from the lowest place of the whole line, wherever the ends are.
    let begin = (rise / tanh(x) - L) / 2, deep = (size * size + begin * begin).squareRoot(), left = size * asinh(begin / size)
    let first = atan(begin / size), turns = atan((begin + L) / size) - first, gap = max(0, Double(wide) - over) / 2
    return done { k in
      let goal = Double(k) / Double(count - 1)
      var low = 0.0, high = L
      for _ in 0..<60 {
        let s = (low + high) / 2, part = (s / L + (atan((begin + s) / size) - first) / turns) / 2
        if part < goal { low = s } else { high = s }
      }
      let s = (low + high) / 2, t = begin + s, part = s / L
      let across = (size * asinh(t / size) - left) * over / d - gap * sin(2 * .pi * part)
      return from + side * across + SIMD3(0, (size * size + t * t).squareRoot() - deep, 0)
    }
  }
}
