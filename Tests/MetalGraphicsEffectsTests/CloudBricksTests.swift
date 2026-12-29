import Foundation
@testable import MetalGraphicsEffects
import simd
import XCTest
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// Clouds as numbers: `CloudBricks`, and what a renderer gets of them.
final class CloudBricksTests: XCTestCase {
  /// A soft ball that is a little uneven, so that no two places are alike.
  private static func ball(_ p: SIMD3<Float>) -> Float { max(0, 1 - simd_length(p - [1, 1.2, 0.9]) / 0.8) * (1 + 0.2 * p.x + 0.1 * p.y * p.z) }
  private static func cloud(cell: Float = 0.03, blocks: SIMD3<Int> = [3, 3, 2], _ density: @Sendable @escaping (SIMD3<Float>) -> Float = ball) throws -> CloudBricks {
    try CloudBricks(origin: .zero, cell: cell, blocks: blocks) { block, brick in
      for i in brick.indices {
        let at = 32 &* block &+ SIMD3(i % 34, i / 34 % 34, i / (34 * 34)) &- 1
        brick[i] = Float16(density(cell * (SIMD3<Float>(at) + 0.5)))
      }
    }
  }

  func testAVolumeOfItIsWhatTheFunctionSays() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU") }
    let cloud = try Self.cloud()
    XCTAssertGreaterThan(cloud.count, 4)
    XCTAssertLessThan(cloud.count, 18)
    let numbers = try AirVolume(cloud, on: device).numbers()
    // The same by the way that asks for each cell of the box, which has no smoke outside it either.
    let other = try AirVolume(AirBox(middle: [1.44, 0.96], size: [2.88, 2.88, 1.92], cell: 0.03), on: device, density: Self.ball).numbers()
    XCTAssertEqual(numbers.pages.bytes, other.pages.bytes)
    XCTAssertEqual(numbers.bricks.size, other.bricks.size)
    let a = numbers.bricks.bytes.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }, b = other.bricks.bytes.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
    XCTAssertLessThan(zip(a, b).map { abs(Float($0) - Float($1)) }.max()!, 0.002)
  }

  func testItIsReadBetweenItsCells() throws {
    let cloud = try Self.cloud { p in 0.1 + 0.3 * p.x + 0.2 * p.y + 0.4 * p.z }
    for p in [SIMD3<Float>(0.5, 0.5, 0.5), [0.96, 0.961, 0.959], [2.5, 1.1, 1.7], [1.92, 0.96, 0.96]] {
      XCTAssertEqual(cloud.density(at: p), 0.1 + 0.3 * p.x + 0.2 * p.y + 0.4 * p.z, accuracy: 0.001)
    }
    XCTAssertEqual(cloud.density(at: [-0.1, 1, 1]), 0)
    XCTAssertEqual(cloud.density(at: [1, 1, 2]), 0)
  }

  func testMovedAndLargerItKeepsItsNumbers() throws {
    let cloud = try Self.cloud(), m = simd_float4x4([2, 0, 0, 0], [0, 2, 0, 0], [0, 0, 2, 0], [5, 6, 7, 1]), there = try cloud.placed(m)
    XCTAssertEqual(there.values, cloud.values)
    XCTAssertEqual(there.cell, 0.06, accuracy: 1e-7)
    XCTAssertEqual(there.density(at: [2 * 0.9 + 5, 2 * 1.1 + 6, 2 * 0.8 + 7]), cloud.density(at: [0.9, 1.1, 0.8]), accuracy: 1e-4)
  }

  func testTurnedItIsTheSameCloud() throws {
    let cloud = try Self.cloud(), turn = simd_float3x3(simd_quatf(angle: 0.7, axis: simd_normalize([1, 2, 0.5]))) * simd_float3x3(diagonal: [1, 1.5, 0.8])
    let m = simd_float4x4(SIMD4(turn.columns.0, 0), SIMD4(turn.columns.1, 0), SIMD4(turn.columns.2, 0), [3, -1, 2, 1]), there = try cloud.placed(m)
    XCTAssertEqual(there.cell, 0.03 * 0.8, accuracy: 1e-6)
    var most: Float = 0, held = 0
    for i in 0..<2000 {
      let p = SIMD3<Float>(Float(i % 20) / 10, Float(i / 20 % 10) / 5, Float(i / 200) / 6), here = cloud.density(at: p)
      most = max(most, abs(there.density(at: turn * p + [3, -1, 2]) - here))
      if here > 0 { held += 1 }
    }
    XCTAssertGreaterThan(held, 300)
    XCTAssertLessThan(most, 0.02)
    // Nothing of it is lost at the edges of blocks.
    func all(_ c: CloudBricks) -> Float {
      var sum: Float = 0
      for (i, v) in c.values.enumerated() {
        let at = SIMD3(i % 34, i / 34 % 34, i / (34 * 34) % 34)
        if at.min() > 0, at.max() < 33 { sum += Float(v) }
      }
      return sum * c.cell * c.cell * c.cell
    }
    XCTAssertEqual(all(there), all(cloud) * 1.5 * 0.8, accuracy: 0.003 * all(cloud))
  }

  func testTooManyCellsAreRefusedAndATurnedCloudGetsLargerOnes() throws {
    XCTAssertThrowsError(try CloudBricks(origin: .zero, cell: 0.1, blocks: [16, 16, 16]) { _, brick in brick[0] = 1 })
    XCTAssertThrowsError(try CloudBricks(origin: .zero, cell: 0.1, blocks: [513, 1, 1]) { _, _ in })
    XCTAssertTrue(try CloudBricks(origin: .zero, cell: 0.1, blocks: [16, 16, 16]) { _, _ in }.isEmpty)
    // A slab that fills all its blocks, pulled long: with cells as small as before it would have too many.
    let slab = try CloudBricks(origin: .zero, cell: 0.1, blocks: [12, 12, 12]) { _, brick in brick.update(repeating: 1) }
    let long = try slab.placed(simd_float4x4(diagonal: [8, 1, 1, 1]))
    XCTAssertGreaterThan(long.cell, 0.1)
    XCTAssertEqual(long.density(at: [150, 19, 19]), 1, accuracy: 1e-3)
  }
}
