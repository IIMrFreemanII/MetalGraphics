import Foundation
import MetalGraphicsPhysics
import simd

/// Pose of the receiver in the workstation frame. The target is the payload
/// centre reconstructed from the solved left palm and its support offset.
public struct ReceiverSample: Equatable, Sendable {
  public let hand, target, root: SIMD3<Float>
  public let activation: Float
  public let response: String
}

/// The same generated skeleton, pose and skin binding drive both passes.
/// Sample first without load for the socket path, then build a new track from
/// the measured rigid-body reaction forces. Each track owns its pose history.
public final class ReceiverTrack {
  private let model: ModelAnimator
  private let drive: ReceiverDrive
  private let body: ActiveBody
  private let controls = BodyControls()
  public init(
    handoff: SIMD3<Float>, impulse: Float, impulseTick: Int = 500,
    reactions: [SIMD3<Float>] = []
  ) throws {
    guard handoff.isFiniteVector, simd_abs(handoff).max() < 10000,
      abs(impulse) <= 20, (0...720).contains(impulseTick),
      reactions.isEmpty || reactions.count == 721,
      reactions.allSatisfy({ $0.isFiniteVector && simd_abs($0).max() <= 1e6 })
    else { throw StudioError.invalid("Invalid handoff or receiver force history.") }
    let binding = try CrowdTrack.binding.get()
    drive = try ReceiverDrive(handoff, binding.rig, reactions)
    var dynamics = binding.generator.dynamics ?? BodyDynamics()
    dynamics.impulse = impulse
    dynamics.tick = impulseTick
    body = try ActiveBody(binding.rig, dynamics, receiver: drive)
    model = try ModelAnimator(walker: binding, receiver: body)
  }

  /// Sample the mechanical pose only. Computing actuator targets must not
  /// expand render parts or start the secondary hair simulation.
  public func sample(_ tick: Int) -> ReceiverSample {
    let pose = body.sample(tick, controls, [])
    let p = drive.world(pose.sockets["leftHand"]!)
    let activation = (pose.activations[0].max() + pose.activations[1].max()) * 0.5
    return ReceiverSample(
      hand: p, target: p + ReceiverDrive.support, root: drive.world(pose.root),
      activation: activation, response: pose.response)
  }

  /// One collision chain without expanding render parts or secondary motion.
  /// Digits 0...4 are index, middle, ring, little and thumb, respectively.
  public func finger(at tick: Int, digit: Int, curl: SIMD3<Float>, rightHand: Bool = false)
    -> FingerChain?
  {
    guard (0..<5).contains(digit), model.fingerRigs.count == 10 else { return nil }
    let hand = body.sample(tick, controls, []).palette[rightHand ? 6 : 3]
    return model.fingerRigs[(rightHand ? 5 : 0) + digit].chain(hand, curl, world: drive.world)
  }

  /// Contact capsule endpoints in workstation coordinates, all five digits.
  /// Each vector specifies base, middle and tip flexion in radians.
  public func fingers(at tick: Int, curl: [SIMD3<Float>], rightHand: Bool = false) -> [FingerChain]
  {
    guard model.fingerRigs.count == 10 else { return [] }
    let hand = body.sample(tick, controls, []).palette[rightHand ? 6 : 3]
    return (0..<5).map { digit in
      let angles = curl.indices.contains(digit) ? curl[digit] : .zero
      return model.fingerRigs[(rightHand ? 5 : 0) + digit].chain(hand, angles, world: drive.world)
    }
  }

  public func prepare() throws { try model.prepare() }

  public func parts(
    _ root: SceneObject, at tick: Int, curl: [SIMD3<Float>]? = nil, rightCurl: [SIMD3<Float>]? = nil
  ) throws -> [SceneObject] {
    let t = min(720, max(0, tick))
    var pose = RigPose(root: root)
    let (_, mesh) = try CrowdTrack.character.get()
    pose.add(
      RigPart("Receiver", drive.origin, .one, .one, mesh: mesh),
      orientation: ReceiverDrive.orientation)
    var skin = pose.parts[0]
    try model.apply(&skin, at: t, leftCurl: curl, rightCurl: rightCurl)
    return [skin] + model.parts(skin, at: t)
  }
}

