import Foundation
import MetalGraphicsMachines
import simd

/// A control taken in hand at a tick, or let go again: nil.
public struct ControlSample: Codable, Equatable, Sendable {
  public let tick: Int
  public let value: Float?
  public init(_ tick: Int, _ value: Float?) {
    self.tick = tick
    self.value = value
  }
}

extension MachineBuild {
  /// Where the joints that the machine moves are, on what they are mounted on.
  func frames(_ now: MachineReading, _ links: [Link]) -> [Int: Frame] {
    var out = [Int: Frame](minimumCapacity: bodies.count + followers.count + 1)
    func put(_ i: Int, _ at: Double) {
      let link = links[i]
      if link.slides { out[i] = link.posed(Float(at)) } else {
        let turn = at - (at / (2 * .pi)).rounded() * 2 * .pi
        out[i] = Frame(p: link.local.p, q: link.local.q * simd_quatf(angle: Float(turn), axis: link.axis))
      }
    }
    for (b, i) in bodies.enumerated() { put(i, now.positions[b]) }
    for f in followers { put(f.link, f.place(now.positions)) }
    func frame(_ placement: MachinePlacement) -> Frame {
      let q = placement.turn
      return Frame(p: SIMD3<Float>(placement.position), q: simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real)))
    }
    if let housing, let base = now.base { out[housing] = links[housing].local.child(frame(base)) }
    if let mounted, let lean = now.housing { out[mounted] = links[mounted].local.child(frame(lean)) }
    if let vehicle = now.vehicle {
      for (u, corner) in zip(uprights, vehicle.corners) {
        // Moved in the chassis's space, then seen from what it hangs on again.
        let moved = frame(corner.upright).child(u.mount.child(links[u.link].local)), back = u.mount.q.inverse
        out[u.link] = Frame(p: back.act(moved.p - u.mount.p), q: simd_normalize(back * moved.q))
      }
      for (g, value) in zip(ground, vehicle.ground) { put(g.link, value * g.gain) }
    }
    return out
  }
}

/// What a machine does at a moment, by the names in its recipe.
public struct MachineState: Equatable, Sendable {
  public struct Cylinder: Equatable, Sendable {
    public let name: String
    /// In bar, and degrees Celsius.
    public let pressure, temperature: Double
    public let burning: Bool
    /// The pressure behind the throttle, in bar.
    public let intake: Double
  }
  public struct Vehicle: Equatable, Sendable {
    public struct Wheel: Equatable, Sendable {
      public let name: String
      /// N on the ground, m/s of slip, the part of its grip it uses, and metres it is above where it is drawn.
      public let load, along, across, use, lift: Double
      /// How warm its tyre is, nil for one that does not warm up.
      public let warmth: MachineVehicle.Warmth?
      /// How warm its brake's disc is, nil for one that does not warm up.
      public let disc: MachineVehicle.Disc?
    }
    public let wheels: [Wheel]
    /// m/s along the frame's own axes, and N·m on the steering wheel.
    public let speed: SIMD3<Double>
    public let hands: Double
    /// Where the frame is, moved from where it is drawn.
    public let place: SIMD3<Double>
    /// Millimetres of water on the ground.
    public let water: Double
    /// How many pieces of marks its tyres have left on the road by then.
    public let marks: Int
    /// How many puffs of smoke are over its tyres.
    public let smoke: Int
    /// While its driver drives: the m/s they mean to go here, and with a path the metres along it and to the left of it.
    public let wanted, along, aside: Double?
  }
  /// The tick it is for, and the machine's own time in seconds.
  public let tick: Int
  public let time: Double
  /// Turns a minute, or metres a second for what slides, from the joints nearest the root outwards.
  public let speeds: [(name: String, slides: Bool, value: Double)]
  public func speed(of joint: String) -> Double? { speeds.first { $0.name == joint }?.value }
  /// Degrees, or metres.
  public let positions: [String: Double]
  /// N or N·m, by the kind of coupling and its joints.
  public let forces: [(name: String, value: Double)]
  public let cylinders: [Cylinder]
  /// The tick it is on its way to, when it is not there yet.
  public let goal: Int?
  /// How far the housing has moved on its mounts, in metres. 0 for a vehicle with nothing on mounts.
  public let shake: Double
  /// The joint whose speed says how fast the machine runs: a crank under a cylinder, or what a motor turns.
  public let lead: String
  /// The number of the gear whose dogs are in, 0 between gears, below zero for a reverse so numbered, and nil without dogs.
  public let gear: Int?
  /// How fast it goes along its road, in m/s.
  public let road: Double?
  /// The controls that its rider works, as they have them, by name. Empty while nobody rides.
  public let ridden: [String: Double]
  /// What a chassis does, nil without one.
  public let vehicle: Vehicle?
  public static func == (a: Self, b: Self) -> Bool {
    a.tick == b.tick && a.time == b.time && a.positions == b.positions && a.cylinders == b.cylinders && a.goal == b.goal && a.gear == b.gear && a.ridden == b.ridden
      && a.vehicle == b.vehicle
      && a.speeds.elementsEqual(b.speeds) { $0.name == $1.name && $0.value == $1.value }
      && a.forces.elementsEqual(b.forces) { $0.name == $1.name && $0.value == $1.value }
  }
}

