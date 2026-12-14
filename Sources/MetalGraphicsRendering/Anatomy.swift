import Foundation
import simd

public enum AnatomyLayer: String, Codable, CaseIterable, Sendable {
  case surface, cutaway, bone, tendon, muscle, fascia, fat, skin
  var color: V3 {
    switch self {
    case .bone: [0.94, 0.81, 0.58]
    case .tendon: [0.76, 0.83, 0.89]
    case .muscle: [0.73, 0.061, 0.042]
    case .fascia: [0.59, 0.75, 0.81]
    case .fat: [1, 0.58, 0.11]
    case .skin, .surface, .cutaway: [0.69, 0.32, 0.18]
    }
  }
}

/// Absolute rest thicknesses in rig units. A section belongs to the span
/// ending at the named frame. Bundles run on opposite sides of the bone.
struct AnatomyProfile: Sendable {
  let bone, muscle, fascia, fat, skin, sliding: Float
  init(radius r: Float) {
    self.init(r * 0.24, r * 0.48, r * 0.05, r * 0.18, r * 0.05, 0.7)
  }
  init(_ b: Float, _ m: Float, _ f: Float, _ a: Float, _ s: Float, _ t: Float) {
    bone = b
    muscle = m
    fascia = f
    fat = a
    skin = s
    sliding = t
  }
  var radius: Float { bone + muscle + fascia + fat + skin }
}

struct TissuePose: Sendable {
  var flex: Float = 1, ext: Float = 1, sleeve: Float = 0, fat: Float = 0, slide: Float = 0,
    dermis: Float = 0
  var shear = V3.zero
  var tension: Float = 0
}

struct TissueDynamics {
  var output = TissuePose()
  private var fatVelocity: Float = 0, slipVelocity: Float = 0, skinVelocity: Float = 0
  private var previous = V3.zero, velocity = V3.zero
  private var shearVelocity = V3.zero
  private var tendon = SIMD2<Float>.zero

  mutating func advance(
    _ d: AnatomyProfile, _ axis: V3, _ center: V3, _ ratio: Float, _ activation: SIMD2<Float>,
    _ pressure: Float, _ parent: Float, _ initial: Bool
  ) {
    if initial {
      self = Self()
      previous = center
    }
    let delta = center - previous
    let acceleration = delta - velocity
    previous = center
    velocity = delta
    // Series elasticity. Fixed contractile volume gives A/A0 = L0/L.
    let stretch = SIMD2<Float>(repeating: max(0, ratio - 1))
    tendon += ((activation * 0.085 + stretch * 0.35) - tendon) * 0.24
    let lengths = simd_clamp(
      SIMD2(repeating: ratio) - activation * 0.22 - tendon, SIMD2(repeating: 0.54),
      SIMD2(repeating: 1.45))
    output.flex = 1 / sqrt(lengths.x)
    output.ext = 1 / sqrt(lengths.y)
    output.tension = max(tendon.x, tendon.y)
    let growth = d.muscle * ((output.flex + output.ext) * 0.5 - 1)
    // Fascia transmits strain along a chain, fat lags and compresses under contact.
    output.sleeve += ((0.87 * growth + 0.13 * parent) - output.sleeve) * 0.62
    let target = output.sleeve - min(d.fat * 0.76, pressure * 0.33)
    fatVelocity = 0.79 * fatVelocity + 0.17 * (target - output.fat)
    output.fat = max(output.sleeve - d.fat * 0.8, output.fat + fatVelocity)
    skinVelocity = 0.68 * skinVelocity + 0.39 * (output.fat - output.dermis)
    output.dermis = max(output.fat - d.skin * 0.7, output.dermis + skinVelocity)
    let slip =
      d.sliding * (d.muscle * (activation.x - activation.y) * 0.21 - dot(axis, acceleration) * 0.8)
    slipVelocity = 0.82 * slipVelocity + 0.16 * (slip - output.slide)
    output.slide = min(d.radius * 0.32, max(-d.radius * 0.32, output.slide + slipVelocity))
    shearVelocity =
      shearVelocity * 0.76 - output.shear * 0.19 - (acceleration - axis * dot(axis, acceleration))
      * d.sliding
    output.shear += shearVelocity
    let limit = d.fat * 0.65
    if length_squared(output.shear) > limit * limit {
      output.shear = normalize(output.shear) * limit
    }
  }
}

