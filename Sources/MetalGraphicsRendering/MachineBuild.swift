import Foundation
import MetalGraphicsMachines
import simd

/// A solid's volume, and the integrals of position and its square over it.
struct Moments: Sendable {
  var volume = 0.0
  var first = SIMD3<Double>.zero
  var second = simd_double3x3(0)

  static func outer(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> simd_double3x3 { simd_double3x3(a * b.x, a * b.y, a * b.z) }
  /// One across, about its middle.
  static let box = Moments(volume: 1, second: simd_double3x3(diagonal: SIMD3(repeating: 1.0 / 12)))
  static let ball = Moments(volume: .pi / 6, second: simd_double3x3(diagonal: SIMD3(repeating: .pi / 6 * 0.05)))

  /// Nil when the surface does not close.
  static func of(_ mesh: SceneMesh) -> Moments? {
    var out = Moments(), face = SIMD3<Double>.zero, size = 0.0
    mesh.positions.withUnsafeBufferPointer { p in
      mesh.indices.withUnsafeBufferPointer { k in
        for i in stride(from: 0, to: k.count, by: 3) {
          let a = SIMD3<Double>(p[Int(k[i])]), b = SIMD3<Double>(p[Int(k[i + 1])]), c = SIMD3<Double>(p[Int(k[i + 2])])
          let area = simd_cross(b - a, c - a)
          face += area
          size += simd_length(area)
          let v = simd_dot(a, simd_cross(b, c)) / 6, sum = a + b + c
          out.volume += v
          out.first += v / 4 * sum
          out.second += v / 20 * (outer(a, a) + outer(b, b) + outer(c, c) + outer(sum, sum))
        }
      }
    }
    // The areas of a closed surface, each with its direction, add up to nothing.
    guard size > 0, simd_length(face) < 2e-3 * size else { return nil }
    if out.volume < 0 { out = Moments(volume: -out.volume, first: -out.first, second: -1 * out.second) }
    return out
  }
  func placed(_ frame: Frame, size: V3) -> Moments {
    let turn = simd_float3x3(frame.q)
    let a = simd_double3x3(turn.columns.0.double * Double(size.x), turn.columns.1.double * Double(size.y), turn.columns.2.double * Double(size.z))
    let t = frame.p.double, scale = Double(size.x * size.y * size.z)
    let f = a * first, moved = a * second * a.transpose + Self.outer(f, t) + Self.outer(t, f) + volume * Self.outer(t, t)
    return Moments(volume: volume * scale, first: (f + volume * t) * scale, second: scale * moved)
  }
  static func += (a: inout Moments, b: Moments) {
    a.volume += b.volume
    a.first += b.first
    a.second += b.second
  }
  static func * (a: Double, b: Moments) -> Moments { Moments(volume: a * b.volume, first: a * b.first, second: a * b.second) }
  /// As a mass: its centre, and the inertia about it.
  var body: (mass: Double, center: SIMD3<Double>, inertia: simd_double3x3) {
    guard volume > 0 else { return (0, .zero, simd_double3x3(0)) }
    let c = first / volume, m = second - volume * Self.outer(c, c)
    let trace = m.columns.0.x + m.columns.1.y + m.columns.2.z
    return (volume, c, trace * matrix_identity_double3x3 - m)
  }
}
extension SIMD3 where Scalar == Float { var double: SIMD3<Double> { SIMD3<Double>(self) } }
extension simd_quatf {
  var double: simd_quatd { simd_normalize(simd_quatd(ix: Double(imag.x), iy: Double(imag.y), iz: Double(imag.z), r: Double(real))) }
}

/// A recipe's machine, checked against its joints and meshes, and ready to run.
struct MachineBuild: Sendable {
  let model: MachineModel
  /// The link of each body, and of the housing or the chassis; and with both, of the housing on its mounts in the chassis.
  let bodies: [Int]
  let housing: Int?, mounted: Int?
  /// Where the chassis is drawn.
  let drawn: Frame?
  /// The link of each corner's upright, where its parent is in the chassis's space, and the name of its wheel.
  let uprights: [(link: Int, mount: Frame, wheel: String)]
  /// The link of each part of the ground, and its radians or metres for each unit of its control.
  let ground: [(link: Int, gain: Double)]
  /// How its tyres and discs show how warm they are, and the control that lets them.
  let heat: (colours: HeatColours, slot: Int?)?
  let names: [String]
  let slides: [Bool]
  /// The name of each coupling's force, and what kind it is.
  let forces: [String]
  let cylinders: [String]
  /// The body whose speed says how fast the machine runs: the first cylinder's crank, or what the first motor turns.
  let lead: Int
  /// The controls that act on it while it runs, by their place.
  let steers: Set<Int>
  /// Those that its rider works.
  let ridden: [Int]
  /// Joints that copy a body: their link, and what to multiply its place with, in its own units.
  let followers: [Follower]

  struct Follower: Sendable {
    let link, body: Int
    let less: Int?
    let ratio: Double
    let path: GroovePath?
    let every: Double?
    /// Where it goes with its leader at a place, both in radians or metres.
    func place(_ positions: [Double]) -> Double {
      let leader = positions[body] - (less.map { positions[$0] } ?? 0)
      if let path { return path.value(leader).place }
      let far = leader * ratio
      return every.map { far - $0 * (far / $0).rounded() } ?? far
    }
  }
  struct Piece {
    let id: String
    let parent: Int
    let local: Frame
    let size: V3
    let shape: SceneShape
    let mesh: SceneMesh?
    let density: Double
  }

