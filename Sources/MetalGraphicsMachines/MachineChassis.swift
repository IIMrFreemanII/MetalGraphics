import Foundation
import simd

/// A vehicle's frame, free to move over the ground, with wheels that hang from it on arms and springs. Every other body of
/// the model is mounted on it. All places are in the frame as it is drawn, which is also where it starts.
public struct MachineChassis: Equatable, Sendable {
  /// The frame alone. What is mounted on it adds its own weight.
  public var mass: Double
  public var center: SIMD3<Double>
  public var inertia: simd_double3x3
  public var corners: [MachineCorner]
  public var bars: [MachineBar]
  public var rack: MachineRack?
  /// Drag coefficient times frontal area, m², at the centre of mass or where its `air` is.
  public var drag: Double
  /// Where the air pushes, and how it does from the side and from below. Without, it only holds back, at the centre of mass.
  public var air: MachineAir?
  /// Nil for a road that is always dry.
  public var water: MachineWater?
  /// Where the frame can touch the ground.
  public var feelers: [MachineFeeler]
  /// Solids without dents, each by its corners, that things lying about bump into. None is the one around the ends of its feelers.
  public var solids: [[SIMD3<Double>]]
  /// How high the level ground is, against the pull of the weight.
  public var level: Double
  /// What stands on the level ground. Two of them should not overlap: where they do, both push. A vehicle that is drawn over
  /// one of them starts standing on it.
  public var ground: [MachineGround]
  /// Metres a second it has at the start, in the frame's directions, when the model is `running`.
  public var speed: SIMD3<Double>
  /// The longest step it is worked out in, in seconds.
  public var longestStep: Double

  public init(
    mass: Double, center: SIMD3<Double>, inertia: simd_double3x3, corners: [MachineCorner], bars: [MachineBar] = [], rack: MachineRack? = nil,
    drag: Double = 0, air: MachineAir? = nil, water: MachineWater? = nil, feelers: [MachineFeeler] = [], solids: [[SIMD3<Double>]]? = nil, level: Double = 0, ground: [MachineGround] = [], speed: SIMD3<Double> = .zero,
    longestStep: Double = 2.5e-4
  ) {
    self.mass = mass
    self.center = center
    self.inertia = inertia
    self.corners = corners
    self.bars = bars
    self.rack = rack
    self.drag = drag
    self.air = air
    self.water = water
    self.feelers = feelers
    self.solids = solids ?? (feelers.count > 3 ? [feelers.map(\.outer)] : [])
    self.level = level
    self.ground = ground
    self.speed = speed
    self.longestStep = longestStep
  }
}

/// How the air pushes a vehicle that turns out of its way, and lifts it.
public struct MachineAir: Equatable, Sendable {
  /// The middle of what it pushes on, in the frame as drawn.
  public var place: SIMD3<Double>
  /// Drag coefficient times area seen from the side, m². From the front it is the chassis's `drag`.
  public var side: Double
  /// Lift coefficient times area, m², over the front and the rear axle. Below zero it presses them down.
  public var front, rear: Double
  public init(place: SIMD3<Double>, side: Double, front: Double = 0, rear: Double = 0) {
    self.place = place
    self.side = side
    self.front = front
    self.rear = rear
  }
}

/// A wheel on an upright that two arms and a rod hold. The angle of the lower arm and the place of the rack say where it is.
public struct MachineCorner: Equatable, Sendable {
  /// Bodies of the model: the wheel, a hinge as it is drawn, and the hinges of the two arms on the frame. Nothing else moves them.
  public var wheel, lower, upper: Int
  /// Where the lower arm, the upper arm and the rod hold the upright, and where the rod begins: on the rack when it steers,
  /// else on the frame.
  public var lowerBall, upperBall, rodOuter, rodInner: SIMD3<Double>
  public var steers: Bool
  /// What goes with the upright and does not turn with the wheel.
  public var mass: Double
  public var center: SIMD3<Double>
  public var inertia: simd_double3x3
  public var spring: MachineCoilover
  public var tyre: MachineTyre
  public var brakes: [MachineWheelBrake]
  /// What the brakes rub on. Without, they hold the same however hot they would be.
  public var disc: MachineDisc?
  public init(
    wheel: Int, lower: Int, upper: Int, lowerBall: SIMD3<Double>, upperBall: SIMD3<Double>, rodOuter: SIMD3<Double>, rodInner: SIMD3<Double>,
    steers: Bool = false, mass: Double, center: SIMD3<Double>, inertia: simd_double3x3, spring: MachineCoilover, tyre: MachineTyre,
    brakes: [MachineWheelBrake] = [], disc: MachineDisc? = nil
  ) {
    self.wheel = wheel
    self.lower = lower
    self.upper = upper
    self.lowerBall = lowerBall
    self.upperBall = upperBall
    self.rodOuter = rodOuter
    self.rodInner = rodInner
    self.steers = steers
    self.mass = mass
    self.center = center
    self.inertia = inertia
    self.spring = spring
    self.tyre = tyre
    self.brakes = brakes
    self.disc = disc
  }
}

