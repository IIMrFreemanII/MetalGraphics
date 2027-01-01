#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// Bodies that joints hold together, as the shaders take them (Shaders/Links.metal): all joints of a small step are solved at once.
struct LinkInput {
  /// Eight rows of four numbers a joint, the last of whole ones.
  let rows: [R4]
  /// The bodies that move and have joints, in the order of their numbers, and for each its number, its node, and where its joints begin in `holds` and how many these are.
  let bodies: [Int], members: [U4]
  /// What each node hangs together with, from 0 on, with `holds` where it is a body that holds cloth; and how many of these there are.
  let wholes: [UInt32], wholeCount: Int
  /// The joints of each body, twice their number and 1 more where it is their second.
  let holds: [UInt32]
  let plan: LinkPlan
  /// Whose each joint is.
  let owners: [BodyJoint]
  let hasMotors: Bool, snaps: Bool
  /// Two that hang together and lie in each other from the beginning on never touch, or what holds them and what pushes them apart would go on for ever.
  let apart: [(Int, Int)]
  var count: Int { owners.count }
  /// What is kept of them from tick to tick, in rows of four numbers: what each joint pushes with, how much loads each body, and beside cloth what that pushed and twisted each body with.
  func kept(besideCloth: Bool) -> Int { 4 * count + (besideCloth ? 3 : 1) * bodies.count }
  static let row = 8

