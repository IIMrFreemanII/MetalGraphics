import Foundation
import MetalGraphicsPhysics
import simd

/// The terrain is in formation space. The same profiles are evaluated by
/// the Metal gait kernel. Z is the direction of travel at zero heading.
public enum CrowdTerrain: String, Codable, Sendable {
  case flat, rise, rolling, steps
  var code: Float {
    switch self {
    case .flat: 0
    case .rise: 1
    case .rolling: 2
    case .steps: 3
    }
  }
  public func height(_ x: Float, _ z: Float, _ h: Float) -> Float {
    switch self {
    case .flat: return 0
    case .rise: return h * smoothStep((z + 2) / 3.2)
    case .rolling:
      return h * (0.5 + 0.33 * sin(1.7 * z + 0.31 * x) + 0.17 * sin(2.1 * x - 0.91 * z))
    case .steps:
      var y: Float = 0
      for k in 0..<4 { y += smoothStep((z + 1.8 - 0.83 * Float(k)) / 0.38) * 0.25 }
      return h * y
    }
  }
  func up(_ x: Float, _ z: Float, _ h: Float) -> V3 {
    normalize(
      V3(
        height(x - 0.02, z, h) - height(x + 0.02, z, h), 0.04,
        height(x, z - 0.02, h) - height(x, z + 0.02, h)))
  }
  func mesh(_ plan: CrowdPlan, _ h: Float, routes: [Int: WalkPath] = [:]) throws -> SceneMesh? {
    if self == .flat { return nil }
    var lo = SIMD2<Float>(-2, -2)
    var hi = SIMD2<Float>(2, 3)
    for a in plan.paths {
      let start = SIMD2(a.x, a.y)
      let end = start + 6 * SIMD2(a.z, a.w)
      lo = simd_min(lo, simd_min(start, end))
      hi = simd_max(hi, simd_max(start, end))
    }
    for route in routes.values {
      for p in route.nodes {
        lo = simd_min(lo, p)
        hi = simd_max(hi, p)
      }
    }
    lo -= SIMD2(repeating: 2)
    hi += SIMD2(repeating: 2)
    let nx = min(320, Int(ceil((hi.x - lo.x) * 8)))
    let nz = min(768, Int(ceil((hi.y - lo.y) * 18)))
    var points = [V3]()
    var normals = [V3]()
    var indices = [UInt32]()
    for j in 0...nz {
      let z = lo.y + (hi.y - lo.y) * Float(j) / Float(nz)
      for i in 0...nx {
        let x = lo.x + (hi.x - lo.x) * Float(i) / Float(nx)
        points.append([x, height(x, z, h), z])
        normals.append(up(x, z, h))
        if i < nx && j < nz {
          let a = UInt32(j * (nx + 1) + i)
          let b = a + UInt32(nx + 1)
          indices += [a, b, a + 1, a + 1, b, b + 1]
        }
      }
    }
    return try SceneMesh(positions: points, normals: normals, indices: indices)
  }
}

/// Dense time samples exist only on lanes that receive an impulse. Keep
/// contact displacement fixed from heel strike to toe-off. The swing
/// interpolates to the next planted position, including recovery steps.
struct CrowdResponse {
  typealias P = SIMD2<Float>
  var samples = [PedestrianContact]()
  var begin = 721, end = -1
  var planLanding = false
  func sample(_ t: Int) -> PedestrianContact {
    samples.isEmpty ? PedestrianContact() : samples[min(720, max(0, t))]
  }
  func correction(_ tick: Int, _ g: SIMD4<Float>, _ leg: Int) -> P {
    let t = Float(tick) / 120
    let f = t * g.y + g.z + Float(leg) * 0.5
    let cycle = f - floor(f)
    let contact = t - cycle / g.y
    func landing(_ strike: Float) -> P {
      // Place the foot under the predicted mid-stance pelvis, rather than
      // under the body at heel strike. Support remains fixed for the step.
      let anchor = planLanding ? strike + 0.28 / g.y : strike
      return sample(Int((anchor * 120).rounded())).delta
    }
    let a = landing(contact)
    let b = landing(contact + 1 / g.y)
    return a + (b - a) * smoothStep((cycle - 0.56) / 0.44)
  }
}

struct StrideTarget {
  var hip: V3
  var ankles: [V3]
  var support: [Bool]
  var up: [V3]
  var lean: SIMD2<Float>
  var gain, phase, stress: Float
}

