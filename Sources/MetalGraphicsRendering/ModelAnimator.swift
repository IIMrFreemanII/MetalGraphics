import Foundation
import MetalGraphicsPhysics
import simd

/// A cached binding from welded cage attributes to seam-split render
/// vertices. A moving frame updates only the small skinning palette.
public final class ModelAnimator {
  public private(set) var generator: GeneratorInstance
  public let meshID: UUID
  private var weights = [SkinWeight]()
  private var fingerWeights = [SkinWeight]()
  private(set) var fingers = [FingerAxis]()
  private(set) var fingerRigs = [FingerRig]()
  private var articulatedWeights = [SkinWeight]()
  private var mapped: SceneMesh?
  private var ramp: SceneImage?
  private var bodyRig: BodyRig?
  private var solver: RigidWorld?
  private var elbow: ElbowTrack?
  private var animal: Quadruped?
  private(set) var secondary: SecondaryTrack?
  private(set) var active: ActiveBody?
  var limbPose: (Int, BodySample, LimbContactReport, [SkinMatrix])?
  public func limbReport(at t: Int) -> LimbContactReport {
    if let pose = limbPose, pose.0 == t { return pose.2 }
    return LimbContactReport()
  }
  func drive(_ route: CrowdRoute) { active?.route = route }
  func pathPosition(_ t: Int) -> V3 { base(t, generator.body ?? BodyControls(), []).root }
  private var preparedAnimal: [BodySample] = []
  public private(set) var sample = BodySample()
  public var prepared: Bool {
    (secondary?.prepared ?? true)
      && (active?.prepared ?? elbow?.prepared ?? !preparedAnimal.isEmpty)
  }