  init(_ machine: Machine, links: [Link], names index: [String: Int], ids: [String], pieces: [Piece], controls: [RigControl], slots: [String: Int]) throws {
    func fail(_ text: String) -> StudioError { .invalid(text) }
    func link(_ name: String) throws -> Int {
      guard let i = index[name] else { throw fail("The machine names the joint \(name), which does not exist.") }
      return i
    }
    let deg = Double.pi / 180, turnsPerMinute = 2 * Double.pi / 60

    // Which joints move.
    var moving = Set<Int>()
    var housing: (link: Int, mounts: [Mount])?
    var chassis: (link: Int, part: Chassis)?
    var corners = [(part: Wishbones, wheel: Int, upright: Int, lower: Int, upper: Int)]()
    var bars = [AntiRollBar](), rack: SteeringRack?, driver: Driver?, grounds = [(link: Int, part: Ground)]()
    for part in machine.parts {
      if case .housing(let h) = part {
        guard housing == nil else { throw fail("The machine has two housings, \(ids[housing!.link]) and \(h.joint).") }
        guard !h.mounts.isEmpty else { throw fail("The housing \(h.joint) has no mounts.") }
        housing = (try link(h.joint), h.mounts)
      }
      switch part {
      case .housing, .weight, .start, .cylinder, .manifold, .follow, .antiRollBar, .frameTubes: break
      case .exhaust, .inlet, .gearCase: _ = try link(part.joints[0])
      case .chassis(let c):
        guard chassis == nil else { throw fail("The machine has two chassis, \(ids[chassis!.link]) and \(c.joint).") }
        chassis = (try link(c.joint), c)
      case .wishbones(let w):
        let corner = (w, try link(w.wheel), try link(w.upright), try link(w.lower), try link(w.upper))
        guard !corners.contains(where: { $0.upright == corner.2 }) else { throw fail("Two wheels have the upright \(w.upright).") }
        guard !corners.contains(where: { $0.wheel == corner.1 }) else { throw fail("The wheel \(w.wheel) is on two uprights.") }
        corners.append(corner)
        moving.formUnion([corner.1, corner.3, corner.4])
      case .driver(let d):
        guard driver == nil else { throw fail("The machine has two drivers.") }
        _ = try link(d.engine)
        driver = d
      case .ground(let g):
        let i = try link(g.joint)
        guard !grounds.contains(where: { $0.link == i }) else { throw fail("\(g.joint) is ground twice.") }
        grounds.append((i, g))
      default:
        if case .rack(let r) = part {
          guard rack == nil else { throw fail("The machine has two steering racks, \(rack!.joint) and \(r.joint).") }
          rack = r
        }
        for name in part.joints { moving.insert(try link(name)) }
      }
      if case .antiRollBar(let b) = part { bars.append(b) }
    }
    if chassis == nil {
      if let w = corners.first { throw fail("The wheel \(w.part.wheel) has Wishbones but the machine has no Chassis.") }
      if let b = bars.first { throw fail("The anti-roll bar of \(b.first) and \(b.second) needs a Chassis.") }
      if let rack { throw fail("The steering rack \(rack.joint) needs a Chassis.") }
      if let g = grounds.first { throw fail("The ground \(g.part.joint) needs a Chassis to drive on it.") }
    }
    for w in corners where w.part.steers && rack == nil { throw fail("\(w.part.wheel) steers, but there is no SteeringRack.") }
    for bar in bars {
      for name in [bar.first, bar.second] where !corners.contains(where: { $0.part.wheel == name }) {
        throw fail("The anti-roll bar names \(name), which is not a wheel of the chassis.")
      }
      guard bar.first != bar.second else { throw fail("The anti-roll bar names \(bar.first) twice.") }
    }
    // What bodies are mounted on: the housing, the chassis, or the housing in the chassis as well as that itself.
    let frameLink = chassis?.link ?? housing?.link
    let bases = Set([housing?.link, chassis?.link].compactMap { $0 })
    let uprightLinks = Set(corners.map(\.upright)), groundLinks = Set(grounds.map(\.link))
    var follows = [Int: (leader: Int, part: Follow)]()
    for part in machine.parts {
      guard case .follow(let f) = part else { continue }
      let i = try link(f.joint), to = try link(f.leader)
      guard !moving.contains(i), !bases.contains(i), !uprightLinks.contains(i), !groundLinks.contains(i) else {
        throw fail("\(f.joint) follows \(f.leader) and is moved by the machine as well.")
      }
      guard moving.contains(to) else { throw fail("\(f.joint) follows \(f.leader), which the machine does not move.") }
      if let less = f.less {
        let k = try link(less)
        guard moving.contains(k), links[k].slides == links[to].slides else { throw fail("\(f.joint) follows how far \(f.leader) is ahead of \(less), which the machine must move in the same way.") }
      }
      guard links[i].drive == nil else { throw fail("\(f.joint) follows \(f.leader) and its drive \(links[i].drive!.control). Take the drive away.") }
      guard follows[i] == nil else { throw fail("\(f.joint) follows two joints.") }
      if let path = f.path, path.count < 2 || zip(path, path.dropFirst()).contains(where: { $0.x >= $1.x }) {
        throw fail("\(f.joint) follows \(f.leader) along a path that must rise and have two places or more.")
      }
      if let every = f.every, !(every > 0) { throw fail("\(f.joint) follows \(f.leader) and starts over every \(every), which must be more than 0.") }
      follows[i] = (to, f)
    }
    guard !moving.isEmpty else { throw fail("The machine moves nothing: name its joints in a coupling.") }
    if let housing, moving.contains(housing.link) { throw fail("The housing \(ids[housing.link]) stands on mounts and cannot turn as well.") }
    let order = moving.sorted()
    for i in moving.union(uprightLinks).union(groundLinks).union(chassis.map { [$0.link] } ?? []).sorted() where links[i].drive != nil {
      throw fail("\(ids[i]) is moved by the machine and by its drive \(links[i].drive!.control). Take the drive away.")
    }
    /// Nothing above a joint may move it.
    func standing(_ i: Int, _ what: String) throws {
      var k = links[i].parent
      while k >= 0 {
        guard !moving.contains(k), !uprightLinks.contains(k), !groundLinks.contains(k), k != chassis?.link, follows[k] == nil, links[k].drive == nil else {
          throw fail("The \(what) \(ids[i]) hangs from \(ids[k]), which moves. It hangs from nothing that does.")
        }
        k = links[k].parent
      }
    }
    if let chassis {
      let i = chassis.link
      guard !moving.contains(i) else { throw fail("The chassis \(ids[i]) drives freely and cannot turn as well.") }
      guard !links[i].slides else { throw fail("The chassis \(ids[i]) must be a hinge.") }
      try standing(i, "chassis")
    }
    for g in grounds {
      let i = g.link
      guard !moving.contains(i), !uprightLinks.contains(i), !bases.contains(i) else { throw fail("The ground \(ids[i]) is a part of the vehicle as well.") }
      try standing(i, "ground")
    }
    for w in corners where moving.contains(w.upright) || bases.contains(w.upright) {
      throw fail("The upright \(ids[w.upright]) is moved by the machine as well.")
    }

    // What each joint is fixed to, and where it sits there with everything at rest.
    let values = controls.map(\.value)
    var owner = [Int](), placed = [Frame](), world = [Frame]()
    // A slide that is pushed along weighs on what pushes it, and turns with what it sits on.
    var carried = [Int: Int]()
    for (i, l) in links.enumerated() {
      let rest = l.posed(l.amount(values, 0))
      world.append(l.parent < 0 ? rest : world[l.parent].child(rest))
      if moving.contains(i) || bases.contains(i) || uprightLinks.contains(i) || groundLinks.contains(i) {
        owner.append(i)
        placed.append(Frame(p: .zero, q: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)))
      } else if l.parent < 0 {
        owner.append(-1)
        placed.append(rest)
      } else {
        owner.append(owner[l.parent])
        placed.append(placed[l.parent].child(rest))
      }
      if let f = follows[i], owner[i] >= 0, l.slides, links[f.leader].slides, f.part.ratio == 1, f.part.path == nil, f.part.less == nil { carried[i] = f.leader } else if l.parent >= 0, owner[i] != i {
        carried[i] = carried[l.parent]
      }
    }
    let bodyOf = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    if let chassis {
      func on(_ i: Int) -> Int { links[i].parent < 0 ? -1 : owner[links[i].parent] }
      for w in corners {
        guard on(w.upright) == chassis.link else { throw fail("The upright \(ids[w.upright]) is not on the chassis \(ids[chassis.link]).") }
        guard on(w.wheel) == w.upright else { throw fail("The wheel \(ids[w.wheel]) is not on its upright \(ids[w.upright]).") }
      }
      if let housing {
        guard on(housing.link) == chassis.link else { throw fail("The housing \(ids[housing.link]) is not on the chassis \(ids[chassis.link]).") }
        guard !links[housing.link].slides, links[housing.link].drive == nil else { throw fail("The housing \(ids[housing.link]) must be a hinge that no control turns.") }
      }
    }
    if let frameLink {
      let wheels = Set(corners.map(\.wheel))
      if let loose = order.first(where: { !wheels.contains($0) && !bases.contains(Self.root($0, links, owner, moving)) }) {
        throw fail("\(ids[loose]) is not mounted on the \(chassis == nil ? "housing" : "chassis") \(ids[frameLink]).")
      }
    }

