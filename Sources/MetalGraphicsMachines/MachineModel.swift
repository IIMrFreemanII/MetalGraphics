import Foundation
import simd

/// A machine as the solver sees it: bodies on joints, what acts between them and what steers it.
/// SI units and radians throughout. It knows nothing about meshes, scenes or time lines.
/// docs/Machines.md.
public struct MachineModel: Equatable, Sendable {
  /// What the joints without a parent are mounted on. Nil is the ground.
  public var base: MachineBase?
  /// Parents come before their children.
  public var bodies: [MachineBody]
  public var couplings: [MachineCoupling]
  /// The names and starting values of what steers it, in the order the solver is given them.
  public var controls: [MachineControl]
  /// The control that says how fast its time runs, or nil for true speed.
  public var timeScale: Int?
  /// Seconds simulated before the first tick, with the controls as they are there.
  public var settle: Double
  /// The control that turns `settle` and the bodies' starting speeds on when it is above a half.
  public var running: Int?
  public var gravity: SIMD3<Double>
  /// The longest step in seconds, and the largest turn of a shaft whose load depends on its angle.
  public var longestStep: Double
  public var largestTurn: Double

  public init(
    base: MachineBase? = nil, bodies: [MachineBody], couplings: [MachineCoupling],
    controls: [MachineControl] = [], timeScale: Int? = nil, settle: Double = 0, running: Int? = nil,
    gravity: SIMD3<Double> = [0, -9.81, 0], longestStep: Double = 5e-5, largestTurn: Double = .pi / 360
  ) {
    self.base = base
    self.bodies = bodies
    self.couplings = couplings
    self.controls = controls
    self.timeScale = timeScale
    self.settle = settle
    self.running = running
    self.gravity = gravity
    self.longestStep = longestStep
    self.largestTurn = largestTurn
  }
}

public struct MachineControl: Equatable, Sendable {
  public var name: String
  public var value: Double
  public init(_ name: String, _ value: Double) {
    self.name = name
    self.value = value
  }
}

/// A body on a hinge or a slide.
public struct MachineBody: Equatable, Sendable {
  public var name: String
  /// An earlier body, or nil for the base.
  public var parent: Int?
  public var slides: Bool
  /// The joint's place and rest orientation in its parent's frame, and its axis in its own.
  public var place: SIMD3<Double>
  public var turn: simd_quatd
  public var axis: SIMD3<Double>
  public var mass: Double
  /// The centre of mass and the inertia about it, in the joint's frame.
  public var center: SIMD3<Double>
  public var inertia: simd_double3x3
  /// Where it starts, and how fast when the machine starts running.
  public var position: Double
  public var speed: Double

  public init(
    _ name: String, on parent: Int? = nil, slides: Bool = false, at place: SIMD3<Double> = .zero,
    turn: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), axis: SIMD3<Double> = [0, 0, 1],
    mass: Double, center: SIMD3<Double> = .zero, inertia: simd_double3x3 = simd_double3x3(0),
    position: Double = 0, speed: Double = 0
  ) {
    self.name = name
    self.parent = parent
    self.slides = slides
    self.place = place
    self.turn = turn
    self.axis = axis
    self.mass = mass
    self.center = center
    self.inertia = inertia
    self.position = position
    self.speed = speed
  }
  /// A round body about its axis: `inertia` along it, half that across.
  public static func rotor(
    _ name: String, on parent: Int? = nil, at place: SIMD3<Double> = .zero, axis: SIMD3<Double> = [0, 0, 1],
    mass: Double = 1, inertia: Double, speed: Double = 0
  ) -> MachineBody {
    let a = simd_normalize(axis)
    let across = simd_double3x3(diagonal: SIMD3(repeating: inertia / 2))
    let along = simd_double3x3(a * a.x, a * a.y, a * a.z) * (inertia / 2)
    return MachineBody(name, on: parent, at: place, axis: a, mass: mass, inertia: across + along, speed: speed)
  }
}

