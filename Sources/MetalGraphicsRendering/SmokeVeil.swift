import MetalGraphicsMachines
import simd

/// The smoke of a scene as the shaders take it (`haze` in Studio.metal): a ball around every sixteen puffs, so that a ray passes most of
/// them by at once, then the puffs: the middle, and in the last number two halves, the radius and how dense it is, or below 0 how bright.
struct SmokeVeil {
  static let together = 16
  private(set) var rows = [SIMD4<Float>]()
  private(set) var groups = 0, puffs = 0

  /// The middle and radius of a puff.
  func ball(_ i: Int) -> SIMD4<Float> {
    var b = rows[groups + i]
    b.w = Float(Float16(bitPattern: UInt16(truncatingIfNeeded: b.w.bitPattern)))
    return b
  }

  /// Takes the smoke of all traces, in the scene's space.
  mutating func take(_ traces: [RoadTraces]) {
    rows.removeAll(keepingCapacity: true)
    puffs = traces.reduce(0) { $0 + $1.smoke.count }
    groups = (puffs + Self.together - 1) / Self.together
    guard puffs > 0 else { return }
    rows.append(contentsOf: repeatElement(.zero, count: groups))
    for t in traces where !t.smoke.isEmpty {
      let size = simd_length(t.place.columns.1)
      for p in t.smoke {
        let at = t.place * SIMD4(p.ball.x, p.ball.y, p.ball.z, 1)
        // A ray through the middle of a ball that is (1 - r²)² dense goes through 16/15 of it.
        // Fire is below 0.
        let radius = Float16(p.ball.w * size), dense = Float16((p.glow > 0 ? -p.glow : p.depth) * 15 / 16)
        rows.append(SIMD4(at.x, at.y, at.z, Float(bitPattern: UInt32(radius.bitPattern) | UInt32(dense.bitPattern) << 16)))
      }
    }
    for g in 0..<groups {
      let mine = g * Self.together..<min(puffs, (g + 1) * Self.together)
      var low = SIMD3<Float>(repeating: .infinity), high = -low
      for i in mine {
        let b = ball(i), p = SIMD3(b.x, b.y, b.z)
        low = simd_min(low, p - b.w)
        high = simd_max(high, p + b.w)
      }
      let middle = (low + high) / 2
      let reach = mine.reduce(Float(0)) { let b = ball($1); return max($0, simd_distance(middle, SIMD3(b.x, b.y, b.z)) + b.w) }
      rows[g] = SIMD4(middle, reach)
    }
  }

  /// The pixels that could show some of it: the first, and how many. All of them when it is around the camera.
  func window(_ viewProjection: simd_float4x4, _ size: SIMD2<Int>) -> SIMD4<UInt32> {
    var low = SIMD2<Float>(repeating: .infinity), high = -low
    for g in 0..<groups {
      let b = rows[g]
      for k in 0..<8 {
        let corner = SIMD3<Float>(k & 1 == 0 ? -b.w : b.w, k & 2 == 0 ? -b.w : b.w, k & 4 == 0 ? -b.w : b.w)
        let p = viewProjection * SIMD4(SIMD3(b.x, b.y, b.z) + corner, 1)
        guard p.w > 0.01 else { return [0, 0, UInt32(size.x), UInt32(size.y)] }
        low = simd_min(low, SIMD2(p.x, -p.y) / p.w)
        high = simd_max(high, SIMD2(p.x, -p.y) / p.w)
      }
    }
    let whole = SIMD2<Float>(Float(size.x), Float(size.y))
    let a = simd_clamp((low * 0.5 + 0.5) * whole, .zero, whole).rounded(.down), b = simd_clamp((high * 0.5 + 0.5) * whole, .zero, whole).rounded(.up)
    return [UInt32(a.x), UInt32(a.y), UInt32(max(0, b.x - a.x)), UInt32(max(0, b.y - a.y))]
  }
}
