import Foundation
import MetalGraphicsPhysics
import simd

public struct SecondaryControls: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case portrait, sleeve }
  public let kind: Kind
  public var perform = true, visible = true, landmarks = false
  public var turn: Float = 0, blink: Float = 0, jaw: Float = 0, smile: Float = 0
  public var gazeX: Float = 0, gazeY: Float = 0, brow: Float = 0
  public var wind: Float = 0, compliance: Float = 1, damping: Float = 1
  /// A cap of simple shapes with ribbons that swing: for the people of a crowd. Others grow hair (`SceneGroom`).
  public internal(set) var cap: Bool?
  /// Whether there is cloth, or ribbons, to work out.
  var drapes: Bool { visible && (kind == .sleeve || cap == true) }
  public init(_ kind: Kind) { self.kind = kind }
  public mutating func neutral() {
    turn = 0
    blink = 0
    jaw = 0
    smile = 0
    gazeX = 0
    gazeY = 0
    brow = 0
    perform = false
  }
  public func pose(_ t: Int) -> Self {
    guard perform && kind == .portrait else { return self }
    var s = self
    let x = Float(t) / 120
    let sweep = smoothStep((x - 0.24) / 1.14) - smoothStep((x - 2.17) / 1.14)
    s.turn = 0.92 * sweep
    s.gazeX =
      0.8 * (smoothStep(x * 3) - smoothStep((x - 1) / 0.42)) - 0.48
      * (smoothStep((x - 2) * 4) - smoothStep(x - 2.31))
    s.gazeY = 0.25 * sweep
    s.smile = smoothStep(x - 0.63) - smoothStep(x - 2.72)
    s.jaw = s.smile * (0.32 + 0.25 * sin(x * 10))
    s.brow = 0.69 * sweep
    s.blink = max(0, 1 - abs(x - 0.6) * 9, 1 - abs(x - 2.4) * 9)
    return s
  }
  func validate(_ g: GeneratorInstance) throws {
    guard g.dynamics != nil,
      kind == .portrait ? g.isBiped : g.definition.geometry.recipe?.source == .arm,
      abs(turn) <= 1.2, (0...1).contains(blink), (0...1).contains(jaw),
      [smile, brow, gazeX, gazeY].allSatisfy({ abs($0) <= 1 }), abs(wind) <= 12,
      (0.1...5).contains(compliance), (0.25...3).contains(damping)
    else {
      throw StudioError.invalid("Invalid face or material controls. Keep muscle drive enabled.")
    }
  }
}
public struct SecondarySample: Sendable {
  public var pose: SecondaryControls
  public var landmarks = [String: SIMD3<Float>]()
  public var stretch: Float = 0, pinError: Float = 0, clearance: Float = 0, speed: Float = 0
  public var slide: Float = 0, slideRate: Float = 0, volumeError: Float = 0, expansion: Float = 0
  public var particles = [SIMD3<Float>]()
  var motion: VertexMotion?
}
private struct Tissue {
  var volume = MuscleVolume()
  var slide: Float = 0, rate: Float = 0, speed: Float = 0
  mutating func step(_ e: MuscleSample, _ pair: TendonPair, _ damping: Float) {
    let ratio = pair.lengths(e).x / pair.rest
    volume.step(lengthRatio: ratio, activation: e.activation.x, velocity: e.speed)
    let target = 0.062 * (1 - ratio) + 0.023 * e.activation.x
    rate += ((target - slide) * 540 - damping * 16 * rate) / 120 - (e.speed - speed) * 0.024
    slide += rate / 120
    speed = e.speed
  }
}
/// Skin the moving shell from the same centerline as the elbow. Distances
/// are in model units, including the arm study's enlarged display scale.
private func shell(_ g: GeneratorInstance, _ angle: Float, _ swell: Float) -> [Frame] {
  let upper = 1.55 * Float(g.overrides["Upper"] ?? 1)
  let girth = Float(g.overrides["Girth"] ?? 1)
  let load = Float(g.overrides["Load"] ?? 0.35)
  var points = [Frame]()
  for i in 0...15 {
    let s = Float(i) * 0.117 - 0.936
    let t = max(0, min(1, (s + 0.44) / 0.88))
    let a = angle * t
    let q = simd_quatf(angle: a, axis: [0, 0, 1])
    var p = V3(upper - 1.55 + s, 0, 0)
    if angle > 1e-4 && t > 0 {
      let r: Float = 0.88 / angle
      p = V3(upper - 1.99 + r * sin(a), r * (1 - cos(a)), 0) + q.act([max(0, s - 0.44), 0, 0])
    }
    let belly = exp(-pow((s / upper + 0.414) * 5.4, 2))
    let upperRadius: Float = 0.183 + 0.128 * smoothStep(-s / 0.69)
    let foreRadius: Float = 0.189 + 0.052 * exp(-pow((s - 0.399) * 3.9, 2))
    let radius = max(upperRadius, foreRadius) * girth + 0.048
    for j in 0..<16 {
      let phase = Float(j) * Float.pi / 8
      let muscle = (0.086 + load * 0.08) * girth * max(0, cos(phase))
      let size = radius + belly * (muscle + swell) + 0.008 * cos(4 * phase + s * 2)
      let n = q.act([0, cos(phase), sin(phase)])
      points.append(Frame(p: p + n * size, q: q))
    }
  }
  return points
}
/// One immutable vertex binding, shared by live and prepared frames.
private struct Garment {
  let mesh: SceneMesh
  var weights = [SkinWeight]()
  init(_ d: ClothPattern) throws {
    if !d.tube {
      mesh = try d.mesh()
      weights = d.weights
      return
    }
    var normals = [V3]()
    var indices = [UInt32]()
    var uv = [SIMD2<Float>]()
    for i in d.rest.indices {
      let j = i % 16
      let phase = Float(j) * Float.pi / 8
      normals.append([0, cos(phase), sin(phase)])
      weights.append(SkinWeight(i, i, 0))
      uv.append([Float(i / 16) / 15, Float(j) / 16])
      if i >= 16 {
        let a = UInt32(i)
        let b = UInt32(i - j + (j + 1) % 16)
        indices += [a - 16, b - 16, a, a, b - 16, b]
      }
    }
    mesh = try SceneMesh(positions: d.rest, normals: normals, uv: uv, indices: indices)
  }
}
final class SecondaryTrack {
  private(set) var controls: SecondaryControls
  private var body: BodyControls?, preview = [ReachKey]()
  // Expression edits do not move collision proxies. Preserve the simulation
  // and immutable mesh when only those channels or the overlay change.
  func retarget(_ c: SecondaryControls) -> Bool {
    guard c.kind == controls.kind, c.drapes == controls.drapes, c.perform == controls.perform,
      c.turn == controls.turn, c.wind == controls.wind, c.damping == controls.damping,
      c.compliance == controls.compliance
    else { return false }
    controls = c
    return true
  }
  func bind(_ body: BodyControls, _ preview: [ReachKey]) {
    guard self.body != body || self.preview != preview else { return }
    self.body = body
    self.preview = preview
    guard !poses.isEmpty else { return }
    poses = []
    states = []
    live = []
    gpu = []
    tissue = Tissue()
    sheet = SheetSolver(pattern)
  }
  private let pattern: ClothPattern, garment: Garment
  private var sheet: SheetSolver
  private var tissue = Tissue()
  private var poses = [[Frame]](), states = [Tissue](), live = [[V3]](), gpu = [V3]()
  var prepared: Bool { !gpu.isEmpty || !controls.drapes }
  var mesh: SceneMesh { garment.mesh }
  init(_ g: GeneratorInstance, _ c: SecondaryControls) throws {
    controls = c
    if c.kind == .portrait {
      pattern = ClothPattern(
        "Hair", 0, 0, [0, 0.065, -0.143], 0.147, 0.4, 14, 12, 0, true, locks: true,
        compliance: c.compliance)
    } else {
      pattern = ClothPattern(
        "Sleeve", 0, 0, .zero, 1, 1, 16, 16, 0, false, wrap: shell(g, 0.91, 0.018).map(\.p),
        compliance: c.compliance)
    }
    sheet = SheetSolver(pattern)
    garment = try Garment(pattern)
  }
  func prepare(_ g: GeneratorInstance, _ sample: (Int) -> BodySample) throws {
    guard !prepared else { return }
    append(g, 720, sample)
    gpu = try MetalCloth.prepare(pattern, poses, wind: controls.wind).0
    live.removeAll()
  }
  private func append(_ g: GeneratorInstance, _ t: Int, _ sample: (Int) -> BodySample) {
    while poses.count <= t {
      let k = poses.count
      let f = sample(k)
      if let e = f.elbow, let pair = f.pair {
        tissue.step(e, pair, controls.damping)
        poses.append(shell(g, e.angle, max(0, tissue.volume.expansion) * 0.34))
      } else if let h = f.sockets["head"], let q = f.rotations["head"] {
        let turn = controls.pose(k).turn
        var joints = [Frame(p: h, q: q * simd_quatf(angle: turn, axis: [0, 1, 0]))]
        joints.append(Frame(p: h + q.act([0, -0.205, 0]), q: q))
        for limb in [BodyLimb.leftArm, .rightArm] {
          if let arm = f.limb(limb) { joints.append(Frame(p: arm.start, q: q)) }
        }
        poses.append(joints)
      } else {
        return
      }
      states.append(tissue)
    }
  }
  func update(
    _ f: inout BodySample, _ g: GeneratorInstance, _ t: Int, _ sample: (Int) -> BodySample
  ) {
    // Long seeks would require hundreds of synchronous CPU steps.
    // Use the same batched path as Prepare and fall back on failure.
    if t - live.count > 40 && !prepared { try? prepare(g, sample) }
    append(g, t, sample)
    guard poses.indices.contains(t) else { return }
    let frame = poses[t]
    let state = states[t]
    var s = SecondarySample(pose: controls.pose(t))
    if pattern.tube {
      s.slide = state.slide
      s.slideRate = state.rate
      s.volumeError = state.volume.volumeError
      s.expansion = state.volume.expansion
      s.landmarks["elbow"] = (frame[128].p + frame[136].p) * 0.5
      s.landmarks["flexor"] = frame[32].p
    } else {
      face(&f, g, &s, frame[0])
    }
    guard controls.drapes else {
      f.secondary = s
      return
    }
    let n = pattern.rest.count
    if gpu.isEmpty {
      while live.count <= t {
        sheet.solve(poses[live.count], controls.wind, live.count)
        live.append(sheet.x)
      }
    }
    func points(_ tick: Int) -> [V3] {
      gpu.isEmpty ? live[tick] : Array(gpu[tick * n..<(tick + 1) * n])
    }
    let x = points(t)
    let old = points(max(0, t - 1))
    s.particles = x
    var palette = [SkinMatrix]()
    palette.reserveCapacity(n)
    s.clearance = Float.greatestFiniteMagnitude
    for i in x.indices {
      let p = x[i]
      s.speed = max(s.speed, distance(old[i], p) * 120)
      if pattern.tube {
        let slip = distance(p, frame[i].p)
        if i < 16 || i >= 240 { s.pinError = max(s.pinError, slip) }
        s.clearance = min(s.clearance, 0.048 - slip)
        let a = i - i % 16
        let across = x[a + (i + 1) % 16] - x[a + (i + 15) % 16]
        let along = x[i < 240 ? i + 16 : i] - x[i >= 16 ? i - 16 : i]
        let normal = cross(across, along)
        let q =
          length_squared(normal) > 1e-10
          ? simd_quatf(from: garment.mesh.normals[i], to: normalize(normal)) : frame[i].q
        palette.append(skinPose(pattern.rest[i], p, q))
      } else {
        if i < pattern.cols {
          let root = frame[0].p + frame[0].q.act(pattern.rest[i])
          s.pinError = max(s.pinError, distance(root, p))
        } else {
          for joint in frame { s.clearance = min(s.clearance, distance(p, joint.p) - 0.145) }
        }
        palette.append(skinPose(pattern.rest[i], p, identityQ))
      }
    }
    for e in pattern.edges
    where abs(e.a - e.b) == pattern.cols
      || (pattern.tube && e.a / 16 == e.b / 16 && (abs(e.a - e.b) == 1 || abs(e.a - e.b) == 15))
    {
      s.stretch = max(s.stretch, distance(x[e.a], x[e.b]) / e.length - 1)
    }
    s.motion = VertexMotion(weights: garment.weights, matrices: palette)
    f.secondary = s
  }
}
