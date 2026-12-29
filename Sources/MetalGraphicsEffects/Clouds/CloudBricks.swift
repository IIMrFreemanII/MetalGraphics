import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// A cloud as numbers: how dense it is in small cells, kept only where there is something of it. They lie as `AirVolume` has them, so a renderer takes a cloud as it takes smoke.
///
/// Its bricks are in the order of its blocks, so the same cloud always has the same numbers.
public struct CloudBricks: Equatable, Sendable {
  /// Cells along a side of a block, and of its brick, which has one more all around.
  public static let block = 32, side = 34
  /// Values of a brick.
  public static let size = side * side * side
  /// The most bricks that a cloud has: so many a texture of Metal holds.
  public static let most = 3840

  /// The lowest corner of its box, and the side of a cell, in metres.
  public private(set) var origin: SIMD3<Float>, cell: Float
  /// Blocks along x, y and z.
  public let blocks: SIMD3<Int>
  /// Which brick each block has, counted from 1, or 0 for none. x goes fastest, then y.
  public let pages: [UInt16]
  /// How dense it is at the middle of each cell, brick by brick, in grams of soot for each cubic metre as smoke is. x goes fastest, then y.
  public let values: [Float16]
  /// The most of each 8 cells and of those beside them, in one grid of the whole box.
  public let tops: [Float16]
  /// The lowest and the highest cell with something in it, counted from the corner.
  private let low, high: SIMD3<Int>

