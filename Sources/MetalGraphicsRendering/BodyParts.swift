import Foundation
import simd

extension ModelAnimator {
  /// Expand rigid attachments with the same root transform and stable part
  /// IDs as an articulated assembly. The skin remains one scene mesh.
  public func parts(_ object: SceneObject, at tick: Int) -> [SceneObject] {
    let c = generator.dynamics ?? BodyDynamics()
    guard
      generator.secondary != nil || animalEnabled
        || (generator.dynamics != nil && generator.isBiped) || generator.props != nil
    else { return [] }
    var pose = RigPose(root: object)
    let f = sample
    func incoming(_ end: V3) -> V3 {
      let flight = 1 - smoothStep((Float(tick) - 108) / 96)
      return end + (V3(1.04, 1.27, 0.5) - end) * flight + V3(0, 0.32 * sin(flight * Float.pi), 0)
    }
    let ink = V3(0.072, 0.102, 0.162)
    let white = V3(1, 0.956, 0.844)
    let sun = V3(1, 0.55, 0.156)
    func piece(
      _ key: String, _ p: V3, _ size: V3, _ color: V3, _ q: simd_quatf = identityQ,
      _ mesh: SceneMesh? = nil
    ) {
      pose.add(
        RigPart(key, p, size, color, 0, .sphere, mesh: mesh), orientation: q, metal: 0.04,
        roughness: 0.47)
    }
    if let s = f.secondary {
      details(&pose, f, s)
    } else if let h = f.sockets["head"], let q = f.rotations["head"], animalEnabled {
      let spine = Float(generator.overrides["Spine"] ?? 1)
      func point(_ v: V3) -> V3 { h + q.act(v * V3(spine, 1, 1)) }
      for i in 0...1 {
        let s: Float = i == 0 ? -1 : 1
        let eye = V3(0.21, 0.064, s * 0.133)
        piece("Eye\(i)", point(eye), [0.064, 0.073, 0.054], ink, q)
        piece("Glint\(i)", point(eye + V3(0.017, 0.012, 0.019 * s)), [0.014, 0.014, 0.014], white)
        let earQ =
          q * simd_quatf(angle: s * 0.47, axis: [1, 0, 0])
          * simd_quatf(angle: 0.28, axis: [0, 0, 1])
        let ear = V3(0.043, 0.197, 0.123 * s)
        piece("Ear\(i)", point(ear), [0.102, 0.241, 0.155], ink, earQ)
        piece(
          "Ear lining\(i)", point(ear) + earQ.act([0.038, 0.016, 0]), [0.047, 0.151, 0.101], sun,
          earQ)
      }
      piece("Nose", point([0.364, -0.009, 0]), [0.081, 0.094, 0.133], ink, q)
      if c.terrain {
        piece(
          "Trail", [0, -0.001, 0], [1, max(0.001, c.ground), 1], [0.29, 0.46, 0.398], identityQ,
          Quadruped.groundMesh)
      }
    } else if let h = f.sockets["head"], let q = f.rotations["head"], generator.dynamics != nil {
      let size = Float(generator.overrides["Head"] ?? 1)
      for i in 0...1 {
        let s: Float = i == 0 ? -1 : 1
        let eye = h + q.act(V3(0.049 * s, 0.004, 0.121) * size)
        piece("Eye\(i)", eye, V3(0.033, 0.042, 0.032) * size, ink, q)
        piece(
          "Glint\(i)", eye + q.act(V3(0.004, 0.006, 0.014) * size), V3(repeating: 0.008 * size),
          white, q)
      }
      piece("Cap", h + q.act(V3(0, 0.096, -0.011) * size), V3(0.259, 0.137, 0.274) * size, ink, q)
      piece("Visor", h + q.act(V3(0, 0.074, 0.094) * size), V3(0.21, 0.026, 0.144) * size, sun, q)
      if c.receive, let hand = f.sockets["leftHand"], generator.props?["leftHand"] == nil {
        let center = incoming(hand + q.act([0, 0.042, 0.008]))
        piece("Parcel", center, [0.15, 0.134, 0.147], sun, q, MachineMeshes.block)
        piece("Band", center, [0.037, 0.137, 0.15], white, q, MachineMeshes.block)
      }
    }
    var result = pose.parts
    if let props = generator.props {
      for key in props.keys.sorted() {
        guard let item = props[key], let origin = f.sockets[key], let q = f.rotations[key] else {
          continue
        }
        let t = item.transform
        let r = t.rotation * (Float.pi / 180)
        let orient =
          q * simd_quatf(angle: r.z, axis: [0, 0, 1]) * simd_quatf(angle: r.y, axis: [0, 1, 0])
          * simd_quatf(angle: r.x, axis: [1, 0, 0])
        let p = origin + q.act(t.position)
        let target = c.receive && key == "leftHand" ? incoming(p) : p
        var accessory = RigPose(root: object)
        accessory.add(
          RigPart("Socket." + key, target, t.scale, .one, mesh: item.mesh),
          orientation: orient)
        var part = accessory.parts[0]
        part.material = item.material
        result.append(part)
      }
    }
    return result
  }
  private var animalEnabled: Bool { generator.isQuadruped }
}