  /// `input` has the joints of all `bodies` in their order; `holders` are the bodies that hold cloth.
  init(_ bodies: [RigidBody], _ input: RigidInput, holders: Set<Int> = []) throws {
    let n = input.attributes.count, joints = bodies.flatMap(\.settings.joints)
    owners = bodies.enumerated().flatMap { i, b in b.settings.joints.indices.map { BodyJoint(i, $0) } }
    let pairs = owners.indices.map { SIMD2(Int(input.joints[6 * $0].x), Int(input.joints[6 * $0].y)) }
    let all = Set(pairs.flatMap { [$0.x, $0.y] }).filter { input.state[$0].w > 0 }.sorted()
    let number = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1, Int32($0)) })
    let plan = try LinkPlan(pairs.map { SIMD2(number[$0.x] ?? -1, number[$0.y] ?? -1) }, bodies: all.count)
    (self.bodies, self.plan) = (all, plan)

    // How much hangs together, by its first joint.
    var weighs = [Float](repeating: 0, count: (plan.wholes.max() ?? -1) + 1), whole = [Int](repeating: 0, count: all.count)
    for (k, pair) in pairs.enumerated() { for i in [pair.x, pair.y] { if let b = number[i] { whole[Int(b)] = plan.wholes[k] } } }
    for (b, i) in all.enumerated() { weighs[whole[b]] += 1 / input.state[i].w }
    var wholes = [UInt32](repeating: 0, count: plan.nodes.count)
    for (k, node) in plan.joints.enumerated() { wholes[Int(node.x)] = UInt32(plan.wholes[k]) }
    for (b, i) in all.enumerated() { wholes[Int(plan.bodies[b])] = UInt32(whole[b]) | (holders.contains(i) ? 1 << 31 : 0) }
    (self.wholes, wholeCount) = (wholes, weighs.count)

    var rows = [R4](), holds = [[UInt32]](repeating: [], count: all.count)
    for (k, j) in joints.enumerated() {
      let old = Array(input.joints[6 * k..<6 * k + 6]), kind = old[0].z, turns = j.kind == .hinge || j.kind == .cone
      let length = j.length ?? old[1].w
      // A whole turn either way is no limit.
      var ends = turns && j.lower <= -.pi && j.upper >= .pi ? SIMD2(-Self.far, Self.far) : SIMD2(j.lower, j.upper)
      if j.kind == .distance { ends = j.isSlack == true ? [-Self.far, length] : j.effort > 0 ? [max(0, length + j.lower), max(0, length + j.upper)] : [length, length] }
      if j.kind == .spring { ends = [length, length] }
      rows += [R4(old[0].x, old[0].y, kind, weighs[plan.wholes[k]]), R4(j.anchor, Float(plan.wholes[k])), R4(j.otherAnchor, j.effort), old[3], old[4], R4(ends.x, ends.y, j.swing ?? Self.far, 0),
               R4(j.stiffness ?? 0, j.damping ?? 0, j.stretch ?? 0, j.snapsAt ?? 0), unsafeBitCast(plan.joints[k], to: R4.self)]
      for (side, i) in [pairs[k].x, pairs[k].y].enumerated() { if let b = number[i] { holds[Int(b)].append(UInt32(2 * k + side)) } }
    }
    var begin = 0
    members = all.indices.map { b in
      defer { begin += holds[b].count }
      return U4(UInt32(all[b]), plan.bodies[b], UInt32(begin), UInt32(holds[b].count))
    }
    (self.rows, self.holds) = (rows, holds.flatMap { $0 })
    (hasMotors, snaps) = (joints.contains { $0.effort > 0 }, joints.contains { $0.snapsAt != nil })
    apart = Self.within(bodies, pairs, plan.wholes, number, whole)
    precondition(rows.count == Self.row * joints.count && n < BodyInput.most + 1)
    // The shaders have 18 bits for the number of one that gives way.
    guard joints.count < 1 << 18 else { throw ComputeError.failed("There can be \(1 << 18) joints in a scene.") }
  }
  /// For the shaders, which know no endless number.
  private static let far: Float = 1e30

  /// The pairs of what hangs together that lie in each other at the beginning.
  private static func within(_ bodies: [RigidBody], _ pairs: [SIMD2<Int>], _ wholes: [Int], _ number: [Int: Int32], _ whole: [Int]) -> [(Int, Int)] {
    var parts = [[Int]](repeating: [], count: (wholes.max() ?? -1) + 1)
    for (i, b) in number { parts[whole[Int(b)]].append(i) }
    // What stands is part of all that hangs on it.
    for (k, pair) in pairs.enumerated() { for i in [pair.x, pair.y] where number[i] == nil { parts[wholes[k]].append(i) } }
    var all = [(Int, Int)]()
    for part in parts {
      let cores = Set(part).sorted().compactMap { i -> (body: Int, form: ShapeCore, core: ShapeCore?)? in
        ShapeCore(bodies[i]).map { (i, $0, number[i] == nil ? nil : ShapeCore(bodies[i], isCore: true)) }
      }
      // Along the way that they lie farthest apart.
      let middles = cores.map(\.form.place), least = middles.reduce(middles.first ?? .zero, simd_min), most = middles.reduce(middles.first ?? .zero, simd_max), wide = most - least
      let axis = wide.x >= max(wide.y, wide.z) ? 0 : wide.y >= wide.z ? 1 : 2
      let sorted = cores.sorted { ($0.form.place[axis] - $0.form.reach, $0.body) < ($1.form.place[axis] - $1.form.reach, $1.body) }
      for (k, a) in sorted.enumerated() {
        for b in sorted[(k + 1)...] {
          guard b.form.place[axis] - b.form.reach < a.form.place[axis] + a.form.reach else { break }
          // A rope that hangs down along a wall lies in it by half of how thick it is, and is pushed out: with what stands only the middle of the other counts.
          let isIn = switch (a.core, b.core) {
          case (nil, nil): false
          case (let core?, nil): core.meets(b.form)
          case (nil, let core?): core.meets(a.form)
          default: a.form.meets(b.form)
          }
          if isIn { all.append((min(a.body, b.body), max(a.body, b.body))) }
        }
      }
    }
    return all
  }
}

/// What joints that are solved at once need on the GPU (Shaders/Links.metal).
struct LinkRoom {
  /// Of a node, of a link, and of what a joint says in a small step, in bytes.
  static let node = 192, link = 144, said = 96
  let input: LinkInput
  let joints, members, holds, order, later, targets, takes: any MTLBuffer
  /// Two rows for each round: the first of its nodes, how many these are and the most links that one has; the first of what takes something in it, how many of these are nodes, and how many these are. Then one with
  /// the rounds that one group of threads does.
  let rounds: any MTLBuffer
  let light, sums, nodes, links, said: any MTLBuffer
  /// For all that hangs together, which joint of it was pulled at hardest by what it bears. There are no more of these than joints.
  let worst: any MTLBuffer
  /// Beside cloth (Shaders/Weave.metal): what that pulled each body with in a small step; how many nodes, bodies and rounds there are; what each node hangs together with, and which of that feels the cloth.
  struct Woven { let pulled, count, wholes, awake: any MTLBuffer }
  let woven: Woven?
  var all: [any MTLBuffer] { [joints, members, holds, order, later, targets, takes, rounds, light, sums, nodes, links, said, worst] + (woven.map { [$0.pulled, $0.count, $0.wholes, $0.awake] } ?? []) }
}

