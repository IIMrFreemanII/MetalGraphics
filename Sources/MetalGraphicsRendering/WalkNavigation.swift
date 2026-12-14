import Foundation
import simd

extension SceneObject {
  public var canBlockWalkers: Bool {
    rig == nil && assembly == nil && clip == nil && generator?.animated != true
      && (physics?.mass ?? 0) == 0 && (shape == .cube || shape == .sphere || canSupportWalkers)
  }
}

/// The planner stores paths only for changed lanes. Distance is measured
/// along the route, so a turn does not accelerate the walker.
struct WalkPath {
  typealias P = SIMD2<Float>
  let goal: P
  let nodes: [P]
  let arc: [Float]
  let facing: P
  var length: Float { arc.last ?? 0 }
  var blocked: Bool { nodes.count == 1 && distance(nodes[0], goal) > 0.0001 }
  init(_ points: [P], goal: P, facing: P) {
    nodes = points
    self.goal = goal
    self.facing = facing
    var d: [Float] = [0]
    for i in 1..<points.count { d.append(d[i - 1] + distance(points[i], points[i - 1])) }
    arc = d
  }
  func position(_ time: Float) -> P {
    if time <= 0 || nodes.count == 1 { return nodes[0] }
    if time >= 6 { return nodes[nodes.count - 1] }
    let x = length * (time / 6)
    var lo = 0
    var hi = nodes.count - 1
    while hi - lo > 1 {
      let mid = (hi + lo) / 2
      if arc[mid] < x { lo = mid } else { hi = mid }
    }
    return nodes[lo] + (nodes[hi] - nodes[lo]) * ((x - arc[lo]) / max(1e-7, arc[hi] - arc[lo]))
  }
  /// Distance to the focus and the enclosing entry/exit times on the
  /// authored polyline. Include the exit band to avoid rapid tier changes.
  func focus(_ center: P, _ radius: Float) -> (distance: Float, begin: Float, end: Float) {
    var closest = distance(nodes[0], center)
    var begin: Float = closest < radius ? 0 : 20
    var end: Float = begin == 0 ? 6 : -20
    guard length > 0 else { return (closest, begin, end) }
    end = -20
    for i in 1..<nodes.count {
      let span = arc[i] - arc[i - 1]
      guard span > 0 else { continue }
      let dir = (nodes[i] - nodes[i - 1]) / span
      let delta = center - nodes[i - 1]
      let mid = dot(delta, dir)
      closest = min(closest, simd_length(delta - dir * min(span, max(0, mid))))
      let d2 = length_squared(delta - dir * mid)
      if d2 < radius * radius {
        let half = sqrt(radius * radius - d2)
        if mid + half >= 0 && mid - half <= span {
          begin = min(begin, 6 * (arc[i - 1] + max(0, mid - half)) / length)
        }
      }
      let outer = radius + 0.75
      if begin <= 6 && d2 < outer * outer {
        let half = sqrt(outer * outer - d2)
        if mid + half >= 0 && mid - half <= span {
          end = max(end, 6 * (arc[i - 1] + min(span, mid + half)) / length)
        }
      }
    }
    return (closest, begin, end)
  }
  func direction(_ time: Float) -> P {
    let t = min(6, max(0, time))
    let v = position(t + 0.28) - position(t - 0.28)
    return length_squared(v) > 1e-9 ? normalize(v) : facing
  }
  func ankle(_ time: Float, _ gait: SIMD4<Float>, _ leg: Int) -> P {
    let phase = time * gait.y + gait.z + Float(leg) * 0.5
    let f = phase - floor(phase)
    let plant = time + (0.28 - f) / gait.y
    func contact(_ t: Float) -> P {
      let d = direction(t)
      return position(t) + P(d.y, -d.x) * ((leg == 0 ? 0.106 : -0.106) * gait.x)
    }
    let a = contact(plant)
    if f <= 0.56 { return a }
    return a + (contact(plant + 1 / gait.y) - a) * smoothStep((f - 0.56) / 0.44)
  }
  func center(_ tick: Int, event: SIMD4<Float>) -> P {
    let t = Float(tick) / 120
    let u = max(0, t - event.y)
    let d = direction(t)
    return position(t) + P(d.y, -d.x) * (event.x * 0.41 * u * exp(-5 * u))
  }
}

