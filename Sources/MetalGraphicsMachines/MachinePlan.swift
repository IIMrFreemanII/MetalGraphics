import Foundation
import simd

typealias V3 = SIMD3<Double>
typealias M3 = simd_double3x3

@inline(__always) func dot(_ a: UnsafePointer<Double>, _ b: UnsafePointer<Double>, _ n: Int) -> Double {
  var i = 0
  var sum = SIMD4<Double>.zero
  while i + 4 <= n {
    let x = UnsafeRawPointer(a + i).loadUnaligned(as: SIMD4<Double>.self)
    let y = UnsafeRawPointer(b + i).loadUnaligned(as: SIMD4<Double>.self)
    sum.addProduct(x, y)
    i += 4
  }
  var total = sum.x + sum.y + sum.z + sum.w
  while i < n {
    total += a[i] * b[i]
    i += 1
  }
  return total
}
@inline(__always) func addScaled(_ y: UnsafeMutablePointer<Double>, _ x: UnsafePointer<Double>, _ s: Double, _ n: Int) {
  for i in 0..<n { y[i] += x[i] * s }
}

/// Crank, rod and piston: the piston's place and the rod's angle as functions of the crank's.
struct RodPlan {
  let crank, rod, piston: Int
  let length, radius, angle, along, offset, side, rodSign: Double
  /// The piston's place at the top, and the crank's angle there.
  let top, stroke, topAngle: Double

  init(_ model: MachineModel, rod r: Int, crank c: Int, piston p: Int, length: Double) throws {
    let bodies = model.bodies
    let (rod, crank, piston) = (bodies[r], bodies[c], bodies[p])
    let a = simd_normalize(crank.turn.act(crank.axis)), s = simd_normalize(piston.turn.act(piston.axis))
    guard rod.parent == c, !rod.slides, !crank.slides, piston.slides, crank.parent == piston.parent else {
      throw MachineError("The rod \(rod.name) must hang on its crank \(crank.name), and the piston \(piston.name) slide beside the crank.")
    }
    guard abs(simd_dot(a, s)) < 1e-6 else {
      throw MachineError("The piston \(piston.name) must slide square to the crank \(crank.name).")
    }
    let e2 = simd_cross(a, s)
    let pin = crank.turn.act(rod.place), to = piston.place - crank.place
    let c1 = simd_dot(pin, s), c2 = simd_dot(pin, e2)
    radius = (c1 * c1 + c2 * c2).squareRoot()
    angle = atan2(c2, c1)
    along = simd_dot(to, s)
    offset = simd_dot(to, e2)
    side = along < 0 ? -1 : 1
    let rodAxis = crank.turn.act(rod.turn.act(rod.axis))
    guard abs(abs(simd_dot(rodAxis, a)) - 1) < 1e-6 else {
      throw MachineError("The rod \(rod.name) must turn about an axis along its crank's.")
    }
    rodSign = simd_dot(rodAxis, a) < 0 ? -1 : 1
    self.length = length
    guard radius > 0, length > (radius + abs(offset)) * 1.0001 else {
      throw MachineError("The rod \(rod.name) is too short to pass its crank: \(length) m against \(radius + abs(offset)) m.")
    }
    self.crank = c
    self.rod = r
    self.piston = p
    let high = ((length + radius) * (length + radius) - offset * offset).squareRoot()
    let low = ((length - radius) * (length - radius) - offset * offset).squareRoot()
    top = side * high
    stroke = high - low
    // Half a turn is always the one ahead: a pin just as far to either side must not decide on which turn its cylinder fires.
    var ahead = atan2(offset, side * high) - angle
    while ahead > .pi + 1e-6 { ahead -= 2 * .pi }
    while ahead < -.pi + 1e-6 { ahead += 2 * .pi }
    topAngle = ahead
  }
  struct Value {
    var piston, slope, curve, rod, rodSlope, rodCurve: Double
  }
  @inline(__always) func value(_ q: Double) -> Value {
    let (s, c) = (sin(q + angle), cos(q + angle))
    let c1 = radius * c, c2 = radius * s, e = offset - c2
    let d = (length * length - e * e).squareRoot()
    let d1 = e * c1 / d
    let d2 = (-c1 * c1 - e * c2 - d1 * d1) / d
    return Value(
      piston: c1 + side * d - along, slope: side * d1 - c2, curve: side * d2 - c1,
      rod: (asin(side * e / length) - q) * rodSign, rodSlope: (-side * c1 / d - 1) * rodSign,
      rodCurve: side * (c2 * d + c1 * d1) / (d * d) * rodSign)
  }
}

