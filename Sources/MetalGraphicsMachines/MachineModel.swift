import Foundation
import simd

/// A machine as the solver sees it: bodies on joints, what acts between them and what steers it.
/// SI units and radians throughout. It knows nothing about meshes, scenes or time lines.
/// docs/Machines.md.
public struct MachineModel: Equatable, Sendable {
  /// What the joints without a parent are mounted on. Nil is the ground.
  public var base: MachineBase?
  /// Instead of a base, a vehicle's frame that drives over the ground.
  public var chassis: MachineChassis?
  /// What a vehicle finds around it.
  public var world: MachineWorld?
  /// Who drives it.
  public var driver: MachineDriver?
  /// Parents come before their children.
  public var bodies: [MachineBody]
  public var couplings: [MachineCoupling]
  /// The names and starting values of what steers it, in the order the solver is given them.
  public var controls: [MachineControl]
  /// Those of `controls` that change how it is drawn and nothing it does. They may change without it starting again.
  public var drawn: [Int]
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
  /// What its cylinders breathe through together.
  public var manifold: MachineManifold?
  /// The shafts, by their place in `couplings`, at which `MachineGroup` takes it apart: what is on either side of them
  /// goes at its own pace.
  public var cuts: [Int]
  /// How it sounds.
  public var voice = MachineVoice()

