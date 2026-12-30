import Foundation
import simd

/// How high the highest thing is at each place, as rain meets them from above.
public struct TopMap: Equatable, Sendable {
  /// x and z of the lowest corner.
  public let origin: SIMD2<Float>
  /// The side of a cell in metres.
  public let cell: Float
  public let count: SIMD2<Int32>
  /// Metres, x first, then z; the middle of each cell. -infinity where there is nothing.
  public private(set) var heights: [Float]

  public init(middle: SIMD2<Float>, size: SIMD2<Float>, cell: Float, ground: Float?) throws {
    guard cell > 0, size.min() > 0 else { throw EffectError("The area under the rain and its cells have to be larger than nothing.") }
    let across = simd_max((size / cell - 0.001).rounded(.up), SIMD2(repeating: 1))
    guard across.x * across.y <= Float(1 << 20) else { throw EffectError("That area would have more than a million cells under the rain. Take larger cells or a smaller area.") }
    self.cell = cell
    count = SIMD2<Int32>(across)
    origin = middle - across * cell / 2
    heights = [Float](repeating: ground ?? -.infinity, count: Int(count.x) * Int(count.y))
  }

  /// Raises it to the top of a thing.
  public mutating func cover(_ thing: AirObstacle) {
    let reach = thing.shape.reach, middle = SIMD2(thing.position.x, thing.position.z), back = thing.rotation.inverse
    let last = SIMD2(Float(count.x - 1), Float(count.y - 1))
    let from = ((middle - reach - origin) / cell - 0.5).rounded(.up), to = ((middle + reach - origin) / cell - 0.5).rounded(.down)
    guard from.x <= min(to.x, last.x), from.y <= min(to.y, last.y), to.x >= 0, to.y >= 0 else { return }
    for z in Int(max(from.y, 0))...Int(min(to.y, last.y)) {
      for x in Int(max(from.x, 0))...Int(min(to.x, last.x)) {
        let at = origin + SIMD2(Float(x) + 0.5, Float(z) + 0.5) * cell, index = x + Int(count.x) * z
        var y = thing.position.y + reach
        // Down from the highest it could be, by the distance to it, until it is met.
        for _ in 0..<64 where y >= thing.position.y - reach && y > heights[index] {
          let distance = thing.shape.distance(back.act(SIMD3(at.x, y, at.y) - thing.position))
          if distance < 0.0005 {
            heights[index] = max(heights[index], y - distance)
            break
          }
          y -= max(distance, 0.001)
        }
      }
    }
  }

  /// Raises it to the tops of many boxes at once, given by half of their sizes, their middles and their turns. What is smaller than a cell may be missed.
  public mutating func cover(boxes halves: [SIMD3<Float>], _ middles: [SIMD4<Float>], _ turns: [SIMD4<Float>]) {
    precondition(halves.count == middles.count && halves.count == turns.count)
    let width = Int(count.x), last = SIMD2(Float(count.x - 1), Float(count.y - 1)), origin = origin, cell = cell
    heights.withUnsafeMutableBufferPointer { heights in
      for i in halves.indices {
        let middle = SIMD3(middles[i].x, middles[i].y, middles[i].z), axes = simd_float3x3(simd_quatf(vector: turns[i])), half = halves[i], reach = length(half)
        // In cells, with the middle of the first one at 0.
        let at = (SIMD2(middle.x, middle.z) - origin) / cell - 0.5, far = reach / cell
        guard at.x + far >= 0, at.y + far >= 0, at.x - far <= last.x, at.y - far <= last.y else { continue }
        // Of each pair of faces the one that looks up, from its corner along both of its edges.
        for k in 0..<3 {
          let a = (k + 1) % 3, b = (k + 2) % 3, along = axes[a] * (2 * half[a]), aside = axes[b] * (2 * half[b])
          let corner = middle + axes[k] * (axes[k].y < 0 ? -half[k] : half[k]) - (along + aside) / 2
          let p = (SIMD2(corner.x, corner.z) - origin) / cell - 0.5, u = SIMD2(along.x, along.z) / cell, v = SIMD2(aside.x, aside.z) / cell, area = u.x * v.y - u.y * v.x
          guard abs(area) > 1e-6 else { continue }
          let low = simd_max((p + simd_min(u, .zero) + simd_min(v, .zero)).rounded(.up), .zero), high = simd_min((p + simd_max(u, .zero) + simd_max(v, .zero)).rounded(.down), last)
          guard low.x <= high.x, low.y <= high.y else { continue }
          for z in Int(low.y)...Int(high.y) {
            for x in Int(low.x)...Int(high.x) {
              let d = SIMD2(Float(x), Float(z)) - p, s = (d.x * v.y - d.y * v.x) / area, t = (u.x * d.y - u.y * d.x) / area
              guard min(s, t) >= -1e-4, max(s, t) <= 1.0001 else { continue }
              heights[x + width * z] = max(heights[x + width * z], corner.y + s * along.y + t * aside.y)
            }
          }
        }
      }
    }
  }

