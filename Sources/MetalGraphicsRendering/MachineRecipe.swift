import Foundation
import simd

/// What moves an assembly by forces: which of its joints are bodies, and what acts on and between them. Joints named
/// here turn and slide freely, by what the machine works out; their limits and rest poses do not hold them.
/// Angles are in degrees and lengths in metres, as in joints; forces are in N, torques in N·m, masses in kg.
/// docs/Machines.md.
public struct Machine: Codable, Equatable, Sendable {
  public let parts: [MachinePart]
  /// The control that slows its time, from 1 down.
  public let timeScale: String?
  /// The control that says whether it already runs at the start of the timeline, above a half. Nil is always.
  public let running: String?
  /// Seconds it has run by then.
  public let settle: Float
  public init(timeScale: String? = nil, running: String? = nil, settle: Float = 0, @MachineBuilder _ parts: () -> [MachinePart]) {
    self.timeScale = timeScale
    self.running = running
    self.settle = settle
    self.parts = parts()
  }
}

public enum MachinePart: Codable, Equatable, Sendable {
  case housing(Housing), weight(Weight), start(Start)
  case rod(Rod), gears(GearPair), bevels(Bevels), cam(Cam), push(Push), shaft(Shaft), spring(Spring), stop(EndStop), friction(Friction)
  case motor(Motor), governor(Governor), brake(Brake), clutch(Clutch), freewheel(Freewheel), cylinder(Cylinder)
  case dogs(Dogs), synchro(Synchro), gate(Gate), groove(Groove), notches(Notches), ratchet(Ratchet), road(Road), rider(Rider), follow(Follow)
  case chassis(Chassis), wishbones(Wishbones), antiRollBar(AntiRollBar), rack(SteeringRack), ground(Ground), differential(Differential)
  case manifold(Manifold), belt(Belt), driver(Driver)
  case exhaust(Exhaust), inlet(Inlet), gearCase(GearCase), frameTubes(FrameTubes)

  /// The joints it acts on. Of two, the first is the one that drives.
  public var joints: [String] {
    switch self {
    case .housing(let h): [h.joint]
    case .weight(let w): [w.joint]
    case .start(let s): [s.joint]
    case .cylinder(let c): [c.piston]
    case .rod(let r): [r.joint, r.crank, r.piston]
    case .gears(let g): [g.first, g.second]
    case .bevels(let g): [g.first, g.second]
    case .cam(let c): [c.joint, c.follower]
    case .push(let p): [p.joint, p.slide]
    case .shaft(let s): [s.first, s.second]
    case .spring(let s): [s.joint]
    case .stop(let s): [s.joint]
    case .friction(let f): [f.joint]
    case .motor(let m): [m.joint]
    case .governor(let g): [g.joint]
    case .brake(let b): [b.joint]
    case .clutch(let c): [c.first, c.second]
    case .freewheel(let f): [f.joint, f.drives]
    case .dogs(let d): [d.gear, d.shaft, d.slide]
    case .synchro(let s): [s.gear, s.shaft, s.slide]
    case .gate(let g): [g.stick, g.across] + g.rails
    case .groove(let g): [g.drum, g.slide]
    case .notches(let n): [n.joint]
    case .ratchet(let r): [r.lever, r.drum]
    case .road(let r): [r.joint]
    case .rider(let r): [r.engine, r.output, r.drum, r.lever]
    case .follow(let f): [f.leader, f.joint]
    case .chassis(let c): [c.joint]
    case .wishbones(let w): [w.wheel, w.upright, w.lower, w.upper]
    case .antiRollBar(let b): [b.first, b.second]
    case .rack(let r): [r.joint]
    case .ground(let g): [g.joint]
    case .differential(let d): [d.joint, d.left, d.right]
    case .manifold, .frameTubes: []
    case .belt(let b): b.joints
    case .driver(let d): [d.engine]
    case .exhaust(let e): [e.joint]
    case .inlet(let i): [i.joint]
    case .gearCase(let c): [c.joint]
    }
  }
}