  private var upper: Float = 0, angle: Float = 0
  private let samples = 24
  public var motorEnabled: Bool { solver != nil || elbow != nil }
  /// Immutable render binding shared by crowd leads and featured walkers.
  /// Each actor retains private muscles, face controls and guide history.
  struct WalkerBinding: Sendable {
    let generator: GeneratorInstance, meshID: UUID, rig: BodyRig
    let fingerWeights: [SkinWeight], fingers: [FingerAxis]
    let fingerRigs: [FingerRig]
    let weights: [SkinWeight], mapped: SceneMesh?, ramp: SceneImage?
    init(_ source: ModelAnimator) throws {
      guard let body = source.bodyRig else { throw GeometryInputError.points }
      generator = source.generator
      meshID = source.meshID
      rig = body
      fingerWeights = source.fingerWeights
      fingers = source.fingers
      fingerRigs = source.fingerRigs
      weights = source.weights
      mapped = source.mapped
      ramp = source.ramp
    }
  }
  init(walker b: WalkerBinding, receiver: ActiveBody? = nil) throws {
    generator = b.generator
    meshID = b.meshID
    fingerWeights = b.fingerWeights
    fingers = b.fingers
    fingerRigs = b.fingerRigs
    weights = b.weights
    mapped = b.mapped
    ramp = b.ramp
    bodyRig = b.rig
    if let receiver {
      active = receiver
      generator.dynamics = receiver.settings
      generator.secondary?.neutral()
      generator.secondary?.gazeY = -0.58
      generator.secondary?.gazeX = 0.18
    } else {
      active = try ActiveBody(b.rig, b.generator.dynamics ?? BodyDynamics())
    }
    secondary = try generator.secondary.map { try SecondaryTrack(generator, $0) }
  }
  public init(_ object: SceneObject) throws {
    guard let instance = object.generator, let mesh = object.mesh else {
      throw GeometryInputError.points
    }
    generator = instance
    try instance.validate()
    secondary = try instance.secondary.map { try SecondaryTrack(instance, $0) }
    meshID = mesh.id
    let geometry = instance.definition.geometry
    let info = try geometry.parameters(instance.overrides)
    let params = Dictionary(
      uniqueKeysWithValues: info.map { ($0.name!, Float(instance.overrides[$0.name!] ?? $0.value)) }
    )
    let model = try geometry.buildModel(overrides: instance.overrides)
    let coords = try model.values(.uv)
    let study = instance.study ?? .surface
    let regions = try model.values(.region)
    let mask = model.data.scalars["point.elbowWeight"] ?? []
    let strain = try model.values(AttributeKey<PointDomain, Float>.strain)
    let driven = instance.driven == true
    if driven || (instance.dynamics != nil && geometry.recipe?.source == .arm) {
      guard geometry.recipe?.source == .arm, mask.count == model.surface.points.count else {
        throw GeometryInputError.points
      }
      upper = params["Upper"]! * 1.55
      angle = params["Bend"]! * .pi / 180
      if let c = instance.dynamics {
        elbow = try elbowTrack(c)
      } else {
        let length = params["Forearm"]! * 1.38 + 0.32
        let mass = 1 + params["Load"]! * 3
        let q = simd_quatf(angle: angle, axis: [0, 0, 1])
        let pivot = RigidBody(shape: .sphere(0.05), settings: RigidSettings(mass: 0))
        var link = RigidBody(
          shape: .box(half: [length * 0.5, 0.13, 0.13]), position: q.act([length * 0.5, 0, 0]),
          rotation: q, settings: RigidSettings(mass: mass))
        link.settings.joints = [
          RigidJoint(
            target: pivot.id, kind: .hinge, anchor: [-length * 0.5, 0, 0], lower: -angle,
            upper: 135 * Float.pi / 180 - angle)
        ]
        // A repeatable lift every two seconds. The loaded link falls under
        // gravity. The same applied impulse lifts a heavier link less.
        for tick in [72, 312, 552] {
          link.settings.impulses.append(
            RigidImpulse(tick: tick, impulse: [0, 6.6, 0], lever: [length * 0.45, 0, 0]))
        }
        solver = try RigidWorld([link, pivot])
      }
    }
    var uv = mesh.uv
    var consumed = 0
    var binding = [SkinWeight]()
    var digitBinding = [Int: SkinWeight]()
    if instance.isBiped {
      fingers = FingerAxis.guides(model)
      if fingers.count == 10 {
        let offset = instance.secondary == nil ? 13 : 17
        for j in fingers.indices {
          guard let column = model.data.scalars["point.digit.\(j)"] else { continue }
          for i in column.indices where column[i] > 0.001 {
            if column[i] > (digitBinding[i]?.factors.y ?? 0) {
              digitBinding[i] = SkinWeight(j < 5 ? 3 : 6, offset + j, min(1, column[i]))
            }
          }
        }
      }
    }
    let skinned = instance.isBiped || instance.isQuadruped
    if skinned {
      if instance.isBiped {
        let rig = try BodyRig(instance)
        bodyRig = rig
        fingerRigs = fingers.enumerated().map { i, axis in
          let arm: BodyLimb = i < 5 ? .leftArm : .rightArm
          return FingerRig(axis, arm: rig.rest(arm), side: arm.side, thumb: i % 5 == 4)
        }
        if let c = instance.dynamics { active = try ActiveBody(rig, c) }
      } else {
        animal = Quadruped(params)
      }
      let columns = try (0..<(instance.isBiped ? 13 : Quadruped.bones)).map {
        try model.values(AttributeKey<PointDomain, Float>("point.bone.\($0)"))
      }
      let muscle = try model.values(AttributeKey<PointDomain, Float>.activation)
      for i in model.surface.points.indices {
        var weight = SkinWeight(0, 0, 0, muscle[i])
        weight.factors = .zero
        var k = 0
        for j in columns.indices where columns[j][i] > 0 {
          guard k < 4 else { throw GeometryInputError.points }
          weight.joints[k] = UInt32(j)
          weight.factors[k] = columns[j][i]
          k += 1
        }
        guard k > 0 else { throw GeometryInputError.points }
        weight.factors /= weight.factors.sum()
        if let rig = bodyRig, secondary != nil {
          weight = SecondaryTrack.mask(model.surface.points[i], rig, weight)
        }
        binding.append(weight)
      }
    }
    if instance.animated { weights = Array(repeating: SkinWeight(0, 0, 0), count: uv.count) }
    if !digitBinding.isEmpty { fingerWeights = weights }
    // Walk triangles in face order. Triangulation can rotate a triangle,
    // so resolve the face's corner by its unique UV within the chart.
    var start = 0
    for (face, ids) in model.surface.primitives.enumerated() {
      guard consumed + (ids.count - 2) * 3 <= mesh.indices.count else {
        throw GeometryInputError.topology
      }
      for _ in 0..<((ids.count - 2) * 3) {
        let j = Int(mesh.indices[consumed])
        consumed += 1
        guard let corner = ids.indices.first(where: { coords[start + $0] == mesh.uv[j] }) else {
          throw GeometryInputError.topology
        }
        let i = ids[corner]
        if skinned {
          weights[j] = binding[i]
          if !fingerWeights.isEmpty { fingerWeights[j] = digitBinding[i] ?? binding[i] }
        }
        if driven || elbow != nil {
          let t = min(1, max(0, mask[i])) * Float(samples)
          var muscle: Float = 0
          if elbow != nil && t < 1 {
            let p = model.surface.points[i]
            let u = (p.x + 1.55) / upper
            muscle = exp(-pow((u - 0.55) * 6, 2)) * (0.38 + 0.62 * min(1, abs(p.y) * 4))
          }
          weights[j] = SkinWeight(Int(t), min(samples, Int(t) + 1), t - Float(Int(t)), muscle)
        }
        var level: Float = 0
        switch study {
        case .surface:
          if let r = bodyRig, secondary != nil {
            let p = model.surface.points[i]
            let region = Int(regions[face].rounded())
            let exposed =
              region == 1 || region == 4 || region == 7
              || (region == 0 && p.y > r.hip + 0.58 * r.torso)
            let trousers = region >= 8 || (region == 0 && p.y < r.hip + 0.09 * r.torso)
            uv[j] = [
              exposed ? 0.125 : trousers ? 0.375 : p.y > r.shoulder + 0.025 ? 0.875 : 0.625, 0.5,
            ]
          }
          continue
        case .uv:
          let cell = mesh.uv[j]
          uv[j] = cell
          continue
        case .weights:
          level =
            skinned ? 2 * (1 - binding[i].factors.max()) : (mask.isEmpty ? 0 : mask[i])
        case .regions:
          level =
            regions[face]
            / max(
              1, skinned ? (instance.isBiped ? 13 : 21) : (geometry.recipe?.source == .arm ? 7 : 1))
        case .strain: level = 0.5 + strain[i] * 1.4
        }
        uv[j] = [0.01 + 0.98 * min(1, max(0, level)), 0.5]
      }
      start += ids.count
    }
    guard consumed == mesh.indices.count else { throw GeometryInputError.topology }
    if study == .surface && bodyRig != nil && secondary != nil {
      let palette: [SIMD4<Float16>] = [
        [0.612, 0.247, 0.125, 1], [0.021, 0.041, 0.089, 1], [0.008, 0.227, 0.238, 1],
        [0.013, 0.098, 0.135, 1],
      ]
      ramp = try SceneImage(width: 4, height: 1, pixels: palette.withUnsafeBytes { Data($0) })
      mapped = try SceneMesh(
        positions: mesh.positions, normals: mesh.normals, uv: uv, indices: mesh.indices, inner: mesh.inner)
    } else if study != .surface {
      let h = study == .uv ? 256 : 1
      var pixels = [SIMD4<Float16>]()
      for y in 0..<h {
        for x in 0..<256 {
          let t = Float(x) / 255
          let c: SIMD3<Float>
          if study == .uv {
            c = ((x / 8 + y / 8) % 2 == 0) ? [0.08, 0.14, 0.21] : [0.9, 0.92, 0.93]
          } else {
            let a = SIMD3<Float>(0.018, 0.047, 0.35)
            let b = SIMD3<Float>(0.07, 0.85, 0.65)
            let z = SIMD3<Float>(1, 0.067, 0.01)
            c = t < 0.5 ? a + (b - a) * (t * 2) : b + (z - b) * ((t - 0.5) * 2)
          }
          pixels.append([Float16(c.x), Float16(c.y), Float16(c.z), 1])
        }
      }
      ramp = try SceneImage(width: 256, height: h, pixels: pixels.withUnsafeBytes { Data($0) })
      mapped = try SceneMesh(
        positions: mesh.positions, normals: mesh.normals, uv: uv, indices: mesh.indices, inner: mesh.inner)
    }
  }
  private func elbowTrack(_ c: BodyDynamics) throws -> ElbowTrack {
    let fore = Float(generator.overrides["Forearm"] ?? 1)
    let pair = try TendonPair(
      upper: upper * 0.197, lower: (fore * 1.38 + 0.32) * 0.197, handLoad: c.load,
      radius: c.routing, force: c.force, passive: c.passive)
    return try ElbowTrack(
      pair, start: min(angle, pair.limit), excitation: [c.flex, c.extend], impulse: c.impulse,
      tick: c.tick)
  }
  /// Keep the expensive seam mapping on control, take and attachment edits.
  public func reuse(_ object: SceneObject) throws -> Bool {
    guard let g = object.generator, meshID == object.mesh?.id, g.definition == generator.definition,
      g.overrides == generator.overrides, g.study == generator.study, g.driven == generator.driven,
      g.secondary?.kind == generator.secondary?.kind
    else { return false }
    if g != generator { limbPose = nil }
    if g.dynamics != generator.dynamics {
      if let rig = bodyRig {
        active = try g.dynamics.map { try ActiveBody(rig, $0) }
      } else if animal != nil {
        preparedAnimal.removeAll()
      } else if let c = g.dynamics, elbow != nil {
        elbow = try elbowTrack(c)
      } else {
        return false
      }
    }
    if let c = g.secondary,
      g.body != generator.body || g.dynamics != generator.dynamics
        || (c != generator.secondary && secondary?.retarget(c) != true)
    {
      secondary = try SecondaryTrack(g, c)
    }
    generator = g
    return true
  }
  public func prepare() throws {
    try solver?.prepare()
    try elbow?.prepareMetal()
    try active?.prepare(generator.body ?? BodyControls())
    secondary?.bind(generator.body ?? BodyControls(), [])
    try secondary?.prepare(generator) { self.base($0, generator.body ?? BodyControls(), []) }
    if let animal {
      let c = generator.dynamics ?? BodyDynamics()
      preparedAnimal = try animal.prepare(c)
    }
  }
  public func inspect(at tick: Int, controls: BodyControls? = nil, preview: [ReachKey] = [])
    -> BodySample
  {
    let t = min(720, max(0, tick))
    let c = controls ?? generator.body ?? BodyControls()
    var f: BodySample
    if let pose = limbPose, pose.0 == t { f = pose.1 } else { f = base(t, c, preview) }
    secondary?.bind(c, preview)
    secondary?.update(&f, generator, t) { self.base($0, c, preview) }
    f.prepared = prepared
    return f
  }
  private func base(_ t: Int, _ c: BodyControls, _ preview: [ReachKey]) -> BodySample {
    if let active { return active.sample(t, c, preview) }
    var f = BodySample()
    if let animal {
      f =
        preparedAnimal.isEmpty
        ? animal.evaluate(generator.dynamics ?? BodyDynamics(), t) : preparedAnimal[t]
    } else if let e = elbow?.sample(t), let pair = elbow?.pair {
      f.elbow = e
      f.pair = pair
      f.angles = [e.angle]
      f.torques = [pair.torque(e)]
      f.bulges = [pair.bulge(e)]
      f.activations = [e.activation]
      f.response = "muscle"
    } else if let rig = bodyRig {
      f.palette = rig.palette(c, at: t, preview: preview)
      if c.walk {
        for limb in [BodyLimb.leftLeg, .rightLeg] {
          let sole = rig.pose(limb, c, at: t, preview: preview).end - V3(0, 0.112, 0)
          f.feet.append(sole)
          f.contacts.append(sole.y < 0.005)
        }
      }
      if generator.props != nil {
        let offset = rig.offset(c, at: t)
        f.socket("head", V3(0, rig.hip + 0.637 * rig.torso + 0.14 * rig.head, 0) + offset)
        f.socket("back", V3(0, rig.hip + 0.32 * rig.torso, -0.113) + offset)
        for limb in [BodyLimb.leftArm, .rightArm] {
          let arm = rig.pose(limb, c, at: t, preview: preview)
          let q = simd_quatf(from: rig.rest(limb), to: normalize(arm.end - arm.mid))
          f.socket(
            limb == .leftArm ? "leftHand" : "rightHand", arm.end + q.act(rig.rest(limb) * 0.081), q)
        }
      }
    }
    f.prepared = prepared
    return f
  }
  public func angle(at tick: Int) throws -> Float {
    if let e = elbow?.sample(tick) { return e.angle }
    guard let solver else { return angle }
    let q = try solver.evaluate(at: tick).bodies[0].rotation
    return 2 * atan2(q.imag.z, q.real)
  }
  /// Expand the single-digit mask only when a character first uses a
  /// three-joint hand pose. The resulting buffer stays fixed across frames.
  private func articulate(_ mesh: SceneMesh, _ left: [V3]?, _ right: [V3]?) throws -> VertexMotion {
    let offset = sample.palette.count
    guard fingerRigs.count == 10, fingerWeights.count == mesh.positions.count,
      offset == (generator.secondary == nil ? 13 : 17)
    else { throw StudioError.invalid("An articulated hand requires a generated biped binding.") }
    if articulatedWeights.isEmpty {
      articulatedWeights = fingerWeights
      for i in fingerWeights.indices {
        let mask = fingerWeights[i]
        let j = Int(mask.joints.y) - offset
        guard fingerRigs.indices.contains(j) else { continue }
        articulatedWeights[i] = fingerRigs[j].weight(
          mesh.positions[i], palm: mask, offset: offset + j * 3)
      }
    }
    var palette = sample.palette
    palette.reserveCapacity(offset + 30)
    for side in 0..<2 {
      let hand = sample.palette[side == 0 ? 3 : 6]
      guard let curls = side == 0 ? left : right else {
        palette.append(contentsOf: repeatElement(hand, count: 15))
        continue
      }
      let rotation = simd_quatf(
        simd_float3x3(hand.rotate([1, 0, 0]), hand.rotate([0, 1, 0]), hand.rotate([0, 0, 1])))
      for j in 0..<5 {
        let curl = curls.indices.contains(j) ? curls[j] : .zero
        fingerRigs[side * 5 + j].append(hand, rotation: rotation, curl: curl, to: &palette)
      }
    }
    return VertexMotion(weights: articulatedWeights, matrices: palette)
  }

