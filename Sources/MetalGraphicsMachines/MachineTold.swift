import Foundation

/// Something a machine can tell many times in a tick, for whoever makes sound of it. Bodies, couplings and controls go by their
/// place in the model, cylinders by their own number.
public enum MachineSign: Hashable, Sendable {
  /// A cylinder's gas: Pa, K, m³, and the part of it that has not burnt.
  case pressure(Int), heat(Int), volume(Int), fresh(Int)
  /// The openings of its valves and of the throttle it breathes through, in m² that gas really uses.
  case exhaustOpening(Int), intakeOpening(Int), throttleOpening(Int)
  /// A body's angle and speed, in rad or m.
  case place(Int), speed(Int)
  /// The size of all pushes of a coupling, in N or N·m: the mean since it was told last, so that no knock is missed.
  case force(Int)
  /// The push in N between the faces of dogs that are not in yet, a mean like `force`.
  case faces(Int)
  /// A control as the rider or the driver has it.
  case control(Int)
  /// kg of mixture that burn in the exhaust in a second.
  case afterBurn
  /// What the wheel at a corner of a vehicle does.
  case wheel(Int, MachineWheelSign)
  /// m/s of a vehicle's frame along its own axis x, y or z.
  case frame(Int)
  /// N that throw a thing that lies about, by its place in the machine's world, while something touches it: a mean like `force`. At rest it has none.
  case knock(Int)
  /// N with which a vehicle's frame hits the ground and what lies about, and W that it rubs there. Means.
  case bump, scrape
}
/// Of a wheel.
public enum MachineWheelSign: Int, Hashable, Sendable {
  /// N on the ground, m/s of the tread over it along and across the wheel, N that hold it there along and across, and the part of its grip that it uses.
  case load, slipAlong, slipAcross, forceAlong, forceAcross, use
  /// N·m of its brake, its angle in rad and its speed in rad/s.
  case brake, place, speed
}

/// What a machine told from one tick to the next: rows of numbers, one for each sign, in the order they were asked for.
public struct MachineTold: Sendable {
  /// Its own seconds from the tick to the next.
  public let seconds: Double
  /// By row, its own seconds since the tick. The last is `seconds`.
  public let times: [Double]
  public let width: Int
  /// Where a vehicle's frame was at the tick, in the space in which the ground lies.
  public let frame: MachinePlacement?
  /// Where what lies about was then, by its centre of mass in the same space. Empty unless `knock` was asked for.
  public let things: [SIMD3<Double>]
  public let values: [Double]
  public var rows: Int { times.count }
}

/// Writes down what a machine tells while it runs. It only reads.
final class MachineTap {
  /// How many rows there are at least in a second.
  static let rate = 4000.0
  private enum Wire {
    case number(UnsafePointer<Double>)
    /// A valve: how far it is open, by its solver; the round of its seat, and the most it lets through.
    case opening(UnsafePointer<Double>, round: Double, most: Double)
    case share(UnsafePointer<Double>, of: UnsafePointer<Double>)
    case throttle(UnsafePointer<Double>?, idle: Double, area: Double)
    /// Impulses, by their rows.
    case mean(UnsafeMutablePointer<Double>, [Int])
    case nothing
  }
  private var wires = [Wire]()
  private(set) var times = [Double](), values = [Double]()
  private var since = 0.0
  /// The column of what burns in the exhaust, which is known only when the tick is over.
  private let late: Int?
  /// Whether anybody wants to know where the things are.
  private let looks: Bool

