import Foundation
import simd

/// Build a single quad cage in longitudinal coordinates. The elbow is a
/// constant-length circular arc with a pose-dependent inside corrective.
struct ArmSurface {
  typealias V = SIMD3<Float>
  var points = [V](), faces = [[Int]](), regions = [Float](), weights = [Float](), mask = [Float]()
  var labels = [String: [UInt64]]()
  let upper, fore, girth, bend, twist, grip, load: Float
  let radius: Float = 0.44
  init(_ args: [String: Float], neutral: Bool = false) {
    upper = 1.55 * (neutral ? 1 : args["Upper"]!)
    fore = 1.38 * (neutral ? 1 : args["Forearm"]!)
    girth = neutral ? 1 : args["Girth"]!
    bend = neutral ? 0 : args["Bend"]! * .pi / 180
    twist = neutral ? 0 : (args["Twist"]! - 90) * .pi / 180
    grip = neutral ? 0 : args["Grip"]!
    load = neutral ? 0 : args["Load"]!
  }
  func place(_ local: V) -> V {
    let h = local.y
    let rise = h - upper
    let s = max(0, min(1, (rise + radius) / (2 * radius)))
    let angle = bend * s
    let theta = twist * min(1, max(0, (rise - 0.1) / (fore - 0.1)))
    let x = local.x * cos(theta) - local.z * sin(theta)
    let z = local.x * sin(theta) + local.z * cos(theta)
    var center = V(h, 0, 0)
    if bend > 0.0001 && s > 0 {
      let r = 2 * radius / bend
      center = V(upper - radius + r * sin(angle), r * (1 - cos(angle)), 0)
      if rise > radius { center += V(cos(bend), sin(bend), 0) * (rise - radius) }
    }
    let flex = sin(s * .pi) * sin(bend * 0.5)
    let side = x * (1 - 0.09 * flex)
    return center + V(sin(angle) * side, -cos(angle) * side, z * (1 + 0.15 * flex)) - V(1.55, 0, 0)
  }
  mutating func point(_ p: V, _ group: String) -> Int {
    let i = points.count
    let h = p.y < upper ? (p.y - upper) / upper * 1.55 : (p.y - upper) / fore * 1.38
    let s = (max(0, min(1, (h + radius) / (2 * radius))) * 10000).rounded() / 10000
    weights.append(s)
    labels[group, default: []].append(UInt64(i))
    mask.append(max(0, 1 - abs(p.y - upper) / radius))
    points.append(place(p))
    return i
  }
  mutating func patch(_ ids: [Int], _ region: Int) {
    faces.append(ids)
    regions.append(Float(region))
  }
  mutating func join(_ a: [Int], _ b: [Int], _ region: Int, thumb: Bool = false) {
    for i in a.indices {
      if thumb && i >= 18 { continue }
      let j = (i + 1) % a.count
      patch([a[i], b[i], b[j], a[j]], region)
    }
  }
  /// Perimeter of an eight-by-two grid, shared by the limb and finger patches.
  func square(_ i: Int) -> SIMD2<Float> {
    if i <= 8 { return [Float(i) / 4 - 1, -1] }
    if i == 9 { return [1, 0] }
    if i <= 18 { return [1 - Float(i - 10) / 4, 1] }
    return [-1, 0]
  }
  mutating func cap(_ ring: [Int], _ middle: V, _ region: Int, _ group: String) {
    let center = point(middle, group)
    for i in stride(from: 0, to: 8, by: 2) {
      patch([ring[i], ring[(i + 7) % 8], center, ring[i + 1]], region)
    }
  }
  mutating func build() -> PolygonSurface {
    var prev = [Int]()
    let start: [(Float, Float, Float)] = [
      (0, 0.095, 0.088), (0.035, 0.20, 0.18), (0.11, 0.291, 0.264), (0.235, 0.327, 0.30),
      (0.34, 0.298, 0.268), (0.455, 0.269, 0.235), (0.57, 0.274, 0.217), (0.67, 0.24, 0.20),
      (0.77, 0.208, 0.18), (0.86, 0.174, 0.155), (0.92, 0.159, 0.15), (0.97, 0.155, 0.16),
    ]
    let end: [(Float, Float, Float)] = [
      (0, 0.161, 0.17), (0.04, 0.157, 0.163), (0.09, 0.165, 0.165), (0.16, 0.196, 0.19),
      (0.25, 0.215, 0.195), (0.35, 0.207, 0.181), (0.48, 0.185, 0.157), (0.64, 0.158, 0.129),
      (0.78, 0.14, 0.105), (0.88, 0.13, 0.093), (0.94, 0.145, 0.101), (1, 0.14, 0.092),
    ]
    for (i, section) in (start + end).enumerated() {
      let up = i < start.count
      let (t, rx, rz) = section
      let h = up ? t * upper : upper + t * fore
      var ring = [Int]()
      for j in 0..<20 {
        let a = (Float(j) - 9) * Float.pi / 10
        let c = cos(a)
        let s = sin(a)
        let belly = up ? exp(-pow((t - 0.59) * 5.9, 2)) : 0
        let muscle = belly * max(0, -c) * (0.035 + load * 0.082 + 0.046 * sin(bend))
        let tendon = up ? 0 : 0.013 * sin(t * .pi) * cos(3 * a + 2 * t)
        let x = (rx * c - muscle + tendon * c) * girth
        let z = (rz + tendon + belly * load * 0.031) * s * girth
        ring.append(point([x, h, z], up ? "Upper arm" : "Forearm"))
      }
      if prev.isEmpty {
        var mid = [ring[19]]
        for x in 1...7 {
          mid.append(point([(Float(x) - 4) * 0.023 * girth, -0.011, 0], "Shoulder"))
        }
        mid.append(ring[9])
        for k in 0..<8 {
          patch([ring[k], ring[k + 1], mid[k + 1], mid[k]], 0)
          patch([mid[k], mid[k + 1], ring[17 - k], ring[18 - k]], 0)
        }
      } else {
        join(prev, ring, up ? 0 : 1)
      }
      prev = ring
    }
    let wrist = upper + fore
    var palm = [[Int]]()
    let rows: [(Float, Float, Float)] = [
      (0.04, 0.155, 0.092), (0.095, 0.19, 0.102), (0.18, 0.224, 0.108), (0.27, 0.254, 0.095),
      (0.375, 0.28, 0.078), (0.46, 0.29, 0.072), (0.495, 0.29, 0.063),
    ]
    for (r, row) in rows.enumerated() {
      var ring = [Int]()
      for j in 0..<20 {
        let uv = square(j)
        let round: Float = r < 3 ? 0.25 : 0.125
        let x = uv.x * row.1 * (abs(uv.x) == 1 && uv.y != 0 ? 0.96 : 1)
        let z = uv.y * row.2 * (1 - round * uv.x * uv.x) - 0.016 * uv.x * uv.x
        ring.append(point([x, wrist + row.0, z], "Palm"))
      }
      join(prev, ring, 2, thumb: r == 2 || r == 3)
      prev = ring
      palm.append(ring)
    }
    var mids = [prev[19]]
    for i in 1...3 { mids.append(point([(Float(i) - 2) * 0.145, wrist + 0.495, 0], "Palm")) }
    mids.append(prev[9])
    for finger in 0..<4 {
      let j = finger * 2
      var ring = [
        prev[j], prev[j + 1], prev[j + 2], mids[finger + 1], prev[16 - j], prev[17 - j],
        prev[18 - j], mids[finger],
      ]
      let group = ["Index", "Middle", "Ring", "Little"][finger]
      let size: [Float] = [0.415, 0.475, 0.435, 0.339]
      let length = size[finger]
      let fan: Float = (Float(finger) - 1.4) * 0.13
      let root = V((Float(finger) - 1.5) * 0.145, wrist + 0.495, 0)
      var center = root
      var last: Float = 0
      let profile: [(Float, Float)] = [
        (0.055, 0.066), (0.14, 0.063), (0.33, 0.052), (0.4, 0.057), (0.47, 0.056), (0.57, 0.049),
        (0.7, 0.046), (0.75, 0.047), (0.81, 0.046), (0.915, 0.041), (0.975, 0.031), (1, 0.015),
      ]
      var dir = V(0, 1, 0)
      for (t, r) in profile {
        let curl =
          grip
          * (0.45 + 0.94 * min(1, max(0, (t - 0.29) * 5)) + 0.66 * min(1, max(0, (t - 0.66) * 6)))
        dir = V(sin(fan) * cos(curl), cos(fan) * cos(curl), -sin(curl))
        center += dir * (t - last) * length
        last = t
        let right = V(cos(fan), -sin(fan), 0)
        let front = cross(right, dir)
        var next = [Int]()
        for k in 0..<8 {
          let a = Float(k - 3) * Float.pi / 4
          let v = right * cos(a) + front * (sin(a) * 0.91)
          next.append(point(center + v * r * (finger == 3 ? 0.88 : 1), group))
        }
        join(ring, next, 3 + finger)
        ring = next
      }
      cap(ring, center + dir * 0.004, 3 + finger, group)
    }
    // Remove a 2x2 side patch for the thumb. All eight boundary
    // vertices are shared. No internal cap or coincident faces remain.
    var root = [
      palm[1][18], palm[1][19], palm[1][0], palm[2][0], palm[3][0], palm[3][19], palm[3][18],
      palm[2][18],
    ]
    var c = V(-0.246, wrist + 0.18, -0.01)
    let distal = normalize(V(-0.68 + 0.44 * grip, 0.79, -0.31 - 0.75 * grip))
    var dir = V(-1, 0, 0)
    for k in 1...10 {
      let t = Float(k) / 10
      let f = min(1, Float(k - 1) / 5)
      dir = normalize(V(-1, 0, 0) * (1 - f) + distal * f)
      c += dir * 0.035
      let axis = normalize(cross(dir, V(0, 0, 1)))
      let front = cross(axis, dir)
      let r: Float = k == 10 ? 0.023 : k == 9 ? 0.048 : 0.088 - t * 0.028
      var ring = [Int]()
      for j in 0..<8 {
        let a = Float(j - 5) * Float.pi / 4
        ring.append(point(c + (axis * cos(a) + front * sin(a)) * r, "Thumb"))
      }
      join(root, ring, 7)
      root = ring
    }
    cap(root, c + dir * 0.005, 7, "Thumb")
    // The omitted thumb patch leaves its former center unused.
    let unused = palm[2][19]
    points.remove(at: unused)
    weights.remove(at: unused)
    mask.remove(at: unused)
    faces = faces.map { $0.map { $0 > unused ? $0 - 1 : $0 } }
    labels = labels.mapValues {
      $0.filter { $0 != UInt64(unused) }.map { $0 > UInt64(unused) ? $0 - 1 : $0 }
    }
    return PolygonSurface(points: points, primitives: faces)
  }
}