  public init(
    base: MachineBase? = nil, chassis: MachineChassis? = nil, bodies: [MachineBody], couplings: [MachineCoupling],
    controls: [MachineControl] = [], timeScale: Int? = nil, settle: Double = 0, running: Int? = nil,
    gravity: SIMD3<Double> = [0, -9.81, 0], longestStep: Double = 5e-5, largestTurn: Double = .pi / 360,
    manifold: MachineManifold? = nil, cuts: [Int] = [], world: MachineWorld? = nil, driver: MachineDriver? = nil, drawn: [Int] = []
  ) {
    self.base = base
    self.chassis = chassis
    self.bodies = bodies
    self.couplings = couplings
    self.controls = controls
    self.timeScale = timeScale
    self.settle = settle
    self.running = running
    self.gravity = gravity
    self.longestStep = longestStep
    self.largestTurn = largestTurn
    self.manifold = manifold
    self.cuts = cuts
    self.world = world
    self.driver = driver
    self.drawn = drawn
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
  /// With a chassis the mounts stand on that: where the housing is in the chassis's space at rest, and what hangs in it. All other
  /// bodies hang in the chassis.
  public var place: SIMD3<Double>, turn: simd_quatd
  public var carries: Set<Int>
  public init(
    mass: Double, center: SIMD3<Double>, inertia: simd_double3x3, mounts: [MachineMount], place: SIMD3<Double> = .zero,
    turn: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), carries: Set<Int> = []
  ) {
    self.mass = mass
    self.center = center
    self.inertia = inertia
    self.mounts = mounts
    self.place = place
    self.turn = turn
    self.carries = carries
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
  /// The pitch cones' half angles of two bevel gears, whose axes cross. Nil for gears side by side.
  public var cones: SIMD2<Double>?
  public init(
    _ first: Int, _ second: Int, radii: SIMD2<Double>, backlash: Double, offset: Double = 0,
    stiffness: Double, damping: Double = 0.07, friction: Double = 0, pitch: Double,
    contactRatio: Double, overlap: Double = 0, approach: Double, span: Double, cones: SIMD2<Double>? = nil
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
    self.cones = cones
  }
}

/// How far a cam lifts its follower: `height` at `center`, nothing `duration`/2 to either side, with no
/// step in the speed or the acceleration. In radians of the cam and units of the follower's joint.
public struct CamLift: Equatable, Sendable {
  public var height, center, duration: Double
  /// 0 for a pointed cam. Up to 1.5 stays open longer near the top, with a rounder nose.
  public var fullness: Double
  public init(height: Double, center: Double, duration: Double, fullness: Double = 0) {
    self.height = height
    self.center = center
    self.duration = duration
    self.fullness = fullness
  }
  @inline(__always) public func value(_ angle: Double) -> (lift: Double, slope: Double) {
    var x = angle - center
    x -= 2 * .pi * (x / (2 * .pi)).rounded()
    let half = duration / 2, s = x / half
    guard s > -1, s < 1 else { return (0, 0) }
    let u = 1 - s * s
    let full = 1 + fullness * s * s
    return (height * u * u * u * full, height * s * u * u * (2 * fullness * u - 6 * full) / half)
  }
}

/// Dogs that lock a gear to the shaft it turns on. They stand on a part that slides along the shaft and turns with it,
/// and go between the dogs on the gear's side. They meet only where a dog comes to a gap; before, their faces rub, and
/// their rounded edges throw them apart again.
public struct MachineDogs: Equatable, Sendable {
  public var gear, shaft, slide: Int
  public var count: Int
  /// The free play between them in radians, and the radius at which they touch.
  public var play, radius: Double
  /// Where the slide is when their faces meet. It goes in on the same side: down when this is negative.
  public var from: Double
  /// How deep the edges of both are broken, together. A flank carries only below this.
  public var edge: Double
  /// How much the flanks lean, in radians. A load then pulls them in.
  public var undercut: Double
  public var friction: Double
  /// N·m a radian between the flanks and N/m between the faces, and their damping as a part of critical.
  public var stiffness, faces, damping: Double
  /// The number of the gear they make, for the rider and for reading it.
  public var number: Int
  public init(
    _ gear: Int, on shaft: Int, slide: Int, count: Int, play: Double, radius: Double, from: Double, edge: Double = 0.0005,
    undercut: Double = 0, friction: Double = 0.08, stiffness: Double = 6e4, faces: Double = 2e7, damping: Double = 0.2, number: Int = 0
  ) {
    self.gear = gear
    self.shaft = shaft
    self.slide = slide
    self.count = count
    self.play = play
    self.radius = radius
    self.from = from
    self.edge = edge
    self.undercut = undercut
    self.friction = friction
    self.stiffness = stiffness
    self.faces = faces
    self.damping = damping
    self.number = number
  }
}

/// A cone ring between a gear and the sleeve that locks it to its shaft. The sleeve pushes the ring onto the gear's cone, and
/// its friction brings the gear to the shaft's speed. As long as that slips, the ring's points stand before the sleeve's and
/// keep it out. Then it takes next to nothing to turn the ring aside, with the gear on it, and the sleeve goes through.
public struct MachineSynchro: Equatable, Sendable {
  public var gear, shaft, slide: Int
  /// Where the slide is when its points meet the ring's. It goes in on the same side: down when this is negative.
  public var from: Double
  /// How far the slide goes on from there until it is past them.
  public var through: Double
  /// N·m between gear and shaft for each newton on the slide: by the friction of the cone, and by which the points turn
  /// the ring aside. A worn ring, whose cone has less than its points, lets the sleeve through at any speed.
  public var cone, points: Double
  /// N/m, and its damping as a part of critical.
  public var stiffness, damping: Double
  public init(_ gear: Int, on shaft: Int, slide: Int, from: Double, through: Double, cone: Double, points: Double, stiffness: Double = 1e7, damping: Double = 0.4) {
    self.gear = gear
    self.shaft = shaft
    self.slide = slide
    self.from = from
    self.through = through
    self.cone = cone
    self.points = points
    self.stiffness = stiffness
    self.damping = damping
  }
}

/// A gear stick in its gate, and the hand on it. Across, the stick picks one of several rails; along, its finger pushes that
/// one, while the others are locked in the middle. The hand goes to the gear that its control names, by way of the middle.
public struct MachineGate: Equatable, Sendable {
  /// The joint that the stick leans along the car with, and the one across it.
  public var stick, across: Int
  /// Each rail's slide, with the place of `across` that picks it.
  public var rails: [Int]
  public var at: [Double]
  /// How far a rail goes for one unit of the stick, and the finger's free play in it.
  public var arm, play: Double
  public struct Place: Equatable, Sendable {
    public var gear, rail: Int
    /// Where the stick is with this gear in.
    public var stick: Double
    public init(_ gear: Int, rail: Int, stick: Double) {
      self.gear = gear
      self.rail = rail
      self.stick = stick
    }
  }
  public var places: [Place]
  /// The most that the hand pushes along with, and across.
  public var push, side: Double
  /// The control with the number of the gear. One that is not among the places is neutral.
  public var gear: Int
  public var stiffness: Double
  public init(
    _ stick: Int, across: Int, rails: [Int], at: [Double], arm: Double, play: Double = 0.0003, places: [Place], push: Double, side: Double, gear: Int,
    stiffness: Double = 3e6
  ) {
    self.stick = stick
    self.across = across
    self.rails = rails
    self.at = at
    self.arm = arm
    self.play = play
    self.places = places
    self.push = push
    self.side = side
    self.gear = gear
    self.stiffness = stiffness
  }
}

/// Where a turning drum puts what runs in its groove: through these places at these angles, level at each of them.
public struct GroovePath: Equatable, Sendable {
  public struct Point: Equatable, Sendable {
    public var angle, place: Double
    public init(_ angle: Double, _ place: Double) {
      self.angle = angle
      self.place = place
    }
  }
  public var points: [Point]
  public init(_ points: [Point]) { self.points = points }
  public func value(_ angle: Double) -> (place: Double, slope: Double) {
    guard let i = points.lastIndex(where: { $0.angle <= angle }) else { return (points.first?.place ?? 0, 0) }
    guard i + 1 < points.count else { return (points[i].place, 0) }
    let a = points[i], b = points[i + 1], wide = b.angle - a.angle, s = (angle - a.angle) / wide, d = b.place - a.place
    return (a.place + d * s * s * (3 - 2 * s), d * 6 * s * (1 - s) / wide)
  }
}

/// A vehicle's weight, moved by a shaft: `reach` metres of road for each radian, below zero when it goes forwards as the
/// joint turns down.
public struct MachineRoad: Equatable, Sendable {
  public var joint: Int
  public var mass, reach: Double
  /// Drag coefficient times frontal area, m², and rolling resistance as a part of the weight.
  public var drag, rolling: Double
  /// The control that gives the slope, as rise over run in percent, and the one that brakes, with the force at 1 as a part of the weight.
  public var hill, brake: Int?
  public var grip: Double
  public init(_ joint: Int, mass: Double, reach: Double, drag: Double = 0, rolling: Double = 0, hill: Int? = nil, brake: Int? = nil, grip: Double = 0.8) {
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

/// Somebody who shifts: given the number of a gear, they work the throttle, the clutch and the lever until it is in.
public struct MachineRider: Equatable, Sendable {
  /// What the clutch joins the box to, the shaft that drives the road, the drum and the foot lever.
  public var engine, output, drum, lever: Int
  /// The drum's rest places in order, each with the number of its gear, 0 for neutral, and how often the engine turns
  /// for one turn of the output.
  public struct Place: Equatable, Sendable {
    public var angle: Double
    public var gear: Int
    public var ratio: Double
    public init(_ angle: Double, gear: Int, ratio: Double) {
      self.angle = angle
      self.gear = gear
      self.ratio = ratio
    }
  }
  public var places: [Place]
  /// The controls: whether they ride, the gear they are to take, and what they work.
  public var on, gear, clutch, up, down: Int
  public var throttle: Int?
  /// Engine speeds in radians a second: the clutch is pulled below the first, and slips up to the second.
  public var low, high: Double
  public init(
    engine: Int, output: Int, drum: Int, lever: Int, places: [Place], on: Int, gear: Int, clutch: Int, up: Int, down: Int, throttle: Int?,
    low: Double, high: Double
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
  /// One free length of a toothed belt between two wheels of these radii, tight enough never to hang: N/m and N·s/m.
  case belt(Int, Int, radii: SIMD2<Double>, stiffness: Double, damping: Double)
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
  /// The same worked by a lever: whole when its control is 0, open when it is 1. Then only `drag` of it is left, by the oil
  /// between its plates.
  case pulledClutch(Int, Int, torque: Double, drag: Double, control: Int)
  /// The first turns as fast as the mean of the other two, which share its torque. Between those two it takes `holds` before
  /// one can turn faster than the other, for each unit of the control.
  case differential(Int, Int, Int, stiffness: Double, holds: Double, control: Int?)
  /// The first can turn the second and never the other way round.
  case freewheel(Int, drives: Int)
  case cylinder(MachineCylinder)
  case dogs(MachineDogs)
  case synchro(MachineSynchro)
  case gate(MachineGate)
  /// A drum's groove holds a slide on both sides, with `play` between them.
  case groove(Int, slide: Int, path: GroovePath, play: Double, stiffness: Double, damping: Double)
  /// A spring presses a roller into a star, or a ball into a rail, so that its joint rests only at these places. It cannot go past the first and
  /// the last. `torque` is what it takes to turn it out of one.
  case notches(Int, at: [Double], torque: Double)
  /// A lever's hook takes a drum on by one `step` for each stroke, either way, and slips back over it. `ratio` is the drum's
  /// turn for the lever's, `lead` how far the hook moves before it touches, and `start` an angle the drum may rest at.
  case ratchet(Int, drum: Int, step: Double, ratio: Double, lead: Double, start: Double)
  case road(MachineRoad)
  case rider(MachineRider)

  /// The name used to report its force, by the names of the bodies.
  func name(_ bodies: [MachineBody]) -> String {
    func n(_ i: Int) -> String { bodies.indices.contains(i) ? bodies[i].name : "body \(i)" }
    return switch self {
    case .rod(let r, _, _, _): "rod " + n(r)
    case .gears(let g): "gears " + n(g.first) + " " + n(g.second)
    case .cam(let a, let b, _, _, _): "cam " + n(a) + " " + n(b)
    case .push(let a, let b, _, _, _, _, _): "push " + n(a) + " " + n(b)
    case .shaft(let a, let b, _, _): "shaft " + n(a) + " " + n(b)
    case .belt(let a, let b, _, _, _): "belt " + n(a) + " " + n(b)
    case .spring(let a, _, _, _): "spring " + n(a)
    case .stop(let a, _, _, _, _): "stop " + n(a)
    case .friction(let a, _, _): "friction " + n(a)
    case .motor(let a, _, _, _): "motor " + n(a)
    case .governor(let a, _, _, _): "governor " + n(a)
    case .brake(let a, _, _, _): "brake " + n(a)
    case .clutch(let a, let b, _, _): "clutch " + n(a) + " " + n(b)
    case .pulledClutch(let a, let b, _, _, _): "clutch " + n(a) + " " + n(b)
    case .freewheel(let a, let b): "freewheel " + n(a) + " " + n(b)
    case .differential(let a, _, _, _, _, _): "differential " + n(a)
    case .cylinder(let c): "cylinder " + n(c.piston)
    case .dogs(let d): "dogs " + n(d.gear) + " " + n(d.shaft)
    case .synchro(let s): "synchro " + n(s.gear) + " " + n(s.shaft)
    case .gate(let g): "gate " + n(g.stick)
    case .groove(let a, let b, _, _, _, _): "groove " + n(a) + " " + n(b)
    case .notches(let a, _, _): "notches " + n(a)
    case .ratchet(let a, let b, _, _, _, _): "ratchet " + n(a) + " " + n(b)
    case .road(let r): "road " + n(r.joint)
    case .rider(let r): "rider " + n(r.lever)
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
  /// The space between throttle and valve, m³. With a `runner` that between the pipe and the valve.
  public var plenum: Double
  /// The pipes to its valves and away from them. Air in them has a mass: it goes on when a valve shuts, and packs what is
  /// before it. The one to it comes from the machine's `manifold`, whose throttle takes the place of its own.
  public var runner, header: MachinePipe?
  /// How many valves each of the two slides stands for.
  public var valves = 1
  /// 0, or 360 when it fires at the other of the two tops of its cycle.
  public var phase = 0.0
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

/// A pipe with a length and a cross-section in m and m², and what of its pressure is lost on the way, in parts of the pressure
/// that its speed is worth. `port` is the space between it and the valve, m³, for the one that leads away.
public struct MachinePipe: Equatable, Sendable {
  public var length, area, loss, port: Double
  public init(length: Double, area: Double, loss: Double = 0.4, port: Double = 8e-5) {
    self.length = length
    self.area = area
    self.loss = loss
    self.port = port
  }
}

/// What the cylinders of an engine share: one throttle, the chamber behind it that their pipes start from, and one silencer.
public struct MachineManifold: Equatable, Sendable {
  /// The throttle's bore and the chamber, m and m³.
  public var throat, volume: Double
  /// How far the throttle stays open at 0, as a part of its bore's area.
  public var idle: Double
  public var throttle: Int?
  /// Back pressure in bar for each (g/s)² of all of them.
  public var silencer: Double
  public init(throat: Double, volume: Double, idle: Double = 0.004, throttle: Int? = nil, silencer: Double = 0) {
    self.throat = throat
    self.volume = volume
    self.idle = idle
    self.throttle = throttle
    self.silencer = silencer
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
  /// The gap past the rings in m², through which gas gets out of the cylinder: the slower the engine, the more of it.
  public var leak = 0.0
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