/// A housing that stands on springy mounts and can move every way.
public struct MachineBase: Equatable, Sendable {
  public var mass: Double
  public var center: SIMD3<Double>
  public var inertia: simd_double3x3
  public var mounts: [MachineMount]
  public init(mass: Double, center: SIMD3<Double>, inertia: simd_double3x3, mounts: [MachineMount]) {
    self.mass = mass
    self.center = center
    self.inertia = inertia
    self.mounts = mounts
  }
}
public struct MachineMount: Equatable, Sendable {
  public var place: SIMD3<Double>
  /// N/m and N·s/m along each axis.
  public var stiffness, damping: SIMD3<Double>
  public init(at place: SIMD3<Double>, stiffness: SIMD3<Double>, damping: SIMD3<Double>) {
    self.place = place
    self.stiffness = stiffness
    self.damping = damping
  }
}

/// Two gears with their teeth in contact, reduced to the line their tooth force lies on.
public struct GearMesh: Equatable, Sendable {
  public var first, second: Int
  /// Base radii in metres. The second is negative inside a ring gear.
  public var radii: SIMD2<Double>
  /// Free play along the line of action, and where the teeth start in it: 0 is the middle.
  public var backlash, offset: Double
  /// The mean stiffness of the teeth in contact, N/m, and their damping as a part of critical.
  public var stiffness, damping: Double
  public var friction: Double
  /// How the load is shared: base pitch, contact ratio, overlap ratio, the first gear's radius of
  /// curvature where contact starts, and the sum of both gears' radii of curvature.
  public var pitch, contactRatio, overlap, approach, span: Double
  public init(
    _ first: Int, _ second: Int, radii: SIMD2<Double>, backlash: Double, offset: Double = 0,
    stiffness: Double, damping: Double = 0.07, friction: Double = 0, pitch: Double,
    contactRatio: Double, overlap: Double = 0, approach: Double, span: Double
  ) {
    self.first = first
    self.second = second
    self.radii = radii
    self.backlash = backlash
    self.offset = offset
    self.stiffness = stiffness
    self.damping = damping
    self.friction = friction
    self.pitch = pitch
    self.contactRatio = contactRatio
    self.overlap = overlap
    self.approach = approach
    self.span = span
  }
}

/// How far a cam lifts its follower: `height` at `center`, nothing `duration`/2 to either side, with no
/// step in the speed or the acceleration. In radians of the cam and units of the follower's joint.
public struct CamLift: Equatable, Sendable {
  public var height, center, duration: Double
  public init(height: Double, center: Double, duration: Double) {
    self.height = height
    self.center = center
    self.duration = duration
  }
  @inline(__always) public func value(_ angle: Double) -> (lift: Double, slope: Double) {
    var x = angle - center
    x -= 2 * .pi * (x / (2 * .pi)).rounded()
    let half = duration / 2, s = x / half
    guard s > -1, s < 1 else { return (0, 0) }
    let u = 1 - s * s
    return (height * u * u * u, -6 * height * s * u * u / half)
  }
}

/// Everything that can act on or between bodies.
public enum MachineCoupling: Equatable, Sendable {
  /// The rod hangs on the crank's pin and holds the piston's joint at its other end. Both follow the crank.
  case rod(Int, crank: Int, piston: Int, length: Double)
  case gears(GearMesh)
  /// The follower rests on the cam and may leave it.
  case cam(Int, follower: Int, lift: CamLift, stiffness: Double, damping: Double)
  /// A lever of this length pushes a slide, after `lash`. `angle` is the lever's from square on.
  case push(Int, slide: Int, arm: Double, angle: Double, lash: Double, stiffness: Double, damping: Double)
  /// A shaft that twists, or a slide's link that gives, between two joints.
  case shaft(Int, Int, stiffness: Double, damping: Double)
  /// Pulls its joint towards zero with preload + rate × position.
  case spring(Int, rate: Double, preload: Double, damping: Double)
  /// An end stop: the position is never below (`above` false) or above the limit.
  case stop(Int, limit: Double, above: Bool, stiffness: Double, damping: Double)
  /// Dry friction of this size, and drag by speed.
  case friction(Int, dry: Double, drag: Double)
  /// Full torque at rest, none at `speed`. It only drives, never brakes.
  case motor(Int, torque: Double, speed: Double, control: Int?)
  /// Holds the speed that a control asks for, `gain` rad/s for each unit, with at most this torque.
  case governor(Int, torque: Double, gain: Double, control: Int)
  /// Dry friction against the base, or against the ground when `grounded`: `torque` for each unit of its control.
  case brake(Int, torque: Double, control: Int?, grounded: Bool)
  /// Slips above its torque. A control of 1 lets it take all of it.
  case clutch(Int, Int, torque: Double, control: Int?)
  /// The first can turn the second and never the other way round.
  case freewheel(Int, drives: Int)
  case cylinder(MachineCylinder)