/// All inverse kinematics below use the receiver's unrotated object space.
/// The root transformation is applied exactly once to both sockets and skin.
struct ReceiverDrive {
  static let orientation = simd_quatf(angle: -Float.pi / 2, axis: [0, 1, 0])
  // Offset from the support pad on the palm to a 180 mm cube's centre.
  static let support = V3(-0.023, 0.12, 0)
  static let approachDuration: Float = 2.05
  let origin: V3
  let wrist: V3
  let palm: simd_quatf
  let reactions: [V3]
  let shoulderX: Float

  init(_ handoff: V3, _ rig: BodyRig, _ measured: [V3]) throws {
    var settings = MachineSettings()
    settings.stride = min(0.34, rig.stride)
    settings.stop = Self.approachDuration
    settings.turn = 0
    let path = MachineTrack(
      try MachineInput(
        .robot, settings: settings, speed: rig.pace, phase: rig.phase, height: rig.legs))
    guard case .walker(let end) = path.sample(330) else { throw ComputeError.invalidBatch }
    let shoulder = rig.anchor(.leftArm)
    shoulderX = shoulder.x
    let stop = end.path.z - 0.32 * rig.legs
    origin = [handoff.x + 0.46 + stop, 0, handoff.z - shoulder.x]
    // Rotate the generated hand to place the palm up and the fingers forward.
    let axis = rig.rest(.leftArm)
    let basis = simd_float3x3(axis, V3(-axis.y, axis.x, 0), V3(0, 0, 1))
    let pad = simd_float3x3(V3(0, 0, 1), V3(0, -1, 0), V3(1, 0, 0))
    palm = simd_quatf(pad * basis.transpose)
    wrist = Self.orientation.inverse.act(handoff - Self.support - origin) - V3(0, 0, 0.081)
    // Low pass high-frequency contact impulses before applying muscle
    // recruitment and postural feedback. The force acts on the receiver.
    var average = V3.zero
    var result = [V3]()
    result.reserveCapacity(measured.count)
    for v in measured {
      let local = Self.orientation.inverse.act(v)
      average += (local - average) * 0.14
      result.append(average * min(1, 100 / max(1, length(average))))
    }
    reactions = result
  }

  /// MachineTrack computes a balance command from the instantaneous ankle
  /// torque. A carried load follows the inertia of the pelvis and torso.
  /// Two cascaded 60 ms stages at 120 Hz give a critically damped response.
  struct Posture {
    private static let gain: Float = 1 - exp(-1 / (120 * 0.060))
    private var first = SIMD4<Float>.zero
    private var second = SIMD4<Float>.zero

    mutating func update(_ walker: WalkerFrame, responding: Bool) -> (root: V3, lean: Float) {
      let command = SIMD4(walker.root, walker.lean)
      if responding {
        first += (command - first) * Self.gain
        second += (first - second) * Self.gain
      } else {
        first = command
        second = command
      }
      return (V3(second.x, second.y, second.z), second.w)
    }
  }

  /// Rotate the arm against the balance lean while the shoulder compensates.
  /// Beyond the normal stance range, yield smoothly to the falling torso.
  func supportTilt(_ tilt: simd_quatf, lean: Float) -> simd_quatf {
    let compensation = 0.88 * (1 - smoothStep((abs(lean) - 0.31) / 0.65))
    return simd_quatf(angle: lean * compensation, axis: V3(0, 0, 1)) * tilt
  }

  func world(_ local: V3) -> V3 { origin + Self.orientation.act(local) }
  func force(_ t: Int) -> V3 { reactions.isEmpty ? .zero : reactions[t] }

  func reach(_ t: Int) -> Float { smoothStep(Float(t - 278) / 62) }
  func goal(_ t: Int, root: V3, lean: simd_quatf, load: V3) -> V3 {
    let lift = smoothStep(Float(t - 380) / 86)
    let hold = root + lean.act(V3(shoulderX - 0.083, 0.265, 0.29))
    return wrist + (hold - wrist) * lift + load * 0.0008
  }
}
