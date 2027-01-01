import Dispatch
import MetalGraphicsPhysics
import XCTest
import simd
@testable import MetalGraphicsPhysics

/// Soft bodies for the tests: blocks of boxes, and what one can measure on them.
enum Softs {
  static let isSlow = Cloths.isSlow
  /// Boxes that lie side by side, so many along each axis, around 0. `isFilled` leaves some of them out.
  struct Lattice {
    var size: V, nodes = [V](), cells = [SIMD8<UInt32>](), points = [V](), triangles = [SIMD3<UInt32>](), joints = [SIMD4<UInt32>](), shares = [SIMD4<Float>]()
    /// The outer sides, half a layer in, so that what is drawn of it touches.
    init(_ many: SIMD3<Int>, _ all: V, inset: Float = 0.0005, isFilled: (SIMD3<Int>) -> Bool = { _ in true }) {
      size = all / V(Float(many.x), Float(many.y), Float(many.z))
      var numbers = [SIMD3<Int>: UInt32](), of = [SIMD3<Int>: Int]()
      for z in 0..<many.z {
        for y in 0..<many.y {
          for x in 0..<many.x where isFilled([x, y, z]) {
            var cell = SIMD8<UInt32>()
            for k in 0..<8 {
              let at = SIMD3(x + (k & 1), y + (k >> 1 & 1), z + (k >> 2))
              if numbers[at] == nil {
                numbers[at] = UInt32(nodes.count)
                nodes.append(V(Float(at.x), Float(at.y), Float(at.z)) * size - all / 2)
              }
              cell[k] = numbers[at]!
            }
            of[[x, y, z]] = cells.count
            cells.append(cell)
          }
        }
      }
      // Each outer side of a box as two triangles, the points of all of them shared where they are the same node.
      var skin = [UInt32: UInt32](), out = [V](), home = [Int]()
      func point(_ node: UInt32, _ cell: Int, _ way: V) -> UInt32 {
        if skin[node] == nil {
          skin[node] = UInt32(out.count)
          out.append(.zero)
          home.append(cell)
        }
        out[Int(skin[node]!)] += way
        return skin[node]!
      }
      var last = [UInt32]()
      for z in 0..<many.z {
        for y in 0..<many.y {
          for x in 0..<many.x {
            guard let c = of[[x, y, z]] else { continue }
            for axis in 0..<3 {
              for up in 0...1 {
                var beside = SIMD3(x, y, z)
                beside[axis] += up == 1 ? 1 : -1
                guard of[beside] == nil else { continue }
                let u = (axis + 1) % 3, v = (axis + 2) % 3, from = up << axis
                var way = V.zero
                way[axis] = up == 1 ? 1 : -1
                let k = [from, from | 1 << u, from | 1 << u | 1 << v, from | 1 << v].map { point(cells[c][$0], c, way) }
                triangles += up == 1 ? ((x + y + z) % 2 == 0 ? [[k[0], k[1], k[2]], [k[0], k[2], k[3]]] : [[k[0], k[1], k[3]], [k[1], k[2], k[3]]])
                  : ((x + y + z) % 2 == 0 ? [[k[0], k[2], k[1]], [k[0], k[3], k[2]]] : [[k[0], k[3], k[1]], [k[1], k[3], k[2]]])
              }
            }
          }
        }
      }
      last = Array(repeating: 0, count: out.count)
      for (node, i) in skin { last[Int(i)] = node }
      for i in out.indices {
        let node = nodes[Int(last[i])], c = cells[home[i]], low = nodes[Int(c[0])]
        let p = simd_clamp(node - inset * simd_sign(out[i]), low, low + size), u = (p - low) / size
        points.append(p)
        // On the six corners' ways through the box the nearest one's: along the greatest first.
        let order = [0, 1, 2].sorted { u[$0] > u[$1] }, a = 1 << order[0], b = a | 1 << order[1]
        joints.append([c[0], c[a], c[b], c[7]])
        shares.append([1 - u[order[0]], u[order[0]] - u[order[1]], u[order[1]] - u[order[2]], u[order[2]]])
      }
    }
  }
  static func body(_ lattice: Lattice, _ settings: SoftSettings, at: V = .zero, turned: simd_quatf = simd_quatf(angle: 0, axis: V(0, 1, 0)), pins: [ClothPin] = [], speed: V = .zero) -> BodyCloth {
    func there(_ p: V) -> V { at + turned.act(p) }
    var filling = BodyFilling(size: lattice.size, cells: lattice.cells, fill: Array(repeating: 1, count: lattice.cells.count), nodes: lattice.nodes.map(there), joints: lattice.joints, shares: lattice.shares, settings: settings)
    if speed != .zero { filling.speeds = Array(repeating: speed, count: lattice.nodes.count) }
    return BodyCloth(points: lattice.points.map(there), triangles: lattice.triangles, made: lattice.points, pins: pins, filling: filling)
  }
  /// How far each of some places is from a closed surface, below 0 for those in it.
  static func distances(_ places: [V], _ x: [V], _ triangles: [SIMD3<UInt32>]) -> [Float] {
    let faces = triangles.map { t -> V in normalize(cross(x[Int(t.y)] - x[Int(t.x)], x[Int(t.z)] - x[Int(t.x)])) }
    @Sendable func one(_ p: V) -> Float {
      var least = Float.infinity
      for (t, n) in zip(triangles, faces) {
        let a = x[Int(t.x)], b = x[Int(t.y)], c = x[Int(t.z)], h = dot(p - a, n)
        guard abs(h) < least else { continue }
        let q = p - h * n, at = [a, b, c]
        var near = q, isIn = true
        for k in 0..<3 where dot(cross(at[(k + 1) % 3] - at[k], q - at[k]), n) < 0 { isIn = false }
        if !isIn {
          var best = Float.infinity
          for k in 0..<3 {
            let from = at[k], along = at[(k + 1) % 3] - from, s = simd_clamp(dot(p - from, along) / length_squared(along), 0, 1), place = from + s * along, d = distance(p, place)
            if d < best { (best, near) = (d, place) }
          }
        }
        least = min(least, distance(p, near))
      }
      // It is in it when the surface goes around it: that is known also beside a fold, where the ways out of what is near say nothing.
      var turns: Float = 0
      for t in triangles {
        let a = x[Int(t.x)] - p, b = x[Int(t.y)] - p, c = x[Int(t.z)] - p, la = length(a), lb = length(b), lc = length(c)
        turns += atan2(dot(a, cross(b, c)), la * lb * lc + dot(a, b) * lc + dot(b, c) * la + dot(c, a) * lb)
      }
      return turns > .pi ? -least : least
    }
    // Whoever is farther than 5 mm from all of it is only asked how far from the box around it.
    let low = x.reduce(x[0], simd_min), high = x.reduce(x[0], simd_max)
    var far = Array(repeating: Float(0), count: places.count)
    far.withUnsafeMutableBufferPointer { out in
      nonisolated(unsafe) let to = out.baseAddress!
      DispatchQueue.concurrentPerform(iterations: places.count) { i in
        let p = places[i], beside = length(simd_max(simd_max(low - p, p - high), .zero))
        to[i] = beside > 0.005 ? beside : one(p)
      }
    }
    return far
  }
  /// How often edges of either of two surfaces go through triangles of the other one.
  static func cuts(_ x: [V], _ triangles: [SIMD3<UInt32>], _ y: [V], _ sheet: [SIMD3<UInt32>]) -> Int {
    func one(_ x: [V], _ t: [SIMD3<UInt32>], _ y: [V], _ s: [SIMD3<UInt32>]) -> Int {
      var edges = Set<SIMD2<UInt32>>(), far: Float = 0
      for c in t { for (a, b) in [(c.x, c.y), (c.y, c.z), (c.z, c.x)] { edges.insert([min(a, b), max(a, b)]); far = max(far, distance(x[Int(a)], x[Int(b)])) } }
      var wide: Float = 0
      for c in s { wide = max(wide, max(distance(y[Int(c.x)], y[Int(c.y)]), distance(y[Int(c.x)], y[Int(c.z)]))) }
      let list = Array(edges), near = (far + wide) * (far + wide)
      var counts = Array(repeating: 0, count: list.count)
      counts.withUnsafeMutableBufferPointer { out in
        nonisolated(unsafe) let out = out.baseAddress!
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
          let p = x[Int(list[i].x)], d = x[Int(list[i].y)] - p
          for c in s {
            let a = y[Int(c.x)], s = p - a
            if dot(s, s) > near { continue }
            let u = y[Int(c.y)] - a, v = y[Int(c.z)] - a, h = cross(d, v), by = dot(u, h)
            guard abs(by) > 1e-20 else { continue }
            let f = dot(s, h) / by, q = cross(s, u), g = dot(d, q) / by, r = dot(v, q) / by
            if f >= 0, g >= 0, f + g <= 1, r > 0, r < 1 { out[i] += 1 }
          }
        }
      }
      return counts.reduce(0, +)
    }
    return one(x, triangles, y, sheet) + one(y, sheet, x, triangles)
  }
  /// Which share of the whole weight each node has.
  static func shares(_ lattice: Lattice) -> [Float] {
    var shares = Array(repeating: Float(0), count: lattice.nodes.count)
    for c in lattice.cells { for k in 0..<8 { shares[Int(c[k])] += 1 / Float(8 * lattice.cells.count) } }
    return shares
  }
  /// How large all boxes are together, and the smallest and the largest against how they were made.
  static func volume(_ x: [V], _ lattice: Lattice) -> (all: Float, least: Float, most: Float) {
    let made = lattice.size.x * lattice.size.y * lattice.size.z
    var all: Float = 0, least = Float.infinity, most = -Float.infinity
    for c in lattice.cells {
      func side(_ bit: Int) -> V { (0..<8).reduce(V.zero) { $0 + ($1 & bit != 0 ? 0.25 : -0.25) * x[Int(c[$1])] } }
      let v = dot(cross(side(1), side(2)), side(4))
      all += v
      (least, most) = (min(least, v / made), max(most, v / made))
    }
    return (all, least, most)
  }
}
