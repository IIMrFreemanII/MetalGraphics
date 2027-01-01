import Foundation
import simd

/// What pushes one body in one tick, as the shaders take it.
struct BodyPush {
  /// N·s, with the number of the body, and N·m·s.
  var impulse = R4.zero, turn = R4.zero
  /// How much faster it goes and turns beside that, in m/s and 1/s, whatever it weighs.
  var speed = R4.zero, spin = R4.zero
  init(_ body: Int) { impulse.w = Float(bitPattern: UInt32(body)) }
  var body: Int { Int(impulse.w.bitPattern) }
}

/// How a body that moves by itself goes in one tick, as the shaders take it.
struct BodyLead {
  /// Where it is at the end, with its number, and how it is turned there.
  let place, turn: R4
  /// In m/s and 1/s: 0 when it only turns up there.
  let speed, spin: R4
  init(_ body: Int, from a: BodyPlace, to b: BodyPlace) {
    (place, turn) = (R4(b.position, Float(bitPattern: UInt32(body))), b.rotation.normalized.vector)
    guard !b.jumps, a != .away else { (speed, spin) = (.zero, .zero); return }
    speed = R4((b.position - a.position) / BodySolver.tick, 0)
    guard a.rotation != b.rotation else { spin = .zero; return }
    // By the shorter way.
    let q = (b.rotation.normalized * a.rotation.normalized.inverse).vector, d = q.w < 0 ? -q : q, axis = R3(d.x, d.y, d.z), size = length(axis)
    spin = R4(axis * ((size > 1e-6 ? 2 * atan2(size, d.w) / size : 2) / BodySolver.tick), 0)
  }
}

/// Bodies as the shaders take them (Shaders/Bodies.h).
struct BodyInput {
  /// The numbers of the two bodies of a pair go into 32 bits.
  static let most = 65_536
  /// How many there are, with those that stand for a group or for what ties hold together after all others, and the first of these.
  let count, first: Int
  /// The groups that are held together.
  let bonds: [UUID]
  /// The bodies that stand for those that have a solver of their own.
  let guests: Range<Int>
  /// How they begin.
  let state: [R4]
  let dims: [R4], tags: [U4], geometry: [R4]
  /// `tags` as cloth has them: whatever counts as it is has its triangles there. Empty without cloth.
  let clothTags: [U4]
  /// The planes, then for each body where the list of those that it does not touch begins, and then these lists.
  let lists: [UInt32], planes: Int
  /// Joints that are solved one after the other. Those of a colour lie together, and share no body that moves.
  let joints: [R4], colors: [Range<Int>]
  /// Those that are solved at once.
  let links: LinkInput?
  /// The side of a cell of the middle size: the usual body fits into one.
  let cell: Float
  /// How many can move, and whether any bounces.
  let loose: Int, bounces: Bool
  /// Whether the points of a row go along with what they are on. They stay where they were at the start of the tick when all bodies are from before there was a number for rolling, and joints too.
  let goes: Bool
  /// Whether the ends of capsules go with them too: in all worlds that are not from before there were links.
  let ends: Bool
  /// Whether any body is met by its triangles, and any by the distances around it.
  let hasMeshes, hasFields: Bool
  var hasExact: Bool { hasMeshes || hasFields }
  /// What pushes them from outside, by tick.
  let pushes: [Int: [BodyPush]]
  /// What hangs together by ties at tick 0. Nil without ties.
  let wholes: BodyWholes?
  /// Nil without cloth.
  let cloth: ClothInput?

