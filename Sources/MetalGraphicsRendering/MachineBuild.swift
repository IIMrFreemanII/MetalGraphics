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

/// A recipe's machine, checked against its joints and meshes, and ready to run.
struct MachineBuild: Sendable {
  let model: MachineModel
  /// The link of each body, and of the housing.
  let bodies: [Int]
  let housing: Int?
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
    let ratio: Double
    let path: GroovePath?
    /// Where it goes with its leader at a place, both in radians or metres.
    func place(_ leader: Double) -> Double { path?.value(leader).place ?? leader * ratio }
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
    for part in machine.parts {
      if case .housing(let h) = part {
        guard housing == nil else { throw fail("The machine has two housings, \(ids[housing!.link]) and \(h.joint).") }
        guard !h.mounts.isEmpty else { throw fail("The housing \(h.joint) has no mounts.") }
        housing = (try link(h.joint), h.mounts)
      }
      switch part {
      case .housing, .weight, .start, .cylinder, .follow: break
      default: for name in part.joints { moving.insert(try link(name)) }
      }
    }
    var follows = [Int: (leader: Int, part: Follow)]()
    for part in machine.parts {
      guard case .follow(let f) = part else { continue }
      let i = try link(f.joint), to = try link(f.leader)
      guard !moving.contains(i), i != housing?.link else { throw fail("\(f.joint) follows \(f.leader) and is moved by the machine as well.") }
      guard moving.contains(to) else { throw fail("\(f.joint) follows \(f.leader), which the machine does not move.") }
      guard links[i].drive == nil else { throw fail("\(f.joint) follows \(f.leader) and its drive \(links[i].drive!.control). Take the drive away.") }
      guard follows[i] == nil else { throw fail("\(f.joint) follows two joints.") }
      if let path = f.path, path.count < 2 || zip(path, path.dropFirst()).contains(where: { $0.x >= $1.x }) {
        throw fail("\(f.joint) follows \(f.leader) along a path that must rise and have two places or more.")
      }
      follows[i] = (to, f)
    }
    guard !moving.isEmpty else { throw fail("The machine moves nothing: name its joints in a coupling.") }
    if let housing, moving.contains(housing.link) { throw fail("The housing \(ids[housing.link]) stands on mounts and cannot turn as well.") }
    let order = moving.sorted()
    for i in order where links[i].drive != nil { throw fail("\(ids[i]) is moved by the machine and by its drive \(links[i].drive!.control). Take the drive away.") }