struct WalkNavigation {
  typealias P = SIMD2<Float>
  struct Block {
    let low, high: V3
    init(_ object: SceneObject, _ inverse: simd_float4x4) {
      let m = inverse * object.transform.matrix
      let bounds = object.mesh?.bounds ?? (min: V3(repeating: -0.5), max: V3(repeating: 0.5))
      var lo = V3(repeating: .infinity)
      var hi = -lo
      for i in 0..<8 {
        let p =
          m
          * SIMD4(
            i & 1 == 0 ? bounds.min.x : bounds.max.x,
            i & 2 == 0 ? bounds.min.y : bounds.max.y, i & 4 == 0 ? bounds.min.z : bounds.max.z, 1)
        let v = V3(p.x, p.y, p.z)
        lo = simd_min(lo, v)
        hi = simd_max(hi, v)
      }
      low = lo
      high = hi
    }
  }
  let blocks: [Block]
  let floor: WalkerFloor
  let radius: Float
  let scale: Float
  let missing: Bool
  func support(_ p: P) -> Float? {
    if let grid = floor.surface {
      guard let hit = grid.hit(p.x, p.y), hit.up.y >= 0.77 else { return nil }
      return hit.y
    }
    return floor.height(p.x, p.y)
  }
  func valid(_ p: P) -> Float? {
    guard let h = support(p) else { return nil }
    for b in blocks where b.high.y > h + 0.04 && b.low.y < h + 1.93 * scale {
      let near = simd_clamp(p, P(b.low.x, b.low.z), P(b.high.x, b.high.z))
      if length_squared(near - p) < radius * radius { return nil }
    }
    if floor.surface != nil {
      let r = 0.17 * scale
      for k in 0..<4 {
        let delta: P = k < 2 ? [k == 0 ? r : -r, 0] : [0, k == 2 ? r : -r]
        guard let y = support(p + delta), abs(y - h) < 0.19 * scale else { return nil }
      }
    }
    return h
  }
  func visible(_ a: P, _ b: P) -> Bool {
    guard var last = valid(a) else { return false }
    let n = max(1, Int(ceil(distance(a, b) / 0.085)))
    for j in 1...n {
      guard let h = valid(a + (b - a) * (Float(j) / Float(n))), abs(h - last) < 0.155 * scale else {
        return false
      }
      last = h
    }
    return true
  }
  private struct Entry {
    let score: Float, cost: Float, id: Int
    func precedes(_ b: Entry) -> Bool { score == b.score ? id < b.id : score < b.score }
  }

  /// Bounded eight-neighbour A* with clearance checks on each edge and
  /// greedy line-of-sight reduction. Equal-cost paths use stable cell IDs.
  func plan(_ start: P, _ goal: P, _ facing: P, custom: Bool) -> WalkPath? {
    func stopped() -> WalkPath { WalkPath([start], goal: goal, facing: facing) }
    guard !missing, distance(start, goal) > 0.0001, distance(start, goal) <= 12 else {
      return stopped()
    }
    if (floor.surface == nil && blocks.isEmpty) || visible(start, goal) {
      return custom ? WalkPath([start, goal], goal: goal, facing: facing) : nil
    }
    guard valid(start) != nil, valid(goal) != nil else { return stopped() }
    let step: Float = 0.18
    let extent = SIMD2<Int32>(ceil(simd_abs(goal - start) / step))
    let w = Int(extent.x) + 41
    let h = Int(extent.y) + 41
    let origin =
      start - P(Float(goal.x < start.x ? w - 21 : 20), Float(goal.y < start.y ? h - 21 : 20)) * step
    func point(_ k: Int) -> P { origin + P(Float(k % w), Float(k / w)) * step }
    let first = (goal.y < start.y ? h - 21 : 20) * w + (goal.x < start.x ? w - 21 : 20)
    var cost = [Float](repeating: .infinity, count: w * h)
    var parent = [Int](repeating: -1, count: w * h)
    var heap = [Entry(score: distance(start, goal), cost: 0, id: first)]
    cost[first] = 0
    while !heap.isEmpty {
      let top = heap[0]
      heap.swapAt(0, heap.count - 1)
      heap.removeLast()
      var k = 0
      while k * 2 + 1 < heap.count {
        var j = k * 2 + 1
        if j + 1 < heap.count && heap[j + 1].precedes(heap[j]) { j += 1 }
        if !heap[j].precedes(heap[k]) { break }
        heap.swapAt(k, j)
        k = j
      }
      let i = top.id
      if top.cost > cost[i] { continue }
      let p = point(i)
      if distance(p, goal) < 0.29 && visible(p, goal) {
        var reverse = [goal]
        var idx = i
        while idx != first {
          reverse.append(point(idx))
          idx = parent[idx]
        }
        var nodes = [start]
        var last = start
        while !reverse.isEmpty {
          guard let n = reverse.firstIndex(where: { visible(last, $0) }) else { return stopped() }
          last = reverse[n]
          nodes.append(last)
          reverse.removeSubrange(n...)
        }
        let path = WalkPath(nodes, goal: goal, facing: facing)
        return path.length <= 12 ? path : stopped()
      }
      for y in max(0, i / w - 1)...min(h - 1, i / w + 1) {
        for x in max(0, i % w - 1)...min(w - 1, i % w + 1) {
          let j = y * w + x
          let q = point(j)
          let g = cost[i] + distance(p, q)
          guard g + 0.00001 < cost[j], visible(p, q) else { continue }
          cost[j] = g
          parent[j] = i
          heap.append(Entry(score: g + distance(q, goal), cost: g, id: j))
          var child = heap.count - 1
          while child > 0 && heap[child].precedes(heap[(child - 1) / 2]) {
            heap.swapAt(child, (child - 1) / 2)
            child = (child - 1) / 2
          }
        }
      }
    }
    return stopped()
  }
}
