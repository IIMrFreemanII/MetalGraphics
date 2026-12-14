import Foundation
import simd

/// Row-major particle grid. Hair shares the solver but has independent vertical
/// constraints. Each hair ribbon spans a fraction of two guide trajectories.
struct ClothPattern: Sendable {
  struct Edge: Sendable {
    let a, b: Int, length, compliance: Float
  }
  let id: String, part: Int, parent: Int, cols: Int, rows: Int, wind: Int, groom: Bool
  var offsets: [UInt32] = [0]
  var rest = [V3](), edges = [Edge](), weights = [SkinWeight]()
  let iterations: Int
  let tube: Bool
  var thickness: Float = 0
  private var p = [V3](), uv = [SIMD2<Float>](), indices = [UInt32]()
  init(
    _ id: String, _ part: Int, _ parent: Int, _ origin: V3, _ width: Float, _ height: Float,
    _ cols: Int, _ rows: Int, _ wind: Int, _ groom: Bool, wrap: [V3]? = nil, locks: Bool = false,
    compliance: Float = 1
  ) {
    iterations = locks ? 14 : 5
    tube = wrap != nil
    self.id = id
    self.part = part
    self.parent = parent
    self.cols = cols
    self.rows = rows
    self.wind = wind
    self.groom = groom
    for r in 0..<rows {
      let v = Float(r) / Float(rows - 1)
      for c in 0..<cols {
        let u = Float(c) / Float(cols - 1)
        let x = (u - 0.5) * width * (1 + (groom ? 0.12 : 0.52) * v)
        let fold = sin(u * 19) * 0.025 * v
        let strand =
          locks ? 0.026 * sin(Float(c) * 13) * v : groom ? 0.15 * sin(Float(c) * 17) * v : 0
        if locks {
          rest.append(origin + V3(x, -height * v + strand, -0.07 * v + fold * 0.36))
          continue
        }
        rest.append(origin + V3(x, -height * v + strand, -0.22 * height * v + fold))
      }
    }
    if let wrap { rest = wrap }
    func connect(_ i: Int, _ j: Int, _ softness: Float) {
      edges.append(
        Edge(a: i, b: j, length: distance(rest[i], rest[j]), compliance: softness * compliance))
    }
    for r in 0..<rows {
      for c in 0..<cols {
        let i = r * cols + c
        if r > 0 { connect(i, i - cols, 0.000001) }
        if r > 1 { connect(i, i - 2 * cols, groom ? 0.0008 : 0.001) }
        if tube {
          let j = r * cols + (c + 1) % cols
          connect(i, j, 0.000002)
          if r > 0 {
            connect(i, j - cols, 0.00002)
            connect(j, i - cols, 0.00002)
          }
          connect(i, r * cols + (c + 2) % cols, 0.002)
        } else if !groom && c > 0 {
          connect(i, i - 1, 0.000002)
          if r > 0 {
            connect(i, i - cols - 1, 0.00002)
            connect(i - 1, i - cols, 0.00002)
          }
          if c > 1 { connect(i, i - 2, 0.002) }
        }
      }
    }
    if !groom && !tube { thickness = min(0.055, (edges.map(\.length).min() ?? 0) * 0.82) }
    // Assign a stable graph coloring once, shared by CPU and Metal.
    var used = Array(repeating: UInt64(0), count: rest.count)
    var colors = [[Edge]]()
    for e in edges {
      let k = (~(used[e.a] | used[e.b])).trailingZeroBitCount
      used[e.a] |= 1 << k
      used[e.b] |= 1 << k
      if colors.count == k { colors.append([]) }
      colors[k].append(e)
    }
    edges.removeAll(keepingCapacity: true)
    for color in colors {
      edges.append(contentsOf: color)
      offsets.append(UInt32(edges.count))
    }
    if tube { return }
    let ribbons = groom ? (cols - 1) * 3 : 1
    for k in 0..<ribbons {
      let start = p.count
      let stride = groom ? 2 : cols
      for r in 0..<rows {
        let v = Float(r) / Float(rows - 1)
        for c in 0..<stride {
          let a = r * cols + (groom ? k / 3 : c)
          let b = groom ? a + 1 : a
          let t = groom ? (Float(k % 3) + 0.5) / 3 : 0
          let u = Float(c) / Float(stride - 1)
          let dx = groom ? (u - 0.5) * width / Float(ribbons) * 1.6 * (1 - 0.97 * v * v) : 0
          p.append(rest[a] + (rest[b] - rest[a]) * t + V3(dx, 0, 0))
          uv.append([u, v])
          weights.append(SkinWeight(a, b, t))
          if r > 0 && c > 0 {
            let i = UInt32(start + r * stride + c)
            let s = UInt32(stride)
            indices += [i - s - 1, i - 1, i, i - s - 1, i, i - s]
          }
        }
      }
    }
  }
  func mesh() throws -> SceneMesh {
    try SceneMesh(
      positions: p, normals: Array(repeating: [0, 0, 1], count: p.count), uv: uv, indices: indices)
  }
}