@resultBuilder public enum MachineBuilder {
  public static func buildExpression(_ value: Housing) -> [MachinePart] { [.housing(value)] }
  public static func buildExpression(_ value: Weight) -> [MachinePart] { [.weight(value)] }
  public static func buildExpression(_ value: Start) -> [MachinePart] { [.start(value)] }
  public static func buildExpression(_ value: Rod) -> [MachinePart] { [.rod(value)] }
  public static func buildExpression(_ value: GearPair) -> [MachinePart] { [.gears(value)] }
  public static func buildExpression(_ value: Bevels) -> [MachinePart] { [.bevels(value)] }
  public static func buildExpression(_ value: Cam) -> [MachinePart] { [.cam(value)] }
  public static func buildExpression(_ value: Push) -> [MachinePart] { [.push(value)] }
  public static func buildExpression(_ value: Shaft) -> [MachinePart] { [.shaft(value)] }
  public static func buildExpression(_ value: Spring) -> [MachinePart] { [.spring(value)] }
  public static func buildExpression(_ value: EndStop) -> [MachinePart] { [.stop(value)] }
  public static func buildExpression(_ value: Friction) -> [MachinePart] { [.friction(value)] }
  public static func buildExpression(_ value: Motor) -> [MachinePart] { [.motor(value)] }
  public static func buildExpression(_ value: Governor) -> [MachinePart] { [.governor(value)] }
  public static func buildExpression(_ value: Brake) -> [MachinePart] { [.brake(value)] }
  public static func buildExpression(_ value: Clutch) -> [MachinePart] { [.clutch(value)] }
  public static func buildExpression(_ value: Freewheel) -> [MachinePart] { [.freewheel(value)] }
  public static func buildExpression(_ value: Cylinder) -> [MachinePart] { [.cylinder(value)] }
  public static func buildExpression(_ value: Dogs) -> [MachinePart] { [.dogs(value)] }
  public static func buildExpression(_ value: Synchro) -> [MachinePart] { [.synchro(value)] }
  public static func buildExpression(_ value: Gate) -> [MachinePart] { [.gate(value)] }
  public static func buildExpression(_ value: Groove) -> [MachinePart] { [.groove(value)] }
  public static func buildExpression(_ value: Notches) -> [MachinePart] { [.notches(value)] }
  public static func buildExpression(_ value: Ratchet) -> [MachinePart] { [.ratchet(value)] }
  public static func buildExpression(_ value: Road) -> [MachinePart] { [.road(value)] }
  public static func buildExpression(_ value: Rider) -> [MachinePart] { [.rider(value)] }
  public static func buildExpression(_ value: Follow) -> [MachinePart] { [.follow(value)] }
  public static func buildExpression(_ value: Chassis) -> [MachinePart] { [.chassis(value)] }
  public static func buildExpression(_ value: Wishbones) -> [MachinePart] { [.wishbones(value)] }
  public static func buildExpression(_ value: Belt) -> [MachinePart] { [.belt(value)] }
  public static func buildExpression(_ value: Driver) -> [MachinePart] { [.driver(value)] }
  public static func buildExpression(_ value: Manifold) -> [MachinePart] { [.manifold(value)] }
  public static func buildExpression(_ value: Exhaust) -> [MachinePart] { [.exhaust(value)] }
  public static func buildExpression(_ value: Inlet) -> [MachinePart] { [.inlet(value)] }
  public static func buildExpression(_ value: GearCase) -> [MachinePart] { [.gearCase(value)] }
  public static func buildExpression(_ value: FrameTubes) -> [MachinePart] { [.frameTubes(value)] }
  public static func buildExpression(_ value: AntiRollBar) -> [MachinePart] { [.antiRollBar(value)] }
  public static func buildExpression(_ value: SteeringRack) -> [MachinePart] { [.rack(value)] }
  public static func buildExpression(_ value: Ground) -> [MachinePart] { [.ground(value)] }
  public static func buildExpression(_ value: Differential) -> [MachinePart] { [.differential(value)] }
  public static func buildExpression(_ values: [MachinePart]) -> [MachinePart] { values }
  public static func buildBlock(_ parts: [MachinePart]...) -> [MachinePart] { parts.flatMap { $0 } }
  public static func buildArray(_ parts: [[MachinePart]]) -> [MachinePart] { parts.flatMap { $0 } }
  public static func buildOptional(_ parts: [MachinePart]?) -> [MachinePart] { parts ?? [] }
  public static func buildEither(first parts: [MachinePart]) -> [MachinePart] { parts }
  public static func buildEither(second parts: [MachinePart]) -> [MachinePart] { parts }
}