extension AssemblyDefinition {
  /// Whether forces move it. Such an assembly runs on instead of repeating after six seconds.
  public var hasMachine: Bool { machine != nil }
  /// The controls that act on its machine while it runs, so that they can be steered.
  public var machineControls: [String] { machine.map { m in m.steers.sorted().map { controls[$0].id } } ?? [] }
  /// The control that slows its machine down.
  public var machineTimeScale: String? { machine?.model.timeScale.map { controls[$0].id } }
  /// The joints that its machine moves.
  public var machineJoints: [String] { machine?.names ?? [] }
  /// Masses in kg by joint, with the housing's or the chassis's and the uprights', as the machine has them.
  public var machineMasses: [String: Double] {
    guard let machine else { return [:] }
    var out = Dictionary(uniqueKeysWithValues: zip(machine.names, machine.model.bodies.map(\.mass)))
    if let i = machine.housing, let mass = machine.model.chassis?.mass ?? machine.model.base?.mass { out[frameIDs[i]] = mass }
    if let i = machine.mounted, let mass = machine.model.base?.mass { out[frameIDs[i]] = mass }
    for (u, corner) in zip(machine.uprights, machine.model.chassis?.corners ?? []) { out[frameIDs[u.link]] = corner.mass }
    return out
  }
}

extension AssemblyPose {
  /// What its machine does where it was last shown.
  public var machineState: MachineState? { shown.flatMap { state($0, at: $1) } }
  /// The same as a gauge would show it, over the ticks before: mean speeds and forces, and the highest pressures.
  public func machineState(over ticks: Int) -> MachineState? {
    guard let run, let (_, tick) = shown else { return nil }
    let past = run.past(ticks, at: tick)
    guard var now = past.last, let first = past.first, now.time > first.time else { return machineState }
    for i in now.speeds.indices { now.speeds[i] = (now.positions[i] - first.positions[i]) / (now.time - first.time) }
    for i in now.forces.indices { now.forces[i] = past.reduce(0) { $0 + $1.forces[i] } / Double(past.count) }
    for i in now.cylinders.indices { now.cylinders[i].pressure = past.reduce(0) { max($0, $1.cylinders[i].pressure) } }
    return state(now, at: tick)
  }
  /// How far its vehicle has gone from where it is drawn, in the scene. Nil for what is none.
  public var journey: SIMD3<Float>? {
    guard let last, let facing = instance.definition.machine?.drawn?.q, let (now, _) = shown, let base = now.base else { return nil }
    let way = last.matrix * SIMD4(facing.act(SIMD3<Float>(base.position)), 0)
    return SIMD3(way.x, way.y, way.z)
  }
  private func state(_ now: MachineReading, at tick: Int) -> MachineState? {
    guard let build = instance.definition.machine else { return nil }
    let turn = 30 / Double.pi
    var puffs = [SmokePuff]()
    run?.smoke(at: tick, into: &puffs)
    return MachineState(
      tick: tick, time: now.time,
      speeds: build.names.indices.map { (build.names[$0], build.slides[$0], build.slides[$0] ? now.speeds[$0] : now.speeds[$0] * turn) },
      positions: Dictionary(uniqueKeysWithValues: build.names.indices.map { (build.names[$0], build.slides[$0] ? now.positions[$0] : now.positions[$0] * 180 / .pi) }),
      forces: Array(zip(build.forces, now.forces)).map { (name: $0, value: $1) },
      cylinders: zip(build.cylinders, now.cylinders).map {
        .init(name: $0, pressure: $1.pressure / 1e5, temperature: $1.temperature - 273.15, burning: $1.burning, intake: $1.intake / 1e5)
      },
      goal: run?.catchingUp?.to, shake: (now.vehicle == nil ? now.base : now.housing).map { simd_length($0.position) } ?? 0,
      lead: build.names[build.lead], gear: now.gear, road: now.road,
      ridden: Dictionary(uniqueKeysWithValues: now.ridden.map { (instance.definition.controls[$0].id, $1) }),
      vehicle: now.vehicle.map { v in
        .init(
          wheels: zip(build.uprights, v.corners).map {
            .init(name: $0.wheel, load: $1.load, along: $1.slip.x, across: $1.slip.y, use: $1.use, lift: $1.lift, warmth: $1.warmth, disc: $1.disc)
          },
          speed: v.speed, hands: v.hands, place: now.base?.position ?? .zero, water: v.water, marks: run?.marks(at: tick)?.count ?? 0, smoke: puffs.count, wanted: now.drive?.wanted, along: now.drive?.along, aside: now.drive?.aside)
      })
  }