final class SheetSolver {
  let pattern: ClothPattern
  var x, previous: [V3]
  var contacts = 0
  private var priorPose = [Frame]()
  private var bins = [SIMD3<Int32>: Int]()
  private var next: [Int]
  private var limits: [Float]
  private var correction: [V3]
  private var lambda: [Float]
  init(_ d: ClothPattern) {
    pattern = d
    next = Array(repeating: -1, count: d.rest.count)
    limits = Array(repeating: d.thickness, count: d.rest.count)
    correction = Array(repeating: .zero, count: d.rest.count)
    x = d.rest
    previous = d.rest
    lambda = Array(repeating: 0, count: d.edges.count)
  }
  func solve(_ pose: [Frame], _ wind: Float, _ tick: Int) {
    contacts = 0
    let d = pattern
    let base = pose[d.parent]
    let t = Float(tick) / 120
    for i in x.indices {
      let old = x[i]
      if d.tube && (tick == 0 || i < d.cols || i >= x.count - d.cols) {
        x[i] = pose[i].p
      } else if i < d.cols || tick == 0 {
        x[i] = base.p + base.q.act(d.rest[i])
      } else {
        let gust = wind * (1 + 0.32 * sin(4 * t + Float(i % d.cols) * 0.4))
        let force = V3(gust * 0.9, -9.81, -abs(gust) * 0.68)
        x[i] += (old - previous[i]) * (d.groom ? 0.975 : 0.986) + force / 14400
      }
      previous[i] = tick == 0 ? x[i] : old
    }
    if tick == 0 {
      priorPose = pose
      return
    }
    lambda.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
    for iteration in 0..<d.iterations {
      for j in d.edges.indices {
        let edge = d.edges[j]
        let a = edge.a
        let b = edge.b
        let u: Float = a < d.cols || (d.tube && a >= x.count - d.cols) ? 0 : 1
        let v: Float = b < d.cols || (d.tube && b >= x.count - d.cols) ? 0 : 1
        let delta = x[a] - x[b]
        let len = length(delta)
        guard len > 1e-7, u + v > 0 else { continue }
        let alpha = edge.compliance * 14400
        let dl = (edge.length - len - alpha * lambda[j]) / (u + v + alpha)
        lambda[j] += dl
        let correction = delta * (dl / len)
        x[a] += correction * u
        x[b] -= correction * v
      }
      for i in d.cols..<x.count {
        var p = x[i]
        if d.tube {
          // A tailored offset surface bounds slip and keeps the sleeve
          // outside its animated collision shell. Both cuffs are pinned.
          let offset = p - pose[i].p
          x[i] = pose[i].p + offset * min(1, 0.018 / max(length(offset), 1e-7))
          continue
        }
        // Keep the hanging surface outside the moving mount and nearby body joints.
        for k in pose.indices {
          let joint = pose[k]
          let delta = p - joint.p
          let radius: Float = d.groom ? 0.145 : 0.135
          let len2 = length_squared(delta)
          if iteration == d.iterations - 1, priorPose.indices.contains(k),
            let move = sweptParticle(previous[i] - priorPose[k].p, delta, radius)
          {
            p += move
          } else if len2 < radius * radius {
            p = joint.p + (len2 > 1e-10 ? delta * (radius / sqrt(len2)) : V3(0, 0, -radius))
          }
        }
        p.y = max(0.006, p.y)
        x[i] = p
      }
    }
    priorPose = pose
    contacts = separate(continuous: true)
  }

