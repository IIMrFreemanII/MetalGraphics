import Foundation
import MetalGraphicsPhysics
import simd

/// Author a module in its local frame. Names identify sockets across pose changes.
public struct RigPart: Sendable {
  let name: String
  let center, size, color: SIMD3<Float>
  let angle: Float
  let shape: SceneShape
  let mesh: SceneMesh?
  public init(
    _ name: String, _ center: SIMD3<Float>, _ size: SIMD3<Float>, _ color: SIMD3<Float>,
    _ angle: Float = 0, _ shape: SceneShape = .cube, mesh: SceneMesh? = nil
  ) {
    self.name = name
    self.center = center
    self.size = size
    self.color = color
    self.angle = angle
    self.shape = shape
    self.mesh = mesh
  }
}
@resultBuilder public enum PartsBuilder {
  public static func buildExpression(_ part: RigPart) -> [RigPart] { [part] }
  public static func buildBlock(_ groups: [RigPart]...) -> [RigPart] { groups.flatMap { $0 } }
  public static func buildArray(_ groups: [[RigPart]]) -> [RigPart] { groups.flatMap { $0 } }
  public static func buildOptional(_ group: [RigPart]?) -> [RigPart] { group ?? [] }
  public static func buildEither(first group: [RigPart]) -> [RigPart] { group }
  public static func buildEither(second group: [RigPart]) -> [RigPart] { group }
}
public struct RigPose {
  typealias V = SIMD3<Float>
  public let root: SceneObject
  public private(set) var parts: [SceneObject] = []
  private let matrix: simd_float4x4
  private let orientation: simd_quatf
  public init(root: SceneObject) {
    self.root = root
    matrix = root.transform.matrix
    let r = root.transform.rotation * (Float.pi / 180)
    orientation =
      simd_quatf(angle: r.z, axis: [0, 0, 1]) * simd_quatf(angle: r.y, axis: [0, 1, 0])
      * simd_quatf(angle: r.x, axis: [1, 0, 0])
  }
  public mutating func module(@PartsBuilder _ build: () -> [RigPart]) {
    for p in build() { add(p) }
  }
  public mutating func add(
    _ part: RigPart, orientation: simd_quatf? = nil, metal: Float = 0.22, roughness: Float = 0.38,
    motion: VertexMotion? = nil
  ) {
    var bytes = root.id.uuid
    var hash: UInt64 = 14_695_981_039_346_656_037
    for b in part.name.utf8 { hash = (hash ^ UInt64(b)) &* 1_099_511_628_211 }
    withUnsafeMutableBytes(of: &bytes) { raw in
      for i in 0..<8 { raw[8 + i] ^= UInt8(truncatingIfNeeded: hash >> (8 * i)) }
    }
    let t = root.transform
    let center = matrix * SIMD4(part.center, 1)
    let q = self.orientation * (orientation ?? simd_quatf(angle: part.angle, axis: [0, 0, 1]))
    let m = simd_float3x3(q)
    let horizontal = hypot(m[0].x, m[0].y)
    // At a vertical X axis only the combined roll/yaw is observable.
    let rotation =
      (horizontal < 1e-6
        ? V(0, atan2(-m[0].z, horizontal), atan2(-m[1].x, m[1].y))
        : V(atan2(m[1].z, m[2].z), atan2(-m[0].z, horizontal), atan2(m[0].y, m[0].x)))
      * (180 / Float.pi)
    let transform = SceneTransform(
      position: V(center.x, center.y, center.z), rotation: rotation, scale: part.size * t.scale)
    var o = SceneObject(
      shape: part.mesh == nil ? part.shape : .mesh, name: root.name + " / " + part.name,
      id: UUID(uuid: bytes), transform: transform, color: part.color)
    o.mesh = part.mesh
    o.deformation = motion
    o.material.roughness = roughness
    o.material.metallic = metal
    parts.append(o)
  }
  private static let torso = try? Geometry(
    surface: PolygonSurface.loft([
      [0.24, 0, 0.15], [0.22, 0.14, 0.13], [0.31, 0.43, 0.18], [0.28, 0.52, 0.15],
      [0.12, 0.59, 0.12],
    ])
  ).mesh()
  public mutating func evaluate(
    _ rig: MotionRig, tick: Int, arm: ArmState, target: SIMD2<Float>, machine: MachineFrame? = nil,
    flexible: FlexTrack? = nil
  ) {
    let dark: V = [0.14, 0.19, 0.25]
    let light: V = [0.89, 0.91, 0.92]
    let orange: V = [1, 0.47, 0.12]
    let blue: V = [0.15, 0.63, 0.74]
    let green: V = [0.24, 0.57, 0.33]
    let t = Float(tick) / 120 * rig.speed + rig.phase * 6
    let a = t * Float.pi
    func point(_ v: SIMD2<Float>, _ z: Float = 0) -> V { V(v.x, v.y, z) }
    func rod(_ name: String, _ p: V, _ q: V, _ r: Float, _ color: V, _ rounded: Bool = false)
      -> RigPart
    {
      let d = q - p
      return RigPart(
        name, (p + q) / 2, [max(0.001, length(d)), r, r], color, atan2(d.y, d.x),
        rounded ? .sphere : .cube)
    }
    func ball(_ name: String, _ p: V, _ r: Float, _ c: V) -> RigPart {
      RigPart(name, p, V(repeating: r), c, 0, .sphere)
    }
    switch rig.kind {
    case .arm:
      let base = point(ArmState.shoulder, -0.33)
      let elbow = point(arm.elbow, -0.33)
      let w = point(arm.wrist, -0.33)
      module {
        RigPart("Plinth", [-1, 0.07, -0.33], [0.86, 0.14, 0.75], dark)
        RigPart("Motor", [-1, 0.28, -0.33], [0.5, 0.32, 0.45], light)
        rod("Upper", base, elbow, 0.28, orange)
        rod("Forearm", elbow, w, 0.21, light)
        rod("Insert", elbow + V(0, 0, 0.11), w + V(0, 0, 0.11), 0.06, blue)
        for (i, p) in [base, elbow, w].enumerated() {
          ball("Joint\(i)", p, i == 2 ? 0.31 : 0.42, dark)
          ball("Cap\(i)", p + V(0, 0, i == 2 ? 0.13 : 0.18), 0.17, orange)
        }
        RigPart("Carriage", w + V(0, 0.27, 0.33), [0.84, 0.11, 0.28], dark)
        RigPart("Coupler", w + V(0, 0.18, 0.14), [0.15, 0.22, 0.44], light)
        for side: Float in [-1, 1] {
          RigPart(
            "Jaw\(side)", w + V(side * (arm.gap + 0.045), 0.065, 0.33), [0.09, 0.36, 0.24],
            arm.contact ? blue : orange)
        }
        RigPart("Payload", point(arm.block), [0.4, 0.4, 0.4], blue)
        if rig.debug {
          ball("Target", point(target, 0.27), 0.092, orange)
          rod("Error", point(target, 0.27), point(arm.wrist, 0.27), 0.014, orange)
          for s: Float in [-1, 1] {
            let p = point(arm.wrist, 0.24) + V(s * arm.gap, 0, 0)
            rod("Normal\(s)", p, p + V(-s * 0.13, 0, 0), 0.022, arm.contact ? green : light)
          }
        }
      }
    case .robot, .mechanism:
      if let input = rig.machineInput {
        drawMachine(input, machine ?? MachineTrack(input).sample(tick), debug: rig.debug)
      }
    // Older versions' rig: see `RigKind`.
    case .vehicle: break
    case .workcell:
      // The scene's rigid world evaluates all participants together.
      break
    case .crowd:
      if let c = rig.crowdInput, let batch = try? CrowdTrack(c, phase: rig.phase) {
        parts = (try? batch.objects(root, at: tick)) ?? []
      }
    case .plant, .cable:
      if let c = rig.flexInput, let track = flexible ?? (try? FlexTrack(c)) {
        let time = Int(Float(tick) * rig.speed + rig.phase * 720)
        if rig.kind == .plant { drawPlant(track, time) } else { drawCable(track, time) }
      }
    case .human, .humanoid, .quadruped:
      let quad = rig.kind == .quadruped
      let skin: V = rig.kind == .human ? [0.77, 0.5, 0.36] : orange
      let phase = 2 * a
      let age = Float(max(0, tick - rig.impulseTick)) / 120
      let push = rig.impulse * (tick >= rig.impulseTick ? 1 : 0)
      let fallen = abs(push) > 7 ? min(1, max(0, (age - 0.54) * 2)) : 0
      let lean = push * 0.045 * sin(age * 7) * exp(-age * 3) + fallen * 1.45 * (push > 0 ? 1 : -1)
      let step = abs(push) > 2 ? min(1, max(0, (age - 0.2) * 4)) * (push > 0 ? 0.38 : -0.38) : 0
      let origin = V(0.43 * sin(a / 3) + step, 0.04 * abs(sin(phase)), 0)
      func pose(_ x: Float, _ y: Float, _ z: Float) -> V {
        origin + V(x * cos(lean) + y * sin(lean), max(0.08, y * cos(lean) - x * sin(lean)), z)
          * rig.height
      }
      let h = rig.height
      let top: Float = quad ? 1.37 : 1.95
      let front: Float = quad ? 0.85 : 0
      let head = pose(front, top, 0)
      if quad {
        add(RigPart("Spine", pose(0, 0.98, 0), V(1.65, 0.58, 0.6) * h, skin, -lean, .sphere))
        let end = pose(-1.24, 1.36 + 0.15 * sin(phase), 0)
        add(rod("Tail", pose(-0.6, 1, 0), end, 0.1 * h, skin, true))
      } else {
        add(
          RigPart(
            "Torso", pose(0, 1.03, 0), V(repeating: h), blue, -lean,
            mesh: Self.torso))
        add(ball("Neck", pose(0, 1.66, 0), 0.24 * h, dark))
        add(RigPart("Pelvis", pose(0, 1, 0), V(0.5, 0.26, 0.4) * h, dark, -lean, .sphere))
      }
      add(RigPart("Head", head, V(0.52, 0.54, 0.5) * h, skin, -lean, .sphere))
      for s: Float in [-1, 1] {
        let gait = s * sin(phase)
        let blink: Float = cos(a) > 0.99 ? 0.015 : 0.08
        add(
          RigPart(
            "Eye\(s)", pose(front + s * 0.11, top + 0.03, 0.23),
            V(0.079, blink, 0.05) * h, dark, -lean, .sphere))
        for k in 0..<(quad ? 2 : 1) {
          let x: Float = quad ? (k == 0 ? -0.52 : 0.52) : 0.16 * s
          let z: Float = quad ? s * 0.22 : s * 0.09
          let swing = gait * (k == 0 ? 1 : -1)
          let lift = max(0, s * cos(phase) * (k == 0 ? 1 : -1)) * 0.19
          let hip = pose(x, 0.98, z)
          let knee = pose(x + 0.13 * swing + lift, 0.56 + lift * 0.45, z)
          let foot = pose(x + 0.32 * swing, 0.105 + lift, z)
          let key = "\(s).\(k)"
          module {
            rod("Thigh" + key, hip, knee, 0.21 * h, skin, true)
            ball("Knee" + key, knee, 0.17 * h, dark)
            rod("Shin" + key, knee, foot, 0.16 * h, skin, true)
            RigPart("Foot" + key, foot, V(0.32, 0.15, 0.25) * h, dark, -lean)
          }
        }
        if !quad {
          let shoulder = pose(0.34 * s, 1.5, 0)
          let elbow = pose(0.46 * s - 0.12 * gait, 1.18, 0.11)
          let hand = pose(0.5 * s - 0.21 * gait, 0.94 + 0.12 * abs(gait), 0.32)
          module {
            ball("Shoulder\(s)", shoulder, 0.24 * h, blue)
            rod("Biceps\(s)", shoulder, elbow, (0.15 + 0.04 * abs(gait)) * h, skin, true)
            ball("Elbow\(s)", elbow, 0.15 * h, dark)
            rod("Forearm\(s)", elbow, hand, 0.14 * h, skin, true)
            ball("Hand\(s)", hand, 0.18 * h, skin)
          }
        }
      }
    }
  }
}
