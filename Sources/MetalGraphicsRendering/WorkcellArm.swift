import Foundation
import MetalGraphicsPhysics
import simd

/// Driven two-link manipulator in workcell space. The level tool is kept
/// vertical by a wrist compensator. All 721 ticks reuse one pair of Metal
/// servo trajectories. Scrubbing never changes the motor state.
public final class WorkcellArm {
  typealias P = SIMD2<Float>
  typealias V = SIMD3<Float>
  static let shoulder = P(-1.52, 0.56)
  static let upper: Float = 1.10
  static let fore: Float = 1.045
  static let offset: Float = 0.325
  struct Frame {
    let shoulder, elbow, wrist: V
    let upperAngle, foreAngle: Float

    init(_ q: P) {
      let p = WorkcellArm.shoulder
      upperAngle = q.x
      foreAngle = q.x + q.y
      shoulder = V(p.x, p.y, 0)
      elbow = shoulder + WorkcellArm.upper * V(cos(q.x), sin(q.x), 0)
      wrist = elbow + WorkcellArm.fore * V(cos(foreAngle), sin(foreAngle), 0)
    }
    var grip: V { wrist - V(0, WorkcellArm.offset, 0) }
  }
  private let frames: [Frame]
  let shells: [WorkcellArmShell]

  static func ramp(_ tick: Int, _ first: Int, _ last: Int) -> Float {
    let u = min(1, max(0, Float(tick - first) / Float(last - first)))
    return u * u * u * (10 + u * (-15 + 6 * u))
  }

  // Quintic moves keep velocity and acceleration continuous around both
  // contact windows. Solve the high-elbow branch of the workspace.
  private static func target(_ tick: Int) -> P {
    let down = ramp(tick, 2, 96)
    let lift = ramp(tick, 120, 220)
    let present = ramp(tick, 146, 279)
    let retreat = ramp(tick, 396, 561)
    let x: Float = -0.90 + 0.12 * down + 0.96 * present - 1.08 * retreat
    var y: Float = 1.21 - 0.42 * down + 0.49 * lift - 0.15 * ramp(tick, 220, 286)
    y += 0.25 * ramp(tick, 368, 449) - 0.17 * ramp(tick, 485, 563)
    let d = P(x, y + offset) - shoulder
    let c = (length_squared(d) - upper * upper - fore * fore) / (2 * upper * fore)
    let elbow = -acos(min(1, max(-1, c)))
    let angle = atan2(d.y, d.x) - atan2(fore * sin(elbow), upper + fore * cos(elbow))
    return P(angle, elbow)
  }

  /// Reaction is force in N applied to the gripper, indexed in simulation ticks.
  /// Project the previous solve's contact force with the planar Jacobian
  /// transpose. Each gear train reflects its torque to the unit-inertia hinge.
  public init(reaction: [SIMD3<Float>] = []) throws {
    guard
      reaction.isEmpty
        || (reaction.count == 721 && reaction.allSatisfy({ length_squared($0) < 1e12 }))
    else {
      throw ComputeError.invalidBatch
    }
    shells = try WorkcellArmShell.shared.get()
    let home = Self.target(0)
    let initial: [SIMD4<Float>] = [[home.x, 0, 0.1, 2.7], [home.y, 0, -2.75, -0.1]]
    var goals = [Float]()
    goals.reserveCapacity(1442)
    var previous = home
    var rate = P.zero
    let dt = HingeSolver.dt
    for tick in 0...720 {
      let q = Self.target(tick)
      let speed = (q - previous) / dt
      // Feed forward the desired acceleration and damping in the same
      // semi-implicit step as HingeSolver. Contact torque remains uncompensated.
      var torque = (speed - rate) / dt + rate * 34
      if !reaction.isEmpty && tick > 0 {
        let pose = Frame(previous)
        let force = reaction[tick - 1]
        let a = cross(pose.grip - pose.shoulder, force).z
        let b = cross(pose.grip - pose.elbow, force).z
        torque += P(a / 18, b / 12)
      }
      let control = previous + torque / 360
      goals.append(control.x)
      goals.append(control.y)
      previous = q
      rate = speed
    }
    let solved = try HingeSolver.trajectories(initial: initial, loads: [0, 0], targets: goals)
    frames = (0...720).map { t in Frame(P(solved[2 * t].x, solved[2 * t + 1].x)) }
  }

  public func center(_ tick: Int) -> SIMD3<Float> {
    frames[max(0, min(720, tick))].grip
  }

  public static let padRadius: Float = 0.010
  static let compression: Float = 0.003
  // The same four pads fit every face down to 90 × 90 mm. Keep their
  // spacing fixed so the jaw castings can be shared across payloads.
  static let padPattern: [P] = [
    [-0.030, -0.029], [0.030, -0.029], [-0.030, 0.029], [0.030, 0.029],
  ]

  /// Distance in metres from the tool centre to the inner face of either
  /// unloaded pad. A closed tool compresses the pads against the payload.
  public static func jawGap(at tick: Int, halfWidth: Float) -> Float {
    let t = max(0, min(720, tick))
    let closed = ramp(t, 86, 110) * (1 - ramp(t, 359, 375))
    let clearance: Float = 0.030
    return halfWidth + clearance - (clearance + compression) * closed
  }

  /// Contact sphere centres relative to center(tick), in workcell metres.
  /// The four back pads (−Z) precede their matching front pads (+Z).
  public static func pads(at tick: Int, halfSize: SIMD3<Float>) -> [SIMD3<Float>] {
    let z = jawGap(at: tick, halfWidth: halfSize.z) + padRadius
    var result = [V]()
    result.reserveCapacity(2 * padPattern.count)
    for p in padPattern { result.append(V(p, -z)) }
    for p in padPattern { result.append(V(p, z)) }
    return result
  }

  /// The jaw motors follow the commanded stroke even if the payload slips.
  public func parts(
    _ root: SceneObject, at tick: Int, gripping _: Bool, halfWidth: Float = 0.09
  ) -> [SceneObject] {
    let t = max(0, min(720, tick))
    let f = frames[t]
    let shoulder = simd_quatf(angle: f.upperAngle, axis: [0, 0, 1])
    let elbow = simd_quatf(angle: f.foreAngle, axis: [0, 0, 1])
    // Each pad projects inward by the preload distance from the jaw origin.
    let gap = Self.jawGap(at: t, halfWidth: halfWidth) + Self.compression
    var pose = RigPose(root: root)
    for shell in shells {
      let origin: V
      let rotation: simd_quatf
      switch shell.mount {
      case .base:
        origin = f.shoulder
        rotation = identityQ
      case .upper:
        origin = f.shoulder
        rotation = shoulder
      case .fore:
        origin = f.elbow
        rotation = elbow
      case .tool:
        origin = f.grip
        rotation = identityQ
      case .jaw(let side):
        origin = f.grip + V(0, 0, side * gap)
        rotation = identityQ
      }
      pose.add(
        RigPart(shell.name, origin, .one, shell.paint.color, mesh: shell.mesh),
        orientation: rotation, metal: shell.paint.metal, roughness: shell.paint.roughness)
    }
    return pose.parts
  }
}