  /// Optional hand arrays are ordered index, middle, ring, little, thumb.
  /// Each vector contains joint flexion in radians, proximal to distal.
  public func apply(
    _ object: inout SceneObject, at tick: Int, display: Bool = true, controls: BodyControls? = nil,
    preview: [ReachKey] = [], leftCurl: [SIMD3<Float>]? = nil, rightCurl: [SIMD3<Float>]? = nil
  ) throws {
    if display || (generator.secondary != nil && (generator.study ?? .surface) == .surface),
      let mapped
    {
      object.mesh = mapped
      object.material = SceneMaterial(baseColor: .one, roughness: 0.64)
      object.material.baseMap = ramp
    }
    sample = inspect(at: tick, controls: controls, preview: preview)
    if !sample.palette.isEmpty {
      if leftCurl != nil || rightCurl != nil, let mesh = object.mesh {
        object.deformation = try articulate(mesh, leftCurl, rightCurl)
      } else if let solved = limbPose, solved.0 == tick, solved.3.count == 10,
        !fingerWeights.isEmpty,
        sample.palette.count == (generator.secondary == nil ? 13 : 17)
      {
        object.deformation = VertexMotion(
          weights: fingerWeights, matrices: sample.palette + solved.3)
      } else {
        object.deformation = VertexMotion(weights: weights, matrices: sample.palette)
      }
      return
    }
    guard solver != nil || elbow != nil else { return }
    let target = try angle(at: tick)
    var matrices = [SkinMatrix]()
    for k in 0...samples {
      let t = Float(k) / Float(samples)
      func pivot(_ theta: Float) -> SIMD3<Float> {
        let h = upper - 1.55 - 0.44
        if abs(theta) < 1e-4 { return [h + 0.88 * t, 0, 0] }
        let r: Float = 0.88 / theta
        return [h + r * sin(t * theta), r * (1 - cos(t * theta)), 0]
      }
      let q = simd_quatf(angle: t * (target - angle), axis: [0, 0, 1])
      var m = simd_float4x4(q)
      m.columns.3 = SIMD4(pivot(target) - q.act(pivot(angle)), 1)
      if let s = sample.secondary {
        matrices.append(SkinMatrix(m, 0.34 * s.expansion, V3(s.slide, 0, 0)))
      } else {
        matrices.append(SkinMatrix(m, (sample.bulges.first ?? 0) * 0.49))
      }
    }
    object.deformation = VertexMotion(weights: weights, matrices: matrices)
  }
}
