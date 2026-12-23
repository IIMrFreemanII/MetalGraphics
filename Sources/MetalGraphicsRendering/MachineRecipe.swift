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
  case rod(Rod), gears(GearPair), cam(Cam), push(Push), shaft(Shaft), spring(Spring), stop(EndStop), friction(Friction)
  case motor(Motor), governor(Governor), brake(Brake), clutch(Clutch), freewheel(Freewheel), cylinder(Cylinder)

  /// The joints it acts on. Of two, the first is the one that drives.
  public var joints: [String] {
    switch self {
    case .housing(let h): [h.joint]
    case .weight(let w): [w.joint]
    case .start(let s): [s.joint]
    case .cylinder(let c): [c.piston]
    case .rod(let r): [r.joint, r.crank, r.piston]
    case .gears(let g): [g.first, g.second]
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
    }
  }
}

@resultBuilder public enum MachineBuilder {
  public static func buildExpression(_ value: Housing) -> [MachinePart] { [.housing(value)] }
  public static func buildExpression(_ value: Weight) -> [MachinePart] { [.weight(value)] }
  public static func buildExpression(_ value: Start) -> [MachinePart] { [.start(value)] }
  public static func buildExpression(_ value: Rod) -> [MachinePart] { [.rod(value)] }
  public static func buildExpression(_ value: GearPair) -> [MachinePart] { [.gears(value)] }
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
  public init(_ joint: String, _ mass: Float, inertia: Float? = nil) {
    self.joint = joint
    self.mass = mass
    self.inertia = inertia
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
/// A cam lifts a follower: a rocker or a slide that rests on it, and may leave it when it turns too fast.
public struct Cam: Codable, Equatable, Sendable {
  public let joint, follower: String
  /// How far, in the follower's degrees or metres; and at which angles of the cam.
  public let height, center, duration: Float
  public let stiffness, damping: Float
  /// Stiffness is in N/m, or N·m a radian for a rocker.
  public init(_ joint: String, lifts follower: String, height: Float, center: Float, duration: Float, stiffness: Float = 4e4, damping: Float = 3) {
    self.joint = joint
    self.follower = follower
    self.height = height
    self.center = center
    self.duration = duration
    self.stiffness = stiffness
    self.damping = damping
  }
  /// The lift at an angle of the cam: smooth in speed and acceleration.
  public func lift(_ degrees: Float) -> Float {
    var x = degrees - center
    x -= 360 * (x / 360).rounded()
    let s = x / (duration / 2), u = 1 - s * s
    return abs(s) < 1 ? height * u * u * u : 0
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
/// A shaft between two joints on one axis, which twists: N·m and N·m·s a radian.
public struct Shaft: Codable, Equatable, Sendable {
  public let first, second: String
  public let stiffness, damping: Float
  public init(_ first: String, _ second: String, stiffness: Float, damping: Float) {
    self.first = first
    self.second = second
    self.stiffness = stiffness
    self.damping = damping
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
/// Joins two joints on one axis until the torque between them passes its own. A control of 0 opens it.
public struct Clutch: Codable, Equatable, Sendable {
  public let first, second: String
  public let torque: Float
  public let control: String?
  public init(_ first: String, _ second: String, torque: Float, control: String? = nil) {
    self.first = first
    self.second = second
    self.torque = torque
    self.control = control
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
  /// Numbers to tune it by, by the names in docs/Machines.md.
  public let tuning: [String: Float]
  public init(
    _ piston: String, bore: Float, compression: Float, intake: String? = nil, exhaust: String? = nil, intakeSeat: Float = 0.045,
    exhaustSeat: Float = 0.038, throat: Float = 0.034, throttle: String? = nil, ignition: String? = nil, idle: Float = 0.004,
    tuning: [String: Float] = [:]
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
    self.tuning = tuning
  }
}