  /// Raises it to the top of a mesh: three corners for each triangle, in metres. What is thinner than a cell may be missed.
  public mutating func cover(_ points: [SIMD3<Float>], corners: [UInt32]) {
    let width = Int(count.x), last = SIMD2(Float(count.x - 1), Float(count.y - 1)), origin = origin, cell = cell
    heights.withUnsafeMutableBufferPointer { heights in
      for i in stride(from: 0, to: corners.count - 2, by: 3) {
        let all = [Int(corners[i]), Int(corners[i + 1]), Int(corners[i + 2])]
        guard all.allSatisfy({ $0 < points.count }) else { continue }
        // In cells, with the middle of the first one at 0.
        func flat(_ p: SIMD3<Float>) -> SIMD2<Float> { (SIMD2(p.x, p.z) - origin) / cell - 0.5 }
        let a = flat(points[all[0]]), b = flat(points[all[1]]), c = flat(points[all[2]]), ab = b - a, ac = c - a
        let area = ab.x * ac.y - ab.y * ac.x
        let low = simd_max(simd_min(a, simd_min(b, c)).rounded(.up), .zero), high = simd_min(simd_max(a, simd_max(b, c)).rounded(.down), last)
        guard abs(area) > 1e-9, low.x <= high.x, low.y <= high.y else { continue }
        let (p, q, r) = (points[all[0]].y, points[all[1]].y, points[all[2]].y)
        for z in Int(low.y)...Int(high.y) {
          for x in Int(low.x)...Int(high.x) {
            let d = SIMD2(Float(x), Float(z)) - a, v = (d.x * ac.y - d.y * ac.x) / area, w = (ab.x * d.y - ab.y * d.x) / area
            guard v >= -1e-4, w >= -1e-4, v + w <= 1.0001 else { continue }
            heights[x + width * z] = max(heights[x + width * z], p + v * (q - p) + w * (r - p))
          }
        }
      }
    }
  }

  /// Height and depth of each cell, one after the other, for a shader.
  public func pack(_ depths: [Float], into cells: UnsafeMutablePointer<SIMD2<Float>>) {
    for i in 0..<heights.count { cells[i] = SIMD2(heights[i], i < depths.count ? depths[i] : 0) }
  }

  /// Between the cells, or of the nearest cell outside. Where one of the four around has nothing, or they differ by more than a cell and a half, that of the cell it is in.
  public func height(at p: SIMD2<Float>) -> Float {
    let width = Int(count.x), last = SIMD2(Float(count.x - 1), Float(count.y - 1)), at = (p - origin) / cell
    let g = simd_clamp(at - 0.5, .zero, last), low = g.rounded(.down), high = simd_min(low + 1, last), t = g - low
    let x0 = Int(low.x), x1 = Int(high.x), z0 = width * Int(low.y), z1 = width * Int(high.y)
    return heights.withUnsafeBufferPointer { h in
      let a = h[x0 + z0], b = h[x1 + z0], c = h[x0 + z1], d = h[x1 + z1]
      let least = min(a, b, c, d), most = max(a, b, c, d)
      if least == -.infinity || most - least > 1.5 * cell {
        let own = simd_clamp(at.rounded(.down), .zero, last)
        return h[Int(own.x) + width * Int(own.y)]
      }
      let near = a + (b - a) * t.x, far = c + (d - c) * t.x
      return near + (far - near) * t.y
    }
  }
}
