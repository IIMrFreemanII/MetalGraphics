import Foundation
import simd

public enum MachineKind: String, Sendable { case robot, mechanism }
public enum LegModule: String, Codable, Sendable, CaseIterable { case standard, long, heavy }

/// Authored values in SI units. Steering and turn angles are in radians.
/// `steer`, `brake`, `bump`, `spring` and `friction` are those of the Vehicle that older versions had; an app reads them to open its scenes.
public struct MachineSettings: Codable, Equatable, Sendable {
  public var leg = LegModule.standard
  public var stride: Float = 0.29, turn: Float = 0.84, stop: Float = 4.5
  public var compliance: Float = 0.5
  public var steer: Float = 0.26, brake: Float = 3.65, bump: Float = 0.155
  public var spring: Float = 16000, friction: Float = 0.87
  public var driver = 16, follower = 24
  public var crank: Float = 0.245, rod: Float = 0.91
  public init() {}
  public func validate() throws {
    guard (0...0.36).contains(stride), abs(turn) <= .pi, (0...6).contains(stop),
      (0...1).contains(compliance), abs(steer) <= 0.56, (0...6).contains(brake),
      (0...0.25).contains(bump), (8000...32000).contains(spring),
      (0.1...1.4).contains(friction), (10...36).contains(driver), (10...36).contains(follower),
      (0.06...0.4).contains(crank), (0.25...1.6).contains(rod),
      rod > crank + 0.04, crank <= Float(follower) * 0.025 - 0.055
    else { throw ComputeError.invalidBatch }
  }
}
public struct MachineInput: Equatable, Sendable {
  public let kind: MachineKind
  public let settings: MachineSettings
  public let speed, phase, height, impulse: Float
  public let impulseTick: Int
  public init(
    _ kind: MachineKind, settings: MachineSettings = .init(), speed: Float = 1, phase: Float = 0,
    height: Float = 1, impulse: Float = 0, impulseTick: Int = 0
  ) throws {
    try settings.validate()
    guard (0...4).contains(speed), (0...1).contains(phase), (0.4...2).contains(height),
      abs(impulse) <= 20, (0...720).contains(impulseTick)
    else { throw ComputeError.invalidBatch }
    self.kind = kind
    self.settings = settings
    self.speed = speed
    self.phase = phase
    self.height = height
    self.impulse = impulse
    self.impulseTick = impulseTick
  }
}
public struct WalkerDimensions: Sendable {
  public let halfLeg, radius, sole, hip, mass, inertia, torque: Float
  public init(_ input: MachineInput) {
    let m = input.settings.leg
    let h = input.height
    halfLeg = (m == .long ? 0.52 : 0.44) * h
    radius = (m == .heavy ? 0.109 : 0.078) * h
    sole = (m == .heavy ? 0.139 : 0.106) * h
    hip = 1.84 * halfLeg + 0.09 * h
    // Derive the moving payload from the same two capsules and sole
    // used for contacts. The shell density includes internal voids.
    let shapes = Self.shapes(halfLeg, radius, sole)
    var volume: Float = 0
    for shape in shapes {
      switch shape {
      case .capsule(let r, let l): volume += Float.pi * r * r * (2 * l + 4 * r / 3)
      case .box(let b): volume += 8 * b.x * b.y * b.z
      default: break
      }
    }
    mass = 4.7 * h * h * h + 2 * volume * 40
    inertia = mass * (hip * hip + 0.08 * h * h) / 3
    torque = mass * 9.81 * h * (m == .heavy ? 0.21 : 0.146)
  }
  /// Local Y capsules followed by the sole, in thigh, shin, foot order per leg.
  public var proxies: [RigidShape] { Self.shapes(halfLeg, radius, sole) }
  private static func shapes(_ halfLeg: Float, _ radius: Float, _ sole: Float) -> [RigidShape] {
    [
      .capsule(radius: radius, halfLength: halfLeg / 2 - radius),
      .capsule(radius: radius * 0.86, halfLength: halfLeg / 2 - radius * 0.86),
      .box(half: [sole, sole * 0.45, sole * 1.59]),
    ]
  }
}
public struct FootState: Sendable {
  public var center: SIMD3<Float> = .zero
  public var yaw: Float = 0
  public var contact = true
  var start: SIMD3<Float> = .zero, goal: SIMD3<Float> = .zero
  var startYaw: Float = 0, endYaw: Float = 0
  mutating func lift(to p: SIMD3<Float>, yaw: Float) {
    start = center
    goal = p
    startYaw = self.yaw
    endYaw = yaw
    contact = false
  }
  mutating func swing(_ t: Float, clearance: Float) {
    let f = min(1, max(0, t))
    let u = f * f * (3 - 2 * f)
    center = start + (goal - start) * u
    center.y += 16 * clearance * f * f * (1 - f) * (1 - f)
    yaw = startYaw + (endYaw - startYaw) * u
    if f >= 1 {
      center = goal
      yaw = endYaw
      contact = true
    }
  }
}
public enum BalancePhase: String, Sendable {
  case walking, stopped, balance, recoveryStep, recovered, fall
}
private func smooth(_ u: Float) -> Float {
  let t = min(1, max(0, u))
  return t * t * (3 - 2 * t)
}
private let dt: Float = 1 / 120