  /// Nil where the machine has no such thing.
  init(_ signs: [MachineSign], in group: MachineGroup) {
    late = signs.firstIndex(of: .afterBurn)
    looks = signs.contains { if case .knock = $0 { true } else { false } }
    wires = signs.map { sign in
      switch sign {
      case .pressure(let i): group.gas(i).map { .number($0.state + 7) } ?? .nothing
      case .heat(let i): group.gas(i).map { .number($0.state + 14) } ?? .nothing
      case .volume(let i): group.gas(i).map { .number($0.state + 6) } ?? .nothing
      case .fresh(let i): group.gas(i).map { .share($0.state + 2, of: $0.state) } ?? .nothing
      case .exhaustOpening(let i): group.gas(i).flatMap { g in g.plan.spec.exhaust.map { Self.valve($0, g.plan.spec.exhaustSeat, g.plan.exhaustMost, g) } } ?? .nothing
      case .intakeOpening(let i): group.gas(i).flatMap { g in g.plan.spec.intake.map { Self.valve($0, g.plan.spec.intakeSeat, g.plan.intakeMost, g) } } ?? .nothing
      case .throttleOpening(let i):
        group.gas(i).map { g in
          let c = g.plan.spec
          if c.runner != nil, let m = g.solver.model.manifold { return .throttle(m.throttle.map { UnsafePointer(g.solver.acting + $0) }, idle: m.idle, area: .pi * m.throat * m.throat / 4 * 0.8) }
          return .throttle(c.throttle.map { UnsafePointer(g.solver.acting + $0) }, idle: c.idle, area: g.plan.throatArea * c.tuning.discharge)
        } ?? .nothing
      case .place(let i): group.wire(i).map { .number($0.place) } ?? .nothing
      case .speed(let i): group.wire(i).map { .number($0.speed) } ?? .nothing
      case .force(let i):
        group.holder(i).map { s, k in .mean(s.hear(), (0..<s.nr).filter { s.rows[$0].coupling == k }) } ?? .nothing
      case .faces(let i): group.holder(i).flatMap { s, k in s.faces(k).map { .mean(s.hear(), [$0]) } } ?? .nothing
      case .control(let i): group.acting(i).map { .number($0) } ?? .nothing
      case .afterBurn: .nothing
      case .wheel(let i, let sign): group.chassis?.wire(i, sign).map { .number($0) } ?? .nothing
      case .frame(let k): group.chassis.flatMap { (0..<3).contains(k) ? .number(UnsafePointer($0.speeds + k)) : nil } ?? .nothing
      case .knock(let i): group.chassis.flatMap { (0..<$0.loose.count).contains(i) ? .mean($0.loose.hear(), [i]) : nil } ?? .nothing
      case .bump: group.chassis.map { .mean($0.hear(), [0]) } ?? .nothing
      case .scrape: group.chassis.map { .mean($0.hear(), [1]) } ?? .nothing
      }
    }
  }
  private static func valve(_ body: Int, _ seat: Double, _ most: Double, _ g: (solver: MachineSolver, plan: CylinderPlan, state: UnsafeMutablePointer<Double>)) -> Wire {
    let s = g.solver, few = g.plan.spec.tuning.discharge, free = s.follows[body] < 0
    return .opening(free ? UnsafePointer(s.state + s.bodies[body].freedom) : UnsafePointer(s.position + body), round: few * .pi * seat * Double(g.plan.spec.valves), most: few * most)
  }

  func things(_ group: MachineGroup) -> [SIMD3<Double>] { looks ? group.chassis?.loose.places ?? [] : [] }
  func begin() {
    times.removeAll(keepingCapacity: true)
    values.removeAll(keepingCapacity: true)
    since = 0
    for case .mean(let sums, let rows) in wires { for r in rows { sums[r] = 0 } }
  }
  /// A row, so many seconds after `begin`.
  func tell(_ seconds: Double) {
    let gone = max(1e-12, seconds - since)
    since = seconds
    times.append(seconds)
    for wire in wires {
      let v: Double
      switch wire {
      case .number(let p): v = p.pointee
      case .opening(let p, let round, let most): v = min(round * max(0, p.pointee), most)
      case .share(let a, let b): v = a.pointee / b.pointee
      case .throttle(let p, let idle, let area): v = area * (idle + (1 - idle) * (1 - cos((p.map { min(1, max(0, $0.pointee)) } ?? 1) * .pi / 2)))
      case .mean(let sums, let rows):
        var sum = 0.0
        for r in rows {
          sum += sums[r]
          sums[r] = 0
        }
        v = sum / gone
      case .nothing: v = 0
      }
      values.append(v)
    }
  }
  func told(_ seconds: Double, frame: MachinePlacement?, things: [SIMD3<Double>], _ burns: (before: AfterBurn, after: AfterBurn)?) -> MachineTold {
    if let late, let burns { for (i, t) in times.enumerated() { values[i * wires.count + late] = burns.after.burning(at: t, of: seconds, before: burns.before) } }
    return MachineTold(seconds: seconds, times: times, width: wires.count, frame: frame, things: things, values: values)
  }
}

extension MachineGroup {
  /// The solver, the plan and the numbers of a cylinder.
  fileprivate func gas(_ i: Int) -> (solver: MachineSolver, plan: CylinderPlan, state: UnsafeMutablePointer<Double>)? {
    guard let (s, k) = cylinder(i) else { return nil }
    return (s, s.gases[k], s.state + s.oGas + k * CylinderPlan.stateSize)
  }
  fileprivate func wire(_ body: Int) -> (place: UnsafePointer<Double>, speed: UnsafePointer<Double>)? {
    guard let (s, b) = holder(ofBody: body), s.follows[b] < 0 else { return nil }
    let f = s.bodies[b].freedom
    return (UnsafePointer(s.state + f), UnsafePointer(s.state + s.oU + f))
  }
}
