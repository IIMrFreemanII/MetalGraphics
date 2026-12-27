import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// The water of one moment: where its particles are and how fast they go. Its surface is made from this (`WaterSurface`).
public final class WaterPicture: @unchecked Sendable {
  /// Bytes for a particle (`Packed` in Water.h).
  static let each = 16

  public let box: WaterBox
  /// How many particles it has room for. A few of them may have just left the room (`isGone` in Water.h).
  public let count: Int
  /// What the particles are in. The CPU can read it once `finish()` is through.
  let particles: any MTLBuffer
  /// The blocks of 8 cells a side that have particles in them, from the lowest number on: x first, then y, then z.
  let blocks: [UInt32]
  private let made: (by: AirWork, piece: UInt64)?
  public var bytes: Int { particles.length }

  init(_ box: WaterBox, _ particles: any MTLBuffer, count: Int, blocks: [UInt32], made: (AirWork, UInt64)? = nil) {
    (self.box, self.particles, self.count, self.blocks) = (box, particles, count, blocks)
    self.made = made.map { ($0.0, $0.1) }
  }
  /// Of particles at these places in metres. Those outside of the room are left out.
  public convenience init(_ box: WaterBox, positions: [SIMD3<Float>], velocities: [SIMD3<Float>] = [], on device: any MTLDevice) throws {
    let low = box.origin, high = box.origin + box.size, n = box.blocks
    var packed = [SIMD4<UInt32>](), blocks = Set<UInt32>()
    for (i, p) in positions.enumerated() where all(p .>= low) && all(p .< high) {
      let q = (p - box.corner) / box.cell, k = SIMD3<UInt32>(q * 2048), v = i < velocities.count ? velocities[i] : .zero, b = SIMD3<Int>(q) / 8
      let x = UInt32(Float16(v.x).bitPattern) | UInt32(Float16(v.y).bitPattern) << 16
      packed.append([k.x | k.y << 21, k.y >> 11 | k.z << 10, x, UInt32(Float16(v.z).bitPattern)])
      blocks.insert(UInt32(b.x + n.x * (b.y + n.y * b.z)))
    }
    guard let buffer = device.makeBuffer(length: max(1, packed.count) * Self.each, options: .storageModeShared) else { throw EffectError("There is no memory for a picture of the water.") }
    packed.withUnsafeBytes { if $0.count > 0 { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) } }
    self.init(box, buffer, count: packed.count, blocks: blocks.sorted())
  }
  /// Whether the GPU has made it.
  var isWhole: Bool { made.map { $0.by.done >= $0.piece } ?? true }
  /// Waits until the GPU has made it.
  public func finish() throws { if let made { try made.by.wait(for: made.piece) } }

  /// The places in metres and the speeds in m/s.
  public func read() throws -> [(position: SIMD3<Float>, velocity: SIMD3<Float>)] {
    try finish()
    let p = particles.contents().assumingMemoryBound(to: SIMD4<UInt32>.self)
    return (0..<count).filter { p[$0].y >> 31 == 0 }.map { i in
      let q = p[i], at = SIMD3<UInt32>(q.x & 0x1fffff, q.x >> 21 | (q.y & 0x3ff) << 11, q.y >> 10 & 0x1fffff)
      func half(_ bits: UInt32) -> Float { Float(Float16(bitPattern: UInt16(truncatingIfNeeded: bits))) }
      return (box.corner + box.cell * SIMD3<Float>(at) / 2048, [half(q.z), half(q.z >> 16), half(q.w)])
    }
  }
}
