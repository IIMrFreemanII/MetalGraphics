import Foundation
import simd

extension SecondaryTrack {
  static func mask(_ p: V3, _ r: BodyRig, _ original: SkinWeight) -> SkinWeight {
    let v = (p - V3(0, r.hip + 0.637 * r.torso, 0)) / r.head
    let follow = smoothStep((v.y + 0.042) / 0.079)
    guard follow > 0 && abs(v.x) < 0.15 else { return original }
    let front = smoothStep((v.z + 0.01) / 0.105)
    let jaw = front * (1 - smoothStep((v.y - 0.031) / 0.053))
    let smile =
      front * (1 - jaw) * smoothStep(abs(v.x) / 0.05) * (1 - smoothStep((v.y - 0.074) / 0.056))
    let brow = front * smoothStep((v.y - 0.12) / 0.04) * (1 - smoothStep((v.y - 0.16) / 0.04))
    var w = SkinWeight(0, 13, follow)
    w.joints = [0, 13, 14, brow > 0 ? 16 : 15]
    w.factors = [
      1 - follow, follow * (1 - jaw - smile - brow), follow * jaw, follow * (smile + brow),
    ]
    return w
  }
  func face(
    _ f: inout BodySample, _ g: GeneratorInstance, _ s: inout SecondarySample, _ head: Frame
  ) {
    let scale = Float(g.overrides["Head"] ?? 1)
    let y =
      0.112 + 0.84 * Float(g.overrides["Legs"] ?? 1) + 0.637 * Float(g.overrides["Torso"] ?? 1)
    let rest = V3(0, y + 0.14 * scale, 0)
    let h = head.p
    let q = head.q
    let c = s.pose
    f.socket("head", h, q)
    f.headAngle = c.turn
    let hinge = V3(0, -0.032, 0.018) * scale
    let open = q * simd_quatf(angle: 0.23 * c.jaw, axis: [1, 0, 0])
    f.palette.append(skinPose(rest, h, q))
    f.palette.append(skinPose(rest + hinge, h + q.act(hinge), open))
    f.palette.append(skinPose(rest, h + q.act(V3(0, 0.014, 0.005) * scale * c.smile), q))
    f.palette.append(skinPose(rest, h + q.act(V3(0, 0.012, 0) * scale * c.brow), q))
    s.landmarks["chin"] = h + q.act(hinge) + open.act(V3(0, -0.121, 0.119) * scale - hinge)
    s.landmarks["nose"] = h + q.act(V3(0, -0.048, 0.16) * scale)
    for limb in BodyLimb.allCases {
      guard let a = f.limb(limb) else { continue }
      let side = limb.side < 0 ? "minusX" : "plusX"
      s.landmarks[side + (limb.arm ? ".shoulder" : ".hip")] = a.start
      s.landmarks[side + (limb.arm ? ".wrist" : ".ankle")] = a.end
      s.landmarks[side + (limb.arm ? ".elbow" : ".knee")] = a.mid
    }
  }
}
extension ModelAnimator {
  func details(_ pose: inout RigPose, _ f: BodySample, _ s: SecondarySample) {
    let hair = V3(0.19, 0.098, 0.093)
    let skin = V3(0.8, 0.53, 0.39)
    let ink = V3(0.102, 0.054, 0.071)
    if let motion = s.motion, let mesh = secondary?.mesh {
      let sleeve = s.pose.kind == .sleeve
      pose.add(
        RigPart(
          sleeve ? "Knit sleeve" : "Guides", .zero, .one, sleeve ? [0.075, 0.45, 0.51] : hair,
          mesh: mesh), metal: 0, roughness: 0.78, motion: motion)
    }
    if s.pose.landmarks {
      for key in s.landmarks.keys.sorted() {
        pose.add(
          RigPart(
            key, s.landmarks[key]!, V3(repeating: key.contains(".") ? 0.143 : 0.023),
            [1, 0.43, 0.065], 0, .sphere))
      }
    }
    guard let h = f.sockets["head"], let q = f.rotations["head"] else { return }
    let size = Float(generator.overrides["Head"] ?? 1)
    let c = s.pose
    func detail(
      _ name: String, _ center: V3, _ dims: V3, _ color: V3, _ angle: Float = 0, _ yaw: Float = 0
    ) {
      let rotation =
        q * simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: angle, axis: [0, 0, 1])
      pose.add(
        RigPart(name, h + q.act(center * size), dims * size, color, 0, .sphere),
        orientation: rotation, metal: 0, roughness: 0.55)
    }
    if c.cap == true {
      detail("Crown", [0, 0.085, -0.025], [0.251, 0.154, 0.279], hair)
      detail("Chignon", [0, 0.095, -0.124], [0.164, 0.152, 0.143], hair)
      detail("Tie", [0, 0.055, -0.151], [0.142, 0.035, 0.081], [0.87, 0.49, 0.17])
    }
    let lid = max(0.028, 1 - c.blink)
    for i in 0...1 {
      let k: Float = i == 0 ? -1 : 1
      detail("Ear\(i)", [0.115 * k, -0.027, -0.002], [0.035, 0.068, 0.04], skin, k * -0.22)
      detail("Stud\(i)", [0.123 * k, -0.052, 0.012], [0.012, 0.013, 0.012], [0.98, 0.66, 0.21])
      if c.cap == true {
        detail("Temple\(i)", [k * 0.088, 0.049, -0.01], [0.079, 0.137, 0.208], hair, k * 0.22)
        detail(
          "Sweep\(i)", [i == 0 ? -0.043 : 0.066, 0.089, 0.069], [i == 0 ? 0.17 : 0.112, 0.07, 0.124],
          hair, -k * 0.46)
      }
      let yaw = 0.345 * k
      detail(
        "Brow\(i)", [0.048 * k, 0.019 + 0.011 * c.brow, 0.125], [0.061, 0.009, 0.012], hair,
        -k * (0.11 + c.brow * 0.17), yaw)
      let eye = V3(0.046 * k, -0.009, 0.113)
      detail("Eye\(i)", eye, [0.052, 0.023 * lid, 0.023], [0.98, 0.936, 0.865], 0, yaw)
      let iris =
        eye + V3(k * 0.003 + 0.009 * c.gazeX, 0.004 * c.gazeY * lid, 0.011 - 0.003 * k * c.gazeX)
      detail("Iris\(i)", iris, [0.018, 0.021 * lid, 0.005], [0.092, 0.265, 0.256], 0, yaw)
      detail("Pupil\(i)", iris + [0, 0, 0.002], [0.011, 0.015 * lid, 0.004], ink, 0, yaw)
      detail("Light\(i)", iris + V3(0.003, 0.004 * lid, 0.004), [0.004, 0.004 * lid, 0.003], .one)
      detail(
        "Eyelid\(i)", eye + V3(0, 0.009 * lid, 0.009), [0.051, 0.004, 0.008], ink, k * 0.063, yaw)
    }
    detail("Nose", [0, -0.045, 0.145], [0.033, 0.023, 0.027], skin)
    LipStrip.profile?.draw(&pose, h, q, size, c)
  }
}