  public var count: Int { values.count / Self.size }
  public var cells: SIMD3<Int> { Self.block &* blocks }
  public var isEmpty: Bool { values.isEmpty }
  /// The box around the cells that have something of it, in metres. Nil when there is nothing.
  public var bounds: (low: SIMD3<Float>, high: SIMD3<Float>)? { low.x > high.x ? nil : (origin + cell * SIMD3<Float>(low), origin + cell * SIMD3<Float>(high &+ 1)) }
  private static func place(_ i: Int, _ blocks: SIMD3<Int>) -> SIMD3<Int> { SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y)) }

  /// Asks `fill` for the values of the bricks of all blocks that `holds` does not rule out. The value at `x + 34 * (y + 34 * z)` is for the cell `32 * block + [x, y, z] - 1`: a brick begins one cell
  /// before its block. What `fill` gets is all 0, and a brick that it leaves so is not kept. It is called on several threads at once.
  public init(origin: SIMD3<Float>, cell: Float, blocks: SIMD3<Int>, holds: (SIMD3<Int>) -> Bool = { _ in true },
              fill: @Sendable (_ block: SIMD3<Int>, _ values: UnsafeMutableBufferPointer<Float16>) -> Void) throws {
    guard blocks.min() > 0, blocks.max() <= 512, cell > 0, cell.isFinite else { throw EffectError("A cloud has 32 to 16384 cells a side.") }
    let all = blocks.x * blocks.y * blocks.z, wanted = (0..<all).filter { holds(Self.place($0, blocks)) }, atOnce = min(max(wanted.count, 1), 512), size = Self.size
    var pages = [UInt16](repeating: 0, count: all), tops = [Float16](repeating: 0, count: 64 * all), values = [Float16]()
    values.reserveCapacity(min(wanted.count, Self.most) * size)
    nonisolated(unsafe) let room = UnsafeMutableBufferPointer<Float16>.allocate(capacity: atOnce * size), most = UnsafeMutableBufferPointer<Float16>.allocate(capacity: atOnce * 64)
    nonisolated(unsafe) let ends = UnsafeMutableBufferPointer<(low: SIMD3<Int>, high: SIMD3<Int>)>.allocate(capacity: atOnce)
    var low = SIMD3<Int>(repeating: .max), high = SIMD3<Int>(repeating: .min)
    defer {
      room.deallocate()
      most.deallocate()
      ends.deallocate()
    }
    for first in stride(from: 0, to: wanted.count, by: atOnce) {
      let some = min(atOnce, wanted.count - first)
      DispatchQueue.concurrentPerform(iterations: some) { i in
        let brick = UnsafeMutableBufferPointer(rebasing: room[i * size..<(i + 1) * size])
        brick.update(repeating: 0)
        fill(Self.place(wanted[first + i], blocks), brick)
        for k in 0..<64 { most[64 * i + k] = Self.top(brick, SIMD3(k % 4, k / 4 % 4, k / 16)) }
        ends[i] = Self.ends(brick)
      }
      for i in 0..<some where most[64 * i..<64 * (i + 1)].contains(where: { $0 > 0 }) {
        guard values.count < Self.most * size else { throw EffectError("The cloud has too many cells: make them larger.") }
        values.append(contentsOf: room[i * size..<(i + 1) * size])
        let at = Self.place(wanted[first + i], blocks)
        pages[wanted[first + i]] = UInt16(values.count / size)
        if ends[i].low.x <= ends[i].high.x { (low, high) = (pointwiseMin(low, Self.block &* at &+ ends[i].low), pointwiseMax(high, Self.block &* at &+ ends[i].high)) }
        for k in 0..<64 {
          let to = 4 &* at &+ SIMD3(k % 4, k / 4 % 4, k / 16)
          tops[to.x + 4 * blocks.x * (to.y + 4 * blocks.y * to.z)] = most[64 * i + k]
        }
      }
    }
    (self.origin, self.cell, self.blocks, self.pages, self.values, self.tops, self.low, self.high) = (origin, cell, blocks, pages, values, tops, low, high)
  }
  /// The lowest and the highest cell of a block with something in it. The lowest is above the highest when it has none.
  private static func ends(_ brick: UnsafeMutableBufferPointer<Float16>) -> (low: SIMD3<Int>, high: SIMD3<Int>) {
    var low = SIMD3<Int>(repeating: .max), high = SIMD3<Int>(repeating: .min)
    for z in 0..<block {
      for y in 0..<block {
        let row = 1 + side * (y + 1 + side * (z + 1))
        guard let first = (0..<block).first(where: { brick[row + $0] > 0 }) else { continue }
        var last = block - 1
        while brick[row + last] <= 0 { last -= 1 }
        (low, high) = (pointwiseMin(low, [first, y, z]), pointwiseMax(high, [last, y, z]))
      }
    }
    return (low, high)
  }
  /// The most of eight cells a side and of those beside them.
  private static func top(_ brick: UnsafeMutableBufferPointer<Float16>, _ at: SIMD3<Int>) -> Float16 {
    var top = Float16(0)
    for z in 8 * at.z..<8 * at.z + 10 {
      for y in 8 * at.y..<8 * at.y + 10 {
        let row = 8 * at.x + side * (y + side * z)
        for x in row..<row + 10 { top = max(top, brick[x]) }
      }
    }
    return top
  }

  // MARK: Reading it

  /// How dense it is at a place, between the middles of its cells, as a renderer sees it.
  public func density(at place: SIMD3<Float>) -> Float { values.withUnsafeBufferPointer { density($0, (place - origin) / cell) } }
  /// `p` counts cells from the lowest corner.
  private func density(_ values: UnsafeBufferPointer<Float16>, _ p: SIMD3<Float>) -> Float {
    let wide = Float(Self.block), at = (p / wide).rounded(.down)
    guard at.x >= 0, at.y >= 0, at.z >= 0, at.x < Float(blocks.x), at.y < Float(blocks.y), at.z < Float(blocks.z) else { return 0 }
    let block = SIMD3<Int>(at), brick = Int(pages[block.x + blocks.x * (block.y + blocks.y * block.z)])
    guard brick > 0 else { return 0 }
    let q = p - wide * at + 0.5, low = q.rounded(.down), t = q - low, from = SIMD3<Int>(low), side = Self.side
    let first = (brick - 1) * Self.size + from.x + side * (from.y + side * from.z)
    func mixed(_ i: Int) -> Float { Float(values[i]) * (1 - t.x) + Float(values[i + 1]) * t.x }
    let near = mixed(first) * (1 - t.y) + mixed(first + side) * t.y, far = mixed(first + side * side) * (1 - t.y) + mixed(first + side * side + side) * t.y
    return near * (1 - t.z) + far * t.z
  }

  // MARK: Somewhere else

  /// The cloud where a matrix puts it. One that is only moved and made larger or smaller evenly keeps its numbers. Others are sampled anew along the world's axes, in cells as small as they get anywhere, or
  /// in larger ones where there would be too many. It is as dense as before, however large it gets.
  public func placed(_ m: simd_float4x4) throws -> CloudBricks {
    let x = SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z), y = SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z), z = SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
    let move = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z), scale = SIMD3(simd_length(x), simd_length(y), simd_length(z)), even = x.x
    guard abs(m.determinant) > 1e-12, scale.min() > 1e-6 else { throw EffectError("A cloud cannot be flat.") }
    if even > 0, simd_distance(x, [even, 0, 0]) + simd_distance(y, [0, even, 0]) + simd_distance(z, [0, 0, even]) < 1e-5 * even {
      var moved = self
      (moved.origin, moved.cell) = (even * origin + move, even * cell)
      return moved
    }
    guard var bounds else { return self }
    // It fades out half a cell beyond its last ones.
    (bounds.low, bounds.high) = (bounds.low - cell / 2, bounds.high + cell / 2)
    var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
    for i in 0..<8 {
      let p = SIMD3(i & 1 == 0 ? bounds.low.x : bounds.high.x, i & 2 == 0 ? bounds.low.y : bounds.high.y, i & 4 == 0 ? bounds.low.z : bounds.high.z), q = p.x * x + p.y * y + p.z * z + move
      (low, high) = (simd_min(low, q), simd_max(high, q))
    }
    let back = m.inverse, wide = Float(Self.block)
    func inside(_ p: SIMD3<Float>) -> SIMD3<Float> {
      let q = back * SIMD4(p, 1)
      return (SIMD3(q.x, q.y, q.z) - origin) / cell
    }
    var fine = cell * scale.min()
    while true {
      let side = fine, blocks = pointwiseMax(SIMD3<Int>(((high - low) / (side * wide)).rounded(.up)), .one)
      // How far a cell of it goes in the cells of this one.
      let zero = inside(low), step = (inside(low + [side, 0, 0]) - zero, inside(low + [0, side, 0]) - zero, inside(low + [0, 0, side]) - zero)
      @Sendable func start(_ block: SIMD3<Int>) -> SIMD3<Float> {
        let c = SIMD3<Float>(Self.block &* block) - 0.5
        return zero + c.x * step.0 + c.y * step.1 + c.z * step.2
      }
      let half = 17 * (simd_abs(step.0) + simd_abs(step.1) + simd_abs(step.2))
      do {
        guard blocks.max() <= 512 else { throw EffectError("") }
        return try values.withUnsafeBufferPointer { values in
          nonisolated(unsafe) let values = values
          return try CloudBricks(origin: low, cell: side, blocks: blocks, holds: { block in
            let middle = start(block) + 16.5 * (step.0 + step.1 + step.2)
            let a = simd_clamp(((middle - half) / wide).rounded(.down), .zero, SIMD3<Float>(self.blocks &- 1)), b = simd_clamp(((middle + half) / wide).rounded(.down), .zero, SIMD3<Float>(self.blocks &- 1))
            for k in Int(a.z)...Int(b.z) { for j in Int(a.y)...Int(b.y) { for i in Int(a.x)...Int(b.x) where pages[i + self.blocks.x * (j + self.blocks.y * k)] > 0 { return true } } }
            return false
          }, fill: { block, brick in
            let first = start(block)
            for k in 0..<Self.side {
              for j in 0..<Self.side {
                let row = first + Float(j) * step.1 + Float(k) * step.2, at = Self.side * (j + Self.side * k)
                for i in 0..<Self.side { brick[at + i] = Float16(density(values, row + Float(i) * step.0)) }
              }
            }
          })
        }
      } catch {
        fine *= 1.26
        guard fine < 1000 * cell * scale.max() else { throw error }
      }
    }
  }
}

