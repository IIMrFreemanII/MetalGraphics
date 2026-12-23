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
    topAngle = atan2(offset, side * high) - angle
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

enum RowKind: UInt8 { case contact, backlash, spring, limited, freewheel }

/// One thing that acts between two joints, or on one.
struct RowPlan {
  var kind: RowKind
  var coupling: Int
  var first, second: Int
  /// How much the gap opens with each body's position. A cam's and a lever's are worked out as they turn.
  var ja, jb: Double
  var offset: Double
  var k, c, theta, half: Double
  var limit: Double
  var control: Int
  var gain: Double
  /// The mesh, cam or lever it comes from.
  var source: Int
  var grounded: Bool
  /// A contact between a follower and a cam, rather than a slide and a lever.
  var onCam: Bool
}

struct MeshTable {
  static let size = 64
  let radius, pitch, friction, damping: Double
  /// The stiffness by where the teeth are in one pitch, 1 on average, and the arms their friction has on
  /// the first and the second gear.
  var stiffness = [Double](), first = [Double](), second = [Double]()

  init(_ g: GearMesh) {
    radius = g.radii.x
    pitch = g.pitch
    friction = g.friction
    damping = g.damping
    let r2 = abs(g.radii.y), path = g.contactRatio * g.pitch
    // Where neither gear slides on the other.
    let still = g.radii.y > 0 ? g.span * g.radii.x / (g.radii.x + r2) : -g.span * g.radii.x / (r2 - g.radii.x)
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
          a += w * way * one
          b += w * way * two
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
  static let stateSize = 19
  let rod: Int
  let area, clearance, displaced: Double
  let spec: MachineCylinder
  let coupling: Int
  let intakeMost, exhaustMost, throatArea, heatSize: Double
  init(_ c: MachineCylinder, rod index: Int, _ rod: RodPlan, coupling: Int) {
    self.rod = index
    spec = c
    self.coupling = coupling
    area = .pi * c.bore * c.bore / 4
    displaced = area * rod.stroke
    clearance = displaced / (c.compression - 1)
    intakeMost = 0.8 * .pi * c.intakeSeat * c.intakeSeat / 4
    exhaustMost = 0.8 * .pi * c.exhaustSeat * c.exhaustSeat / 4
    throatArea = .pi * c.throat * c.throat / 4
    heatSize = 3.26 * pow(c.bore, -0.2) * c.tuning.heat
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
  /// The largest turn in a step, for each freedom.
  var largest = [Double]()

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
      _ kind: RowKind, _ coupling: Int, _ a: Int, _ b: Int = -1, ja: Double = 1, jb: Double = 0, offset: Double = 0, k: Double = 0,
      c: Double = 0, half: Double = 0, limit: Double = 0, control: Int = -1, gain: Double = 0, source: Int = -1, grounded: Bool = false, onCam: Bool = false
    ) {
      rows.append(RowPlan(
        kind: kind, coupling: coupling, first: a, second: b, ja: ja, jb: jb, offset: offset, k: k, c: c, theta: 1, half: half,
        limit: limit, control: control, gain: gain, source: source, grounded: grounded, onCam: onCam))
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
        let way = simd_dot(simd_normalize(a.turn.act(a.axis)), simd_normalize(b.turn.act(b.axis)))
        guard abs(way) > 0.99999 else { throw MachineError("The gears \(a.name) and \(b.name) must have parallel axes.") }
        try positive(g.radii.x, abs(g.radii.y), g.stiffness, g.pitch, g.contactRatio, for: name)
        guard g.backlash >= 0, abs(g.offset) <= g.backlash / 2 + 1e-9 else {
          throw MachineError("The teeth of \(a.name) and \(b.name) overlap by \(abs(g.offset) - g.backlash / 2) m where they start.")
        }
        // A quarter of a tooth at most.
        for (body, r) in [(g.first, g.radii.x), (g.second, abs(g.radii.y))] {
          largest[freedomOf[body]] = min(largest[freedomOf[body]], g.pitch / r / 8)
        }
        row(.backlash, index, g.first, g.second, ja: g.radii.x, jb: g.radii.y * (way < 0 ? -1 : 1), offset: g.offset,
          k: g.stiffness, half: g.backlash / 2, source: meshes.count)
        meshes.append(MeshTable(g))
      case .cam(let a, let f, let lift, let k, let c):
        _ = try hinge(a)
        try check(f)
        try positive(lift.height, lift.duration, k, for: name)
        fine(a)
        row(.contact, index, f, a, ja: 1, jb: 0, k: k, c: c, source: cams.count, onCam: true)
        cams.append(lift)
      case .push(let a, let s, let arm, let angle, let lash, let k, let c):
        _ = try hinge(a)
        try check(s)
        try positive(arm, k, for: name)
        row(.contact, index, s, a, ja: 1, jb: 0, k: k, c: c, source: levers.count)
        levers.append((arm, angle, lash))
      case .shaft(let a, let b, let k, let c):
        try check(a)
        try check(b)
        try positive(k, for: name)
        let one = model.bodies[a], two = model.bodies[b]
        let way = simd_dot(simd_normalize(one.turn.act(one.axis)), simd_normalize(two.turn.act(two.axis)))
        guard one.slides == two.slides, abs(way) > 0.99999 else { throw MachineError("The \(name) must join two parts on one axis.") }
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
        row(.limited, index, a, limit: torque, control: try control(c), gain: gain)
      case .brake(let a, let torque, let c, let grounded):
        try check(a)
        try positive(torque, for: name)
        row(.limited, index, a, limit: torque, control: try control(c), grounded: grounded && model.base != nil)
      case .clutch(let a, let b, let torque, let c):
        _ = try hinge(a)
        _ = try hinge(b)
        try positive(torque, for: name)
        row(.limited, index, a, b, ja: 1, jb: -1, limit: torque, control: try control(c))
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
        fine(c.crank)
        row(.limited, index, c.crank, limit: 0, source: cylinders.count)
        cylinders.append(CylinderPlan(c, rod: i, rods[i], coupling: index))
      }
    }
    guard rows.count <= 64 else { throw MachineError("The machine has \(rows.count) contacts, springs and brakes; it may have 64.") }
    for c in [model.timeScale, model.running] { _ = try control(c) }
  }
}
