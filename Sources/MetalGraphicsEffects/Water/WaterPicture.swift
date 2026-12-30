import Foundation
import MetalGraphicsSimulation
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
  /// Spray, foam and bubbles, 16 bytes each (`Bead` in Water.h), some of which are gone.
  private let beads: (buffer: any MTLBuffer, count: Int)?
  private let made: (by: GPUWork, piece: UInt64)?
  public var bytes: Int { particles.length + (beads?.buffer.length ?? 0) }

  init(_ box: WaterBox, _ particles: any MTLBuffer, count: Int, blocks: [UInt32], beads: (any MTLBuffer, Int)? = nil, made: (GPUWork, UInt64)? = nil) {
    (self.box, self.particles, self.count, self.blocks) = (box, particles, count, blocks)
    self.beads = beads.map { ($0.0, $0.1) }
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

  /// A place in metres, and a radius.
  public struct Balls: Sendable {
    /// Drops of spray, then bubbles under the water, whose radii are below 0: `WaterSurface.make` takes them as its `beads`.
    public var spray = [SIMD4<Float>](), bubbles = [SIMD4<Float>]()
    /// What lies on the water: for `WaterSurface.balls`.
    public var foam = [SIMD4<Float>]()
  }
  /// Its spray, bubbles and foam, or where they are some seconds later when each just goes on.
  public func balls(ahead: Float = 0) throws -> Balls {
    try finish()
    var balls = Balls()
    guard let beads else { return balls }
    let all = UnsafeBufferPointer(start: beads.buffer.contents().assumingMemoryBound(to: SIMD4<UInt32>.self), count: beads.count), corner = box.corner, cell = box.cell
    for q in all where q.y >> 31 == 0 {
      let r = Float(q.w >> 16 & 0x3fff) / 65536 * cell, p = corner + cell * Self.place(q) + ahead * Self.speed(q)
      switch q.w >> 30 {
      case 0: balls.spray.append(SIMD4(p, r))
      case 1: balls.foam.append(SIMD4(p, r))
      default: balls.bubbles.append(SIMD4(p, -r))
      }
    }
    return balls
  }
  /// In cells, and in m/s.
  private static func place(_ q: SIMD4<UInt32>) -> SIMD3<Float> { SIMD3<Float>(SIMD3<UInt32>(q.x & 0x1fffff, q.x >> 21 | (q.y & 0x3ff) << 11, q.y >> 10 & 0x1fffff)) / 2048 }
  private static func speed(_ q: SIMD4<UInt32>) -> SIMD3<Float> {
    func half(_ bits: UInt32) -> Float { Float(Float16(bitPattern: UInt16(truncatingIfNeeded: bits))) }
    return [half(q.z), half(q.z >> 16), half(q.w)]
  }

  /// The places in metres and the speeds in m/s.
  public func read() throws -> [(position: SIMD3<Float>, velocity: SIMD3<Float>)] {
    try finish()
    let p = particles.contents().assumingMemoryBound(to: SIMD4<UInt32>.self)
    return (0..<count).filter { p[$0].y >> 31 == 0 }.map { (box.corner + box.cell * Self.place(p[$0]), Self.speed(p[$0])) }
  }
}