    // Masses.
    var weights = [Int: Weight]()
    var starts = [(body: Int, rpm: Float)]()
    for part in machine.parts {
      if case .weight(let w) = part {
        let i = try link(w.joint)
        guard bases.contains(i) || moving.contains(i) || uprightLinks.contains(i) else {
          throw fail("\(w.joint) does not move by itself, so its weight belongs to \(owner[i] < 0 ? "nothing" : ids[owner[i]]).")
        }
        guard w.mass > 0, w.inertia.map({ $0 > 0 }) ?? true, w.size.map({ $0.min() > 0 }) ?? true else { throw fail("The weight of \(w.joint) must be above zero.") }
        weights[i] = w
      }
      if case .start(let s) = part {
        if corners.contains(where: { $0.part.wheel == s.joint }) { throw fail("The wheel \(s.joint) cannot Start: the chassis's speed says how fast it goes.") }
        guard let b = bodyOf[try link(s.joint)] else { throw fail("\(s.joint) is not moved by the machine, so it has no speed to start with.") }
        starts.append((b, s.rpm))
      }
    }
    var known = [UUID: Moments]()
    var sums = [Int: Moments]()
    var pushed = [(from: Int, to: Int, part: Moments)]()
    for piece in pieces where owner[piece.parent] >= 0 && piece.density > 0 && !groundLinks.contains(owner[piece.parent]) {
      let to = owner[piece.parent]
      if weights[to]?.inertia != nil || weights[to]?.size != nil { continue }
      let own: Moments
      switch piece.shape {
      case .sphere: own = .ball
      case .mesh:
        guard let mesh = piece.mesh else { continue }
        if let k = known[mesh.id] { own = k } else {
          guard let k = Moments.of(mesh) else {
            throw fail("\(piece.id) is not closed, so it has no mass. Close it, give its material a density of 0, or give \(ids[to]) a Weight.")
          }
          known[mesh.id] = k
          own = k
        }
      default: own = .box
      }
      let part = piece.density * own.placed(placed[piece.parent].child(piece.local), size: piece.size)
      if let slide = carried[piece.parent] { pushed.append((to, slide, part)) } else { sums[to, default: Moments()] += part }
    }
    func mass(_ i: Int) -> (mass: Double, center: SIMD3<Double>, inertia: simd_double3x3) {
      var out = sums[i]?.body ?? (0, .zero, simd_double3x3(0))
      guard let w = weights[i] else { return out }
      if let inertia = w.inertia {
        let a = simd_normalize(links[i].axis.double), size = Double(inertia)
        return (Double(w.mass), .zero, simd_double3x3(diagonal: SIMD3(repeating: size / 2)) + Moments.outer(a, a) * (size / 2))
      }
      if let place = w.place, let size = w.size {
        let s = size.double * size.double * Double(w.mass) / 12
        return (Double(w.mass), place.double, simd_double3x3(diagonal: [s.y + s.z, s.x + s.z, s.x + s.y]))
      }
      if out.mass > 0 { out.inertia = Double(w.mass) / out.mass * out.inertia }
      out.mass = Double(w.mass)
      return out
    }
    // Seen from the shaft it only turns; its weight is on the slide.
    var extra = [Int: (mass: Double, turning: simd_double3x3)]()
    for p in pushed {
      let line = simd_normalize(links[p.from].axis.double), about = p.part.second
      let spin = about.columns.0.x + about.columns.1.y + about.columns.2.z - simd_dot(line, about * line)
      extra[p.from, default: (0, simd_double3x3(0))].turning += simd_double3x3(diagonal: SIMD3(repeating: spin / 2)) + Moments.outer(line, line) * (spin / 2)
      extra[p.to, default: (0, simd_double3x3(0))].mass += p.part.volume
    }
    // Where each upright is drawn in the chassis's space.
    let drawn = Dictionary(uniqueKeysWithValues: corners.map { ($0.upright, placed[links[$0.upright].parent].child(links[$0.upright].local)) })
    var list = [MachineBody]()
    for i in order {
      let l = links[i], up = l.parent < 0 ? -1 : owner[l.parent]
      var at = l.parent < 0 ? l.local : placed[l.parent].child(l.local)
      if let upright = drawn[up] { at = upright.child(at) }
      var m = mass(i)
      if let more = extra[i] {
        m.mass += more.mass
        m.inertia += more.turning
      }
      list.append(MachineBody(
        ids[i], on: bodyOf[up], slides: l.slides, at: at.p.double, turn: at.q.double,
        axis: l.axis.double, mass: m.mass, center: m.center, inertia: m.inertia))
    }
    var base: MachineBase?
    var gravity = SIMD3<Double>(0, -9.81, 0)
    if let housing {
      let m = mass(housing.link)
      guard m.mass > 0 else { throw fail("The housing \(ids[housing.link]) has no mass. Give it closed parts or a Weight.") }
      base = MachineBase(mass: m.mass, center: m.center, inertia: m.inertia, mounts: housing.mounts.map {
        MachineMount(at: $0.position.double, stiffness: SIMD3(repeating: Double($0.stiffness)), damping: SIMD3(repeating: Double($0.damping)))
      })
      if chassis != nil {
        let l = links[housing.link], at = placed[l.parent].child(l.local)
        (base!.place, base!.turn) = (at.p.double, at.q.double)
        base!.carries = Set(order.indices.filter { Self.root(order[$0], links, owner, moving) == housing.link })
      }
      gravity = world[housing.link].q.inverse.act(V3(0, -9.81, 0)).double
    }
    /// The chassis joint as drawn, in the object's space.
    let drawnFrame = chassis.map { c in links[c.link].parent < 0 ? links[c.link].local : world[links[c.link].parent].child(links[c.link].local) }
    if let drawnFrame { gravity = drawnFrame.q.inverse.act(V3(0, -9.81, 0)).double }

