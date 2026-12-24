import Foundation
import simd

// A vehicle's parts of a `Machine`. All places are in the space of the chassis joint, as drawn, in metres. Forces are in
// N and angles in degrees. docs/Machines.md.

/// A vehicle's frame: the joint everything else is mounted on, free to drive over the ground. Level ground is where the
/// object's own floor is, y = 0.
public struct Chassis: Codable, Equatable, Sendable {
  public let joint: String
  /// Drag coefficient times frontal area, m².
  public let drag: Float
  /// How the air pushes from the side and from below. Without, it only holds back, at the centre of mass.
  public let air: AirPush?
  /// Water on all the ground it drives on.
  public let water: RoadWater?
  /// Which parts show how warm they are.
  public let heat: HeatColours?
  /// Metres a second it has when the machine already runs, along the frame's own axes.
  public let speed: SIMD3<Float>
  public let feelers: [Feeler]
  public init(
    _ joint: String, drag: Float = 0, air: AirPush? = nil, water: RoadWater? = nil, heat: HeatColours? = nil, speed: SIMD3<Float> = .zero, feelers: [Feeler] = []
  ) {
    self.joint = joint
    self.drag = drag
    self.air = air
    self.water = water
    self.heat = heat
    self.speed = speed
    self.feelers = feelers
  }
}
/// Shows how warm a vehicle's tyres and discs are. While its control is on, they go from blue over green to red. From 500 °C on
/// a disc also glows, whether it is on or not.
public struct HeatColours: Codable, Equatable, Sendable {
  public let control: String?
  /// Material names. Of all parts on a wheel's joint, those with them are coloured.
  public let tyre, disc: String
  /// °C for blue and for red.
  public let tyres, discs: ClosedRange<Float>
  public init(_ control: String? = nil, tyre: String, disc: String, tyres: ClosedRange<Float> = 20...120, discs: ClosedRange<Float> = 20...600) {
    self.control = control
    self.tyre = tyre
    self.disc = disc
    self.tyres = tyres
    self.discs = discs
  }
}
/// How the air pushes a vehicle, by the numbers of `MachineAir`: `side` is drag coefficient times area seen from the side, `front` and
/// `rear` lift coefficient times area over each axle, all in m². Below zero they press it down.
public struct AirPush: Codable, Equatable, Sendable {
  public let place: SIMD3<Float>
  public let side, front, rear: Float
  public init(at place: SIMD3<Float>, side: Float, front: Float = 0, rear: Float = 0) {
    self.place = place
    self.side = side
    self.front = front
    self.rear = rear
  }
}
/// A control that floods the ground with so many millimetres of water. `width` is how much of a tyre's width pushes it away, in metres.
public struct RoadWater: Codable, Equatable, Sendable {
  public let control: String
  public let width: Float
  public init(_ control: String, width: Float = 0.165) {
    self.control = control
    self.width = width
  }
}
/// A corner of the frame that rubs on the ground when it gets there. `inner` is a place inside the frame straight behind it.
public struct Feeler: Codable, Equatable, Sendable {
  public let inner, outer: SIMD3<Float>
  public init(from inner: SIMD3<Float>, to outer: SIMD3<Float>) {
    self.inner = inner
    self.outer = outer
  }
}
/// A wheel on an upright between two arms and a rod.
public struct Wishbones: Codable, Equatable, Sendable {
  /// Joints: the wheel on its upright, and the upright and the hinges of the two arms on the chassis.
  public let wheel, upright, lower, upper: String
  /// Where the arms and the rod hold the upright, and where the rod begins.
  public let lowerBall, upperBall, rodInner, rodOuter: SIMD3<Float>
  /// The rod begins on the rack.
  public let steers: Bool
  public let coilover: Coilover
  public let tyre: Tyre
  public let brakes: [WheelBrake]
  /// What the brakes rub on. Without, they hold the same after any number of stops.
  public let disc: BrakeDisc?
  public init(
    wheel: String, upright: String, lower: String, upper: String, lowerBall: SIMD3<Float>, upperBall: SIMD3<Float>, rodInner: SIMD3<Float>,
    rodOuter: SIMD3<Float>, steers: Bool = false, coilover: Coilover, tyre: Tyre, brakes: [WheelBrake] = [], disc: BrakeDisc? = nil
  ) {
    self.wheel = wheel
    self.upright = upright
    self.lower = lower
    self.upper = upper
    self.lowerBall = lowerBall
    self.upperBall = upperBall
    self.rodInner = rodInner
    self.rodOuter = rodOuter
    self.steers = steers
    self.coilover = coilover
    self.tyre = tyre
    self.brakes = brakes
    self.disc = disc
  }
}
/// A spring around a damper, from the frame to the lower arm.
public struct Coilover: Codable, Equatable, Sendable {
  public let top, bottom: SIMD3<Float>
  /// N/m, and N·s/m for pressing in and for letting out.
  public let rate, bump, rebound: Float
  /// Its length without a load. Nil is the one at which the vehicle stands as it is drawn, lower by what its tyres give.
  public let free: Float?
  /// How far it can go in and out before it meets its rubber stops, and how hard those are.
  public let inward, outward, stop: Float
  public init(
    top: SIMD3<Float>, bottom: SIMD3<Float>, rate: Float, bump: Float, rebound: Float, free: Float? = nil, inward: Float = 0.06,
    outward: Float = 0.06, stop: Float = 4e5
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
/// A tyre, by the numbers of `MachineTyre`.
public struct Tyre: Codable, Equatable, Sendable {
  public let radius, crown, stiffness, damping, along, across, grip, sliding, fade, load, less, settleAlong, settleAcross, trail, rolling, pressure, lean: Float
  public let heat: TyreHeat?
  public init(
    radius: Float, crown: Float = 0.06, stiffness: Float = 190_000, damping: Float = 400, along: Float = 20, across: Float = 16, grip: Float = 1.05,
    sliding: Float = 0.8, fade: Float = 6, load: Float = 1600, less: Float = 0.1, settleAlong: Float = 0.12, settleAcross: Float = 0.35,
    trail: Float = 1, rolling: Float = 0.012, pressure: Float = 2, lean: Float = 0, heat: TyreHeat? = nil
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
/// How a tyre warms up, by the numbers of `MachineTyreHeat`.
public struct TyreHeat: Codable, Equatable, Sendable {
  public let start, around, tread, inside, width, through, road, keeps, best, range, crumbles, filled: Float
  /// A control that has it start as cold as the air while it is on.
  public let cold: String?
  public init(
    start: Float = 50, around: Float = 20, tread: Float = 490, inside: Float = 11_500, width: Float = 0.165, through: Float = 195, road: Float = 900, keeps: Float = 0.5,
    best: Float = 80, range: Float = 137.5, crumbles: Float = 200, filled: Float = 50, cold: String? = nil
  ) {
    self.start = start
    self.around = around
    self.tread = tread
    self.inside = inside
    self.width = width
    self.through = through
    self.road = road
    self.keeps = keeps
    self.best = best
    self.range = range
    self.crumbles = crumbles
    self.filled = filled
    self.cold = cold
  }
}
/// Dry friction between a wheel and its upright: N·m for each unit of its control.
public struct WheelBrake: Codable, Equatable, Sendable {
  public let torque: Float
  public let control: String
  public init(_ torque: Float, control: String) {
    self.torque = torque
    self.control = control
  }
}
/// A brake's disc, which stops warm and air cools, by the numbers of `MachineDisc`. Its pads hold best when it is hot, and fade when
/// it is too hot.
public struct BrakeDisc: Codable, Equatable, Sendable {
  public let mass, area, across, start, around, keeps, glows, best, gains, fades, fall: Float
  public init(
    mass: Float, area: Float, across: Float, start: Float = 20, around: Float = 20, keeps: Float = 0.95, glows: Float = 0.55, best: Float = 400, gains: Float = 0.1,
    fades: Float = 1.0 / 3, fall: Float = 300
  ) {
    self.mass = mass
    self.area = area
    self.across = across
    self.start = start
    self.around = around
    self.keeps = keeps
    self.glows = glows
    self.best = best
    self.gains = gains
    self.fades = fades
    self.fall = fall
  }
}
/// A bar that twists when one of two wheels rises more than the other: N/m at each wheel for the difference.
public struct AntiRollBar: Codable, Equatable, Sendable {
  /// Wheel joints.
  public let first, second: String
  public let rate: Float
  public init(_ first: String, _ second: String, rate: Float) {
    self.first = first
    self.second = second
    self.rate = rate
  }
}
/// A steering rack, a slide on the chassis. A control of 1 takes it `travel` metres; `reach` is metres for each radian of the
/// steering wheel, which weighs `wheel` kg·m² and is held with `stiffness` N·m/rad and `damping` N·m·s/rad.
public struct SteeringRack: Codable, Equatable, Sendable {
  public let joint, control: String
  public let travel, reach, wheel, stiffness, damping: Float
  public init(_ joint: String, control: String, travel: Float, reach: Float, wheel: Float = 0.04, stiffness: Float = 60, damping: Float = 2) {
    self.joint = joint
    self.control = control
    self.travel = travel
    self.reach = reach
    self.wheel = wheel
    self.stiffness = stiffness
    self.damping = damping
  }
}
/// Something hard to drive on: the parts of a joint that hangs from no other joint of the vehicle. A control turns or slides
/// that joint.
public struct Ground: Codable, Equatable, Sendable {
  public let joint: String
  public let control: String?
  /// Degrees or metres for each unit of the control, and how many units it moves in a second at most.
  public let gain, quick: Float
  /// As a part of what a tyre has.
  public let grip: Float
  public init(_ joint: String, control: String? = nil, gain: Float = 0, quick: Float = 0.2, grip: Float = 1) {
    self.joint = joint
    self.control = control
    self.gain = gain
    self.quick = quick
    self.grip = grip
  }
}
/// `joint` turns as fast as the mean of `left` and `right`, which share its torque. Between those two it takes `holds` N·m,
/// for each unit of the control, before one turns faster than the other.
public struct Differential: Codable, Equatable, Sendable {
  public let joint, left, right: String
  public let holds: Float
  public let control: String?
  public let stiffness: Float
  public init(_ joint: String, left: String, right: String, holds: Float = 0, control: String? = nil, stiffness: Float = 2e5) {
    self.joint = joint
    self.left = left
    self.right = right
    self.holds = holds
    self.control = control
    self.stiffness = stiffness
  }
}
