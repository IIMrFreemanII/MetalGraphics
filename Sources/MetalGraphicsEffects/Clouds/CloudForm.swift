import Foundation
import simd

/// A cloud made of noise, or fog in one place: a ball or a box that round bulges eat into from its edges.
///
/// The bulges are balls around points strewn in cells as large as they are, so there are hollows with sharp creases between round heads, as in a heap cloud. Each finer kind is half as large as the one
/// before. The same settings give the same numbers on every computer.
public struct CloudForm: Equatable, Sendable {
  public enum Shape: String, CaseIterable, Sendable { case ball, box }
  public var shape: Shape
  /// Metres across, upwards and along.
  public var size: SIMD3<Float>
  /// How much of it is cloud, 0 to 1. With little there is only a shred here and there.
  public var fill: Float
  /// Metres across of the largest bulges, how many finer kinds there are, and how much each counts next to the one before.
  public var billows: Float, detail: Int, rough: Float
  /// 0 for edges as sharp as the cells, 1 for a cloud that only slowly gets thicker inwards.
  public var soft: Float
  /// How much of its fine bulges are hollows instead, which leaves shreds at its edges.
  public var wisps: Float
  /// How much of a ball is cut off below, 1 for half of it.
  public var flat: Float
  /// How much thinner it is on top than at its foot.
  public var settles: Float
  public var seed: Int
  /// Metres a second that its bulges go through it, and how often in a minute each one has come and gone.
  public var drift: SIMD3<Float>, pace: Float
  /// Metres. A cloud of too many cells gets larger ones.
  public var cell: Float

  public init(shape: Shape = .ball, size: SIMD3<Float> = [4, 2.6, 4], fill: Float = 0.8, billows: Float = 1.2, detail: Int = 5, rough: Float = 0.5, soft: Float = 0.25, wisps: Float = 0,
              flat: Float = 0, settles: Float = 0, seed: Int = 1, drift: SIMD3<Float> = .zero, pace: Float = 0, cell: Float = 0.04) {
    (self.shape, self.size, self.fill, self.billows, self.detail, self.rough, self.soft) = (shape, size, fill, billows, detail, rough, soft)
    (self.wisps, self.flat, self.settles, self.seed, self.drift, self.pace, self.cell) = (wisps, flat, settles, seed, drift, pace, cell)
  }
  /// Whether it is another one at another time.
  public var moves: Bool { pace > 0 || drift != .zero }

  /// How dense it is, 0 to 1, so many seconds into the scene, around the middle of its foot.
  public func bricks(at time: Double = 0) throws -> CloudBricks {
    var cell = max(cell, size.max() / Float(500 * CloudBricks.block))
    while true {
      do { return try bricks(at: time, cell: cell) } catch {
        cell *= 1.26
        guard cell < size.max() else { throw error }
      }
    }
  }

  /// One kind of bulges.
  private struct Kind {
    var size, share: Float
    /// Where the scene's middle is in their cells.
    var cell: SIMD3<Int>, place: SIMD3<Float>
    var turned: Float, number: UInt32
  }

  private func bricks(at time: Double, cell: Float) throws -> CloudBricks {
    let wide = cell * Float(CloudBricks.block), blocks = pointwiseMax(SIMD3<Int>((size / wide - 0.001).rounded(.up)), .one), whole = wide * SIMD3<Float>(blocks), origin = SIMD3(-whole.x / 2, 0, -whole.z / 2)
    var some = [Kind](), share: Float = 1
    for i in 0..<max(detail, 1) {
      let large = billows / Float(1 << i), counts = min(1, large / cell / 2 - 1)
      guard counts > 0 || i == 0 else { break }
      let at = (SIMD3<Double>(origin) - time * SIMD3<Double>(drift)) / Double(large), low = at.rounded(.down)
      some.append(.init(size: large, share: share * max(counts, 0.01), cell: SIMD3<Int>(low), place: SIMD3<Float>(at - low), turned: i < 2 ? 0 : wisps, number: UInt32(i)))
      share *= rough
    }
    let all = some.reduce(0) { $0 + $1.share }, kinds = some.map { kind in
      var kind = kind
      kind.share /= all
      return kind
    }
    let half = size / 2, band = simd_min(SIMD3(repeating: 0.8 * billows), 0.8 * half), edge = 0.04 + 0.96 * soft, side = CloudBricks.side, row = 40
    let turn = time * Double(pace) / 60, round = Float(turn - turn.rounded(.down)), whole2 = UInt32(truncatingIfNeeded: seed)

    /// 0 at the edge of the shape and outside, 1 from a bulge's width on.
    @Sendable func inside(_ p: SIMD3<Float>) -> Float {
      if shape == .box {
        let to = simd_min(simd_max((half - simd_abs(p - [0, half.y, 0])) / band, .zero), .one), up = min(max((size.y - p.y) / (0.9 * size.y), 0), 1)
        return min(to.x, to.z) * up
      }
      let q = p - [0, half.y, 0], a = simd_length(q / half), b = simd_length(q / (half * half)), deep = b > 1e-9 ? a * (1 - a) / b : half.min()
      let cut = flat > 0 ? 2.5 * (q.y + half.y * (1 - flat)) : .infinity
      return min(max(min(deep, cut) / band.min(), 0), 1)
    }
    return try CloudBricks(origin: origin, cell: cell, blocks: blocks) { block, brick in
      let first = origin + cell * (SIMD3<Float>(CloudBricks.block &* block) - 0.5)
      // How far inside the shape each cell is, with rows of 40 so that eight of them fit at a time.
      withUnsafeTemporaryAllocation(of: Float.self, capacity: 3 * row * side * side) { room in
        let deep = UnsafeMutableBufferPointer(rebasing: room[0..<row * side * side]), sum = UnsafeMutableBufferPointer(rebasing: room[row * side * side..<2 * row * side * side])
        let near = UnsafeMutableBufferPointer(rebasing: room[2 * row * side * side..<3 * row * side * side])
        var most: Float = 0
        for k in 0..<side {
          for j in 0..<side {
            let at = row * (j + side * k)
            for i in 0..<row {
              deep[at + i] = i < side ? inside(first + cell * SIMD3(Float(i), Float(j), Float(k))) : 0
              most = max(most, deep[at + i])
            }
          }
        }
        guard most > 0 else { return }
        sum.update(repeating: 0)
        for kind in kinds {
          near.update(repeating: 1)
          Self.strew(kind, seed: whole2, round: round, step: cell / kind.size, from: kind.place + (first - origin) / kind.size, into: near, row: row)
          for i in sum.indices { sum[i] += kind.share * (kind.turned * near[i] + (1 - kind.turned) * (1 - near[i])) }
        }
        for k in 0..<side {
          for j in 0..<side {
            let at = row * (j + side * k), thin = 1 - settles * min(max((first.y + cell * Float(j)) / size.y, 0), 1)
            for i in 0..<side where deep[at + i] > 0 {
              let much = (sum[at + i] - 1 + fill * deep[at + i]) / edge
              brick[i + side * (j + side * k)] = Float16(min(max(much, 0), 1) * thin)
            }
          }
        }
      }
    }
  }