/// A spring around a damper, from the frame to the lower arm.
public struct MachineCoilover: Equatable, Sendable {
  public var top, bottom: SIMD3<Double>
  /// N/m, and N·s/m for pressing in and for letting out.
  public var rate, bump, rebound: Double
  /// Its length without a load. Nil is the one at which the vehicle stands as it is drawn, lower by what its tyres give.
  /// With another length it starts there as well, and then goes up or down to where it stands.
  public var free: Double?
  /// How far it can go in and out from where it is drawn before it meets its rubber stops, and how hard those are.
  public var inward, outward, stop: Double
  public init(
    top: SIMD3<Double>, bottom: SIMD3<Double>, rate: Double, bump: Double, rebound: Double, free: Double? = nil, inward: Double = 0.06,
    outward: Double = 0.06, stop: Double = 4e5
  ) {
    self.top = top
    self.bottom = bottom
    self.rate = rate
    self.bump = bump
    self.rebound = rebound
    self.free = free
    self.inward = inward
    self.outward = outward
    self.stop = stop
  }
}

/// A bar that twists when one of two wheels rises more than the other: N/m at each wheel for the difference between them.
/// The two are places in `corners`.
public struct MachineBar: Equatable, Sendable {
  public var first, second: Int
  public var rate: Double
  public init(_ first: Int, _ second: Int, rate: Double) {
    self.first = first
    self.second = second
    self.rate = rate
  }
}

/// A steering rack. Hands on a wheel hold it where a control says, through arms that give.
public struct MachineRack: Equatable, Sendable {
  /// The body that slides.
  public var body: Int
  public var control: Int
  /// Metres of the rack for a control of 1, which is as far as it goes, and for each radian of the steering wheel.
  public var travel, reach: Double
  /// The steering wheel's weight against turning, kg·m², and how hard the hands hold it, N·m/rad and N·m·s/rad.
  public var wheel, stiffness, damping: Double
  public init(_ body: Int, control: Int, travel: Double, reach: Double, wheel: Double = 0.04, stiffness: Double = 60, damping: Double = 2) {
    self.body = body
    self.control = control
    self.travel = travel
    self.reach = reach
    self.wheel = wheel
    self.stiffness = stiffness
    self.damping = damping
  }
}

/// Dry friction between a wheel and its upright: N·m for each unit of its control.
public struct MachineWheelBrake: Equatable, Sendable {
  public var torque: Double
  public var control: Int
  public init(_ torque: Double, control: Int) {
    self.torque = torque
    self.control = control
  }
}

/// A tyre as a ring of short springs that stick to the ground and slide when they are pulled too far.
public struct MachineTyre: Equatable, Sendable {
  /// The outer radius, and how round it is across: the radius of its shoulder.
  public var radius, crown: Double
  /// How it gives under a load, N/m and N·s/m.
  public var stiffness, damping: Double
  /// The force for a small slip along and across, for each newton it carries.
  public var along, across: Double
  /// What it holds for each newton at rest and when it slides fast, the speed in m/s in between, and how much less it holds
  /// at twice its `load` than at that.
  public var grip, sliding, fade, load, less: Double
  /// How far it rolls until a slip has pulled its springs, along and across, in metres.
  public var settleAlong, settleAcross: Double
  /// How far its force lies behind its middle, which turns the wheel back: 1 for springs that are all alike, 0 for none.
  public var trail: Double
  /// Rolling resistance as a part of the load.
  public var rolling: Double
  /// In bar over the air outside. `stiffness` and `rolling` are those at 2 bar.
  public var pressure: Double
  /// How much it pushes to the side it leans to, as a part of what it does at a slip angle as large.
  public var lean: Double
  /// How it warms up. Without, it always holds as it does at its best.
  public var heat: MachineTyreHeat?
  public init(
    radius: Double, crown: Double = 0.06, stiffness: Double = 190_000, damping: Double = 400, along: Double = 20, across: Double = 16,
    grip: Double = 1.05, sliding: Double = 0.8, fade: Double = 6, load: Double = 1600, less: Double = 0.1, settleAlong: Double = 0.12,
    settleAcross: Double = 0.35, trail: Double = 1, rolling: Double = 0.012, pressure: Double = 2, lean: Double = 0, heat: MachineTyreHeat? = nil
  ) {
    self.radius = radius
    self.crown = crown
    self.stiffness = stiffness
    self.damping = damping
    self.along = along
    self.across = across
    self.grip = grip
    self.sliding = sliding
    self.fade = fade
    self.load = load
    self.less = less
    self.settleAlong = settleAlong
    self.settleAcross = settleAcross
    self.trail = trail
    self.rolling = rolling
    self.pressure = pressure
    self.lean = lean
    self.heat = heat
  }
}