/// Three continuous strips share the same corners. The mouth aperture
/// tapers to zero at the corners as the jaw opens.
private struct LipStrip {
  let mesh: SceneMesh
  let weights: [SkinWeight]
  static let profile: LipStrip? = try? LipStrip()
  init() throws {
    var vertices = [V3]()
    var indices = [UInt32]()
    var skin = [SkinWeight]()
    for i in 0...20 {
      let x = Float(i - 10) / 10
      let taper = sqrt(max(0.001, 1 - x * x))
      for j in 0..<12 {
        let angle = Float(j) * Float.pi / 6
        vertices.append([x, cos(angle) * taper, sin(angle) * taper])
        skin.append(SkinWeight(i, i, 0))
        if i > 0 {
          let a = UInt32(i * 12 + j)
          let b = UInt32(i * 12 + (j + 1) % 12)
          indices += [a - 12, b - 12, a, a, b - 12, b]
        }
      }
    }
    mesh = try SceneMesh(positions: vertices, indices: indices)
    weights = skin
  }
  func draw(_ pose: inout RigPose, _ h: V3, _ q: simd_quatf, _ size: Float, _ c: SecondaryControls)
  {
    for k in 0...2 {
      let color: V3 =
        k == 0 ? [0.14, 0.043, 0.062] : k == 1 ? [0.52, 0.162, 0.139] : [0.69, 0.269, 0.225]
      var palette = [SkinMatrix]()
      for i in 0...20 {
        let x = Float(i - 10) / 10
        let t = x * x
        let height: Float = 0.0015 + 0.0105 * c.jaw
        let mid: Float = -0.079 + 0.011 * c.smile * t - 0.0105 * c.jaw * (1 - t)
        let y = mid + (k == 0 ? 0 : (k == 1 ? 1 : -1) * (height + 0.0017) * sqrt(max(0, 1 - t)))
        let z: Float = 0.131 - 0.009 * t - (k == 2 ? 0.008 : 0.002) * c.jaw * (1 - t)
        var m = matrix_identity_float4x4
        m.columns.0.x = 0.031 + 0.008 * c.smile
        m.columns.1.y = k == 0 ? height + 0.0015 : (k == 1 ? 0.0036 : 0.0048)
        m.columns.2.z = k == 0 ? 0.0045 : 0.006
        m.columns.3 = [0, y, z, 1]
        palette.append(SkinMatrix(m))
      }
      let motion = VertexMotion(weights: weights, matrices: palette)
      pose.add(
        RigPart(["Mouth", "Upper lip", "Lower lip"][k], h, V3(repeating: size), color, mesh: mesh),
        orientation: q, metal: 0, roughness: 0.52, motion: motion)
    }
  }
}