  /// The controls at any tick: by hand where they are held, else as the placement has them.
  static func controls(
    _ instance: AssemblyInstance, _ curves: [(slot: Int, curve: ControlCurve)], _ steering: [String: [ControlSample]]
  ) -> MachineRun.Controls {
    let controls = instance.definition.controls
    let still = controls.map { Double(instance.overrides[$0.id] ?? $0.value) }
    let least = controls.map { Double($0.min) }
    let held = controls.enumerated().compactMap { i, c in steering[c.id].flatMap { $0.isEmpty ? nil : (i, $0) } }
    return { tick, out in
      for i in still.indices { out[i] = still[i] }
      for c in curves { out[c.slot] = Double(c.curve.value(Float(tick) / 120)) }
      for (i, samples) in held { if let v = samples.held(at: tick) { out[i] = Double(v) } }
      for i in still.indices where out[i] < least[i] { out[i] = least[i] }
    }
  }
}
extension [ControlSample] {
  /// What the hand holds at a tick, if it does.
  func held(at tick: Int) -> Float? {
    var low = 0, high = count
    while low < high {
      let mid = (low + high) / 2
      if self[mid].tick <= tick { low = mid + 1 } else { high = mid }
    }
    return low == 0 ? nil : self[low - 1].value
  }
}

extension AssemblyInstance {
  /// The keys that hold what was steered by hand, so that the machine does the same again to the last digit. `end` is
  /// the tick after which nothing was steered.
  public func keys(keeping samples: [String: [ControlSample]], until end: Int) -> [String: [RigKey]] {
    var out = keys ?? [:]
    for control in definition.controls {
      guard let list = samples[control.id], !list.isEmpty else { continue }
      let before = self.keys(for: control), curve = ControlCurve(before, joins: false)
      func old(_ tick: Int) -> Float { before.isEmpty ? overrides[control.id] ?? control.value : curve.value(Float(tick) / 120) }
      let last = max(end, Int((before.last?.time ?? 0) * 120))
      var made = [RigKey]()
      func put(_ tick: Int, _ value: Float) {
        // A level stretch needs only its ends.
        if made.count > 1, made[made.count - 1].value == value, made[made.count - 2].value == value { made.removeLast() }
        made.append(RigKey(Float(tick) / 120, value))
      }
      for tick in 0...last { put(tick, list.held(at: tick) ?? old(tick)) }
      out[control.id] = made
    }
    return out
  }
  /// A press of a button at a tick: on, and let go after its time. In slow motion that takes longer on the timeline, for
  /// the machine sees the same press. Nil for a control that is no button.
  public func press(_ id: String, at tick: Int, timeScale: Float = 1) -> [ControlSample]? {
    guard let seconds = definition.controls.first(where: { $0.id == id })?.press else { return nil }
    return [ControlSample(tick, 1), ControlSample(tick + max(1, Int((seconds * 120 / max(0.001, timeScale)).rounded(.up))), nil)]
  }
}