    // What acts between them.
    func body(_ name: String) throws -> Int { bodyOf[try link(name)]! }
    func slot(_ name: String?) throws -> Int? {
      guard let name else { return nil }
      guard let s = slots[name] else { throw fail("The machine names the control \(name), which does not exist.") }
      return s
    }
    func unit(_ b: Int) -> Double { list[b].slides ? 1 : deg }
    var couplings = [MachineCoupling](), cuts = [Int]()
    var forces = [String]()
    var cylinders = [String](), manifold: MachineManifold?
    for part in machine.parts {
      let next: MachineCoupling
      switch part {
      case .manifold(let m):
        guard manifold == nil else { throw fail("A machine has one Manifold.") }
        manifold = MachineManifold(
          throat: Double(m.throat), volume: Double(m.volume), idle: Double(m.idle), throttle: try slot(m.throttle), silencer: Double(m.silencer))
        continue
      case .housing, .weight, .start, .follow, .chassis, .wishbones, .antiRollBar, .rack, .ground, .driver, .exhaust, .inlet, .gearCase, .frameTubes: continue
      case .differential(let d):
        next = .differential(try body(d.joint), try body(d.left), try body(d.right), stiffness: Double(d.stiffness), holds: Double(d.holds), control: try slot(d.control))
        forces.append("Differential " + d.joint)
      case .rod(let r):
        next = .rod(try body(r.joint), crank: try body(r.crank), piston: try body(r.piston), length: Double(r.length))
        forces.append("Rod " + r.joint)
      case .gears(let g):
        next = .gears(try Self.mesh(g, first: try body(g.first), second: try body(g.second), links: links, world: world, index: index))
        forces.append("Gears \(g.first) \(g.second)")
      case .bevels(let g):
        next = .gears(try Self.bevels(g, first: try body(g.first), second: try body(g.second), links: links, world: world, index: index))
        forces.append("Gears \(g.first) \(g.second)")
      case .cam(let c):
        let f = try body(c.follower)
        next = .cam(try body(c.joint), follower: f, lift: CamLift(height: Double(c.height) * unit(f), center: Double(c.center) * deg, duration: Double(c.duration) * deg, fullness: Double(c.fullness ?? 0)),
          stiffness: Double(c.stiffness), damping: Double(c.damping))
        forces.append("Cam \(c.joint) \(c.follower)")
      case .push(let p):
        next = .push(try body(p.joint), slide: try body(p.slide), arm: Double(p.arm), angle: Double(p.angle) * deg, lash: Double(p.lash),
          stiffness: Double(p.stiffness), damping: Double(p.damping))
        forces.append("Push \(p.joint) \(p.slide)")
      case .shaft(let s):
        if s.apart == true { cuts.append(couplings.count) }
        next = .shaft(try body(s.first), try body(s.second), stiffness: Double(s.stiffness), damping: Double(s.damping))
        forces.append("Shaft \(s.first) \(s.second)")
      case .belt(let b):
        guard b.joints.count > 1, b.joints.count == b.teeth.count, b.pitch > 0 else { throw fail("A Belt needs two or more joints, and as many numbers of teeth.") }
        for i in b.joints.indices {
          let j = (i + 1) % b.joints.count
          couplings.append(.belt(
            try body(b.joints[i]), try body(b.joints[j]), radii: [Double(b.radius(i)), Double(b.radius(j))], stiffness: Double(b.stiffness), damping: Double(b.damping)))
          forces.append("Belt \(b.joints[i]) \(b.joints[j])")
        }
        continue
      case .spring(let s):
        next = .spring(try body(s.joint), rate: Double(s.rate), preload: Double(s.preload), damping: Double(s.damping))
        forces.append("Spring " + s.joint)
      case .stop(let s):
        let b = try body(s.joint)
        next = .stop(b, limit: Double(s.limit) * unit(b), above: s.above, stiffness: Double(s.stiffness), damping: Double(s.damping))
        forces.append("Stop " + s.joint)
      case .friction(let f):
        next = .friction(try body(f.joint), dry: Double(f.dry), drag: Double(f.drag))
        forces.append("Friction " + f.joint)
      case .motor(let m):
        next = .motor(try body(m.joint), torque: Double(m.torque), speed: Double(m.rpm) * turnsPerMinute, control: try slot(m.control))
        forces.append("Motor " + m.joint)
      case .governor(let g):
        next = .governor(try body(g.joint), torque: Double(g.torque), gain: Double(g.rpm) * turnsPerMinute, control: try slot(g.control)!)
        forces.append("Governor " + g.joint)
      case .brake(let b):
        next = .brake(try body(b.joint), torque: Double(b.torque), control: try slot(b.control), grounded: b.grounded)
        forces.append("Brake " + b.joint)
      case .clutch(let c):
        if let drag = c.drag {
          next = .pulledClutch(try body(c.first), try body(c.second), torque: Double(c.torque), drag: Double(drag), control: try slot(c.control)!)
        } else { next = .clutch(try body(c.first), try body(c.second), torque: Double(c.torque), control: try slot(c.control)) }
        forces.append("Clutch \(c.first) \(c.second)")
      case .freewheel(let f):
        next = .freewheel(try body(f.joint), drives: try body(f.drives))
        forces.append("Freewheel \(f.joint) \(f.drives)")
      case .cylinder(let c):
        let crank = machine.parts.lazy.compactMap { if case .rod(let r) = $0, r.piston == c.piston { r.crank } else { nil } }.first
        guard let crank else { throw fail("The cylinder of \(c.piston) needs a Rod to its piston.") }
        for valve in [c.intake, c.exhaust] {
          if let valve, let i = index[valve], !moving.contains(i) { throw fail("The valve \(valve) of the cylinder does not move.") }
        }
        var one = MachineCylinder(
          crank: try body(crank), piston: try body(c.piston), bore: Double(c.bore), compression: Double(c.compression),
          intake: try c.intake.map(body), exhaust: try c.exhaust.map(body), intakeSeat: Double(c.intakeSeat), exhaustSeat: Double(c.exhaustSeat),
          throttle: try slot(c.throttle), ignition: try slot(c.ignition), throat: Double(c.throat), idle: Double(c.idle), tuning: try Self.tuning(c.tuning))
        func pipe(_ p: Pipe) -> MachinePipe {
          MachinePipe(length: Double(p.length), area: .pi * Double(p.bore * p.bore) / 4, loss: Double(p.loss), port: Double(p.port))
        }
        one.runner = c.runner.map(pipe)
        one.header = c.header.map(pipe)
        if let r = c.runner { one.plenum = Double(r.port) }
        one.valves = c.valves ?? 1
        one.phase = Double(c.phase ?? 0)
        next = .cylinder(one)
        forces.append("Cylinder " + c.piston)
        cylinders.append(c.piston)
      case .dogs(let d):
        next = .dogs(MachineDogs(
          try body(d.gear), on: try body(d.shaft), slide: try body(d.slide), count: d.count, play: Double(d.play) * deg, radius: Double(d.radius),
          from: Double(d.faces), edge: Double(d.edge), undercut: Double(d.undercut) * deg, friction: Double(d.friction), number: d.number))
        forces.append("Dogs \(d.gear) \(d.shaft)")
      case .synchro(let s):
        guard s.angle > 0, s.angle < 45, s.lean > 0, s.lean < 80 else { throw fail("The Synchro of \(s.gear) needs a cone of 0 to 45°, and points that lean by 0 to 80°.") }
        next = .synchro(MachineSynchro(
          try body(s.gear), on: try body(s.shaft), slide: try body(s.slide), from: Double(s.faces), through: Double(s.through), cone: Double(s.cone), points: Double(s.aside)))
        forces.append("Synchro \(s.gear) \(s.shaft)")
      case .gate(let g):
        let stick = try body(g.stick), across = try body(g.across)
        next = .gate(MachineGate(
          stick, across: across, rails: try g.rails.map(body), at: g.at.map { Double($0) * unit(across) }, arm: Double(g.arm), play: Double(g.play),
          places: try g.places.map { p in
            guard let rail = g.rails.firstIndex(of: p.rail) else { throw fail("The Gate of \(g.stick) has no rail \(p.rail).") }
            return .init(p.gear, rail: rail, stick: Double(p.angle) * unit(stick))
          }, push: Double(g.push), side: Double(g.side), gear: try slot(g.gear)!))
        forces.append("Gate " + g.stick)
      case .groove(let g):
        next = .groove(try body(g.drum), slide: try body(g.slide), path: GroovePath(g.path.map { .init(Double($0.x) * deg, Double($0.y)) }),
          play: Double(g.play), stiffness: Double(g.stiffness), damping: 0.2)
        forces.append("Groove \(g.drum) \(g.slide)")
      case .notches(let n):
        let b = try body(n.joint)
        next = .notches(b, at: n.angles.map { Double($0) * unit(b) }, torque: Double(n.torque))
        forces.append("Notches " + n.joint)
      case .ratchet(let r):
        next = .ratchet(try body(r.lever), drum: try body(r.drum), step: Double(r.step) * deg, ratio: Double(r.ratio), lead: Double(r.lead) * deg, start: Double(r.from) * deg)
        forces.append("Ratchet \(r.lever) \(r.drum)")
      case .road(let r):
        next = .road(MachineRoad(
          try body(r.joint), mass: Double(r.mass), reach: Double(r.reach), drag: Double(r.drag), rolling: Double(r.rolling),
          hill: try slot(r.hill), brake: try slot(r.brake), grip: Double(r.grip)))
        forces.append("Road " + r.joint)
      case .rider(let r):
        next = .rider(MachineRider(
          engine: try body(r.engine), output: try body(r.output), drum: try body(r.drum), lever: try body(r.lever),
          places: r.places.map { .init(Double($0.angle) * deg, gear: $0.gear, ratio: Double($0.ratio)) },
          on: try slot(r.on)!, gear: try slot(r.gear)!, clutch: try slot(r.clutch)!, up: try slot(r.up)!, down: try slot(r.down)!, throttle: try slot(r.throttle),
          low: Double(r.low) * turnsPerMinute, high: Double(r.high) * turnsPerMinute))
        forces.append("Rider " + r.lever)
      }
      couplings.append(next)
    }