  private static let nothing: RigidSettings = {
    var s = RigidSettings(mass: 0)
    (s.group, s.mask) = (0, 0)
    return s
  }()
  /// `linked` solves all joints that hang together at once. `steps` is how many small steps a tick has.
  init(_ given: [RigidBody], ties: [BodyTie] = [], guests: [BodyGuest] = [], cloths: [BodyCloth] = [], linked: Bool = true, steps: Int = 4) throws {
    var cloth = try cloths.isEmpty ? nil : ClothInput(cloths, given, steps: steps)
    // The kernels need a body, and be it one that nothing meets.
    var bodies = given.isEmpty && !cloths.isEmpty ? [RigidBody(id: UUID(), shape: .sphere(0.001), position: [0, -50_000, 0], settings: Self.nothing)] : given
    // What holds points of a cloth weighs as much more.
    let carried = cloth?.carried ?? [:]
    for (i, load) in carried { bodies[i].settings.mass = ClothInput.weighed(bodies[i].settings.mass, carries: load.mass) }
    guard linked || !bodies.contains(where: { $0.settings.joints.contains(where: \.needsLinks) }) else { throw ComputeError.invalidBatch }
    // What a joint takes, or a group, no tie holds, and nothing that is part of a guest.
    let ids = Dictionary(bodies.enumerated().map { ($1.id, $0) }) { a, _ in a }, own = Set(guests.flatMap(\.bodies)), jointed = ties.isEmpty && guests.isEmpty ? [] : RigidInput.jointed(bodies, ids)
    guard guests.allSatisfy({ $0.isValid(among: bodies) }), own.count == guests.reduce(0, { $0 + $1.bodies.count }), own.isDisjoint(with: jointed) else { throw ComputeError.invalidBatch }
    // (What stands holds whatever hangs on it, but not in scenes that were saved before joints were solved at once.)
    let free = ties.isEmpty ? [] : (linked ? jointed.filter { bodies[$0].settings.mass > 0 } : jointed).union(bodies.indices.filter { bodies[$0].settings.bond.map { $0.tension == nil } == true && bodies[$0].settings.mass > 0 }).union(own)
    let knots = try ties.isEmpty ? [] : TieInput.knots(ties, bodies, free: free)
    let input = try RigidInput(bodies, most: Self.most, shares: true, guests: guests, room: knots.count / 2, turning: carried.mapValues(ClothInput.turning))
    let n = input.attributes.count, first = bodies.count
    (count, self.first, bonds, tags) = (n, first, input.bonds, input.attributes)
    self.guests = first + input.bonds.count..<first + input.bonds.count + guests.count
    // An empty list has no memory of its own.
    var geometry = input.geometry.isEmpty ? [.zero] : input.geometry
    // Cloth meets whatever counts as it is by its triangles, what is loose too, and a hull by those of what it stands for.
    var covers = [Int: BodyCover.Made](), seen = cloth == nil ? [] : input.attributes
    if cloth != nil {
      var placed = [ObjectIdentifier: UInt32](), same = [ExactShape: ExactShape]()
      func put(_ i: Int, _ what: AnyObject, _ rows: () throws -> [R4]) rethrows {
        if placed[ObjectIdentifier(what)] == nil {
          placed[ObjectIdentifier(what)] = UInt32(geometry.count)
          geometry += try rows()
        }
        (seen[i].x, seen[i].y) = (7, placed[ObjectIdentifier(what)]!)
      }
      for (i, b) in bodies.enumerated() {
        switch b.shape {
        case .exact(let shape):
          let one = same[shape] ?? shape
          same[shape] = one
          try put(i, one, one.surface)
        case .convex:
          guard let cover = b.cover, let made = cover.made else { continue }
          put(i, cover) { made.rows }
          covers[i] = made
        default: continue
        }
      }
    }
    self.geometry = geometry

    var state = input.state, dims = input.shapes, sizes = [Float]()
    for i in 0..<n {
      let shape = input.shapes[i], turning = input.shapes[n + i]
      var size = R3.zero, reach = i < first ? shape.z : 0
      if i < first {
        switch bodies[i].shape {
        case .plane: break
        case .sphere(let r): size.x = r
        case .capsule(let r, let h): size = [r, h, 0]
        case .box(let half): size = half
        case .convex(let points):
          size = points.reduce(.zero) { simd_max($0, simd_abs($1)) }
          // It is looked for by the box around both.
          if let cover = covers[i] { (size, reach) = (simd_max(size, cover.half), max(reach, cover.reach)) }
        case .exact(let shape): size = shape.half
        }
        if input.state[i].w != 0, shape.z > 0, !own.contains(i) { sizes.append(shape.z) }
      }
      dims[i] = R4(size, shape.w)
      dims[n + i] = R4(turning.x, turning.y, turning.z, reach)
    }
    dims += (0..<n).map { i in
      guard i < first else { return .zero }
      if case .exact(let shape) = bodies[i].shape { return R4(bodies[i].settings.rolling ?? 0, shape.cell, shape.apart, 0) }
      return R4(bodies[i].settings.rolling ?? 0, 0, 0, 0)
    }
    wholes = knots.isEmpty ? nil : BodyWholes(TieInput(ties, bodies, knots, base: n - knots.count / 2) { input.shapes[n + $0] })
    if let wholes {
      for (k, i) in knots.enumerated() { dims[4 * n + i].w = Float(k + 1) }
      wholes.rows(n) { dims[$0] = $1 }
      wholes.begin(bodies, n) { state[$0] = $1 }
    }
    let links = linked && input.jointCount > 0 ? try LinkInput(bodies, input, holders: Set(carried.keys)) : nil
    self.links = links
    if let links {
      for m in links.members { dims[4 * n + Int(m.x)].w = -Float(m.y) - 1 }
      cloth?.pass(cloths, bodies, links, tags: &seen)
    }
    (self.cloth, clothTags) = (cloth, seen)
    (self.state, self.dims) = (state, dims)
    let exact = bodies.compactMap { if case .exact(let shape) = $0.shape { shape } else { nil } }
    (hasMeshes, hasFields) = (exact.contains { !$0.isLoose }, exact.contains { $0.isLoose })
    ends = linked
    goes = linked || !exact.isEmpty || bodies.contains { $0.settings.rolling != nil }
    sizes.sort()
    cell = max(1e-4, 1.02 * 2 * ((sizes.isEmpty ? 0.5 : sizes[sizes.count / 2]) + 0.002))
    loose = sizes.count
    bounces = bodies.contains { $0.settings.restitution > 0 }

    let flat = (0..<first).filter { input.attributes[$0].x == 0 }
    var apart = [Int: Set<UInt32>](), taken = [Int: Set<Int>](), byColor = [[Int]](), touching = Set<SIMD2<Int>>()
    for guest in guests {
      for a in guest.bodies {
        for b in guest.passes {
          apart[a, default: []].insert(UInt32(b))
          apart[b, default: []].insert(UInt32(a))
        }
      }
    }
    for k in 0..<input.jointCount {
      let ids = input.joints[6 * k], a = Int(ids.x), b = Int(ids.y)
      if ids.w == 0 {
        apart[a, default: []].insert(UInt32(b))
        apart[b, default: []].insert(UInt32(a))
      } else { touching.insert(SIMD2(min(a, b), max(a, b))) }
      if links != nil { continue }
      let movers = [a, b].filter { input.state[$0].w != 0 }
      var c = 0
      while movers.contains(where: { taken[$0]?.contains(c) ?? false }) { c += 1 }
      for i in movers { taken[i, default: []].insert(c) }
      if c == byColor.count { byColor.append([]) }
      byColor[c].append(k)
    }
    for (a, b) in links?.apart ?? [] where !touching.contains(SIMD2(a, b)) {
      apart[a, default: []].insert(UInt32(b))
      apart[b, default: []].insert(UInt32(a))
    }
    planes = flat.count
    var lists = flat.map { UInt32($0) }, partners = [UInt32]()
    let begin = flat.count + n + 1
    for i in 0..<n {
      lists.append(UInt32(begin + partners.count))
      if let own = apart[i] { partners += own.sorted() }
    }
    lists.append(UInt32(begin + partners.count))
    self.lists = lists + partners
    var ranges = [Range<Int>](), sorted = [R4]()
    for one in byColor {
      ranges.append(sorted.count / 6..<sorted.count / 6 + one.count)
      for k in one { sorted += input.joints[6 * k..<6 * k + 6] }
    }
    (joints, colors) = (sorted, ranges)

    var pushes = [Int: [BodyPush]]()
    for (i, b) in bodies.enumerated() {
      var own = [Int: BodyPush]()
      for e in b.settings.impulses {
        var push = own[e.tick] ?? BodyPush(i)
        push.impulse += R4(e.impulse, 0)
        push.turn += R4(cross(e.lever, e.impulse), 0)
        own[e.tick] = push
      }
      for (tick, push) in own { pushes[tick, default: []].append(push) }
    }
    self.pushes = pushes
  }
}