    // What each joint is fixed to, and where it sits there with everything at rest.
    let values = controls.map(\.value)
    var owner = [Int](), placed = [Frame](), world = [Frame]()
    // A slide that is pushed along weighs on what pushes it, and turns with what it sits on.
    var carried = [Int: Int]()
    for (i, l) in links.enumerated() {
      let rest = l.posed(l.amount(values, 0))
      world.append(l.parent < 0 ? rest : world[l.parent].child(rest))
      if moving.contains(i) || i == housing?.link {
        owner.append(i)
        placed.append(Frame(p: .zero, q: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)))
      } else if l.parent < 0 {
        owner.append(-1)
        placed.append(rest)
      } else {
        owner.append(owner[l.parent])
        placed.append(placed[l.parent].child(rest))
      }
      if let f = follows[i], owner[i] >= 0, l.slides, links[f.leader].slides, f.part.ratio == 1, f.part.path == nil { carried[i] = f.leader } else if l.parent >= 0, owner[i] != i {
        carried[i] = carried[l.parent]
      }
    }
    let bodyOf = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    if let housing, owner.indices.contains(where: { i in moving.contains(i) && Self.root(i, links, owner, moving) != housing.link }) {
      let loose = order.first { Self.root($0, links, owner, moving) != housing.link }!
      throw fail("\(ids[loose]) is not mounted on the housing \(ids[housing.link]).")
    }

    // Masses.
    var weights = [Int: Weight]()
    var starts = [(body: Int, rpm: Float)]()
    for part in machine.parts {
      if case .weight(let w) = part {
        let i = try link(w.joint)
        guard i == housing?.link || moving.contains(i) else {
          throw fail("\(w.joint) does not move by itself, so its weight belongs to \(owner[i] < 0 ? "nothing" : ids[owner[i]]).")
        }
        guard w.mass > 0, w.inertia.map({ $0 > 0 }) ?? true else { throw fail("The weight of \(w.joint) must be above zero.") }
        weights[i] = w
      }
      if case .start(let s) = part {
        guard let b = bodyOf[try link(s.joint)] else { throw fail("\(s.joint) is not moved by the machine, so it has no speed to start with.") }
        starts.append((b, s.rpm))
      }
    }
    var known = [UUID: Moments]()
    var sums = [Int: Moments]()
    var pushed = [(from: Int, to: Int, part: Moments)]()
    for piece in pieces where owner[piece.parent] >= 0 && piece.density > 0 {
      let to = owner[piece.parent]
      if weights[to]?.inertia != nil { continue }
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
    var list = [MachineBody]()
    for i in order {
      let l = links[i], up = l.parent < 0 ? -1 : owner[l.parent]
      let at = l.parent < 0 ? l.local : placed[l.parent].child(l.local)
      var m = mass(i)
      if let more = extra[i] {
        m.mass += more.mass
        m.inertia += more.turning
      }
      list.append(MachineBody(
        ids[i], on: bodyOf[up], slides: l.slides, at: at.p.double,
        turn: simd_normalize(simd_quatd(ix: Double(at.q.imag.x), iy: Double(at.q.imag.y), iz: Double(at.q.imag.z), r: Double(at.q.real))),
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
      gravity = world[housing.link].q.inverse.act(V3(0, -9.81, 0)).double
    }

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
    var cylinders = [String]()
    for part in machine.parts {
      let next: MachineCoupling
      switch part {
      case .housing, .weight, .start, .follow: continue
      case .rod(let r):
        next = .rod(try body(r.joint), crank: try body(r.crank), piston: try body(r.piston), length: Double(r.length))
        forces.append("Rod " + r.joint)
      case .gears(let g):
        next = .gears(try Self.mesh(g, first: try body(g.first), second: try body(g.second), links: links, world: world, index: index))
        forces.append("Gears \(g.first) \(g.second)")
      case .cam(let c):
        let f = try body(c.follower)
        next = .cam(try body(c.joint), follower: f, lift: CamLift(height: Double(c.height) * unit(f), center: Double(c.center) * deg, duration: Double(c.duration) * deg),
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
        next = .cylinder(MachineCylinder(
          crank: try body(crank), piston: try body(c.piston), bore: Double(c.bore), compression: Double(c.compression),
          intake: try c.intake.map(body), exhaust: try c.exhaust.map(body), intakeSeat: Double(c.intakeSeat), exhaustSeat: Double(c.exhaustSeat),
          throttle: try slot(c.throttle), ignition: try slot(c.ignition), throat: Double(c.throat), idle: Double(c.idle), tuning: try Self.tuning(c.tuning)))
        forces.append("Cylinder " + c.piston)
        cylinders.append(c.piston)
      case .dogs(let d):
        next = .dogs(MachineDogs(
          try body(d.gear), on: try body(d.shaft), slide: try body(d.slide), count: d.count, play: Double(d.play) * deg, radius: Double(d.radius),
          from: Double(d.faces), edge: Double(d.edge), undercut: Double(d.undercut) * deg, friction: Double(d.friction), number: d.number))
        forces.append("Dogs \(d.gear) \(d.shaft)")
      case .groove(let g):
        next = .groove(try body(g.drum), slide: try body(g.slide), path: GroovePath(g.path.map { .init(Double($0.x) * deg, Double($0.y)) }),
          play: Double(g.play), stiffness: Double(g.stiffness), damping: 0.2)
        forces.append("Groove \(g.drum) \(g.slide)")
      case .notches(let n):
        next = .notches(try body(n.joint), at: n.angles.map { Double($0) * deg }, torque: Double(n.torque))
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
    for s in starts { speeds[s.body] = Double(s.rpm) * turnsPerMinute }
    var changed = true
    while changed {
      changed = false
      for c in couplings {
        let (a, b, ratio): (Int, Int, Double)
        switch c {
        case .gears(let g):
          let way = simd_dot(list[g.first].turn.act(list[g.first].axis), list[g.second].turn.act(list[g.second].axis))
          (a, b, ratio) = (g.first, g.second, -g.radii.x / g.radii.y * (way < 0 ? -1 : 1))
        case .shaft(let x, let y, _, _), .clutch(let x, let y, _, _), .pulledClutch(let x, let y, _, _, _): (a, b, ratio) = (x, y, 1)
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

    model = MachineModel(
      base: base, bodies: list, couplings: couplings, controls: controls.map { MachineControl($0.id, Double($0.value)) },
      timeScale: try slot(machine.timeScale), settle: Double(machine.settle), running: try slot(machine.running), gravity: gravity, cuts: cuts)
    // Everything else that can be wrong is found by making it.
    _ = try MachineGroup(model)
    bodies = order
    self.housing = housing?.link
    names = order.map { ids[$0] }
    slides = list.map(\.slides)
    self.forces = forces
    self.cylinders = cylinders
    var crank: Int?, motor: Int?, used = Set<Int>(), worked = [Int]()
    if let t = model.timeScale { used.insert(t) }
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
      case .rider(let r):
        worked = [r.clutch, r.up, r.down, r.throttle].compactMap { $0 }
        used.formUnion(worked + [r.on, r.gear])
      default: break
      }
    }
    followers = follows.sorted { $0.key < $1.key }.map { i, f in
      let one = links[i].slides ? 1 : deg, other = links[f.leader].slides ? 1 : deg
      let path = f.part.path.map { GroovePath($0.map { .init(Double($0.x) * other, Double($0.y) * one) }) }
      return Follower(link: i, body: bodyOf[f.leader]!, ratio: Double(f.part.ratio) * one / other, path: path)
    }
    lead = crank ?? motor ?? 0
    steers = used
    ridden = worked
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
      "friction": \.friction, "frictionPressure": \.frictionPressure, "frictionSpeed": \.frictionSpeed, "frictionSquare": \.frictionSquare,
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
}