    // Speeds to start with go through gears and shafts.
    var speeds = [Double?](repeating: nil, count: list.count)
    /// A body's axis, seen from the housing it is in, or from the chassis.
    func line(_ b: Int) -> SIMD3<Double> {
      let own = list[b].turn.act(list[b].axis)
      return chassis != nil && base?.carries.contains(b) == true ? base!.turn.act(own) : own
    }
    for s in starts { speeds[s.body] = Double(s.rpm) * turnsPerMinute }
    if let chassis, let drawnFrame, chassis.part.speed != .zero {
      let up = drawnFrame.q.inverse.act(V3(0, 1, 0)).double
      for k in corners {
        let b = bodyOf[k.wheel]!, axle = simd_normalize(list[b].turn.act(list[b].axis))
        speeds[b] = simd_dot(chassis.part.speed.double, simd_cross(axle, up)) / Double(k.part.tyre.radius)
      }
    }
    var changed = true
    while changed {
      changed = false
      for c in couplings {
        let (a, b, ratio): (Int, Int, Double)
        switch c {
        case .gears(let g):
          let way = g.cones == nil ? simd_dot(line(g.first), line(g.second)) : 1
          (a, b, ratio) = (g.first, g.second, -g.radii.x / g.radii.y * (way < 0 ? -1 : 1))
        case .differential(let ring, let x, let y, _, _, _):
          if speeds[ring] == nil, let v = speeds[x], let w = speeds[y] {
            speeds[ring] = (v + w) / 2
            changed = true
          }
          (a, b, ratio) = speeds[ring] == nil ? (x, x, 1) : (ring, speeds[x] == nil ? x : y, 1)
        case .belt(let x, let y, let r, _, _):
          let way = simd_dot(line(x), line(y))
          (a, b, ratio) = (x, y, r.x / r.y * (way < 0 ? -1 : 1))
        case .shaft(let x, let y, _, _): (a, b, ratio) = (x, y, simd_dot(line(x), line(y)) < 0 ? -1 : 1)
        case .clutch(let x, let y, _, _), .pulledClutch(let x, let y, _, _, _): (a, b, ratio) = (x, y, 1)
        default: continue
        }
        if let v = speeds[a], speeds[b] == nil {
          speeds[b] = v * ratio
          changed = true
        } else if let v = speeds[b], speeds[a] == nil {
          speeds[a] = v / ratio
          changed = true
        }
      }
    }
    for (i, v) in speeds.enumerated() { if let v { list[i].speed = v } }

