import Foundation
import simd

/// The same guide positions define the branch holes, rest joints, skin
/// palette and foot planner. X runs from the tail towards the muzzle.
struct Quadruped {
  typealias V = SIMD3<Float>
  static let bones = 21
  let spine, legs, width, tail: Float
  init(_ p: [String: Float]) {
    spine = p["Spine"] ?? 1
    legs = p["Legs"] ?? 1
    width = p["Width"] ?? 1
    tail = p["Tail"] ?? 1
  }
  var y: Float { 0.115 + 0.63 * legs }
  var head: V { [0.57 * spine, y + 0.215, 0] }
  func hip(_ i: Int) -> V {
    [(i < 2 ? 0.36 : -0.36) * spine, y, (i % 2 == 0 ? 0.133 : -0.133) * width]
  }
  func tailBase(_ i: Int) -> V {
    [-0.53 * spine - Float(i) * 0.17 * tail, y + 0.097 + Float(i) * 0.052, 0]
  }
  func surface() throws -> SurfaceModel {
    var p = [V]()
    var polygons = [[Int]]()
    var groups = [String: [UInt64]]()
    var regions = [Float]()
    var weights = Array(repeating: [Float](), count: Self.bones)
    var mask = [Float]()
    func vertex(_ v: V, _ bone: Int, _ label: String, _ belly: Float = 0) -> Int {
      let id = p.count
      p.append(v)
      groups[label, default: []].append(UInt64(id))
      mask.append(belly)
      for k in weights.indices { weights[k].append(k == bone ? 1 : 0) }
      return id
    }
    func face(_ ids: [Int], _ region: Int) {
      polygons.append(ids)
      regions.append(Float(region))
    }
    func connect(_ a: [Int], _ b: [Int], _ region: Int) {
      for i in a.indices {
        let j = (i + 1) % a.count
        face([a[i], a[j], b[j], b[i]], region)
      }
    }
    func cap(_ a: [Int], _ center: Int, _ region: Int) {
      for i in Swift.stride(from: 0, to: a.count, by: 2) {
        face([a[i], a[i + 1], a[(i + 2) % a.count], center], region)
      }
    }
    var rows = [[Int]]()
    // Axial profile with a continuous tail, haunch, ribs, neck, skull and snout.
    func section(
      _ x: Float, _ h: Float, _ r: Float, _ z: Float, _ bone: Int, _ name: String, _ row: Int = -1
    ) {
      var ring = [Int]()
      for j in 0..<24 {
        let hole =
          ((4...6).contains(row) || (12...14).contains(row))
          && ((8...10).contains(j) || (14...16).contains(j))
        let a = Float(j) * Float.pi / 12
        ring.append(hole ? -1 : vertex([x, y + h + r * cos(a), z * sin(a)], bone, name))
      }
      if let last = rows.last {
        for i in 0..<24 {
          if ((4...7).contains(row) || (12...15).contains(row))
            && ((7...10).contains(i) || (13...16).contains(i))
          {
            continue
          }
          let j = (i + 1) % 24
          face([last[i], last[j], ring[j], ring[i]], bone)
        }
      }
      rows.append(ring)
    }
    for k in (0...12).reversed() {
      let u = Float(k) / 12
      let r: Float = 0.051 + 0.039 * sin(u * Float.pi) - 0.044 * pow(u, 7)
      section(-0.53 * spine - u * 0.68 * tail, 0.097 + u * 0.208, r, r, 5 + min(3, k / 3), "Tail")
    }
    cap(rows[0].reversed(), vertex(tailBase(4) - V(0.012, 0, 0), 8, "Tail"), 8)
    for i in 0...18 {
      let x: Float =
        i < 3
        ? [-0.515, -0.49, -0.465][i] : i > 15 ? [0.465, 0.49, 0.51][i - 16] : Float(i - 9) * 0.09
      let u: Float = i < 3 ? [0.46, 0.76, 0.9][i] : i > 15 ? [0.95, 0.84, 0.76][i - 16] : 1
      let rib = exp(-pow((x - 0.29) * 6, 2))
      let r = (0.193 + 0.048 * rib) * u
      let h: Float = i < 3 ? [0.071, 0.036, 0.009][i] : max(0, x - 0.26) * 0.57
      section(x * spine, h, r, 0.202 * width * u, i < 8 ? 0 : i < 11 ? 1 : 2, "Spine", i)
    }
    let faceProfile: [(Float, Float, Float, Float)] = [
      (-0.045, 0.17, 0.155, 0.15), (-0.02, 0.205, 0.153, 0.151), (0.017, 0.244, 0.17, 0.17),
      (0.088, 0.258, 0.196, 0.187), (0.158, 0.25, 0.187, 0.18), (0.22, 0.228, 0.152, 0.15),
      (0.251, 0.194, 0.102, 0.12), (0.307, 0.181, 0.08, 0.099), (0.361, 0.187, 0.059, 0.076),
    ]
    for (k, s) in faceProfile.enumerated() {
      section((0.57 + s.0) * spine, s.1, s.2, s.3, k < 2 ? 3 : 4, "Head")
    }
    cap(rows.last!, vertex(head + V(0.375 * spine, -0.028, 0), 4, "Head"), 4)
    for i in 0..<4 {
      let k = 13 + (i < 2 ? 11 : 3)
      let j = i % 2 == 0 ? 7 : 13
      var previous = [Int]()
      for d in 0..<4 { previous.append(rows[k][j + d]) }
      for d in 0..<4 { previous.append(rows[k + d][j + 4]) }
      for d in 0..<4 { previous.append(rows[k + 4][j + 4 - d]) }
      for d in 0..<4 { previous.append(rows[k + 4 - d][j]) }
      let base = hip(i)
      let bone = 9 + 3 * i
      let label = ["Front.L", "Front.R", "Rear.L", "Rear.R"][i]
      let sections: [(Float, Float, Float, Float)] = [
        (0.185, 0.136, 0.082, 0), (0.242, 0.105, 0.078, 0), (0.29, 0.081, 0.068, 0),
        (0.317, 0.069, 0.06, 0), (0.339, 0.066, 0.058, 0), (0.369, 0.06, 0.052, 0),
        (0.44, 0.054, 0.047, 0), (0.53, 0.042, 0.04, 0), (0.596, 0.041, 0.037, 0),
        (0.63, 0.041, 0.04, 0), (0.658, 0.052, 0.045, 0.006), (0.682, 0.098, 0.06, 0.043),
        (0.714, 0.109, 0.065, 0.049), (0.74, 0.101, 0.064, 0.047), (0.745, 0.086, 0.052, 0.044),
      ]
      for (h, rx, rz, x) in sections {
        let joint = bone + (h < 0.33 ? 0 : h < 0.62 ? 1 : 2)
        let height = min(h, 0.63) * legs + max(0, h - 0.63)
        var ring = [Int]()
        for a in 0..<16 {
          let angle = Float(a + 6) * Float.pi / 8
          let v = base + V(rx * cos(angle) + x, -height, rz * sin(angle))
          ring.append(vertex(v, joint, label, max(0, 1 - abs(h - 0.245) * 12)))
        }
        connect(previous, ring, joint)
        previous = ring
      }
      cap(previous, vertex([base.x + 0.044, 0, base.z], bone + 2, label), bone + 2)
    }
    // Share neck rotation over a length of spine, keeping the same
    // weights on every ring as proportions change.
    for i in p.indices where weights[2][i] + weights[3][i] + weights[4][i] > 0 {
      let u = smoothStep((p[i].x / spine - 0.355) / 0.36)
      weights[2][i] = (1 - u) * (1 - u)
      weights[3][i] = 2 * u * (1 - u)
      weights[4][i] = u * u
    }
    var model = try SurfaceModel(PolygonSurface(points: p, primitives: polygons))
    model.data.groups = groups
    try model.set(.restPosition, p)
    try model.set(.activation, mask)
    try model.set(.region, regions)
    for i in weights.indices {
      try model.set(AttributeKey<PointDomain, Float>("point.bone.\(i)"), weights[i])
    }
    return model
  }
}