  /// Puts the square of the way to the nearest of its points into `near`, where that is less than 1. All in cells of that kind.
  private static func strew(_ kind: Kind, seed: UInt32, round: Float, step: Float, from: SIMD3<Float>, into near: UnsafeMutableBufferPointer<Float>, row: Int) {
    let side = CloudBricks.side, to = from + step * Float(side - 1), low = SIMD3<Int>((from - 1).rounded(.down)), high = SIMD3<Int>((to + 1).rounded(.down))
    let steps = SIMD8<Float>(0, 1, 2, 3, 4, 5, 6, 7) * step, rows = UnsafeMutableRawPointer(near.baseAddress!)
    for z in low.z...high.z {
      for y in low.y...high.y {
        for x in low.x...high.x {
          let c = SIMD3(x, y, z), p = SIMD3<Float>(c) + point(c &+ kind.cell, kind.number, seed, round)
          let j0 = max(Int(((p.y - 1 - from.y) / step).rounded(.up)), 0), j1 = min(Int(((p.y + 1 - from.y) / step).rounded(.down)), side - 1)
          let k0 = max(Int(((p.z - 1 - from.z) / step).rounded(.up)), 0), k1 = min(Int(((p.z + 1 - from.z) / step).rounded(.down)), side - 1)
          guard j0 <= j1, k0 <= k1 else { continue }
          for k in k0...k1 {
            let dz = from.z + step * Float(k) - p.z
            for j in j0...j1 {
              let dy = from.y + step * Float(j) - p.y, off = dy * dy + dz * dz
              guard off < 1 else { continue }
              let reach = (1 - off).squareRoot(), i0 = max(Int(((p.x - reach - from.x) / step).rounded(.up)), 0), i1 = min(Int(((p.x + reach - from.x) / step).rounded(.down)), side - 1)
              guard i0 <= i1 else { continue }
              for e in i0 / 8...i1 / 8 {
                let at = rows + 4 * (8 * e + row * (j + side * k)), dx = steps + (from.x + step * Float(8 * e) - p.x), d = dx * dx + off
                at.storeBytes(of: pointwiseMin(at.loadUnaligned(as: SIMD8<Float>.self), d), as: SIMD8<Float>.self)
              }
            }
          }
        }
      }
    }
  }

  /// Where the point of a cell is in it.
  private static func point(_ c: SIMD3<Int>, _ kind: UInt32, _ seed: UInt32, _ round: Float) -> SIMD3<Float> {
    var h = SIMD3(UInt32(truncatingIfNeeded: c.x), UInt32(truncatingIfNeeded: c.y), UInt32(truncatingIfNeeded: c.z)) &+ SIMD3(seed &* 0x9e37_79b9, kind &* 0x85eb_ca6b, seed ^ kind &* 0xc2b2_ae35)
    // Whole numbers stirred until none of them says anything of the others (the three-way PCG of Jarzynski and Olano, 2020).
    h = h &* 1_664_525 &+ 1_013_904_223
    for _ in 0..<2 {
      h.x &+= h.y &* h.z
      h.y &+= h.z &* h.x
      h.z &+= h.x &* h.y
      h ^= h &>> 16
    }
    let u = SIMD3<Float>(Float(h.x >> 8), Float(h.y >> 8), Float(h.z >> 8)) / 16_777_216
    guard round > 0 else { return u }
    // Each goes round once in a turn of the clock, from where it stands: a little way along each axis, at a beat of its own.
    func wave(_ x: Float) -> Float {
      let v = x - x.rounded(.down)
      return v < 0.5 ? 16 * v * (0.5 - v) : -16 * (v - 0.5) * (1 - v)
    }
    let beat = SIMD3<Float>(1 + Float(h.x & 1), 1 + Float(h.y & 1), 1 + Float(h.z & 1)) * round
    let q = u + 0.35 * SIMD3(wave(beat.x + u.y) - wave(u.y), wave(beat.y + u.z) - wave(u.z), wave(beat.z + u.x) - wave(u.x))
    return simd_min(simd_max(q, .zero), .one)
  }
}
