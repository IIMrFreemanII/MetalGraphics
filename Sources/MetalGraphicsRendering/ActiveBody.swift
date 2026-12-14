import Foundation
import MetalGraphicsPhysics
import simd

/// Each limb owns antagonists at the proximal and middle joints. Legs
/// also own an ankle pair. A contact projects the foot to the support
/// constraint. A free joint follows the integrated angles.
final class ActiveBody {
  typealias V = SIMD3<Float>
  var route: CrowdRoute?
  let rig: BodyRig, settings: BodyDynamics, walk: MachineTrack
  private var pairs = [TendonPair](), states = [MuscleSample](), goals = [Float]()
  private var frames = [BodySample]()
  private var prior: BodyControls?, preview = [ReachKey]()
  private(set) var prepared = false
  private let receiver: ReceiverDrive?
  private var posture = ReceiverDrive.Posture()
  init(_ rig: BodyRig, _ c: BodyDynamics, receiver: ReceiverDrive? = nil) throws {
    self.receiver = receiver
    self.rig = rig
    settings = c
    var config = MachineSettings()
    config.stride = min(0.34, rig.stride)
    config.turn = 0
    config.stop = receiver == nil ? 5.2 : ReceiverDrive.approachDuration
    walk = MachineTrack(
      try MachineInput(
        .robot, settings: config, speed: c.travel ? rig.pace : 0, phase: rig.phase,
        height: rig.legs, impulse: c.impulse, impulseTick: c.tick))
    for limb in BodyLimb.allCases {
      let d = rig.lengths(limb)
      for i in 0..<(limb.arm ? 2 : 3) {
        let a = i == 0 ? d.x * 0.9 : d.x
        let b = i == 0 ? d.x : i == 1 ? d.y : 0.18
        let load: Float = i == 0 ? (limb.arm ? 0.68 : 1.75) : 0.1
        let pair = try TendonPair(
          upper: a, lower: b, handLoad: load, radius: min(c.routing, b * 0.35),
          force: c.force * (limb.arm ? 1 : 2.1), passive: c.passive, limit: i == 1 ? limb.limit : 3)
        pairs.append(pair)
      }
    }
  }
  func prepare(_ c: BodyControls) throws {
    _ = sample(720, c, [])
    guard !prepared else { return }
    // One lane per joint and sample. Send only scalar tendon state,
    // retaining the rest vertex mapping and the existing skin matrices.
    var input = [SIMD4<Float>]()
    input.reserveCapacity(frames.count * pairs.count)
    for f in frames {
      for i in pairs.indices {
        let a = f.activations[i]
        input.append([a.x, a.y, f.angles[i], pairs[i].radius / pairs[i].rest])
      }
    }
    let output = try BatchCompute.shared.run(
      source: Self.inflation, vectors: [input], scalars: Array(repeating: 0, count: input.count),
      controls: [Float(input.count), 0, 0, 0], count: input.count
    ).values
    guard output.allSatisfy({ $0.x.isFinite }) else { throw ComputeError.invalidBatch }
    for t in frames.indices {
      for i in pairs.indices { frames[t].bulges[i] = output[t * pairs.count + i].x }
      // Three palette entries per limb. Upper skin follows the
      // middle joint. The proximal pair also affects the distal belly.
      for (limb, index) in [0, 2, 4, 7].enumerated() {
        let a = frames[t].bulges[index + 1]
        let b = frames[t].bulges[index]
        frames[t].palette[1 + 3 * limb].t.w = min(0.024, 0.103 * a)
        frames[t].palette[2 + 3 * limb].t.w = min(0.013, 0.063 * b)
      }
    }
    prepared = true
  }
  private static let inflation = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void evaluate(device const float4 *input [[buffer(0)]],device const float *unused [[buffer(1)]],
      constant float4 &c [[buffer(2)]],device float4 *out [[buffer(3)]],uint id [[thread_position_in_grid]]){
      if(id>=uint(c.x))return;
      float4 a=input[id];
      float2 ratio=1+float2(-1,1)*a.w*(a.z-1.05f);
      float2 axial=max(0.48f,ratio*(1-a.xy*0.24f));
      out[id]=float4(max(0.f,rsqrt(min(axial.x,axial.y))-1),0,0,0);
    }
    """
  func sample(_ t: Int, _ c: BodyControls, _ live: [ReachKey]) -> BodySample {
    if prior != c || preview != live {
      prior = c
      preview = live
      prepared = false
      frames.removeAll(keepingCapacity: true)
      states.removeAll(keepingCapacity: true)
      goals.removeAll(keepingCapacity: true)
    }
    let tick = min(720, max(0, t))
    while frames.count <= tick {
      guard case .walker(let w) = walk.sample(frames.count) else { preconditionFailure() }
      frames.append(step(frames.count, w, c, live))
    }
    var sample = frames[tick]
    sample.prepared = prepared
    return sample
  }
  private func drive(
    _ id: Int, _ goal: Float, _ fixed: Bool, _ f: inout BodySample, moment: Float = 0,
    capture: Float = 1
  ) -> Float {
    let pair = pairs[id]
    if states.count == id {
      states.append(MuscleSample(angle: goal))
      goals.append(goal)
    }
    let v = min(8, max(-8, (goal - goals[id]) * 120))
    var excitation = pair.recruit(
      states[id], goal: goal, velocity: v, reserve: route == nil ? 0.09 : 0.03 + 0.13 * f.blend)
    if moment != 0 {
      // Oppose the payload's joint moment with the appropriate antagonist.
      let u = moment / max(0.001, pair.maximum * pair.radius)
      excitation += SIMD2(max(0, -u), max(0, u))
    }
    var s = pair.step(states[id], excitation: excitation, impulse: moment / 120)
    if fixed && capture < 1 {
      s.angle += (goal - s.angle) * capture
      s.speed += (v - s.speed) * capture
    } else if fixed || (route != nil && f.blend == 0) {
      s.angle = goal
      s.speed = v
    }
    goals[id] = goal
    states[id] = s
    f.angles.append(s.angle)
    f.activations.append(s.activation)
    f.torques.append(pair.torque(s))
    f.bulges.append(pair.bulge(s))
    return s.angle
  }
  private func step(_ t: Int, _ walker: WalkerFrame, _ controls: BodyControls, _ live: [ReachKey])
    -> BodySample
  {
    var f = BodySample()
    let time = Float(t) / 120
    let driveFrame = route?.frame(t)
    var hips = walker.root
    var balance = walker.lean
    if receiver != nil {
      (hips, balance) = posture.update(
        walker, responding: t > 0 && t >= settings.tick && settings.impulse != 0)
    }
    var lean = driveFrame?.lean ?? SIMD2<Float>(balance, 0)
    let load = receiver?.force(t) ?? .zero
    let reach = receiver?.reach(t) ?? 0
    if receiver != nil {
      let support = max(0, -load.y)
      // Counterbalance the force at the extended hand across both feet.
      lean.x -= min(0.12, support * 0.0012) + load.x * 0.0008
      lean.y -= min(0.17, support * 0.002) + load.z * 0.0008
    }
    let tilt =
      simd_quatf(angle: -lean.x, axis: V(0, 0, 1)) * simd_quatf(angle: lean.y, axis: V(1, 0, 0))
    let supportTilt = receiver?.supportTilt(tilt, lean: balance) ?? tilt
    f.blend = driveFrame?.gain ?? 0
    let base = V(0, rig.hip, 0)
    let shift = V(0, 0, settings.travel ? -0.32 * rig.legs : 0.88 * rig.legs)
    var root = hips + shift
    root.y += rig.hip - walker.dimensions.hip - 0.046 * rig.legs
    if let driveFrame { root = driveFrame.hip }
    if receiver != nil { root.y -= max(0, -load.y) * 0.0005 }
    var feet = [V]()
    for i in 0...1 {
      let foot = walker.foot(i)
      let ground = foot.center + shift - V(0, walker.dimensions.sole * 0.45, 0)
      feet.append(driveFrame?.ankles[i] ?? (ground + V(0, 0.112, 0)))
      f.contacts.append(driveFrame?.support[i] ?? foot.contact)
      f.clearance.append(ground.y)
      let d = root + tilt.act(V((i == 0 ? 1 : -1) * 0.097 * rig.width, 0, 0)) - feet[i]
      root.y -= max(0, d.y - sqrt(max(0, pow(0.837 * rig.legs, 2) - d.x * d.x - d.z * d.z)))
    }
    func world(_ p: V) -> V { root + tilt.act(p - base) }
    f.root = root
    f.response = walker.response.rawValue
    if receiver != nil, walker.stabilized != nil, walker.response == .stopped {
      f.response = BalancePhase.recovered.rawValue
    }
    if let driveFrame { f.response = driveFrame.stress > 0.1 ? "recoveryStep" : "walking" }
    f.palette = [skinPose(base, root, tilt)]
    f.socket("head", world([0, rig.hip + 0.637 * rig.torso + 0.14 * rig.head, 0]), tilt)
    f.socket("back", world([0, rig.hip + 0.32 * rig.torso, -0.113]), tilt)
    var c = controls
    c.walk = settings.travel && walker.response != .stopped && walker.response != .fall
    let offset = rig.offset(c, at: t)
    for (i, limb) in BodyLimb.allCases.enumerated() {
      let d = rig.lengths(limb)
      let start = world(rig.anchor(limb))
      let manual =
        c.poses[limb] != nil || c.take.contains { $0.limb == limb }
        || live.contains { $0.limb == limb }
      let receiving = settings.receive && i == 0 && !manual && walker.response != .fall
      var target = rig.pose(limb, c, at: t, preview: live)
      // Complete the arm swing before reaching. A foot may remain in
      // flight after forward travel stops, so use shot time for this blend.
      if receiver != nil && limb.arm && t > 230 {
        let settle = smoothStep(Float(t - 230) / 48)
        let rest = target.start + V(limb.side * 0.118, -0.545, 0.094)
        target = rig.solve(limb, from: target.start, to: target.end + (rest - target.end) * settle)
      }
      let supporting = i == 0 && reach > 0
      if let receiver, supporting {
        let wrist = receiver.goal(t, root: root, lean: supportTilt, load: load)
        let wanted = tilt.inverse.act(wrist - root) + base + offset
        target = rig.solve(
          limb, from: target.start, to: target.end + (wanted - target.end) * reach,
          hint: target.start + V(0.08 * reach, -0.52 * reach, -0.55 + 0.42 * reach))
      } else if let driveFrame, limb.arm {
        let swing = -limb.side * 0.196 * cos(driveFrame.phase * 2 * Float.pi)
        let brace = driveFrame.stress
        let wanted =
          target.start
          + V(
            limb.side * (0.085 + brace * 0.14), -0.544 + brace * 0.18,
            swing * (1 - brace) + 0.064 - brace * 0.09)
        target = rig.solve(
          limb, from: target.start, to: wanted,
          hint: target.start + V(0.12 * limb.side, -0.35, -0.54))
      } else if manual && c.poses[limb]?.fk != true {
        // Authored handles and recorded targets stay in object space
        // as the pelvis travels through the shot.
        let wanted = tilt.inverse.act(target.target - root) + base + offset
        let hint = tilt.inverse.act(target.pole - root) + base + offset
        target = rig.solve(limb, from: rig.anchor(limb) + offset, to: wanted, hint: hint)
      } else if !limb.arm && !manual {
        let p = tilt.inverse.act(feet[i - 2] - root) + base + offset
        target = rig.solve(limb, from: rig.anchor(limb) + offset, to: p)
      } else if receiving {
        let extend = smoothStep((time - 0.55) / 1.02)
        let lift = smoothStep((time - 1.8) / 0.85)
        let reach = target.start + V(0.139, -0.209 + lift * 0.115, 0.448 - lift * 0.104) * rig.arms
        target = rig.solve(
          limb, from: target.start, to: target.end + (reach - target.end) * extend,
          hint: target.start + V(0.24 * extend, -0.53 * extend, -0.57 + 0.39 * extend))
      }
      let axis = normalize(tilt.act(target.mid - target.start))
      let distal = normalize(tilt.act(target.end - target.mid))
      let planted = !limb.arm && !manual && f.contacts[i - 2]
      let lock = planted || manual || receiving || supporting || walker.response == .fall
      let index = f.angles.count
      let pitch = max(0, min(3, 1.5 + atan2(axis.z, -axis.y)))
      let plane = cross(axis, distal)
      let hinge = length_squared(plane) > 1e-7 ? normalize(plane) : V(limb.arm ? -1 : 1, 0, 0)
      var proximal: Float = 0
      var middle: Float = 0
      if supporting {
        let forearm = distal * d.y + supportTilt.act(V(0, 0, 0.081))
        proximal = -cross(axis * d.x + forearm, load).x
        middle = dot(cross(forearm, load), hinge)
      }
      let capture = supporting ? smoothStep(reach * 4) : 1
      let hip = drive(index, pitch, lock, &f, moment: proximal, capture: capture)
      let flex = drive(index + 1, target.flex, lock, &f, moment: middle, capture: capture)
      // Blend to the planted constraint before impact.
      let free: Float =
        driveFrame != nil
        ? (limb.arm ? f.blend * 0.52 : 0)
        : (limb.arm || manual ? 1 : smoothStep(f.clearance[i - 2] / 0.065))
      let delta = simd_quatf(angle: (pitch - hip) * free, axis: [1, 0, 0])
      let upper = delta.act(axis)
      let lower = delta.act(simd_quatf(angle: (flex - target.flex) * free, axis: hinge).act(distal))
      let mid = start + upper * d.x
      var end = mid + lower * d.y
      var actualUpper = upper
      var actualLower = lower
      var joint = mid
      if !limb.arm && !manual && !planted && walker.response != .fall && end.y < 0.112 {
        // Unilateral floor contact clips downward swing errors.
        actualUpper = axis
        actualLower = distal
        joint = start + axis * d.x
        end = joint + distal * d.y
      }
      let q = simd_quatf(from: rig.rest(limb), to: actualUpper)
      let fore = simd_quatf(from: actualUpper, to: actualLower) * q
      let attach = rig.anchor(limb)
      f.palette.append(skinPose(attach, start, q, min(0.024, 0.103 * f.bulges[index + 1])))
      f.palette.append(
        skinPose(attach + rig.rest(limb) * d.x, joint, fore, min(0.013, 0.063 * f.bulges[index])))
      var terminal = fore
      if !limb.arm {
        let goal = max(0, min(3, 1.5 + atan2(actualLower.z, -actualLower.y)))
        let angle = drive(index + 2, goal, lock, &f)
        terminal = simd_quatf(angle: (angle - goal) * free, axis: [1, 0, 0])
        if let driveFrame { terminal = simd_quatf(from: V(0, 1, 0), to: driveFrame.up[i - 2]) }
        f.feet.append(end - V(0, 0.112, 0))
        f.joints.append(joint)
        f.clearance[i - 2] = end.y - 0.112
      } else {
        if let receiver, supporting {
          terminal = simd_slerp(fore, supportTilt * receiver.palm, reach)
        }
        f.socket(
          i == 0 ? "leftHand" : "rightHand", end + terminal.act(rig.rest(limb) * 0.081), terminal)
        if i == 0 && settings.receive { f.received = t >= 204 }
      }
      f.palette.append(skinPose(attach + rig.rest(limb) * (d.x + d.y), end, terminal))
      let expected = world(target.target - offset)
      let result = LimbFrame(
        start: start, mid: joint, end: end, target: expected, pole: world(target.pole - offset),
        bend: tilt.act(target.bend), flex: acos(min(1, max(-1, dot(actualUpper, actualLower)))))
      f.limbs[limb] = result
      if receiving || manual { f.reachError = max(f.reachError, result.error) }
    }
    return f
  }
}
extension BodyRig {
  func solve(_ limb: BodyLimb, from origin: V, to target: V, hint: V? = nil) -> LimbFrame {
    let d = lengths(limb)
    let delta = target - origin
    let n = length_squared(delta) > 1e-8 ? normalize(delta) : rest(limb)
    let pole = hint.map { $0 - origin } ?? V(0, 0, limb.arm ? -1 : 1)
    var tangent = pole - dot(n, pole) * n
    if length_squared(tangent) < 1e-6 {
      tangent = cross(n, abs(n.y) < 0.9 ? V(0, 1, 0) : V(1, 0, 0))
    }
    tangent = normalize(tangent)
    let r = min(
      d.x + d.y, max(sqrt(d.x * d.x + d.y * d.y + 2 * d.x * d.y * cos(limb.limit)), length(delta)))
    let x = (r * r + d.x * d.x - d.y * d.y) / (2 * r)
    let mid = origin + n * x + tangent * sqrt(max(0, d.x * d.x - x * x))
    let end = origin + n * r
    let flex = acos(max(-1, min(1, dot(normalize(mid - origin), normalize(end - mid)))))
    return LimbFrame(
      start: origin, mid: mid, end: end, target: target, pole: hint ?? (origin + 0.6 * pole),
      bend: tangent,
      flex: flex)
  }
}