struct BodyPlan {
  var parent: Int
  var slides: Bool
  /// Turning it changes nothing but its own angle: its share of the masses is added once.
  var constant: Bool
  /// The freedom it follows.
  var freedom: Int
  var place: V3
  var rest: M3
  var axis: V3
  var mass: Double
  var center: V3
  var inertia: M3
  /// The first of its columns, how many, and for each of them the parent's column or -1.
  var columns, columnCount: Int
  /// Which of its columns its own joint adds to.
  var own: Int
}

enum RowKind { case contact, backlash, spring, limited, freewheel }
/// What says how wide a row's gap is: its joints' places in proportion, or a shape between them. A cam's row begins with its
/// follower, a lever's and a groove's with the slide, those of dogs with the gear and with the slide.
enum RowShape { case joints, teeth, cam, lever, groove, flanks, faces, ratchet, ring, finger }
/// What says how much a brake or a clutch can hold: its own size times its control, a cylinder's friction, a lever that lets
/// go of it, a road with its brake, or the ring that is pushed onto a cone. One of `speed` holds the speed its control asks for.
enum LimitRule { case own, cylinder, speed, pulled, road, cone }

/// One thing that acts between two joints, or on one.
struct RowPlan {
  var kind: RowKind
  var shape: RowShape
  /// The coupling whose force it is, or -1 when another row of that says it.
  var coupling: Int
  var first, second: Int
  /// How much the gap opens with each body's position. A shape's are worked out as it turns.
  var ja, jb: Double
  /// A differential joins three.
  var third = -1, jc = 0.0
  var offset: Double
  /// `zeta` is the damping as a part of critical, where that says how large `c` is.
  var k, c, zeta, theta, half: Double
  var rule: LimitRule
  /// `more` is what a clutch still drags when it is pulled, what a road's brake adds, or a governor's speed for each unit.
  var limit, more: Double
  var control: Int
  /// The mesh, cam, lever, groove, dogs, ratchet or cylinder it comes from.
  var source: Int
  var grounded: Bool
  /// Friction that grows with the load on dogs: the first of them in `MachinePlan.grips`, and how many.
  var grip = 0, grips = 0
}

/// Dogs with the rows that hold them.
struct DogPlan {
  let spec: MachineDogs
  /// 1 when the slide goes up to go in.
  let way, pitch: Double
  let flanks, faces: Int
}
/// Where dogs are in a step.
struct DogPlace {
  /// The gear's turn from the middle of the nearest gap, how deep the slide is past where the faces meet, and how much
  /// more than half its play a flank has at that depth.
  var angle = 0.0, depth = 0.0, room = 0.0
  /// How deep it can go at the start of the step, and how that changes with the angle over all of the step.
  var face = 0.0, slope = 0.0
  /// In front of a gap, and in it for good.
  var open = false, locked = false
}
/// A cone ring with the rows that hold the sleeve before it and the gear on it.
struct RingPlan {
  /// Before the sleeve; turned aside by it, up or down; and out of its way.
  static let before = 0.0, through = 2.0
  let spec: MachineSynchro
  let way: Double
  let stop, cone: Int
}
struct NotchPlan {
  let body: Int
  let torque: Double
  let at: [Double]
}
struct RatchetPlan {
  let step, ratio, lead, start: Double
}

struct MeshTable {
  static let size = 64
  let radius, pitch, friction: Double
  /// The stiffness by where the teeth are in one pitch, 1 on average, and the arms their friction has on
  /// the first and the second gear.
  var stiffness = [Double](), first = [Double](), second = [Double]()