    var driving: MachineDriver?
    if let d = driver {
      guard chassis != nil, let rolls = corners.first(where: { !$0.part.steers })?.part.tyre.radius else { throw fail("The Driver of \(d.engine) needs a Chassis with wheels that do not steer.") }
      driving = MachineDriver(
        on: try slot(d.on)!, speed: try slot(d.speed)!, throttle: try slot(d.throttle)!, brake: try slot(d.brake), clutch: try slot(d.clutch)!, gear: try slot(d.gear)!,
        steering: try slot(d.steering), starter: try slot(d.starter), engine: try body(d.engine), gears: d.gears.map { .init($0.number, ratio: Double($0.ratio / rolls)) },
        low: Double(d.low) * turnsPerMinute, high: Double(d.high) * turnsPerMinute, easy: Double(d.easy) * turnsPerMinute, hard: Double(d.hard) * turnsPerMinute,
        bends: Double(d.bends))
    }

    var vehicle: MachineChassis?
    if let chassis, let drawnFrame {
      let m = mass(chassis.link), c = chassis.part
      guard m.mass > 0 else { throw fail("The chassis \(ids[chassis.link]) has no mass. Give it closed parts or a Weight.") }
      let held = try corners.map { k -> MachineCorner in
        let w = k.part, own = mass(k.upright), at = drawn[k.upright]!, turn = simd_double3x3(at.q.double), spring = w.coilover, t = w.tyre
        return MachineCorner(
          wheel: bodyOf[k.wheel]!, lower: bodyOf[k.lower]!, upper: bodyOf[k.upper]!, lowerBall: w.lowerBall.double, upperBall: w.upperBall.double,
          rodOuter: w.rodOuter.double, rodInner: w.rodInner.double, steers: w.steers, mass: own.mass, center: at.p.double + turn * own.center,
          inertia: turn * own.inertia * turn.transpose,
          spring: MachineCoilover(
            top: spring.top.double, bottom: spring.bottom.double, rate: Double(spring.rate), bump: Double(spring.bump), rebound: Double(spring.rebound),
            free: spring.free.map(Double.init), inward: Double(spring.inward), outward: Double(spring.outward), stop: Double(spring.stop)),
          tyre: MachineTyre(
            radius: Double(t.radius), crown: Double(t.crown), stiffness: Double(t.stiffness), damping: Double(t.damping), along: Double(t.along),
            across: Double(t.across), grip: Double(t.grip), sliding: Double(t.sliding), fade: Double(t.fade), load: Double(t.load), less: Double(t.less),
            settleAlong: Double(t.settleAlong), settleAcross: Double(t.settleAcross), trail: Double(t.trail), rolling: Double(t.rolling),
            pressure: Double(t.pressure), lean: Double(t.lean),
            heat: try t.heat.map {
              try MachineTyreHeat(
                start: Double($0.start), around: Double($0.around), tread: Double($0.tread), inside: Double($0.inside), width: Double($0.width), through: Double($0.through),
                road: Double($0.road), keeps: Double($0.keeps), best: Double($0.best), range: Double($0.range), crumbles: Double($0.crumbles), filled: Double($0.filled),
                cold: slot($0.cold))
            }),
          brakes: try w.brakes.map { MachineWheelBrake(Double($0.torque), control: try slot($0.control)!) },
          disc: w.disc.map {
            MachineDisc(
              mass: Double($0.mass), area: Double($0.area), across: Double($0.across), start: Double($0.start), around: Double($0.around), keeps: Double($0.keeps),
              glows: Double($0.glows), best: Double($0.best), gains: Double($0.gains), fades: Double($0.fades), fall: Double($0.fall))
          })
      }
      let wheel = { (name: String) in corners.firstIndex { $0.part.wheel == name }! }
      let terrain = try grounds.map { g in
        try Self.terrain(
          g.part, link: g.link, links: links, world: world, frame: drawnFrame, owner: owner, placed: placed, pieces: pieces, control: try slot(g.part.control))
      }
      vehicle = MachineChassis(
        mass: m.mass, center: m.center, inertia: m.inertia, corners: held,
        bars: bars.map { MachineBar(wheel($0.first), wheel($0.second), rate: Double($0.rate)) },
        rack: try rack.map {
          MachineRack(
            try body($0.joint), control: try slot($0.control)!, travel: Double($0.travel), reach: Double($0.reach), wheel: Double($0.wheel),
            stiffness: Double($0.stiffness), damping: Double($0.damping))
        },
        drag: Double(c.drag),
        air: c.air.map { MachineAir(place: $0.place.double, side: Double($0.side), front: Double($0.front), rear: Double($0.rear)) },
        water: try c.water.map { MachineWater(control: try slot($0.control)!, width: Double($0.width)) }, feelers: c.feelers.map { MachineFeeler(from: $0.inner.double, to: $0.outer.double) },
        level: -Double(drawnFrame.p.y), ground: terrain, speed: c.speed.double)
    }