/// The joint everything else is mounted on, standing on springy mounts: it shakes with what moves in it. Without
/// one the machine is bolted down.
public struct Housing: Codable, Equatable, Sendable {
  public let joint: String
  public let mounts: [Mount]
  public init(_ joint: String, mounts: [Mount]) {
    self.joint = joint
    self.mounts = mounts
  }
}
/// A mount at a place on the housing: its stiffness in N/m and damping in N·s/m, the same every way.
public struct Mount: Codable, Equatable, Sendable {
  public let position: SIMD3<Float>
  public let stiffness, damping: Float
  public init(_ position: SIMD3<Float>, stiffness: Float, damping: Float) {
    self.position = position
    self.stiffness = stiffness
    self.damping = damping
  }
}
/// The mass of a joint and all that is fixed to it, instead of what its meshes and their materials' densities give.
/// Without an inertia or a centre, theirs is scaled to this mass.
public struct Weight: Codable, Equatable, Sendable {
  public let joint: String
  public let mass: Float
  /// kg·m² about the joint's axis, half of that across it.
  public let inertia: Float?
  /// Instead: the mass lies in a box around a place on the joint.
  public let place, size: SIMD3<Float>?
  public init(_ joint: String, _ mass: Float, inertia: Float? = nil) {
    self.joint = joint
    self.mass = mass
    self.inertia = inertia
    (place, size) = (nil, nil)
  }
  public init(_ joint: String, _ mass: Float, at place: SIMD3<Float>, size: SIMD3<Float>) {
    self.joint = joint
    self.mass = mass
    inertia = nil
    (self.place, self.size) = (place, size)
  }
}
/// How fast a joint turns when the machine is already running, in turns a minute. What its gears and shafts drive
/// starts at the speed that goes with it.
public struct Start: Codable, Equatable, Sendable {
  public let joint: String
  public let rpm: Float
  public init(_ joint: String, rpm: Float) {
    self.joint = joint
    self.rpm = rpm
  }
}
/// A connecting rod: a hinge on the crank, whose other end carries a slide.
public struct Rod: Codable, Equatable, Sendable {
  public let joint, crank, piston: String
  public let length: Float
  public init(_ joint: String, on crank: String, to piston: String, length: Float) {
    self.joint = joint
    self.crank = crank
    self.piston = piston
    self.length = length
  }
}
/// Two gears in mesh. They turn about their joints' z axes, and `turn` and position are as on the joint.
public struct GearPair: Codable, Equatable, Sendable {
  public let first, second: String
  public let gears: [Gear]
  public let friction: Float
  /// N/m for each metre of the teeth's width.
  public let stiffness: Float
  public init(_ first: String, _ gear: Gear, _ second: String, _ other: Gear, friction: Float = 0.06, stiffness: Float = 2e10) {
    self.first = first
    self.second = second
    gears = [gear, other]
    self.friction = friction
    self.stiffness = stiffness
  }
}
/// Two bevel gears in mesh, on joints whose z axes cross at a right angle where both joints stand. Each gear lies on its
/// own z axis, away from there.
public struct Bevels: Codable, Equatable, Sendable {
  public let first, second: String
  public let gears: [BevelGear]
  public let friction: Float
  /// N/m for each metre of the teeth's width.
  public let stiffness: Float
  public init(_ first: String, _ gear: BevelGear, _ second: String, _ other: BevelGear, friction: Float = 0.06, stiffness: Float = 1.4e10) {
    self.first = first
    self.second = second
    gears = [gear, other]
    self.friction = friction
    self.stiffness = stiffness
  }
}
/// A cam lifts a follower: a rocker or a slide that rests on it, and may leave it when it turns too fast.
public struct Cam: Codable, Equatable, Sendable {
  public let joint, follower: String
  /// How far, in the follower's degrees or metres; and at which angles of the cam.
  public let height, center, duration: Float
  /// 0 for a pointed cam. Up to 1.5 stays open longer near the top, with a rounder nose: what a flat follower needs.
  public let fullness: Float?
  public let stiffness, damping: Float
  /// Stiffness is in N/m, or N·m a radian for a rocker.
  public init(_ joint: String, lifts follower: String, height: Float, center: Float, duration: Float, fullness: Float = 0, stiffness: Float = 4e4, damping: Float = 3) {
    self.joint = joint
    self.follower = follower
    self.height = height
    self.center = center
    self.duration = duration
    self.fullness = fullness == 0 ? nil : fullness
    self.stiffness = stiffness
    self.damping = damping
  }
  /// The lift at an angle of the cam: smooth in speed and acceleration.
  public func lift(_ degrees: Float) -> Float {
    var x = degrees - center
    x -= 360 * (x / 360).rounded()
    let s = x / (duration / 2), u = 1 - s * s
    return abs(s) < 1 ? height * u * u * u * (1 + (fullness ?? 0) * s * s) : 0
  }
}
/// The end of a rocker presses on a slide and may leave it: `arm` metres from its axis, `angle` degrees from square
/// to the slide, with some lash between them at rest.
public struct Push: Codable, Equatable, Sendable {
  public let joint, slide: String
  public let arm, angle, lash, stiffness, damping: Float
  public init(_ joint: String, on slide: String, arm: Float, angle: Float = 0, lash: Float = 0, stiffness: Float = 3e7, damping: Float = 300) {
    self.joint = joint
    self.slide = slide
    self.arm = arm
    self.angle = angle
    self.lash = lash
    self.stiffness = stiffness
    self.damping = damping
  }
}
/// A toothed belt around wheels that turn the same way, in the order in which it runs around them. Tight enough that no length of it
/// ever hangs: each gives a little both ways, N/m and N·s/m. `pitch` is from tooth to tooth, in metres.
public struct Belt: Codable, Equatable, Sendable {
  public let joints: [String], teeth: [Int]
  public let pitch, stiffness, damping: Float
  public init(_ joints: [String], teeth: [Int], pitch: Float = 0.008, stiffness: Float = 1.5e6, damping: Float = 200) {
    self.joints = joints
    self.teeth = teeth
    self.pitch = pitch
    self.stiffness = stiffness
    self.damping = damping
  }
  /// The radius at which it runs around a wheel.
  public func radius(_ i: Int) -> Float { Float(teeth[i]) * pitch / (2 * .pi) }
}
/// A shaft between two joints on one axis, which twists: N·m and N·m·s a radian.
///
/// With `apart` the machine is worked out as two, one on either side of it, each at its own pace: for a soft shaft between an
/// engine and what it drives. Nothing else may join the two, but both may stand in one housing.
public struct Shaft: Codable, Equatable, Sendable {
  public let first, second: String
  public let stiffness, damping: Float
  public let apart: Bool?
  public init(_ first: String, _ second: String, stiffness: Float, damping: Float, apart: Bool = false) {
    self.first = first
    self.second = second
    self.stiffness = stiffness
    self.damping = damping
    self.apart = apart ? true : nil
  }
}
/// Pulls its joint back towards zero: N and N/m, or N·m and N·m a radian.
public struct Spring: Codable, Equatable, Sendable {
  public let joint: String
  public let rate, preload, damping: Float
  public init(_ joint: String, rate: Float, preload: Float = 0, damping: Float = 0) {
    self.joint = joint
    self.rate = rate
    self.preload = preload
    self.damping = damping
  }
}
/// Keeps a joint from going below or above a place.
public struct EndStop: Codable, Equatable, Sendable {
  public let joint: String
  public let limit: Float
  public let above: Bool
  public let stiffness, damping: Float
  public init(_ joint: String, below limit: Float, stiffness: Float = 6e7, damping: Float = 900) {
    self.joint = joint
    self.limit = limit
    above = false
    self.stiffness = stiffness
    self.damping = damping
  }
  public init(_ joint: String, above limit: Float, stiffness: Float = 6e7, damping: Float = 900) {
    self.joint = joint
    self.limit = limit
    above = true
    self.stiffness = stiffness
    self.damping = damping
  }
}
/// What a bearing or a slide takes: the same at any speed, and more with speed (N·m·s a radian).
public struct Friction: Codable, Equatable, Sendable {
  public let joint: String
  public let dry, drag: Float
  public init(_ joint: String, dry: Float, drag: Float = 0) {
    self.joint = joint
    self.dry = dry
    self.drag = drag
  }
}
/// An electric motor: its torque at rest, less with speed, none at `rpm`. With both negative it turns the other way.
/// Its control runs from 0 to 1.
public struct Motor: Codable, Equatable, Sendable {
  public let joint: String
  public let torque, rpm: Float
  public let control: String?
  public init(_ joint: String, torque: Float, rpm: Float, control: String? = nil) {
    self.joint = joint
    self.torque = torque
    self.rpm = rpm
    self.control = control
  }
}
/// Holds a joint at the speed a control asks for, `rpm` for each unit of it, with no more than its torque.
public struct Governor: Codable, Equatable, Sendable {
  public let joint, control: String
  public let torque, rpm: Float
  public init(_ joint: String, holds control: String, rpm: Float = 1, torque: Float) {
    self.joint = joint
    self.control = control
    self.rpm = rpm
    self.torque = torque
  }
}
/// Friction that holds until its torque is passed: `torque` for each unit of its control. One on the ground brakes
/// against what the housing stands on, as a test bench does.
public struct Brake: Codable, Equatable, Sendable {
  public let joint: String
  public let torque: Float
  public let control: String?
  public let grounded: Bool
  public init(_ joint: String, torque: Float = 1, control: String? = nil, grounded: Bool = false) {
    self.joint = joint
    self.torque = torque
    self.control = control
    self.grounded = grounded
  }
}
/// Joins two joints on one axis until the torque between them passes its own. A control of 0 opens it, or one of 1 where a
/// lever pulls it apart. Then only `drag` is left, by the oil between its plates.
public struct Clutch: Codable, Equatable, Sendable {
  public let first, second: String
  public let torque: Float
  public let control: String?
  /// For one that a lever pulls apart.
  public let drag: Float?
  public init(_ first: String, _ second: String, torque: Float, control: String? = nil) {
    self.first = first
    self.second = second
    self.torque = torque
    self.control = control
    drag = nil
  }
  public init(_ first: String, _ second: String, torque: Float, pulledBy control: String, drag: Float = 0) {
    self.first = first
    self.second = second
    self.torque = torque
    self.control = control
    self.drag = drag
  }
}
/// Lets the first drive the second, and the second run ahead.
public struct Freewheel: Codable, Equatable, Sendable {
  public let joint, drives: String
  public init(_ joint: String, drives: String) {
    self.joint = joint
    self.drives = drives
  }
}
/// A four-stroke cylinder above a piston that a rod joins to a crank. Its valves are slides that open as they go up
/// from zero. The charge burns where the piston is at its top nearest the crank's zero, and every second turn from
/// there; the cams have to open the valves for that.
public struct Cylinder: Codable, Equatable, Sendable {
  public let piston: String
  public let bore, compression: Float
  public let intake, exhaust: String?
  public let intakeSeat, exhaustSeat, throat: Float
  /// Controls from 0 to 1.
  public let throttle, ignition: String?
  /// How far the throttle stays open at 0.
  public let idle: Float
  /// How many valves each of the two joints stands for.
  public let valves: Int?
  /// Its pipes, from the machine's `Manifold` and to its silencer. The throttle is the manifold's then.
  public let runner, header: Pipe?
  /// Of two cylinders that are at the top together, 360 for the one that fires a turn later.
  public let phase: Float?
  /// Numbers to tune it by, by the names in docs/Machines.md.
  public let tuning: [String: Float]
  public init(
    _ piston: String, bore: Float, compression: Float, intake: String? = nil, exhaust: String? = nil, intakeSeat: Float = 0.045,
    exhaustSeat: Float = 0.038, throat: Float = 0.034, throttle: String? = nil, ignition: String? = nil, idle: Float = 0.004,
    valves: Int = 1, runner: Pipe? = nil, header: Pipe? = nil, phase: Float = 0, tuning: [String: Float] = [:]
  ) {
    self.piston = piston
    self.bore = bore
    self.compression = compression
    self.intake = intake
    self.exhaust = exhaust
    self.intakeSeat = intakeSeat
    self.exhaustSeat = exhaustSeat
    self.throat = throat
    self.throttle = throttle
    self.ignition = ignition
    self.idle = idle
    self.valves = valves == 1 ? nil : valves
    self.runner = runner
    self.header = header
    self.phase = phase == 0 ? nil : phase
    self.tuning = tuning
  }
}
/// A pipe with air in it that has a mass: it goes on when a valve shuts. In metres. `loss` is what its bends and walls take of the
/// pressure its speed is worth, and `port` the space between it and the valve, m³.
public struct Pipe: Codable, Equatable, Sendable {
  public let length, bore, loss, port: Float
  public init(length: Float, bore: Float, loss: Float = 0.4, port: Float) {
    self.length = length
    self.bore = bore
    self.loss = loss
    self.port = port
  }
}
/// What cylinders with pipes breathe through together: a throttle, the chamber behind it, m³, and a silencer that holds the exhaust
/// up by so many bar for each (g/s)².
public struct Manifold: Codable, Equatable, Sendable {
  public let volume, throat: Float
  public let throttle: String?
  /// How far the throttle stays open at 0.
  public let idle: Float
  public let silencer: Float
  public init(volume: Float, throat: Float, throttle: String? = nil, idle: Float = 0.004, silencer: Float = 0) {
    self.volume = volume
    self.throat = throat
    self.throttle = throttle
    self.idle = idle
    self.silencer = silencer
  }
}
/// What the cylinders blow through after their own pipes, piece by piece to the open end, for its sound alone. In metres. A piece with a `can` is a
/// silencer: wool around a pierced pipe of the bore, in a can that wide. `mouth` is where it ends, in the space of a joint. With a control,
/// `silencer`, that is below a half the pipe ends before the first can, at `end`. `way` is where the gas flies there; without it, on from `end` to `mouth`.
public struct Exhaust: Codable, Equatable, Sendable {
  public struct Piece: Codable, Equatable, Sendable {
    public let length, bore: Float
    public let can: Float?
    public init(_ length: Float, bore: Float, can: Float? = nil) {
      self.length = length
      self.bore = bore
      self.can = can
    }
  }
  public let joint: String
  public let pieces: [Piece]
  public let mouth: SIMD3<Float>
  public let silencer: String?
  public let end: SIMD3<Float>?
  public let way: SIMD3<Float>?
  public init(_ joint: String, _ pieces: [Piece], mouth: SIMD3<Float>, silencer: String? = nil, end: SIMD3<Float>? = nil, way: SIMD3<Float>? = nil) {
    self.joint = joint
    self.pieces = pieces
    self.mouth = mouth
    self.silencer = silencer
    self.end = end
    self.way = way
  }
}
/// Where the air comes in, for its sound alone: the throat in front of the chamber or the valve, in metres, and its mouth in the space of a joint.
public struct Inlet: Codable, Equatable, Sendable {
  public let joint: String
  public let length, bore: Float
  public let mouth: SIMD3<Float>
  public init(_ joint: String, length: Float, bore: Float, mouth: SIMD3<Float>) {
    self.joint = joint
    self.length = length
    self.bore = bore
    self.mouth = mouth
  }
}
/// A housing around gears, for its sound alone: its middle, in the space of a joint, and how large it is against the block of a car's engine. All teeth, dogs,
/// cones and clutches ring in the nearest one, or in the block of an engine that is nearer still. Without any there is one around all of them.
public struct GearCase: Codable, Equatable, Sendable {
  public let name, joint: String
  public let at: SIMD3<Float>
  public let size: Float
  public init(_ name: String, _ joint: String, at: SIMD3<Float> = .zero, size: Float = 0.6) {
    self.name = name
    self.joint = joint
    self.at = at
    self.size = size
  }
}
/// Tubes of a `Chassis` that the wind goes across, for its sound alone: how wide they are and how long all of them that it reaches, in metres. They hum higher the
/// faster it drives and the thinner they are.
public struct FrameTubes: Codable, Equatable, Sendable {
  public let width, length: Float
  public init(width: Float, length: Float) {
    self.width = width
    self.length = length
  }
}
/// Dogs that lock a gear to the shaft it turns on, once what carries them has gone in far enough along the shaft and one of
/// them has come to a gap. Before that their faces rub. The slide is what pushes them, as a fork does: `faces` is where it is
/// when they meet, and they go in on that side.
public struct Dogs: Codable, Equatable, Sendable {
  public let gear, shaft, slide: String
  public let count: Int
  /// Degrees: what a dog can turn in its gap, and how much its flanks lean, so that a load pulls it in.
  public let play, undercut: Float
  /// Where they touch, from the axis, and how deep the edges of both are broken, together.
  public let radius, edge: Float
  public let faces: Float
  public let friction: Float
  /// The number of the gear they make.
  public let number: Int
  public init(
    _ gear: String, on shaft: String, slide: String, count: Int, play: Float, undercut: Float = 0, radius: Float, edge: Float = 0.0005,
    faces: Float, friction: Float = 0.08, number: Int = 0
  ) {
    self.gear = gear
    self.shaft = shaft
    self.slide = slide
    self.count = count
    self.play = play
    self.undercut = undercut
    self.radius = radius
    self.edge = edge
    self.faces = faces
    self.friction = friction
    self.number = number
  }
}
/// A cone ring between a gear and the sleeve that will lock it to its shaft. The sleeve presses the ring onto the gear's cone;
/// while that slips, the ring's points keep the sleeve out. Once the gear turns with the shaft, the sleeve pushes the ring aside
/// and goes on to the gear's own teeth, which are `Dogs`. A shift that asks for too much waits here, and a worn ring lets it
/// through to grind.
public struct Synchro: Codable, Equatable, Sendable {
  public let gear, shaft, slide: String
  /// Where the slide is when its points meet the ring's, on the side it goes in, and how far it goes on through them.
  public let faces, through: Float
  /// The cone: its mean radius, the angle between it and the shaft in degrees, and its friction.
  public let radius, angle, friction: Float
  /// The points: where they meet, from the axis, and how far they lean from the way the sleeve goes, in degrees.
  public let points, lean: Float
  public init(
    _ gear: String, on shaft: String, slide: String, faces: Float, through: Float = 0.001, radius: Float, angle: Float = 6.5, friction: Float = 0.1,
    points: Float, lean: Float = 55
  ) {
    self.gear = gear
    self.shaft = shaft
    self.slide = slide
    self.faces = faces
    self.through = through
    self.radius = radius
    self.angle = angle
    self.friction = friction
    self.points = points
    self.lean = lean
  }
  /// N·m on the gear for each newton on the sleeve: by the cone, and by the points that push the ring aside.
  public var cone: Float { friction * radius / sin(angle * .pi / 180) }
  public var aside: Float {
    let a = lean * .pi / 180, rub: Float = 0.08
    return points * (cos(a) - rub * sin(a)) / (sin(a) + rub * cos(a))
  }
}
/// A gear stick in its gate, with the hand on it. `across` picks one of the rails and `stick` pushes it, by a finger `arm`
/// metres from where the stick turns (below zero when a rail goes the other way). The other rails stay locked. The hand goes to
/// the gear whose number the control has, through the middle, and pushes no harder than it can.
public struct Gate: Codable, Equatable, Sendable {
  public struct Place: Codable, Equatable, Sendable {
    /// The gear's number, below zero for reverse, the slide it lies on, and the stick's angle with it in.
    public let gear: Int
    public let rail: String
    public let angle: Float
    public init(_ gear: Int, on rail: String, at angle: Float) {
      self.gear = gear
      self.rail = rail
      self.angle = angle
    }
  }
  public let stick, across: String
  public let rails: [String]
  /// The place of `across` for each rail, in its degrees or metres.
  public let at: [Float]
  public let arm, play: Float
  public let places: [Place]
  /// The control with the gear's number. 0 is neutral.
  public let gear: String
  /// The most the hand does to `stick` and to `across`, in N·m, or N where they slide.
  public let push, side: Float
  public init(
    _ stick: String, across: String, rails: [String], at: [Float], arm: Float, play: Float = 0.0003, gear: String, push: Float = 20, side: Float = 5, places: [Place]
  ) {
    self.stick = stick
    self.across = across
    self.rails = rails
    self.at = at
    self.arm = arm
    self.play = play
    self.places = places
    self.gear = gear
    self.push = push
    self.side = side
  }
}
/// A drum's groove moves a slide both ways. `path` has the drum's angles in degrees, rising, and the slide's place at each in
/// metres. It is level there and smooth between.
public struct Groove: Codable, Equatable, Sendable {
  public let drum, slide: String
  public let path: [SIMD2<Float>]
  public let play, stiffness: Float
  public init(_ drum: String, moves slide: String, play: Float = 0.0002, stiffness: Float = 1e7, path: [SIMD2<Float>]) {
    self.drum = drum
    self.slide = slide
    self.path = path
    self.play = play
    self.stiffness = stiffness
  }
  /// The slide's place at an angle of the drum.
  public func place(_ degrees: Float) -> Float { smooth(path, degrees) }
}
/// What a path gives at a place: level at each of its points and smooth between, as the solver's `GroovePath` has it. It is
/// written out because the live editor compiles this file without the solver.
private func smooth(_ path: [SIMD2<Float>], _ x: Float) -> Float {
  guard let i = path.lastIndex(where: { $0.x <= x }) else { return path.first?.y ?? 0 }
  guard i + 1 < path.count else { return path[i].y }
  let a = path[i], b = path[i + 1], s = (x - a.x) / (b.x - a.x)
  return a.y + (b.y - a.y) * s * s * (3 - 2 * s)
}
/// A spring presses a roller into a star, or a ball into a rail, so that its joint rests only at these angles, or places in
/// metres, and ends at the first and the last. `torque` is what it takes to turn it out of one, or newtons for a slide.
public struct Notches: Codable, Equatable, Sendable {
  public let joint: String
  public let angles: [Float]
  public let torque: Float
  public init(_ joint: String, at angles: [Float], torque: Float) {
    self.joint = joint
    self.angles = angles
    self.torque = torque
  }
}
/// A lever's hook takes a drum one step on with each stroke, either way, and slips back. The drum turns `ratio` times as far
/// as the lever, after `lead` degrees in which the hook does not touch. `from` is an angle where the drum rests.
public struct Ratchet: Codable, Equatable, Sendable {
  public let lever, drum: String
  public let step, ratio, lead, from: Float
  public init(_ lever: String, turns drum: String, step: Float, ratio: Float, lead: Float, from: Float = 0) {
    self.lever = lever
    self.drum = drum
    self.step = step
    self.ratio = ratio
    self.lead = lead
    self.from = from
  }
}
/// The weight of a vehicle that a joint moves: `reach` metres of road for each radian, below zero when it goes forwards as
/// the joint turns down.
public struct Road: Codable, Equatable, Sendable {
  public let joint: String
  public let mass, reach: Float
  /// Drag coefficient times frontal area in m², and rolling resistance as a part of the weight.
  public let drag, rolling: Float
  /// Controls: the slope as rise over run in percent, and the brake from 0 to 1.
  public let hill, brake: String?
  /// The brake's force at 1, as a part of the weight.
  public let grip: Float
  public init(_ joint: String, mass: Float, reach: Float, drag: Float = 0, rolling: Float = 0, hill: String? = nil, brake: String? = nil, grip: Float = 0.8) {
    self.joint = joint
    self.mass = mass
    self.reach = reach
    self.drag = drag
    self.rolling = rolling
    self.hill = hill
    self.brake = brake
    self.grip = grip
  }
}
/// Somebody who shifts. While `on` is above a half they work the throttle, the clutch and the lever themselves, until the
/// gear whose number `gear` gives is in. They only have what a hand has, so a shift can fail; then they try again.
public struct Rider: Codable, Equatable, Sendable {
  public struct Place: Codable, Equatable, Sendable {
    /// The drum's angle, the number of its gear or 0 for neutral, and the engine's turns for one of the output.
    public let angle: Float
    public let gear: Int
    public let ratio: Float
    public init(_ angle: Float, gear: Int, ratio: Float = 0) {
      self.angle = angle
      self.gear = gear
      self.ratio = ratio
    }
  }
  /// Joints: what the clutch joins the box to, what moves the road, the drum and the lever.
  public let engine, output, drum, lever: String
  public let places: [Place]
  /// Controls.
  public let on, gear, clutch, up, down: String
  public let throttle: String?
  /// The engine's speeds in rpm between which the clutch slips to pull away. Below the first it is pulled.
  public let low, high: Float
  public init(
    engine: String, output: String, drum: String, lever: String, places: [Place], on: String, gear: String, clutch: String, up: String,
    down: String, throttle: String? = nil, low: Float, high: Float
  ) {
    self.engine = engine
    self.output = output
    self.drum = drum
    self.lever = lever
    self.places = places
    self.on = on
    self.gear = gear
    self.clutch = clutch
    self.up = up
    self.down = down
    self.throttle = throttle
    self.low = low
    self.high = high
  }
}
/// Somebody at the wheel of a `Chassis`, who drives with the same pedals, wheel and stick as you, while `on` is set. They hold
/// `speed`, in km/h, and shift; they follow the path that the vehicle has in the scene, as fast as its bends allow and no faster,
/// and stop at its end. Without a path the wheel is yours.
public struct Driver: Codable, Equatable, Sendable {
  public struct Gear: Codable, Equatable, Sendable {
    /// What the gear's control is set to for it, and the engine's turns for one turn of the wheels.
    public let number: Int
    public let ratio: Float
    public init(_ number: Int, ratio: Float) {
      self.number = number
      self.ratio = ratio
    }
  }
  /// The joint that the clutch joins the gearbox to.
  public let engine: String
  /// From the lowest, all forwards.
  public let gears: [Gear]
  /// Controls.
  public let on, speed, throttle, clutch, gear: String
  public let brake, steering, starter: String?
  /// The engine's speeds in rpm between which the clutch slips to pull away, and those at which they shift up: at little throttle
  /// and at all of it.
  public let low, high, easy, hard: Float
  /// The part of the tyres' grip that they use in bends.
  public let bends: Float
  public init(
    engine: String, gears: [Gear], on: String, speed: String, throttle: String, brake: String? = nil, clutch: String, gear: String, steering: String? = nil,
    starter: String? = nil, low: Float, high: Float, easy: Float, hard: Float, bends: Float = 0.6
  ) {
    self.engine = engine
    self.gears = gears
    self.on = on
    self.speed = speed
    self.throttle = throttle
    self.brake = brake
    self.clutch = clutch
    self.gear = gear
    self.steering = steering
    self.starter = starter
    self.low = low
    self.high = high
    self.easy = easy
    self.hard = hard
    self.bends = bends
  }
}
/// A joint that goes where another goes, `ratio` times as far in its own degrees or metres: a gear that a fork moves along
/// its shaft, or the balls of a bearing. A slide that follows another along the same line at a ratio of 1 weighs on it;
/// otherwise its own inertia is left out. With a `path` it goes through these places at these places of its leader, level at
/// each and smooth between, as in a `Groove`: the roller of a star.
public struct Follow: Codable, Equatable, Sendable {
  public let joint, leader: String
  public let ratio: Float
  public let path: [SIMD2<Float>]?
  /// It goes by how far the leader is ahead of this joint: the small gears in a differential, between a wheel and the ring.
  public let less: String?
  /// It starts over each time it has gone this far, and stays within half of it to either side: a row of equal teeth or
  /// links that comes to look the same, as the teeth on a length of belt.
  public let every: Float?
  public init(_ joint: String, _ leader: String, ratio: Float = 1, less: String? = nil, every: Float? = nil) {
    self.joint = joint
    self.leader = leader
    self.ratio = ratio
    self.less = less
    self.every = every
    path = nil
  }
  public init(_ joint: String, _ leader: String, path: [SIMD2<Float>]) {
    self.joint = joint
    self.leader = leader
    self.path = path
    ratio = 1
    less = nil
    every = nil
  }
  /// Its place at a place of its leader, both in their own degrees or metres.
  public func place(_ leader: Float) -> Float {
    if let path { return smooth(path, leader) }
    let far = leader * ratio
    return every.map { far - $0 * (far / $0).rounded() } ?? far
  }
}
