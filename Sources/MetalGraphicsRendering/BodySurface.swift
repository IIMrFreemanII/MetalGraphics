import simd

/// One connected control mesh. Every branch reuses the open boundary of
/// the parent patch. Keep topology indices independent of the proportions.
struct BodySurface {
  typealias V = SIMD3<Float>
  let rig: BodyRig
  var points = [V](), faces = [[Int]](), regions = [Float]()
  var groups = [String: [UInt64]]()
  var weights = Array(repeating: [Float](), count: 13)
  var activation = [Float]()
  mutating func point(
    _ p: V, _ label: String, _ bone: Int = 0, _ previous: Int = 0, _ f: Float = 1, bulge: Float = 0
  ) -> Int {
    let id = points.count
    groups[label, default: []].append(UInt64(id))
    points.append(p)
    for k in weights.indices { weights[k].append(0) }
    weights[bone][id] += f
    weights[previous][id] += 1 - f
    activation.append(bulge)
    return id
  }
  mutating func face(_ ids: [Int], _ region: Int, flip: Bool = false) {
    faces.append(flip ? Array(ids.reversed()) : ids)
    regions.append(Float(region))
  }
  mutating func join(_ a: [Int], _ b: [Int], _ region: Int, flip: Bool = false) {
    for i in a.indices {
      let j = (i + 1) % a.count
      face([a[i], b[i], b[j], a[j]], region, flip: flip)
    }
  }
  mutating func cap(_ a: [Int], _ p: V, _ label: String, _ bone: Int, _ region: Int, flip: Bool) {
    let center = point(p, label, bone)
    for i in stride(from: 0, to: a.count, by: 2) {
      face([a[i], center, a[(i + 2) % a.count], a[i + 1]], region, flip: flip)
    }
  }
  mutating func build() throws -> SurfaceModel {
    let w = rig.width
    // Sections from crotch to neck. Outer shoulder patches span rows 9...15.
    let sections: [(Float, Float, Float)] = [
      (-0.082, 0.176, 0.087), (-0.052, 0.184, 0.114), (0, 0.188, 0.126),
      (0.052, 0.178, 0.115), (0.094, 0.158, 0.102), (0.153, 0.139, 0.092),
      (0.217, 0.143, 0.097), (0.275, 0.16, 0.108), (0.35, 0.165, 0.115),
      (0.43, 0.166, 0.119), (0.446, 0.179, 0.122), (0.463, 0.192, 0.118),
      (0.48, 0.20, 0.11), (0.511, 0.197, 0.099), (0.534, 0.185, 0.091),
      (0.55, 0.169, 0.081), (0.565, 0.12, 0.071), (0.586, 0.069, 0.06),
      (0.612, 0.06, 0.055), (0.637, 0.058, 0.054),
    ]
    var rows = [[Int]]()
    for (r, s) in sections.enumerated() {
      var ring = [Int]()
      for j in 0..<24 {
        let a = Float(j) * Float.pi / 12
        let hole = (10...14).contains(r) && (5...7).contains(j % 12)
        let back: Float = cos(a) < 0 && r < 4 ? 1.18 : 1
        let p = V(s.1 * w * sin(a), rig.hip + s.0 * rig.torso, s.2 * cos(a) * back)
        ring.append(hole ? -1 : point(p, r < 4 ? "Pelvis" : "Spine"))
      }
      if let prev = rows.last {
        for i in 0..<24 where !((10...15).contains(r) && (4...7).contains(i % 12)) {
          let j = (i + 1) % 24
          face([prev[i], prev[j], ring[j], ring[i]], 0)
        }
      }
      rows.append(ring)
    }
    var ring = rows.last!
    let head = rig.head
    let neck = rig.hip + 0.637 * rig.torso
    // Jaw, cheeks, brow and cranium. +Z is forward.
    let skull: [(Float, Float, Float, Float)] = [
      (0.009, 0.062, 0.076, 0.02), (0.019, 0.073, 0.098, 0.025),
      (0.044, 0.091, 0.111, 0.017), (0.078, 0.105, 0.119, 0.01),
      (0.092, 0.11, 0.12, 0.009), (0.113, 0.116, 0.121, 0.006),
      (0.137, 0.119, 0.125, 0.004), (0.158, 0.119, 0.13, 0.004),
      (0.19, 0.116, 0.127, 0.004), (0.228, 0.098, 0.11, 0),
      (0.257, 0.067, 0.075, 0), (0.27, 0.034, 0.037, 0),
    ]
    for (i, s) in skull.enumerated() {
      var next = [Int]()
      for j in 0..<24 {
        let a = Float(j) * Float.pi / 12
        var p = V(s.1 * sin(a), s.0, s.2 * cos(a) + s.3)
        if j == 0 && (3...6).contains(i) { p.z += [0.009, 0.038, 0.024, 0.013][i - 3] }
        if (j == 1 || j == 23) && (5...6).contains(i) { p.z -= 0.012 }
        next.append(point(V(0, neck, 0) + p * head, "Head"))
      }
      join(ring, next, 1, flip: true)
      ring = next
    }
    cap(ring, [0, neck + 0.276 * head, 0], "Head", 0, 1, flip: true)
    var bridge = [rows[0][12]]
    for k in 1...3 {
      bridge.append(point([0, rig.hip - 0.082 * rig.torso, Float(k - 2) * 0.045], "Pelvis"))
    }
    for (index, limb) in BodyLimb.allCases.enumerated() {
      let side = limb.side
      let base = rig.anchor(limb)
      let bone = 1 + index * 3
      let label = limb.rawValue
      let region = 2 + index * 3
      if limb.arm {
        func id(_ r: Int, _ j: Int) -> Int { rows[r][side > 0 ? j : 24 - j] }
        var opening = [Int]()
        for j in (5...8).reversed() { opening.append(id(9, j)) }
        for r in 9...14 { opening.append(id(r, 4)) }
        for j in 4...7 { opening.append(id(15, j)) }
        for r in (10...15).reversed() { opening.append(id(r, 8)) }
        var boundary = (0..<20).map { opening[($0 + 13) % 20] }
        let params: [String: Float] = [
          "Upper": 1, "Forearm": 1, "Girth": 1, "Bend": 0, "Twist": 180, "Grip": rig.grip,
          "Load": 0.15,
        ]
        var arm = ArmSurface(params)
        let mesh = arm.build()
        // Remove cap, first three rings, and the three connecting strips.
        let first = 3 * 20 + 7
        let dir = rig.rest(limb)
        let up = V(0.82 * side, 0.57, 0)
        var map = [Int](repeating: -1, count: mesh.points.count)
        let names = arm.labels.reduce(into: [Int: String]()) { names, pair in
          for n in pair.value { names[Int(n)] = pair.key }
        }
        for k in first..<mesh.points.count {
          let p = mesh.points[k]
          let h = p.x + 1.55
          var v = base + dir * (h * 0.197 * rig.arms) + up * (p.y * 0.197)
          v.z += p.z * 0.197
          if h < 0.75 { v.x += side * 0.047 * (1 - h / 0.75) }
          let previous = h < 0.75 ? 0 : h < 2.25 ? bone : bone + 1
          let joint = h < 0.75 ? bone : previous + 1
          let f: Float =
            previous == 0
            ? min(1, h / 1.04)
            : min(
              1, max(0, (h - (previous == bone ? 1.32 : 2.8)) / (previous == bone ? 0.46 : 0.26)))
          let belly = max(0, 1 - abs(h - 0.87) * 2.4)
          map[k] = point(v, label + "." + (names[k] ?? "hand"), joint, previous, f, bulge: belly)
        }
        // Interpolate one shoulder ring to distribute twist and avoid a pinched seam.
        let upper = Array(map[first..<(first + 20)])
        var loop = [Int]()
        for i in boundary.indices {
          var p = (points[boundary[i]] + points[upper[i]]) * 0.5
          p.x += side * 0.002
          loop.append(point(p, label, bone, 0, 0.15))
        }
        join(boundary, loop, region, flip: side < 0)
        boundary = loop
        join(boundary, upper, region, flip: side < 0)
        for j in (16 + 3 * 20)..<mesh.primitives.count {
          face(
            mesh.primitives[j].map { map[$0] }, region + min(2, Int(arm.regions[j])), flip: side < 0
          )
        }
      } else {
        var prev = (0...11).map { rows[0][side > 0 ? $0 : (24 - $0) % 24] } + bridge
        let levels: [(Float, Float, Float)] = [
          (0.124, 0.087, 0.103), (0.17, 0.087, 0.098), (0.24, 0.081, 0.088),
          (0.32, 0.066, 0.074), (0.376, 0.057, 0.062), (0.41, 0.053, 0.059),
          (0.43, 0.054, 0.06), (0.454, 0.05, 0.055), (0.49, 0.05, 0.054),
          (0.55, 0.058, 0.068), (0.607, 0.057, 0.064), (0.67, 0.047, 0.052),
          (0.759, 0.034, 0.04), (0.804, 0.035, 0.041), (0.84, 0.036, 0.043),
        ]
        for (h, rx, rz) in levels {
          var next = [Int]()
          for i in 0..<16 {
            let a = Float(i - 2) * Float.pi / 8
            let p = base + V(side * rx * sin(a) * w, -h * rig.legs, rz * cos(a))
            let joint = h < 0.3 ? bone : h < 0.7 ? bone + 1 : bone + 2
            let weight: Float =
              h < 0.3
              ? min(1, max(0, (h - 0.085) / 0.17))
              : min(1, max(0, (h - (h < 0.7 ? 0.374 : 0.78)) / (h < 0.7 ? 0.112 : 0.09)))
            next.append(
              point(
                p, label, joint, h < 0.3 ? 0 : joint - 1, weight,
                bulge: max(0, 1 - abs(h - 0.24) * 8)))
          }
          join(prev, next, region + (h > 0.43 ? 1 : 0), flip: side < 0)
          prev = next
        }
        let shoe: [(Float, Float, Float, Float)] = [
          (0.089, 0.042, 0.061, 0.01), (0.063, 0.05, 0.11, 0.054), (0.05, 0.054, 0.135, 0.075),
          (0.025, 0.056, 0.14, 0.078), (0.004, 0.053, 0.134, 0.076), (0, 0.046, 0.12, 0.075),
        ]
        for (y, rx, rz, z) in shoe {
          var next = [Int]()
          for i in 0..<16 {
            let a = Float(i - 2) * Float.pi / 8
            next.append(
              point([base.x + side * rx * sin(a), y, z + rz * cos(a)], label + ".foot", bone + 2))
          }
          join(prev, next, region + 2, flip: side < 0)
          prev = next
        }
        cap(prev, [base.x, 0, 0.075], label + ".foot", bone + 2, region + 2, flip: side < 0)
      }
    }
    var model = try SurfaceModel(PolygonSurface(points: points, primitives: faces))
    model.data.groups = groups
    // Interpolate the digit-to-palm boundary with the same subdivision
    // stencil as body weights, before the UV charts split render vertices.
    for (i, label) in FingerAxis.labels.enumerated() {
      var influence = [Float](repeating: 0, count: points.count)
      for id in groups[label] ?? [] { influence[Int(id)] = 1 }
      try model.set(AttributeKey<PointDomain, Float>("point.digit.\(i)"), influence)
    }
    try model.set(.restPosition, points)
    try model.set(.region, regions)
    try model.set(.activation, activation)
    for i in weights.indices {
      try model.set(AttributeKey<PointDomain, Float>("point.bone.\(i)"), weights[i])
    }
    return model
  }
}