    var model = MachineModel(
      base: base, chassis: vehicle, bodies: list, couplings: couplings, controls: controls.map { MachineControl($0.id, Double($0.value)) },
      timeScale: try slot(machine.timeScale), settle: Double(machine.settle), running: try slot(machine.running), gravity: gravity,
      manifold: manifold, cuts: cuts, driver: driving)
    let still = drawnFrame.map { f in world.map { Frame(p: f.q.inverse.act($0.p - f.p), q: f.q.inverse * $0.q) } } ?? world
    model.voice = try Self.voice(machine, model, at: still, bodies: order, index: index, slot: slot)
    // Everything else that can be wrong is found by making it.
    _ = try MachineGroup(model)
    bodies = order
    self.housing = frameLink
    mounted = chassis == nil ? nil : housing?.link
    self.drawn = drawnFrame
    uprights = corners.map { (link: $0.upright, mount: placed[links[$0.upright].parent], wheel: ids[$0.wheel]) }
    ground = zip(grounds, vehicle?.ground ?? []).map { (link: $0.link, gain: $1.gain) }
    heat = try chassis?.part.heat.map { ($0, try slot($0.control)) }
    names = order.map { ids[$0] }
    slides = list.map(\.slides)
    self.forces = forces
    self.cylinders = cylinders
    var crank: Int?, motor: Int?, used = Set<Int>(), worked = [Int]()
    if let t = model.timeScale { used.insert(t) }
    if let t = model.manifold?.throttle { used.insert(t) }
    if let v = vehicle {
      if let r = v.rack { used.insert(r.control) }
      if let w = v.water { used.insert(w.control) }
      used.formUnion(v.corners.flatMap { $0.brakes.map(\.control) })
      used.formUnion(v.ground.compactMap(\.control))
    }
    if let d = model.driver {
      worked = [d.throttle, d.brake, d.clutch, d.gear, d.steering, d.starter].compactMap { $0 }
      used.formUnion(worked + [d.on, d.speed])
    }
    for c in model.couplings {
      switch c {
      case .cylinder(let c):
        crank = crank ?? c.crank
        used.formUnion([c.throttle, c.ignition].compactMap { $0 })
      case .motor(let b, _, _, let control): motor = motor ?? b; if let control { used.insert(control) }
      case .governor(let b, _, _, let control): motor = motor ?? b; used.insert(control)
      case .brake(_, _, let control, _), .clutch(_, _, _, let control): if let control { used.insert(control) }
      case .pulledClutch(_, _, _, _, let control): used.insert(control)
      case .road(let r): used.formUnion([r.hill, r.brake].compactMap { $0 })
      case .differential(_, _, _, _, _, let control): if let control { used.insert(control) }
      case .gate(let g): used.insert(g.gear)
      case .rider(let r):
        worked = [r.clutch, r.up, r.down, r.throttle].compactMap { $0 }
        used.formUnion(worked + [r.on, r.gear])
      default: break
      }
    }
    followers = follows.sorted { $0.key < $1.key }.map { i, f in
      let one = links[i].slides ? 1 : deg, other = links[f.leader].slides ? 1 : deg
      let path = f.part.path.map { GroovePath($0.map { .init(Double($0.x) * other, Double($0.y) * one) }) }
      return Follower(link: i, body: bodyOf[f.leader]!, less: f.part.less.flatMap { index[$0] }.flatMap { bodyOf[$0] }, ratio: Double(f.part.ratio) * one / other, path: path,
        every: f.part.every.map { Double($0) * one })
    }
    lead = crank ?? motor ?? 0
    model.drawn = Set([heat?.slot, model.voice.engine?.silencer].compactMap { $0 }).subtracting(used).sorted()
    self.model = model
    steers = used
    ridden = worked
  }