  init(_ g: GearMesh) {
    radius = g.radii.x
    pitch = g.pitch
    friction = g.friction
    let r2 = abs(g.radii.y), path = g.contactRatio * g.pitch
    // Bevel gears touch as wider ones side by side would, and only a part of that friction turns them.
    let lean = g.cones.map { SIMD2(cos($0.x), cos($0.y)) } ?? .one, wide = SIMD2(g.radii.x, r2) / lean
    // Where neither gear slides on the other.
    let still = g.radii.y > 0 ? g.span * wide.x / (wide.x + wide.y) : -g.span * g.radii.x / (r2 - g.radii.x)
    func share(_ s: Double) -> Double {
      let x = s / path
      guard x > 0, x < 1 else { return 0 }
      let y = 2 * x - 1, ramp = min(1, min(x, 1 - x) / 0.08)
      return (1 - 0.45 * y * y) * ramp * ramp * (3 - 2 * ramp)
    }
    for i in 0..<Self.size {
      var sum = 0.0, a = 0.0, b = 0.0
      let slices = g.overlap > 0.01 ? 16 : 1
      for slice in 0..<slices {
        let shift = g.overlap * (Double(slice) + 0.5) / Double(slices)
        for pair in -Int(g.overlap.rounded(.up))...Int((g.contactRatio + 1).rounded(.up)) {
          let s = (Double(i) / Double(Self.size) + Double(pair) + shift) * g.pitch, w = share(s)
          guard w > 0 else { continue }
          let one = g.approach + s, two = abs(g.span - one)
          let way: Double = one > still ? 1 : -1
          sum += w
          a += w * way * one * lean.x
          b += w * way * two * lean.y
        }
      }
      stiffness.append(sum)
      first.append(sum > 0 ? a / sum : 0)
      second.append(sum > 0 ? b / sum : 0)
    }
    let mean = stiffness.reduce(0, +) / Double(Self.size)
    for i in stiffness.indices { stiffness[i] = max(0.15, stiffness[i] / mean) }
  }
}

struct CylinderPlan {
  static let stateSize = 24
  let rod: Int
  let area, clearance, displaced: Double
  let spec: MachineCylinder
  let coupling: Int
  let intakeMost, exhaustMost, throatArea, heatSize: Double
  /// The spaces at the valves' other sides, with half of the pipe's own.
  let before, behind: Double
  init(_ c: MachineCylinder, rod index: Int, _ rod: RodPlan, coupling: Int) {
    self.rod = index
    spec = c
    self.coupling = coupling
    area = .pi * c.bore * c.bore / 4
    displaced = area * rod.stroke
    clearance = displaced / (c.compression - 1)
    // All its valves together.
    intakeMost = 0.8 * .pi * c.intakeSeat * c.intakeSeat / 4 * Double(c.valves)
    exhaustMost = 0.8 * .pi * c.exhaustSeat * c.exhaustSeat / 4 * Double(c.valves)
    throatArea = .pi * c.throat * c.throat / 4
    heatSize = 3.26 * pow(c.bore, -0.2) * c.tuning.heat
    before = c.plenum + (c.runner.map { $0.length * $0.area / 2 } ?? 0)
    behind = c.header.map { $0.port + $0.length * $0.area / 2 } ?? 0
  }
}

/// What a machine is made of, checked and in the order the solver goes through it.
struct MachinePlan {
  var bodies = [BodyPlan]()
  var rods = [RodPlan]()
  /// For each body the rod whose function moves it, and whether it is that rod's piston. -1 for its own freedom.
  var follows = [Int]()
  var freedoms = 0
  var freedomBody = [Int]()
  var columnParent = [Int](), columnFreedom = [Int]()
  var rows = [RowPlan]()
  var meshes = [MeshTable]()
  var cams = [CamLift]()
  var levers = [(arm: Double, angle: Double, lash: Double)]()
  var cylinders = [CylinderPlan]()
  /// The chamber's space with half of each pipe's.
  var chamber = 0.0
  var dogs = [DogPlan]()
  var grips = [Int]()
  var grooves = [GroovePath]()
  var rings = [RingPlan]()
  var gates = [MachineGate]()
  /// The rows of the gates' rails, one gate after another.
  var fingers = [Int]()
  var notches = [NotchPlan]()
  var ratchets = [RatchetPlan]()
  var roads = [MachineRoad]()
  var rider: MachineRider?
  /// For each row the joint freedoms it moves, from the first, and for each pair of rows those that both do.
  var touches = [Int](), touchFrom = [Int]()
  var shares = [Int32](), shareFrom = [Int32]()
  /// For each freedom the first that it shares a mass with.
  var envelope = [Int]()
  /// The largest turn in a step, for each freedom.
  var largest = [Double]()
  /// The contacts, springs and brakes that are worked out at once. Their time grows with the cube of how many are in use.
  static let mostRows = 96