/// The form of a body, a little smaller than it is, for whether it lies in another one and not only on it.
struct ShapeCore {
  let place: R3
  /// The farthest that it reaches from its middle.
  let reach: Float
  /// Round about points: the middle of a ball, the two ends of a capsule. Else its corners.
  private let points: [R3], round: Float
  /// `isCore` takes the axis of a capsule and the middle of everything else. Nil for what has no form that points could tell: a plane, and what is met as it is, with holes and hollows.
  init?(_ body: RigidBody, isCore: Bool = false) {
    var own: [R3], round: Float = 0
    switch body.shape {
    case .plane, .exact: return nil
    case .sphere(let r): (own, round) = ([.zero], r)
    case .capsule(let r, let h): (own, round) = ([[0, -h, 0], [0, h, 0]], r)
    case .box(let half): own = isCore ? [.zero] : (0..<8).map { R3($0 & 1 == 0 ? -half.x : half.x, $0 & 2 == 0 ? -half.y : half.y, $0 & 4 == 0 ? -half.z : half.z) }
    case .convex(let points): own = isCore ? [.zero] : points
    }
    own = own.map { 0.98 * $0 }
    self.round = isCore ? 0 : 0.98 * round
    place = body.position
    points = own.map { body.rotation.act($0) + body.position }
    reach = own.map { simd_length($0) }.max()! + self.round
  }
  /// What lies between these places, and so far around it.
  init(_ corners: [R3], round: Float) {
    let middle = corners.reduce(.zero, +) / Float(corners.count)
    (place, points, self.round) = (middle, corners, round)
    reach = corners.map { simd_distance($0, middle) }.max()! + round
  }
  func meets(_ other: ShapeCore) -> Bool {
    let room = round + other.round
    if simd_distance(place, other.place) >= reach + other.reach { return false }
    // The nearest point to nought of all that lies between any two of theirs (Gilbert, Johnson and Keerthi).
    func far(_ d: R3) -> R3 { points.max { dot($0, d) < dot($1, d) }! - other.points.max { dot($0, -d) < dot($1, -d) }! }
    var simplex = [far(place - other.place == .zero ? [0, 1, 0] : other.place - place)], near = simplex[0]
    for _ in 0..<32 {
      let l = simd_length_squared(near)
      if l < 1e-12 { return true }
      let next = far(-near)
      // Nothing is nearer than this.
      if l - dot(next, near) <= 1e-5 * l || simplex.contains(next) { break }
      simplex.append(next)
      guard let (least, point) = Self.nearest(simplex) else { return true }
      (simplex, near) = (least, point)
    }
    return simd_length(near) < room
  }
  /// The point of a simplex that is nearest to nought, and the corners that it lies between. Nil when nought is in it.
  private static func nearest(_ all: [R3]) -> ([R3], R3)? {
    func one(_ a: R3) -> ([R3], R3) { ([a], a) }
    func two(_ a: R3, _ b: R3) -> ([R3], R3) {
      let d = b - a, l = length_squared(d), t = l > 0 ? -dot(a, d) / l : 0
      return t <= 0 ? one(a) : t >= 1 ? one(b) : ([a, b], a + t * d)
    }
    func best(_ list: [([R3], R3)]) -> ([R3], R3) { list.min { length_squared($0.1) < length_squared($1.1) }! }
    func three(_ a: R3, _ b: R3, _ c: R3) -> ([R3], R3) {
      let n = cross(b - a, c - a), l = length_squared(n)
      let isIn = l > 1e-20 && dot(cross(b - a, -a), n) >= 0 && dot(cross(c - b, -b), n) >= 0 && dot(cross(a - c, -c), n) >= 0
      return isIn ? ([a, b, c], n * (dot(a, n) / l)) : best([two(a, b), two(b, c), two(c, a)])
    }
    switch all.count {
    case 1: return one(all[0])
    case 2: return two(all[0], all[1])
    case 3: return three(all[0], all[1], all[2])
    default:
      let sides = [(0, 1, 2, 3), (0, 1, 3, 2), (0, 2, 3, 1), (1, 2, 3, 0)]
      let isIn = sides.allSatisfy { a, b, c, d in
        let n = cross(all[b] - all[a], all[c] - all[a]), own = dot(all[d] - all[a], n)
        return abs(own) > 1e-20 && dot(-all[a], n) * own >= 0
      }
      return isIn ? nil : best(sides.map { three(all[$0.0], all[$0.1], all[$0.2]) })
    }
  }
}