/// The anatomical solver consumes this same stride in body space, so
/// promotion never restarts a gait or changes a support interval.
struct CrowdRoute {
  typealias P = SIMD2<Float>
  let path, gait, event, windows: SIMD4<Float>
  let ground: WalkerFloor
  let navigation: WalkPath?
  let response: CrowdResponse
  var yaw: Float { atan2(path.z, path.w) }
  var rotation: simd_quatf { simd_quatf(angle: yaw, axis: [0, 1, 0]) }
  var start: V3 { V3(path.x, 0, path.y) }
  func origin(_ t: Int) -> V3 {
    guard let navigation else { return start }
    let p = navigation.position(Float(t) / 120)
    return V3(p.x, 0, p.y)
  }
  func orientation(_ t: Int) -> simd_quatf {
    guard let navigation else { return rotation }
    let d = navigation.direction(Float(t) / 120)
    return simd_quatf(angle: atan2(d.x, d.y), axis: [0, 1, 0])
  }
  func frame(_ tick: Int) -> StrideTarget {
    let t = Float(tick) / 120
    let scale = gait.x
    let f = navigation?.direction(t) ?? P(path.z, path.w) / gait.w
    let side = P(f.y, -f.x)
    let org = navigation?.position(t) ?? (P(path.x, path.y) + f * (gait.w * t))
    let stationary = navigation?.length == 0
    let ref = stationary ? 0.025 : t * gait.y + gait.z
    let phase = ref - floor(ref)
    let u = max(0, t - event.y)
    let lateral = event.x * 0.41 * u * exp(-5 * u)
    let state = response.sample(tick)
    let point = org + side * lateral + state.delta
    let wave = cos(phase * 2 * Float.pi)
    let y = ground.height(point.x, point.y)
    let hip = V3(point.x, y + scale * (0.935 + 0.024 * (1 - wave * wave)), point.y)
    let inverse = orientation(tick).inverse
    let anchorOrigin = origin(tick)
    func local(_ p: V3) -> V3 { inverse.act(p - anchorOrigin) / scale }
    func window(_ time: Float, _ begin: Float, _ end: Float) -> Float {
      smoothStep((time - begin + 0.12) / 0.12) * (1 - smoothStep((time - end) / 0.12))
    }
    func shift(_ time: Float) -> Float {
      let strength = smoothStep((abs(event.x) - 1.8) / 1.7)
      return event.x * 0.026 * strength * window(time - event.y, 0.29, 0.57)
    }
    let focus = max(window(t, windows.x, windows.y), window(t, windows.z, windows.w))
    let weight =
      event.z > 1
      ? 1
      : max(focus, window(t, Float(response.begin) / 120 - 0.25, Float(response.end) / 120 + 0.4))
    // Blend the short impulse into the torso over several gait ticks.
    // Keep the pelvis and foot constraints on the exact solved path.
    let speed =
      (response.sample(tick - 5).velocity + state.velocity + response.sample(tick + 5).velocity) / 3
    let brace = window(t, Float(response.begin) / 120, Float(response.end) / 120 + 0.1)
    let lean = P(-lateral * 1.6 - dot(speed, side) * 0.13, -dot(speed, f) * 0.13)
    var target = StrideTarget(
      hip: local(hip), ankles: [], support: [], up: [], lean: lean,
      gain: weight, phase: phase, stress: max(brace, state.stress))
    for leg in 0...1 {
      let sign: Float = leg == 0 ? 1 : -1
      let cycle = ref + Float(leg) * 0.5 - floor(ref + Float(leg) * 0.5)
      let swing = max(0, min(1, (cycle - 0.56) / 0.44))
      let b = smoothStep(swing)
      let at = t - cycle / gait.y
      let step = (shift(at) * (1 - b) + shift(at + 1 / gait.y) * b) * smoothStep(u / 0.12)
      let span = (0.28 - cycle + b) * gait.w / gait.y
      let anchor =
        (navigation?.ankle(t, gait, leg) ?? (org + side * (sign * 0.106 * scale) + f * span)) + side
        * step
      let foot = anchor + response.correction(tick, gait, leg)
      let floorY = ground.height(foot.x, foot.y)
      let lift = (0.109 + 0.04 * state.stress) * 4 * swing * (1 - swing)
      target.ankles.append(local(V3(foot.x, floorY + scale * (0.112 + lift), foot.y)))
      target.up.append(inverse.act(ground.up(foot.x, foot.y)))
      target.support.append(cycle <= 0.56)
    }
    return target
  }
}