  init(_ model: MachineModel) throws {
    let count = model.bodies.count
    guard (1...256).contains(count) else { throw MachineError("A machine has 1 to 256 moving bodies, not \(count).") }
    var names = Set<String>()
    for (i, b) in model.bodies.enumerated() {
      guard names.insert(b.name).inserted else { throw MachineError("Two bodies are called \(b.name).") }
      guard b.parent.map({ $0 >= 0 && $0 < i }) ?? true else { throw MachineError("\(b.name) comes before what it is mounted on.") }
      guard b.mass >= 0, b.mass.isFinite, simd_length_squared(b.axis) > 1e-12, simd_reduce_max(simd_abs(b.place)) < 1e4 else {
        throw MachineError("\(b.name) has no usable mass, place or axis.")
      }
    }
    func check(_ i: Int) throws {
      guard model.bodies.indices.contains(i) else { throw MachineError("A coupling names a body that does not exist.") }
    }
    func control(_ i: Int?) throws -> Int {
      guard let i else { return -1 }
      guard model.controls.indices.contains(i) else { throw MachineError("A coupling names a control that does not exist.") }
      return i
    }
    follows = Array(repeating: -1, count: count)
    for case .rod(let r, let c, let p, let length) in model.couplings {
      for i in [r, c, p] { try check(i) }
      guard follows[r] < 0, follows[p] < 0, follows[c] < 0 else {
        throw MachineError("\(model.bodies[r].name) or its piston already follows another rod.")
      }
      follows[r] = rods.count * 2
      follows[p] = rods.count * 2 + 1
      rods.append(try RodPlan(model, rod: r, crank: c, piston: p, length: length))
    }
    var freedomOf = [Int](repeating: -1, count: count)
    for i in 0..<count where follows[i] < 0 {
      freedomOf[i] = freedoms
      freedomBody.append(i)
      freedoms += 1
    }
    for r in rods {
      freedomOf[r.rod] = freedomOf[r.crank]
      freedomOf[r.piston] = freedomOf[r.crank]
    }
    let parents = Set(model.bodies.compactMap(\.parent))
    var columnsOf = [[Int]]()
    for (i, b) in model.bodies.enumerated() {
      let above = b.parent.map { columnsOf[$0] } ?? []
      let start = columnParent.count
      var mine = above
      for k in above.indices { columnParent.append(bodies[b.parent!].columns + k) }
      let own: Int
      if let k = mine.firstIndex(of: freedomOf[i]) { own = k } else {
        own = mine.count
        mine.append(freedomOf[i])
        columnParent.append(-1)
      }
      columnsOf.append(mine)
      columnFreedom += mine
      let axis = simd_normalize(b.axis)
      // A rotor in balance about its own axis: its mass matrix entry never changes.
      let onAxis = simd_length(b.center - axis * simd_dot(b.center, axis)) < 1e-7
      let along = b.inertia * axis, spin = simd_dot(along, axis)
      let square = simd_length(along - axis * spin) <= 1e-6 * max(1e-12, abs(spin))
      let across = simd_normalize(simd_cross(axis, abs(axis.x) < 0.9 ? [1, 0, 0] : [0, 1, 0])), other = simd_cross(axis, across)
      let i1 = simd_dot(across, b.inertia * across), i2 = simd_dot(other, b.inertia * other)
      let round = abs(i1 - i2) <= 1e-3 * max(abs(i1), abs(i2)) && abs(simd_dot(across, b.inertia * other)) <= 1e-3 * max(abs(i1), 1e-15)
      bodies.append(BodyPlan(
        parent: b.parent ?? -1, slides: b.slides,
        constant: !b.slides && b.parent == nil && !parents.contains(i) && onAxis && square && round && follows[i] < 0,
        freedom: freedomOf[i], place: b.place, rest: M3(b.turn), axis: axis, mass: b.mass, center: b.center,
        inertia: b.inertia, columns: start, columnCount: mine.count, own: own))
    }
    largest = [Double](repeating: model.largestTurn * 24, count: freedoms)
    func fine(_ body: Int) { largest[freedomOf[body]] = min(largest[freedomOf[body]], model.bodies[body].slides ? .infinity : model.largestTurn) }

    func row(
      _ kind: RowKind, shape: RowShape = .joints, _ coupling: Int, _ a: Int, _ b: Int = -1, ja: Double = 1, jb: Double = 0, offset: Double = 0,
      k: Double = 0, c: Double = 0, zeta: Double = 0, half: Double = 0, rule: LimitRule = .own, limit: Double = 0, more: Double = 0,
      control: Int = -1, source: Int = -1, grounded: Bool = false
    ) {
      rows.append(RowPlan(
        kind: kind, shape: shape, coupling: coupling, first: a, second: b, ja: ja, jb: jb, offset: offset, k: k, c: c, zeta: zeta, theta: 1,
        half: half, rule: rule, limit: limit, more: more, control: control, source: source, grounded: grounded))
    }
    /// Two joints that turn or slide along the same line, and whether they count the same way.
    func along(_ a: Int, _ b: Int) -> Double {
      let one = model.bodies[a], two = model.bodies[b]
      return simd_dot(simd_normalize(one.turn.act(one.axis)), simd_normalize(two.turn.act(two.axis)))
    }
    func hinge(_ i: Int) throws -> MachineBody {
      try check(i)
      let b = model.bodies[i]
      guard !b.slides else { throw MachineError("\(b.name) slides, and this needs something that turns.") }
      return b
    }
    func positive(_ values: Double..., for name: String) throws {
      guard values.allSatisfy({ $0 > 0 && $0.isFinite }) else { throw MachineError("The \(name) needs sizes above zero.") }
    }
    for (index, coupling) in model.couplings.enumerated() {
      let name = coupling.name(model.bodies)
      switch coupling {
      case .rod(_, let crank, _, _): fine(crank)
      case .gears(let g):
        let a = try hinge(g.first), b = try hinge(g.second)
        guard a.parent == b.parent else { throw MachineError("The gears \(a.name) and \(b.name) must be mounted on the same part.") }
        let way = g.cones == nil ? along(g.first, g.second) : 1
        guard abs(way) > 0.99999 else { throw MachineError("The gears \(a.name) and \(b.name) must have parallel axes.") }
        try positive(g.radii.x, abs(g.radii.y), g.stiffness, g.pitch, g.contactRatio, for: name)
        guard g.backlash >= 0, abs(g.offset) <= g.backlash / 2 + 1e-9 else {
          throw MachineError("The teeth of \(a.name) and \(b.name) overlap by \(abs(g.offset) - g.backlash / 2) m where they start.")
        }
        // A quarter of a tooth at most.
        for (body, r) in [(g.first, g.radii.x), (g.second, abs(g.radii.y))] {
          largest[freedomOf[body]] = min(largest[freedomOf[body]], g.pitch / r / 8)
        }
        row(.backlash, shape: .teeth, index, g.first, g.second, ja: g.radii.x, jb: g.radii.y * (way < 0 ? -1 : 1), offset: g.offset,
          k: g.stiffness, zeta: g.damping, half: g.backlash / 2, source: meshes.count)
        meshes.append(MeshTable(g))
      case .cam(let a, let f, let lift, let k, let c):
        _ = try hinge(a)
        try check(f)
        try positive(lift.height, lift.duration, k, for: name)
        guard (0...1.5).contains(lift.fullness) else { throw MachineError("The \(name) needs a fullness of 0 to 1.5.") }
        fine(a)
        row(.contact, shape: .cam, index, f, a, k: k, c: c, source: cams.count)
        cams.append(lift)
      case .push(let a, let s, let arm, let angle, let lash, let k, let c):
        _ = try hinge(a)
        try check(s)
        try positive(arm, k, for: name)
        row(.contact, shape: .lever, index, s, a, k: k, c: c, source: levers.count)
        levers.append((arm, angle, lash))
      case .belt(let a, let b, let radii, let k, let c):
        _ = (try hinge(a), try hinge(b))
        let way = along(a, b)
        try positive(k, radii.x, radii.y, for: name)
        guard abs(way) > 0.99999 else { throw MachineError("The \(name) needs two parallel axes.") }
        row(.spring, index, a, b, ja: radii.x, jb: way < 0 ? radii.y : -radii.y, k: k, c: c)
      case .shaft(let a, let b, let k, let c):
        try check(a)
        try check(b)
        try positive(k, for: name)
        let way = along(a, b)
        guard model.bodies[a].slides == model.bodies[b].slides, abs(way) > 0.99999 else { throw MachineError("The \(name) must join two parts on one axis.") }
        row(.spring, index, a, b, ja: 1, jb: way < 0 ? 1 : -1, k: k, c: c)
      case .spring(let a, _, _, _): try check(a)
      case .stop(let a, let limit, let above, let k, let c):
        try check(a)
        try positive(k, for: name)
        row(.contact, index, a, ja: above ? -1 : 1, offset: above ? limit : -limit, k: k, c: c)
      case .friction(let a, let dry, _):
        try check(a)
        if dry > 0 { row(.limited, index, a, limit: dry) }
      case .motor(let a, let torque, let speed, let c):
        try check(a)
        // It turns the other way where both are negative.
        try positive(abs(torque), torque * speed, for: name)
        _ = try control(c)
      case .governor(let a, let torque, let gain, let c):
        try check(a)
        try positive(torque, for: name)
        row(.limited, index, a, rule: .speed, limit: torque, more: gain, control: try control(c))
      case .brake(let a, let torque, let c, let grounded):
        try check(a)
        try positive(torque, for: name)
        row(.limited, index, a, limit: torque, control: try control(c), grounded: grounded)
      case .clutch(let a, let b, let torque, let c):
        _ = try hinge(a)
        _ = try hinge(b)
        try positive(torque, for: name)
        row(.limited, index, a, b, ja: 1, jb: -1, limit: torque, control: try control(c))
      case .pulledClutch(let a, let b, let torque, let drag, let c):
        _ = try hinge(a)
        _ = try hinge(b)
        try positive(torque, for: name)
        guard drag >= 0, drag < torque else { throw MachineError("The \(name) must drag less than it can carry.") }
        row(.limited, index, a, b, ja: 1, jb: -1, rule: .pulled, limit: torque, more: drag, control: try control(c))
      case .differential(let a, let b, let c, let k, let holds, let hand):
        for i in [a, b, c] {
          guard try hinge(i).parent == nil, follows[i] < 0 else { throw MachineError("The \(name) must join three shafts in the housing.") }
        }
        guard along(a, b) > 0.99999, along(a, c) > 0.99999, a != b, b != c, a != c else { throw MachineError("The \(name) needs three parts that turn about one axis, the same way.") }
        try positive(k, for: name)
        guard holds >= 0 else { throw MachineError("The \(name) holds with a torque of zero or more.") }
        row(.spring, index, a, b, ja: 1, jb: -0.5, k: k)
        rows[rows.count - 1].third = c
        rows[rows.count - 1].jc = -0.5
        if holds > 0 { row(.limited, -1, b, c, ja: 1, jb: -1, limit: holds, control: try control(hand)) }
      case .freewheel(let a, let b):
        _ = try hinge(a)
        _ = try hinge(b)
        // It opens when what it drives runs ahead.
        row(.freewheel, index, b, a, ja: 1, jb: -1)
      case .cylinder(let c):
        guard let i = rods.firstIndex(where: { $0.crank == c.crank && $0.piston == c.piston }) else {
          throw MachineError("The \(name) needs a rod between its crank and piston.")
        }
        for v in [c.intake, c.exhaust] { if let v { try check(v) } }
        _ = try control(c.throttle)
        _ = try control(c.ignition)
        guard c.bore > 0, c.compression > 1.5, c.compression < 30, c.plenum > 0 else {
          throw MachineError("The \(name) needs a bore, and a compression between 1.5 and 30.")
        }
        guard c.valves > 0, c.phase == 0 || c.phase == 360 else { throw MachineError("The \(name) needs valves, and a phase of 0 or 360°.") }
        for p in [c.runner, c.header].compactMap({ $0 }) { try positive(p.length, p.area, p.port, for: "pipe of the " + name) }
        guard (c.runner == nil && c.header == nil) || model.manifold != nil else { throw MachineError("The pipes of the \(name) need a manifold.") }
        fine(c.crank)
        row(.limited, index, c.crank, rule: .cylinder, source: cylinders.count)
        cylinders.append(CylinderPlan(c, rod: i, rods[i], coupling: index))
        chamber += c.runner.map { $0.length * $0.area / 2 } ?? 0
      case .dogs(let d):
        let gear = try hinge(d.gear), shaft = try hinge(d.shaft)
        try check(d.slide)
        let slide = model.bodies[d.slide]
        guard slide.slides else { throw MachineError("\(slide.name) turns, and the \(name) need something that slides.") }
        guard along(d.gear, d.shaft) > 0.99999 else { throw MachineError("\(gear.name) and \(shaft.name) must turn about one axis, the same way.") }
        try positive(Double(d.count), d.radius, d.stiffness, d.faces, abs(d.from), d.edge, for: name)
        let pitch = 2 * .pi / Double(d.count)
        // Edges that meet leave a point.
        guard d.play > 0, d.play + 2 * d.edge / d.radius < pitch * (1 + 1e-6) else {
          throw MachineError("The \(name) leave no room for a dog: \(d.count) of them with \(d.play * 180 / .pi)° of play.")
        }
        guard d.undercut >= 0, d.undercut < 0.5, d.friction >= 0 else { throw MachineError("The \(name) need an undercut below 30°.") }
        dogs.append(DogPlan(spec: d, way: d.from < 0 ? -1 : 1, pitch: pitch, flanks: rows.count, faces: rows.count + 1))
        row(.backlash, shape: .flanks, index, d.gear, d.shaft, ja: 1, jb: -1, k: d.stiffness, zeta: d.damping, half: d.play / 2, source: dogs.count - 1)
        row(.contact, shape: .faces, -1, d.slide, k: d.faces, zeta: d.damping, source: dogs.count - 1)
      case .groove(let a, let s, let path, let play, let k, let zeta):
        _ = try hinge(a)
        try check(s)
        try positive(k, for: name)
        let angles = path.points.map(\.angle)
        guard angles.count > 1, zip(angles, angles.dropFirst()).allSatisfy({ $0 < $1 }), play >= 0, path.points.allSatisfy({ $0.place.isFinite }) else {
          throw MachineError("The path of the \(name) needs two or more places, by rising angle.")
        }
        // A tenth of its steepest part in a step at most.
        let least = zip(angles, angles.dropFirst()).map { $1 - $0 }.min()!
        largest[freedomOf[a]] = min(largest[freedomOf[a]], least / 10)
        row(.backlash, shape: .groove, index, s, a, k: k, zeta: zeta, half: play / 2, source: grooves.count)
        grooves.append(path)
      case .synchro(let s):
        let gear = try hinge(s.gear), shaft = try hinge(s.shaft)
        try check(s.slide)
        guard model.bodies[s.slide].slides else { throw MachineError("\(model.bodies[s.slide].name) turns, and the \(name) needs something that slides.") }
        guard along(s.gear, s.shaft) > 0.99999 else { throw MachineError("\(gear.name) and \(shaft.name) must turn about one axis, the same way.") }
        try positive(abs(s.from), s.through, s.cone, s.points, s.stiffness, for: name)
        rings.append(RingPlan(spec: s, way: s.from < 0 ? -1 : 1, stop: rows.count, cone: rows.count + 1))
        row(.contact, shape: .ring, index, s.slide, k: s.stiffness, zeta: s.damping, source: rings.count - 1)
        row(.limited, -1, s.gear, s.shaft, ja: 1, jb: -1, rule: .cone, limit: s.cone, source: rings.count - 1)
      case .gate(let g):
        try check(g.stick)
        try check(g.across)
        _ = try control(g.gear)
        try positive(abs(g.arm), g.push, g.side, g.stiffness, for: name)
        guard g.play >= 0, !g.rails.isEmpty, g.rails.count == g.at.count, g.places.allSatisfy({ g.rails.indices.contains($0.rail) }) else {
          throw MachineError("The \(name) needs a place across for each of its rails, and gears that lie on them.")
        }
        for (i, rail) in g.rails.enumerated() {
          try check(rail)
          guard model.bodies[rail].slides else { throw MachineError("\(model.bodies[rail].name) turns, and the \(name) needs rails that slide.") }
          row(.backlash, shape: .finger, i == 0 ? index : -1, rail, g.stick, k: g.stiffness, zeta: 0.3, half: g.play / 2, source: gates.count)
          fingers.append(rows.count - 1)
        }
        gates.append(g)
      case .notches(let a, let at, let torque):
        try check(a)
        try positive(torque, for: name)
        guard at.count > 1, zip(at, at.dropFirst()).allSatisfy({ $0 < $1 }) else { throw MachineError("The \(name) need two or more angles, rising.") }
        let least = zip(at, at.dropFirst()).map { $1 - $0 }.min()!
        largest[freedomOf[a]] = min(largest[freedomOf[a]], least / 10)
        // Both of its ends are one row. Its bed there is as hard as a stop.
        row(.backlash, index, a, offset: -(at[0] + at[at.count - 1]) / 2, k: torque * 4000, zeta: 0.3, half: (at[at.count - 1] - at[0]) / 2 + least / 40)
        notches.append(NotchPlan(body: a, torque: torque, at: at))
      case .ratchet(let a, let d, let step, let ratio, let lead, let start):
        _ = try hinge(a)
        _ = try hinge(d)
        try positive(step, abs(ratio), for: name)
        guard lead >= 0, lead < step / 2 else { throw MachineError("The hook of the \(name) must touch within half a step.") }
        row(.contact, shape: .ratchet, index, d, a, k: 3000, zeta: 0.3, source: ratchets.count)
        ratchets.append(RatchetPlan(step: step, ratio: ratio, lead: lead, start: start))
      case .road(let r):
        _ = try hinge(r.joint)
        try positive(r.mass, abs(r.reach), for: name)
        guard r.drag >= 0, r.rolling >= 0, r.grip >= 0 else { throw MachineError("The \(name) needs drag and grip of zero or more.") }
        let weight = r.mass * 9.81 * abs(r.reach)
        row(.limited, index, r.joint, rule: .road, limit: weight * r.rolling, more: weight * r.grip, control: try control(r.brake), grounded: true)
        _ = try control(r.hill)
        roads.append(r)
      case .rider(let r):
        for i in [r.engine, r.output, r.drum, r.lever] { _ = try hinge(i) }
        for c in [r.on, r.gear, r.clutch, r.up, r.down] { _ = try control(c) }
        _ = try control(r.throttle)
        guard rider == nil else { throw MachineError("A machine has one rider.") }
        let angles = r.places.map(\.angle)
        guard angles.count > 1, zip(angles, angles.dropFirst()).allSatisfy({ $0 < $1 }), r.low > 0, r.low < r.high else {
          throw MachineError("The \(name) needs the drum's places by rising angle, and the engine's speeds.")
        }
        rider = r
      }
    }
    // Loaded dogs hold the part they slide with: by its own friction, or by some of theirs.
    for slide in Set(dogs.map(\.spec.slide)).sorted() {
      let mine = dogs.indices.filter { dogs[$0].spec.slide == slide && dogs[$0].spec.friction > 0 }
      guard !mine.isEmpty else { continue }
      let dry = rows.indices.first { r in
        guard rows[r].coupling >= 0, case .friction(let a, _, _) = model.couplings[rows[r].coupling] else { return false }
        return a == slide
      }
      if dry == nil { row(.limited, -1, slide) }
      let r = dry ?? rows.count - 1
      (rows[r].grip, rows[r].grips) = (grips.count, mine.count)
      grips += mine
    }
    guard rows.count <= Self.mostRows else {
      throw MachineError("The machine has \(rows.count) contacts, springs and brakes; it may have \(Self.mostRows). Let a shaft between two halves of it be `apart`.")
    }
    for c in [model.timeScale, model.running] { _ = try control(c) }
    skipZeros()
  }