  /// The triangles of a cube. Bit 0 of a corner's number is its side along x, bit 1 along y, bit 2 along z.
  static let box: (points: [V3], faces: [UInt32]) = (
    (0..<8).map { V3($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5) },
    [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4], [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]].flatMap { (f: [UInt32]) in [f[0], f[1], f[2], f[0], f[2], f[3]] }
  )
  /// What stands on a ground joint, as triangles in the chassis's space as drawn.
  private static func terrain(
    _ g: Ground, link: Int, links: [Link], world: [Frame], frame: Frame, owner: [Int], placed: [Frame], pieces: [Piece], control: Int?
  ) throws -> MachineGround {
    let l = links[link], joint = l.parent < 0 ? l.local : world[l.parent].child(l.local), back = frame.q.inverse
    func inside(_ p: V3) -> SIMD3<Double> { back.act(p - frame.p).double }
    var corners = [SIMD3<Double>](), indices = [UInt32]()
    for piece in pieces where owner[piece.parent] == link {
      let at = joint.child(placed[piece.parent].child(piece.local))
      let points: [V3], faces: [UInt32]
      switch piece.shape {
      case .sphere: throw StudioError.invalid("\(piece.id) is a sphere, which is no ground. Make it of boxes or a mesh.")
      case .mesh:
        guard let mesh = piece.mesh else { continue }
        (points, faces) = (mesh.positions, mesh.indices)
      default:
        (points, faces) = box
      }
      let first = UInt32(corners.count), mirrored = piece.size.x * piece.size.y * piece.size.z < 0
      corners += points.map { inside(at.p + at.q.act(piece.size * $0)) }
      for i in stride(from: 0, to: faces.count, by: 3) {
        indices += [first + faces[i], first + faces[i + (mirrored ? 2 : 1)], first + faces[i + (mirrored ? 1 : 2)]]
      }
    }
    guard !indices.isEmpty else { throw StudioError.invalid("The ground \(g.joint) has no parts to drive on.") }
    return MachineGround(
      g.joint, corners: corners, indices: indices, grip: Double(g.grip), control: control, at: inside(joint.p), axis: back.act(joint.q.act(l.axis)).double,
      slides: l.slides, gain: Double(g.gain) * (l.slides ? 1 : .pi / 180), quick: Double(g.quick))
  }

  /// The housing, or the outermost joint that is mounted on nothing that moves.
  private static func root(_ i: Int, _ links: [Link], _ owner: [Int], _ moving: Set<Int>) -> Int {
    var k = i
    while k >= 0, moving.contains(k) { k = links[k].parent < 0 ? -1 : owner[links[k].parent] }
    return k
  }

  private static func tuning(_ given: [String: Float]) throws -> CylinderTuning {
    let names: [String: WritableKeyPath<CylinderTuning, Double>] = [
      "discharge": \.discharge, "sparkIdle": \.sparkIdle, "sparkMore": \.sparkMore, "sparkFrom": \.sparkFrom, "sparkFull": \.sparkFull,
      "burn": \.burn, "burnThin": \.burnThin, "efficiency": \.efficiency, "mixture": \.mixture, "heat": \.heat, "wall": \.wall, "warming": \.warming, "limit": \.limit,
      "leak": \.leak, "friction": \.friction, "frictionPressure": \.frictionPressure, "frictionSpeed": \.frictionSpeed, "frictionSquare": \.frictionSquare,
      "silencer": \.silencer,
    ]
    var out = CylinderTuning()
    for (key, value) in given {
      guard let path = names[key] else { throw StudioError.invalid("A cylinder has no number called \(key). It has \(names.keys.sorted().joined(separator: ", ")).") }
      out[keyPath: path] = Double(value)
    }
    return out
  }

  /// Two gears where their joints stand.
  private static func mesh(_ g: GearPair, first: Int, second: Int, links: [Link], world: [Frame], index: [String: Int]) throws -> GearMesh {
    func fail(_ text: String) -> StudioError { .invalid("The gears of \(g.first) and \(g.second): " + text + ".") }
    let i = index[g.first]!, j = index[g.second]!, one = world[i], two = world[j]
    for (k, name) in [(i, g.first), (j, g.second)] where abs(links[k].axis.z) < 0.99999 || links[k].slides {
      throw fail("\(name) must turn about its own z axis")
    }
    let up = one.q.act([0, 0, 1]), other = two.q.act([0, 0, 1]), way: Float = simd_dot(up, other) < 0 ? -1 : 1
    guard abs(simd_dot(up, other)) > 0.99999 else { throw fail("their axes are not parallel") }
    let apart = two.p - one.p, across = apart - up * simd_dot(apart, up), distance = Double(simd_length(across))
    let a = g.gears[0], b = g.gears[1]
    let contact: Gear.Contact
    do { contact = try a.contact(with: b, distance: distance) } catch { throw fail(error.localizedDescription) }
    // How far each gear's teeth are past the line between the axes, in its own frame.
    let to = one.q.inverse.act(across), back = two.q.inverse.act(-across)
    let past = Double(a.turn) * .pi / 180 - atan2(Double(to.y), Double(to.x))
    let gap = Double(b.turn) * .pi / 180 - atan2(Double(back.y), Double(back.x)) - .pi / Double(b.teeth)
    let sign: Double = links[i].axis.z < 0 ? -1 : 1
    var offset = sign * (contact.first * past + Double(way) * contact.second * gap)
    offset -= (offset / contact.pitch).rounded() * contact.pitch
    // Angles are kept in single precision: a tooth that just touches is no overlap.
    let slack = 2e-7 * (contact.first + contact.second) * 4 + 1e-7
    if abs(offset) > contact.backlash / 2 {
      guard abs(offset) < contact.backlash / 2 + slack else {
        let needed = offset / contact.second * 180 / .pi * Double(way) * sign
        throw fail(String(format: "their teeth stand in each other at rest. Turn %@'s gear by %.3f°, or use Gear.meshed(with:way:)", g.second, -needed))
      }
      offset = min(contact.backlash / 2, max(-contact.backlash / 2, offset))
    }
    let width = Double(min(a.width, b.width))
    return GearMesh(
      first, second, radii: [contact.first, contact.second], backlash: contact.backlash, offset: offset, stiffness: Double(g.stiffness) * width,
      friction: Double(g.friction), pitch: contact.pitch, contactRatio: contact.ratio, overlap: contact.overlap, approach: contact.approach, span: contact.span)
  }
  /// Two bevel gears where their joints stand.
  private static func bevels(_ g: Bevels, first: Int, second: Int, links: [Link], world: [Frame], index: [String: Int]) throws -> GearMesh {
    func fail(_ text: String) -> StudioError { .invalid("The bevel gears of \(g.first) and \(g.second): " + text + ".") }
    let i = index[g.first]!, j = index[g.second]!, one = world[i], two = world[j], a = g.gears[0], b = g.gears[1]
    for (k, name) in [(i, g.first), (j, g.second)] where links[k].axis.z < 0.99999 || links[k].slides { throw fail("\(name) must turn about its own z axis") }
    let up = one.q.act([0, 0, 1]), other = two.q.act([0, 0, 1])
    guard abs(simd_dot(up, other)) < 1e-5 else { throw fail("their axes are not at a right angle") }
    guard simd_distance(one.p, two.p) < 1e-5 else { throw fail("their joints are \(simd_distance(one.p, two.p) * 1000) mm apart. Both stand where the axes cross") }
    let contact: Gear.Contact
    do { contact = try a.contact(with: b) } catch { throw fail(error.localizedDescription) }
    // How far each gear's teeth are past the plane of both axes, in its own frame.
    let to = one.q.inverse.act(other), back = two.q.inverse.act(up), deg = Double.pi / 180
    let past = Double(a.turn) * deg - atan2(Double(to.y), Double(to.x)), gap = Double(b.turn) * deg - atan2(Double(back.y), Double(back.x)) - .pi / Double(b.teeth)
    var offset = contact.first * past + contact.second * gap
    offset -= (offset / contact.pitch).rounded() * contact.pitch
    let slack = 2e-7 * (contact.first + contact.second) * 4 + 1e-7
    guard abs(offset) < contact.backlash / 2 + slack else {
      throw fail(String(format: "their teeth stand in each other at rest. Turn %@'s gear by %.3f°, or use BevelGear.meshed(with:at:from:)", g.second, -offset / contact.second / deg))
    }
    offset = min(contact.backlash / 2, max(-contact.backlash / 2, offset))
    return GearMesh(
      first, second, radii: [contact.first, contact.second], backlash: contact.backlash, offset: offset, stiffness: Double(g.stiffness) * Double(min(a.width, b.width)),
      friction: Double(g.friction), pitch: contact.pitch, contactRatio: contact.ratio, approach: contact.approach, span: contact.span, cones: [a.cone.pitch, b.cone.pitch])
  }
}