  /// Jacobi particle contacts. A uniform grid limits candidates on large panels.
  /// Immediate topological neighbors are already handled by structural constraints.
  @discardableResult func separate(continuous: Bool = false) -> Int {
    let h = pattern.thickness
    let cols = pattern.cols
    guard h > 1e-7 else { return 0 }
    bins.removeAll(keepingCapacity: true)
    correction.withUnsafeMutableBufferPointer { $0.update(repeating: .zero) }
    var travel: Float = 0
    if continuous {
      for i in x.indices { travel = max(travel, distance_squared(x[i], previous[i])) }
    }
    let cellSize = h + 2 * sqrt(travel)
    limits.withUnsafeMutableBufferPointer { $0.update(repeating: h) }
    var hits = 0
    for i in x.indices {
      let v = simd_clamp(floor(x[i] / cellSize), V3(repeating: -1e9), V3(repeating: 1e9))
      let cell = SIMD3<Int32>(v)
      for dx: Int32 in -1...1 {
        for dy: Int32 in -1...1 {
          for dz: Int32 in -1...1 {
            var j = bins[cell &+ SIMD3(dx, dy, dz)] ?? -1
            while j >= 0 {
              defer { j = next[j] }
              if i < cols || (abs(i / cols - j / cols) <= 1 && abs(i % cols - j % cols) <= 1) {
                continue
              }
              let d = x[i] - x[j]
              let l = length_squared(d)
              if continuous, let move = sweptParticle(previous[i] - previous[j], d, h) {
                let bound = length(move)
                limits[i] = max(limits[i], bound)
                limits[j] = max(limits[j], bound)
                let delta = move * (j < cols ? 1 : 0.5)
                correction[i] += delta
                if j >= cols { correction[j] -= delta }
                hits += 1
                continue
              }
              if l >= h * h { continue }
              let dir = l > 1e-12 ? d / sqrt(l) : V3(0, 0, 1)
              let delta = dir * ((h - sqrt(l)) * (j < cols ? 1 : 0.5))
              correction[i] += delta
              if j >= cols { correction[j] -= delta }
              hits += 1
            }
          }
        }
      }
      next[i] = bins.updateValue(i, forKey: cell) ?? -1
    }
    for i in cols..<x.count {
      x[i] += correction[i] * min(1, limits[i] / max(1e-7, length(correction[i])))
      x[i].y = max(0.006, x[i].y)
    }
    return hits
  }
  func motion() -> VertexMotion {
    let d = pattern
    let palette = x.indices.map { i -> SkinMatrix in
      let across = x[i % d.cols == d.cols - 1 ? i : i + 1] - x[i % d.cols == 0 ? i : i - 1]
      let up = x[i < d.cols ? i : i - d.cols] - x[i + d.cols < x.count ? i + d.cols : i]
      let normal = cross(across, up)
      let q =
        length_squared(normal) > 1e-10
        ? simd_quatf(from: V3(0, 0, 1), to: normalize(normal))
        : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
      return SkinMatrix(Frame(p: x[i] - q.act(d.rest[i]), q: q).matrix)
    }
    return VertexMotion(weights: d.weights, matrices: palette)
  }
}