  /// Most rows move two joints of dozens. What each of them reaches through the masses that joints share, and what every
  /// two have in common, does not change.
  private mutating func skipZeros() {
    envelope = Array(0..<freedoms)
    for b in bodies {
      let list = columnFreedom[b.columns..<(b.columns + b.columnCount)]
      if let low = list.min() { for f in list { envelope[f] = min(envelope[f], low) } }
    }
    var sets = [[Int]]()
    for r in rows {
      var on = Set([bodies[r.first].freedom])
      if r.second >= 0 { on.insert(bodies[r.second].freedom) }
      if r.third >= 0 { on.insert(bodies[r.third].freedom) }
      // An edge pushes the slide out and the two that turn apart.
      if r.shape == .faces { for b in [dogs[r.source].spec.gear, dogs[r.source].spec.shaft] { on.insert(bodies[b].freedom) } }
      if r.shape == .ring { for b in [rings[r.source].spec.gear, rings[r.source].spec.shaft] { on.insert(bodies[b].freedom) } }
      for i in 0..<freedoms where !on.contains(i) && on.contains(where: { $0 < i && $0 >= envelope[i] }) { on.insert(i) }
      sets.append(on.sorted())
      touchFrom.append(touches.count)
      touches += sets[sets.count - 1]
    }
    touchFrom.append(touches.count)
    for i in sets.indices {
      for j in 0...i {
        shareFrom.append(Int32(shares.count))
        shares += sets[i].filter(sets[j].contains).map(Int32.init)
      }
    }
    shareFrom.append(Int32(shares.count))
  }
}