  /// The name used to report its force, by the names of the bodies.
  func name(_ bodies: [MachineBody]) -> String {
    func n(_ i: Int) -> String { bodies[i].name }
    return switch self {
    case .rod(let r, _, _, _): "rod " + n(r)
    case .gears(let g): "gears " + n(g.first) + " " + n(g.second)
    case .cam(let a, let b, _, _, _): "cam " + n(a) + " " + n(b)
    case .push(let a, let b, _, _, _, _, _): "push " + n(a) + " " + n(b)
    case .shaft(let a, let b, _, _): "shaft " + n(a) + " " + n(b)
    case .spring(let a, _, _, _): "spring " + n(a)
    case .stop(let a, _, _, _, _): "stop " + n(a)
    case .friction(let a, _, _): "friction " + n(a)
    case .motor(let a, _, _, _): "motor " + n(a)
    case .governor(let a, _, _, _): "governor " + n(a)
    case .brake(let a, _, _, _): "brake " + n(a)
    case .clutch(let a, let b, _, _): "clutch " + n(a) + " " + n(b)
    case .freewheel(let a, let b): "freewheel " + n(a) + " " + n(b)
    case .cylinder(let c): "cylinder " + n(c.piston)
    }
  }
}

/// A four-stroke cylinder: one uniform gas between piston, walls and valves.
public struct MachineCylinder: Equatable, Sendable {
  public var crank, piston: Int
  public var bore, compression: Double
  /// The valves' slides. They open with a positive position.
  public var intake, exhaust: Int?
  public var intakeSeat, exhaustSeat: Double
  /// 0 to 1, or fully open without one.
  public var throttle, ignition: Int?
  public var throat: Double
  /// How far the throttle stays open at 0, as a part of its bore's area.
  public var idle: Double
  /// The space between throttle and valve, m³.
  public var plenum: Double
  public var tuning: CylinderTuning
  public init(
    crank: Int, piston: Int, bore: Double, compression: Double, intake: Int? = nil, exhaust: Int? = nil,
    intakeSeat: Double = 0.045, exhaustSeat: Double = 0.038, throttle: Int? = nil, ignition: Int? = nil,
    throat: Double = 0.034, idle: Double = 0.004, plenum: Double = 3.5e-4, tuning: CylinderTuning = .init()
  ) {
    self.crank = crank
    self.piston = piston
    self.bore = bore
    self.compression = compression
    self.intake = intake
    self.exhaust = exhaust
    self.intakeSeat = intakeSeat
    self.exhaustSeat = exhaustSeat
    self.throttle = throttle
    self.ignition = ignition
    self.throat = throat
    self.idle = idle
    self.plenum = plenum
    self.tuning = tuning
  }
}

/// The numbers of the burn cycle that are measured on engines rather than worked out.
public struct CylinderTuning: Equatable, Sendable {
  /// Flow through a throttle or a valve as a part of the ideal.
  public var discharge = 0.65
  /// The spark, in degrees before the top: at rest, more by speed, up to a speed in rpm.
  public var sparkIdle = 8.0, sparkMore = 22.0, sparkFrom = 1200.0, sparkFull = 3500.0
  /// The rpm above which there is no spark, so that it cannot run away without a load.
  public var limit = Double.infinity
  /// The burn in degrees of crank at full charge, and how much longer a thin charge takes.
  public var burn = 55.0, burnThin = 15.0
  /// The part of the fuel's heat that is released.
  public var efficiency = 0.93
  /// Air to fuel by mass.
  public var mixture = 14.0
  /// Woschni's heat loss, 1 as published.
  public var heat = 1.0
  /// The walls in kelvin once the engine is warm, and the seconds of burning that takes. One that is not already
  /// running starts as cold as the air.
  public var wall = 440.0, warming = 1.0
  /// Friction as mean pressure in bar: at rest, by gas pressure, by piston speed and its square.
  public var friction = 0.35, frictionPressure = 0.005, frictionSpeed = 0.09, frictionSquare = 0.0009
  /// Exhaust back pressure in bar for each (g/s)².
  public var silencer = 0.0
  public init() {}
}

/// A machine that cannot work, with the part it is about.
public struct MachineError: LocalizedError, Equatable, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