/// A corner of the frame that rubs on the ground when it gets there. `inner` is a place inside the frame straight behind it.
public struct MachineFeeler: Equatable, Sendable {
  public var inner, outer: SIMD3<Double>
  public var stiffness, damping, grip: Double
  public init(from inner: SIMD3<Double>, to outer: SIMD3<Double>, stiffness: Double = 2.5e5, damping: Double = 2500, grip: Double = 0.5) {
    self.inner = inner
    self.outer = outer
    self.stiffness = stiffness
    self.damping = damping
    self.grip = grip
  }
}

/// Something hard to drive on: a mesh whose triangles face outwards, closed or open. A control can turn it about an axis or
/// move it along that.
public struct MachineGround: Equatable, Sendable {
  public var name: String
  public var corners: [SIMD3<Double>]
  public var indices: [UInt32]
  /// The grip on it, as a part of what a tyre has.
  public var grip: Double
  public var control: Int?
  public var place, axis: SIMD3<Double>
  public var slides: Bool
  /// Radians or metres for each unit of the control, and how many of them it moves in a second at most.
  public var gain, quick: Double
  public init(
    _ name: String, corners: [SIMD3<Double>], indices: [UInt32], grip: Double = 1, control: Int? = nil, at place: SIMD3<Double> = .zero,
    axis: SIMD3<Double> = [0, 1, 0], slides: Bool = false, gain: Double = 0, quick: Double = 0.2
  ) {
    self.name = name
    self.corners = corners
    self.indices = indices
    self.grip = grip
    self.control = control
    self.place = place
    self.axis = axis
    self.slides = slides
    self.gain = gain
    self.quick = quick
  }
}

/// What a vehicle is doing.
public struct MachineVehicle: Equatable, Sendable {
  public struct Corner: Equatable, Sendable {
    /// Where the upright is in the frame: how it has turned and moved from where it is drawn.
    public var upright: MachinePlacement
    /// How high the wheel is above where it is drawn, and how long its spring is.
    public var lift, spring: Double
    /// N on the ground, m/s of the tread over it and N along and across the wheel: forwards and to the wheel's own axis.
    public var load: Double
    public var slip, force: SIMD2<Double>
    /// How much of its grip it uses, 1 when it slides.
    public var use: Double
    /// Where it touches the ground, in the ground's space. Nil in the air.
    public var touch: SIMD3<Double>?
    /// Nil for a tyre that does not warm up.
    public var warmth: Warmth?
    /// Nil for a brake that does not warm up.
    public var disc: Disc?
  }
  /// How warm a tyre is.
  public struct Warmth: Equatable, Sendable {
    /// °C of its tread, of its walls with the air in them, and of the rubber that leaves the road now.
    public var tread, inside, contact: Double
    /// In bar over the air outside.
    public var pressure: Double
    /// W that crumbs of rubber carry off: what leaves marks and smoke.
    public var burns: Double
    /// J that it was given since it started, and gave away.
    public var made, given: Double
  }
  /// How warm a brake's disc is.
  public struct Disc: Equatable, Sendable {
    /// °C, and the J that it was given since it started and gave away.
    public var celsius, made, given: Double
  }
  public var corners: [Corner]
  /// Along the frame's axes: its speed, how fast it turns, and how fast both change. The speed is that of the frame's own origin.
  public var speed, turning, faster, swinging: SIMD3<Double>
  /// N·m that the hands put on the steering wheel.
  public var hands: Double
  /// The parts of the ground, as far as their controls have moved them.
  public var ground: [Double]
  /// Millimetres of water on it.
  public var water = 0.0
}