/// Reusable closed ring geometry. Only the small matrix palette changes as
/// a layer flexes. The same mesh is used by the rasterizer, rays and bake.
struct AnatomyMesh {
  let cutaway: Bool
  let layer: AnatomyLayer
  let mesh: SceneMesh
  let weights: [SkinWeight]
  let segments: [Int]
  private static let rows = 12, sides = 16
  init(_ layer: AnatomyLayer, _ links: [Link], cutaway: Bool) throws {
    self.cutaway = cutaway
    self.layer = layer
    segments = links.indices.filter {
      links[$0].parent >= 0 && length_squared(links[$0].local.p) > 1e-10
    }
    guard !segments.isEmpty else { throw StudioError.invalid("Anatomy requires at least one bone") }
    var p = [V3]()
    var n = [V3]()
    var uv = [SIMD2<Float>]()
    var ix = [UInt32]()
    var w = [SkinWeight]()
    let copies = layer == .muscle || layer == .tendon ? 2 : 1
    for k in 0..<(segments.count * copies) {
      let base = UInt32(p.count)
      for j in 0...Self.rows {
        let v = Float(j) / Float(Self.rows)
        for i in 0..<Self.sides {
          let u = Float(i) / Float(Self.sides)
          let a = u * 2 * Float.pi
          let normal = V3(cos(a), 0, sin(a))
          let fluting: Float = layer == .muscle ? (i % 2 == 0 ? 1 : 0.97) : 1
          p.append(normal * fluting)
          n.append(normalize(normal + V3(0, (2 * v - 1) * (layer == .muscle ? 0.65 : 0.17), 0)))
          uv.append([u, v])
          let index = k * (Self.rows + 1) + j
          w.append(SkinWeight(index, index, 0))
          if j < Self.rows {
            let a = base + UInt32(j * Self.sides + i)
            let b = base + UInt32(j * Self.sides + (i + 1) % Self.sides)
            let c = a + UInt32(Self.sides)
            let d = b + UInt32(Self.sides)
            ix += [a, c, b, b, c, d]
          }
        }
      }
      let top = base + UInt32(Self.rows * Self.sides)
      for i in 1..<(Self.sides - 1) {
        let a = UInt32(i)
        ix += [base, base + a, base + a + 1, top, top + a + 1, top + a]
      }
    }
    mesh = try SceneMesh(positions: p, normals: n, uv: uv, indices: ix)
    weights = w
  }
  func motion(_ rig: RigSolver) -> VertexMotion {
    var palette = [SkinMatrix]()
    palette.reserveCapacity(weights.count / Self.sides)
    for i in segments {
      let j = rig.links[i].parent
      let start = rig.pose[j].p
      let span = rig.pose[i].p - start
      let axis = length_squared(span) > 1e-12 ? normalize(span) : V3(0, 1, 0)
      let reference = rig.pose[j].q.act(V3(1, 0, 0))
      var z = cross(reference, axis)
      if length_squared(z) < 1e-8 { z = cross(rig.pose[j].q.act(V3(0, 0, 1)), axis) }
      z = normalize(z)
      let x = cross(axis, z)
      let t = rig.tissues[i]
      let d = rig.plan.profiles[i]
      let count = layer == .muscle || layer == .tendon ? 2 : 1
      for side in 0..<count {
        let sign: Float = side == 0 ? 1 : -1
        for row in 0...Self.rows {
          var u = Float(row) / Float(Self.rows)
          if cutaway {
            switch layer {
            case .skin: u *= 0.18
            case .fat: u *= 0.31
            case .fascia: u *= 0.43
            case .muscle: u = 0.12 + 0.68 * u
            default: break
            }
          } else if layer == .muscle {
            u = 0.10 + 0.80 * u
          }
          let curve = max(0, sin(u * Float.pi))
          var center = start + span * u
          var radius = d.bone * (1 + 0.43 * pow(1 - curve, 4))
          let muscle = d.muscle * (0.35 + 0.65 * curve)
          let support = d.bone + muscle + t.sleeve * curve + d.fascia
          switch layer {
          case .bone:
            radius = d.bone * (1 + 0.57 * exp(-pow((curve - 0.22) * 6, 2)))
            if row == 0 || row == Self.rows { radius *= 0.65 }
            center += axis * ((2 * u - 1) * d.bone * 0.42)
          case .tendon, .muscle:
            let belly = max(0, sin((u - 0.10) * Float.pi / 0.8))
            let thickness = side == 0 ? t.flex : t.ext
            radius =
              layer == .tendon
              ? d.muscle * 0.18 / (1 + t.tension)
              : d.muscle * thickness * (0.16 + 0.52 * pow(belly, 0.65))
            center += x * (sign * (d.bone + d.muscle * (0.06 + 0.30 * curve)))
          case .fascia: radius = support
          case .fat:
            radius = support + d.fat + (t.fat - t.sleeve) * curve
            center += t.shear * (curve * 0.75)
          case .skin, .surface, .cutaway:
            radius = support + d.fat + d.skin + (t.dermis - t.sleeve) * curve
            center += (t.shear + axis * t.slide) * curve
          }
          let r = max(0.0001, radius)
          palette.append(
            SkinMatrix(
              simd_float4x4(SIMD4(x * r, 0), SIMD4(axis * r, 0), SIMD4(z * r, 0), SIMD4(center, 1)))
          )
        }
      }
    }
    return VertexMotion(weights: weights, matrices: palette)
  }
}
