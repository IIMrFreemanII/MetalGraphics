import Foundation
import MetalGraphicsPhysics
import simd

private typealias Q = simd_quatf
private let up = V3(0, 1, 0)
private enum BotanicalMesh {
  // A folded, tapered blade with a raised midrib. Y is the growth axis.
  static let blade: SceneMesh? = {
    var p = [V3]()
    var idx = [UInt32]()
    for i in 0...12 {
      let u = Float(i) / 12
      let w = max(0.006, sin(u * Float.pi) * 0.48) * (1.1 - 0.3 * u)
      for j in 0..<10 {
        let a = Float(j) * Float.pi / 5
        let x = w * cos(a)
        p.append([x, u - 0.5, 0.13 * sin(3.8 * u) - 0.21 * abs(x) + 0.064 * w * sin(a)])
        if i > 0 {
          let k = UInt32(i * 10 + j)
          let l = UInt32(i * 10 + (j + 1) % 10)
          idx += [k - 10, k, l, l, l - 10, k - 10]
        }
      }
    }
    return try? SceneMesh(positions: p, indices: idx)
  }()
  static let pot = try? Geometry(
    surface: PolygonSurface.loft([
      [0.252, 0, 0.252], [0.269, 0.019, 0.269], [0.354, 0.42, 0.354], [0.371, 0.438, 0.371],
      [0.371, 0.48, 0.371], [0.36, 0.492, 0.36], [0.31, 0.493, 0.31],
    ])
  ).mesh()
}
public struct BranchSample: Sendable {
  public let index: Int
  public let base, tip, rest: SIMD3<Float>
  public let fraction, twist: Float
}
extension FlexTrack {
  public func branches(at tick: Int) -> [BranchSample] {
    let f = sample(tick)
    func random(_ i: Int) -> Float {
      var x = UInt32(controls.seed) &+ UInt32(i) &* 0x9e37_79b9
      x ^= x >> 16
      x &*= 0x7feb_352d
      x ^= x >> 15
      x &*= 0x846c_a68b
      x ^= x >> 16
      return Float(x & 65535) / 65535
    }
    var branches = [BranchSample]()
    branches.reserveCapacity(16)
    for i in 0..<16 {
      let u = Float(i) / 16
      let height = min(f.age * 1.34, 0.12 + u * 0.93)
      let fixed = V3(0.064 * sin(7 * height), 0.47 + 1.82 * height, 0.047 * sin(5 * height))
      let fraction = smoothStep((f.age - 0.085 - u * 0.702) / 0.21)
      let driver = branch(i, tick)
      let base = fixed + V3(f.bend, 0, 0.15 * f.bend) * height * height * 1.68
      let azimuth = Float(i) * 2.39996 + random(i * 2) * 0.83
      let radial = V3(cos(azimuth), 0, sin(azimuth))
      let len = (0.66 - 0.28 * u) * (0.72 + 0.4 * random(2 * i + 1)) * fraction
      let delta = normalize(radial + up * (0.29 + u * 0.57)) * len
      let q = Q(angle: -driver.x, axis: [0, 0, 1]) * Q(angle: driver.y, axis: up)
      branches.append(
        BranchSample(
          index: i, base: base, tip: base + q.act(delta), rest: fixed + delta,
          fraction: fraction, twist: driver.z + driver.w))
    }
    return branches
  }
}
extension RigPose {
  private mutating func span(_ name: String, _ p: V3, _ end: V3, _ radius: Float, _ color: V3) {
    let d = end - p
    let q = length_squared(d) > 1e-9 ? Q(from: V3(0, 0, 1), to: normalize(d)) : identityQ
    add(
      RigPart(
        name, (p + end) / 2, [radius, radius, max(0.001, length(d) + 0.002)], color,
        mesh: MachineMeshes.disc), orientation: q, metal: 0.04, roughness: 0.61)
  }
  mutating func drawPlant(_ track: FlexTrack, _ tick: Int) {
    let branches = track.branches(at: tick)
    let bark = V3(0.32, 0.23, 0.098)
    add(
      RigPart("Stoneware", .zero, .one, [0.77, 0.335, 0.21], mesh: BotanicalMesh.pot),
      roughness: 0.63)
    add(RigPart("Soil", [0, 0.493, 0], [0.628, 0.04, 0.628], [0.17, 0.103, 0.083], 0, .sphere))
    var previous = V3(0, 0.465, 0)
    for b in branches {
      let i = b.index
      let t = Float(i) / 16
      let name = "Branch.\(i)"
      span("Stem.\(i)", previous, b.base, 0.049 - 0.026 * t, bark)
      previous = b.base
      let delta = b.tip - b.base
      let elbow = b.base + 0.54 * delta - up * 0.055 * b.fraction
      let width = max(0.001, (0.027 - 0.011 * t) * b.fraction)
      span(name, b.base, elbow, width, bark)
      span(name + ".shoot", elbow, b.tip, width * 0.68, [0.26, 0.35, 0.09])
      let axis = length_squared(delta) > 1e-8 ? normalize(delta) : up
      let right = normalize(cross(axis, abs(axis.y) > 0.98 ? V3(0, 0, 1) : up))
      for j in 0..<7 {
        let u = Float(j) / 6
        let side: Float = j == 6 ? 0 : j % 2 == 0 ? -1 : 1
        let p = elbow + (b.tip - elbow) * u
        let v = normalize(axis * (0.44 + 0.55 * u) + up * (0.41 - 0.24 * u) + right * side * 0.93)
        let size = max(
          0.001,
          (0.24 + 0.12 * sin(Float(i * 41 + j * 5))) * (1 - 0.22 * t)
            * smoothStep((b.fraction - 0.36 * u) / 0.64))
        let q = Q(angle: b.twist + side * 0.35, axis: v) * Q(from: up, to: v)
        let shade = Float((j + 2 * i) % 5) / 4
        let color =
          V3(0.118, 0.367, 0.173) + V3(0.22, 0.28, 0.104) * shade + V3(0.19, 0.09, 0.023) * u * t
        add(
          RigPart(
            name + ".leaf.\(j)", p + v * size * 0.45, [size * 0.49, size, size * 0.68], color,
            mesh: BotanicalMesh.blade), orientation: q, metal: 0, roughness: 0.59)
      }
    }
  }
  mutating func drawCable(_ track: FlexTrack, _ tick: Int) {
    let f = track.sample(tick)
    let steel = V3(0.145, 0.215, 0.28)
    let orange = V3(0.95, 0.376, 0.119)
    let y: Float = 1.57
    let mid = V3(0, y - f.displacement, 0)
    add(RigPart("Bench", [0, 0.047, 0], [2.81, 0.094, 0.64], steel, mesh: MachineMeshes.block))
    for sign: Float in [-1, 1] {
      let id = sign < 0 ? "Left" : "Right"
      let anchor = V3(1.12 * sign, y, 0)
      let tip = V3(anchor.x, 0.085, 0)
      span(id + " post", tip, anchor, 0.129, steel)
      span(id + " foot", tip, tip + up * 0.08, 0.27, orange)
      add(RigPart(id + " pin", anchor, [0.235, 0.235, 0.192], orange, mesh: MachineMeshes.disc))
      var prior = anchor
      for i in 1...12 {
        let point = track.cable(i, tick)
        let p = anchor + V3(-sign * point.x, point.y, point.z)
        span(id + " cord.\(i)", prior, p, 0.041, i % 3 == 0 ? orange : V3(0.94, 0.84, 0.65))
        let d = normalize(p - prior)
        let thread =
          Q(angle: sign * Float(i) * 0.88 + point.w, axis: d).act(normalize(cross(d, up)))
          * 0.019
        span(id + " twist.\(i)", prior + thread, p + thread, 0.009, steel)
        prior = p
      }
    }
    let q = Q(angle: f.rotation, axis: up)
    span("Hook", mid, mid - up * 0.18, 0.06, steel)
    add(RigPart("Coupler", mid, [0.143, 0.143, 0.143], steel, 0, .sphere))
    let load = mid - up * 0.276
    add(
      RigPart("Carriage", load, [0.392, 0.267, 0.268], orange, mesh: MachineMeshes.block),
      orientation: q)
    add(
      RigPart("Band", load, [0.096, 0.279, 0.28], steel, mesh: MachineMeshes.block), orientation: q)
  }
}