/// Lateral inverted pendulum about a moving gait reference. The foot planner
/// operates in ground space and changes a planted transform only on lift-off.
public struct WalkerFrame: Sendable {
  public typealias V = SIMD3<Float>
  public let dimensions: WalkerDimensions
  public var root: V = .zero, left = FootState(), right = FootState()
  public var leftKnee: V = .zero, rightKnee: V = .zero
  public var yaw: Float = 0, lean: Float = 0, phase: Float = 0
  public var response: BalancePhase = .walking
  public var capture: Float = 0, support: Float = 0, torque: Float = 0, lateral: Float = 0,
    velocity: Float = 0
  public var landing: V?, stabilized: Int?, error: Float = 0
  public var path: V = .zero
  private var spring: Float = 0, springSpeed: Float = 0
  private var nextLeft = true, flight: Float = 0, elapsed: Float = 0
  private var steady = 0, recoveryLeft = true, fallingSpeed: Float = 0
  private var released = false
  private var catchOffset: Float = 0, transfer: Float = 0
  public var side: V { [cos(yaw), 0, -sin(yaw)] }
  public var forward: V { [sin(yaw), 0, cos(yaw)] }
  public func foot(_ i: Int) -> FootState { i == 0 ? left : right }
  public func hip(_ i: Int) -> V {
    let pivot = V(0, 1, 0)
    return root + (side * cos(lean) - pivot * sin(lean)) * (i == 0 ? 1 : -1) * dimensions.sole
      * 1.32
  }
  public func ankle(_ i: Int) -> V { foot(i).center + V(0, dimensions.sole * 0.42, 0) }
  init(_ input: MachineInput) {
    dimensions = WalkerDimensions(input)
    phase = input.phase
    nextLeft = phase < 0.5
    path = [0, 0, -0.88 * input.height]
    left.center = path + V(dimensions.sole * 1.32, dimensions.sole * 0.45, 0)
    right.center = path + V(-dimensions.sole * 1.32, dimensions.sole * 0.45, 0)
    root = path + V(0, dimensions.hip, 0)
    if input.speed == 0 || input.settings.stride == 0 || input.settings.stop == 0 {
      response = .stopped
    }
    if input.impulseTick == 0 { push(input) }
    solveKnees()
  }
  private mutating func push(_ input: MachineInput) {
    guard input.impulse != 0 else { return }
    velocity += input.impulse / dimensions.mass
    response = .balance
    capture = lateral + velocity * sqrt(dimensions.hip / 9.81)
  }
  mutating func advance(_ input: MachineInput, tick: Int) {
    let d = dimensions
    let s = input.settings
    let h = input.height
    let t = Float(tick) * dt
    let rate = min(1.9, input.speed)
    let walking = t < s.stop && rate > 0 && s.stride > 0
    if response == .walking || response == .stopped || response == .recovered {
      let u = s.stop > 0 ? t / s.stop : 1
      if walking { yaw = s.turn * smooth((u - 0.22) / 0.53) }
      let stride = s.stride * h * smooth(t / 0.28) * smooth((s.stop - t) / 0.65)
      if walking { path += forward * (2 * rate * stride * dt) }
      if walking || !left.contact || !right.contact {
        phase += dt * rate
        if left.contact && right.contact && walking {
          let sign: Float = nextLeft ? 1 : -1
          let lead = min(1.38, max(0, (s.stop - t) * 2 * rate))
          let goal =
            path + forward * (stride * lead) + side * (sign * d.sole * 1.32)
            + V(0, d.sole * 0.45, 0)
          if nextLeft { left.lift(to: goal, yaw: yaw) } else { right.lift(to: goal, yaw: yaw) }
          flight = 0
          nextLeft.toggle()
        }
        flight += dt * 2 * rate
        if !left.contact { left.swing(flight, clearance: 0.13 * h) }
        if !right.contact { right.swing(flight, clearance: 0.13 * h) }
      }
      if !walking && left.contact && right.contact { response = .stopped }
    }
    if tick == input.impulseTick { push(input) }
    if response == .balance || response == .recoveryStep {
      elapsed += dt
      let omega = sqrt(9.81 / d.hip)
      capture = lateral + velocity / omega
      let sign: Float = capture < 0 ? -1 : 1
      let contactWidth = d.sole * (left.contact && right.contact ? 1.30 : 1)
      let reserve = min(contactWidth, d.torque / (d.mass * 9.81))
      let reach = d.halfLeg * 0.96
      if response == .balance && abs(capture) > reserve {
        if abs(capture) > reach {
          response = .fall
        } else {
          response = .recoveryStep
          recoveryLeft = sign > 0
          catchOffset = sign * min(reach, abs(capture) * 1.24)
          let goal = path + side * (catchOffset + sign * d.sole * 0.72) + V(0, d.sole * 0.45, 0)
          landing = goal
          // Land the swinging foot first if the recovery needs the current support foot.
          transfer = (recoveryLeft ? right.contact : left.contact) ? 0 : (1 - flight) * 0.08
        }
      }
      if response == .recoveryStep, let landing, elapsed > transfer {
        if elapsed - dt <= transfer {
          if recoveryLeft {
            left.lift(to: landing, yaw: yaw)
          } else {
            right.lift(to: landing, yaw: yaw)
          }
        }
        let swing = (elapsed - transfer) / 0.245
        if recoveryLeft {
          left.swing(swing, clearance: 0.12 * h)
        } else {
          right.swing(swing, clearance: 0.12 * h)
        }
      }
      // Finish the other foot's swing before shifting support.
      if !left.contact && (response != .recoveryStep || !recoveryLeft) {
        left.swing(min(1, flight + elapsed * (transfer > 0 ? 12.5 : 5)), clearance: 0.13 * h)
      }
      if !right.contact && (response != .recoveryStep || recoveryLeft) {
        right.swing(min(1, flight + elapsed * (transfer > 0 ? 12.5 : 5)), clearance: 0.13 * h)
      }
      let planted = response == .recoveryStep && left.contact && right.contact
      let goal = planted ? catchOffset : 0
      let desired = goal + (lateral - goal) * 3.0 + velocity * 0.91
      let lo = planted ? min(-reserve, goal - d.sole * 1.58) : -reserve
      let hi = planted ? max(reserve, goal + d.sole * 1.58) : reserve
      support = min(hi, max(lo, desired))
      torque = max(-d.torque, min(d.torque, (support - goal) * 9.81 * d.mass))
      velocity += (lateral - support) * omega * omega * dt
      lateral += velocity * dt
      if abs(capture) > reach + d.sole || elapsed > 2.5 { response = .fall }
      if abs(lateral - goal) < 0.029 * h && abs(velocity) < 0.08 * h && left.contact
        && right.contact
      {
        steady += 1
      } else {
        steady = 0
      }
      if steady >= 30 && elapsed >= 0.9 && response != .fall {
        stabilized = tick
        path += side * lateral
        lateral = 0
        velocity = 0
        support = 0
        torque = 0
        capture = 0
        if response == .recoveryStep { nextLeft = !recoveryLeft }
        flight = 0
        response = .recovered
      }
    }
    let sway = response == .walking || response == .recovered ? sin(phase * 2 * Float.pi) : 0
    let load = 0.018 * h * abs(sway) + min(0.08 * h, abs(torque) * 0.003)
    let k: Float = 285 - 180 * s.compliance
    springSpeed += ((load - spring) * k - 1.65 * sqrt(k) * springSpeed) * dt
    spring += springSpeed * dt
    let center = path + side * (lateral - 0.034 * h * sway)
    if response == .fall {
      let sign: Float = input.impulse < 0 ? -1 : 1
      // A toppling base unloads the soles. Release both anchors and
      // settle the legs on the ground beside the chassis.
      if !released {
        released = true
        let base = center + side * (sign * 0.245 * h) + V(0, d.sole * 0.45, 0)
        left.lift(to: base + forward * 0.17 * h, yaw: yaw)
        right.lift(to: base - forward * 0.17 * h, yaw: yaw)
      }
      fallingSpeed +=
        (abs(velocity) * 0.68 + sin(abs(lean)) * d.mass * 9.81 * d.hip / d.inertia) * dt
      lean = sign * min(.pi / 2, abs(lean) + (abs(velocity) / d.hip + fallingSpeed) * dt)
      let f = min(1, abs(lean) * 2 / .pi)
      left.swing(f, clearance: 0.11 * h)
      right.swing(f, clearance: 0.11 * h)
      root = center + side * (sin(lean) * d.hip * 0.82) + V(0, max(0.414 * h, d.hip * cos(lean)), 0)
      // A foot released at maximum stride may already be at full
      // extension. Pull it along as the hip tips, preserving ground clearance.
      for i in 0..<2 {
        let delta = hip(i) - ankle(i)
        let reach = 2 * d.halfLeg
        let excess = length(delta) - reach
        if excess > 0 {
          let offset = normalize(delta) * excess
          if i == 0 { left.center += offset } else { right.center += offset }
        }
      }
      if f >= 1 {
        velocity = 0
        fallingSpeed = 0
        torque = 0
        support = 0
      }
    } else {
      lean = min(0.31, max(-0.31, velocity * 0.23 + 0.16 * torque / d.torque))
      root = center + V(0, d.hip - spring, 0)
      // Bend the knees further if a long step would overextend a link.
      for i in 0..<2 {
        let delta = hip(i) - ankle(i)
        let high = sqrt(
          max(0, 3.98 * d.halfLeg * d.halfLeg - delta.x * delta.x - delta.z * delta.z))
        root.y -= max(0, delta.y - high)
      }
    }
  }
  mutating func solveKnees() {
    error = 0
    for i in 0..<2 {
      let a = hip(i)
      let b = ankle(i)
      let dir = b - a
      var front = forward - dir * (dot(forward, dir) / max(1e-7, dot(dir, dir)))
      if length_squared(front) < 1e-8 { front = side }
      let r = dimensions.halfLeg
      let knee = (a + b) * 0.5 + normalize(front) * sqrt(max(0, r * r - 0.25 * dot(dir, dir)))
      if i == 0 { leftKnee = knee } else { rightKnee = knee }
      error = max(error, length(dir) - 2 * r)
    }
  }
}