extension AirVolume {
  /// A cloud as smoke that stands still.
  public convenience init(_ cloud: CloudBricks, on device: any MTLDevice) throws {
    let memory = try Memory(cloud.cells, room: max(1, cloud.count), fires: nil, device: device), side = CloudBricks.side
    func put<T>(_ values: UnsafePointer<T>, _ texture: any MTLTexture, _ at: SIMD3<Int>, _ size: SIMD3<Int>) {
      let row = size.x * MemoryLayout<T>.stride
      texture.replace(region: MTLRegionMake3D(at.x, at.y, at.z, size.x, size.y, size.z), mipmapLevel: 0, slice: 0, withBytes: values, bytesPerRow: row, bytesPerImage: row * size.y)
    }
    cloud.pages.withUnsafeBufferPointer { put($0.baseAddress!, memory.pages, .zero, cloud.blocks) }
    cloud.tops.withUnsafeBufferPointer { put($0.baseAddress!, memory.most, .zero, 4 &* cloud.blocks) }
    cloud.values.withUnsafeBufferPointer { values in
      for i in 0..<cloud.count { put(values.baseAddress! + i * CloudBricks.size, memory.bricks, Memory.place(i), SIMD3(repeating: side)) }
    }
    self.init(origin: cloud.origin, cell: cloud.cell, cells: cloud.cells, memory, count: cloud.count, fires: 0)
  }
}
