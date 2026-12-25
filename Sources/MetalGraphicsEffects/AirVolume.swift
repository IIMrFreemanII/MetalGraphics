import Foundation
import Metal
import simd

/// The smoke of one moment, as a renderer takes it. It never changes once made; smoke that moves is a new one.
///
/// It lies in bricks of 32 cells a side with one more cell all around, so that a picture can be read between them. `pages` says for each
/// block of the box which brick it has, counted from 1, or 0 for none. `most` says how dense the smoke is at most, for each 8 cells.
public final class AirVolume: Equatable, @unchecked Sendable {
  /// Cells along a side of a brick, with those around it.
  public static let brick = 34
  /// Bricks along x and along y of `bricks`.
  public static let row = 8

  /// The lowest corner of its box, and the side of a cell, in metres.
  public let origin: SIMD3<Float>
  public let cell: Float
  public let cells: SIMD3<Int>
  /// Grams of soot in a cubic metre.
  public var bricks: any MTLTexture { memory.bricks }
  public var pages: any MTLTexture { memory.pages }
  public var most: any MTLTexture { memory.most }
  /// How many bricks there are.
  public let count: Int
  /// The GPU has written it once this event has this value. Nil when it always has.
  public let ready: (event: any MTLSharedEvent, value: UInt64)?

  let memory: Memory
  private let release: (@Sendable (Memory) -> Void)?

  struct Memory: @unchecked Sendable {
    let bricks, pages, most: any MTLTexture
    var room: Int { bricks.depth / AirVolume.brick * AirVolume.row * AirVolume.row }

    init(_ cells: SIMD3<Int>, room: Int, device: any MTLDevice) throws {
      func texture(_ format: MTLPixelFormat, _ size: SIMD3<Int>) throws -> any MTLTexture {
        let shape = MTLTextureDescriptor()
        (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, format, .shared, [.shaderRead, .shaderWrite])
        (shape.width, shape.height, shape.depth) = (size.x, size.y, size.z)
        guard let texture = device.makeTexture(descriptor: shape) else { throw EffectError("There is no memory for the smoke.") }
        return texture
      }
      let side = AirVolume.brick, row = AirVolume.row, layers = max(1, (room + row * row - 1) / (row * row))
      guard layers * side <= 2048 else { throw EffectError("There is too much smoke to show.") }
      bricks = try texture(.r16Float, [side * row, side * row, side * layers])
      pages = try texture(.r16Uint, cells / 32)
      most = try texture(.r16Float, cells / 8)
    }
    /// Where a brick lies, counted from 0.
    static func place(_ index: Int) -> SIMD3<Int> {
      let row = AirVolume.row
      return AirVolume.brick &* SIMD3(index % row, index / row % row, index / (row * row))
    }
  }

  init(_ box: AirBox, _ memory: Memory, count: Int, ready: (event: any MTLSharedEvent, value: UInt64)?, release: @escaping @Sendable (Memory) -> Void) {
    (origin, cell, cells) = (box.origin, box.cell, box.cells)
    self.memory = memory
    self.count = count
    self.ready = ready
    self.release = release
  }

  /// Smoke that a function gives, in grams for each cubic metre: `density` is asked for the middle of every cell of the box.
  public init(_ box: AirBox, on device: any MTLDevice, density: (SIMD3<Float>) -> Float) throws {
    (origin, cell, cells) = (box.origin, box.cell, box.cells)
    (ready, release) = (nil, nil)
    let n = box.cells, side = Self.brick
    var values = [Float16](repeating: 0, count: n.x * n.y * n.z)
    for z in 0..<n.z {
      for y in 0..<n.y {
        for x in 0..<n.x { values[x + n.x * (y + n.y * z)] = Float16(max(0, density(box.origin + box.cell * (SIMD3(Float(x), Float(y), Float(z)) + 0.5)))) }
      }
    }
    func value(_ at: SIMD3<Int>) -> Float16 { at.min() < 0 || at.x >= n.x || at.y >= n.y || at.z >= n.z ? 0 : values[at.x + n.x * (at.y + n.y * at.z)] }
    let blocks = n / 32
    var pages = [UInt16](repeating: 0, count: blocks.x * blocks.y * blocks.z), most = [Float16](repeating: 0, count: pages.count * 64)
    var bricks = [[Float16]]()
    for (i, _) in pages.enumerated() {
      let at = SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y))
      var brick = [Float16](repeating: 0, count: side * side * side)
      for z in 0..<side { for y in 0..<side { for x in 0..<side { brick[x + side * (y + side * z)] = value(at &* 32 &+ SIMD3(x, y, z) &- 1) } } }
      guard brick.contains(where: { $0 > 0 }) else { continue }
      bricks.append(brick)
      pages[i] = UInt16(bricks.count)
      for k in 0..<64 {
        let c = SIMD3(k % 4, k / 4 % 4, k / 16)
        var top = Float16(0)
        for z in 0..<10 { for y in 0..<10 { for x in 0..<10 { top = max(top, brick[8 * c.x + x + side * (8 * c.y + y + side * (8 * c.z + z))]) } } }
        let to = at &* 4 &+ c
        most[to.x + 4 * blocks.x * (to.y + 4 * blocks.y * to.z)] = top
      }
    }
    count = bricks.count
    memory = try Memory(n, room: max(1, count), device: device)
    func put<T>(_ values: [T], _ texture: any MTLTexture, _ at: SIMD3<Int>, _ size: SIMD3<Int>) {
      let row = size.x * MemoryLayout<T>.stride
      values.withUnsafeBytes {
        texture.replace(region: MTLRegionMake3D(at.x, at.y, at.z, size.x, size.y, size.z), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!,
                        bytesPerRow: row, bytesPerImage: row * size.y)
      }
    }
    put(pages, memory.pages, .zero, blocks)
    put(most, memory.most, .zero, blocks &* 4)
    for (i, brick) in bricks.enumerated() { put(brick, memory.bricks, Memory.place(i), SIMD3(repeating: side)) }
  }

  deinit { release?(memory) }

  public static func == (a: AirVolume, b: AirVolume) -> Bool { a === b }

  public var bytes: Int { memory.bricks.allocatedSize + memory.pages.allocatedSize + memory.most.allocatedSize }
}

/// Memory of volumes that nobody shows any more, for the next ones.
final class VolumePool: @unchecked Sendable {
  private let lock = NSLock()
  private var rest = [AirVolume.Memory]()

  func take(_ cells: SIMD3<Int>, room: Int, device: any MTLDevice) throws -> AirVolume.Memory {
    lock.lock()
    let last = rest.popLast()
    lock.unlock()
    if let last, last.room >= room, last.room <= 4 * room + 128 { return last }
    // Smoke that grows would need more each time.
    return try AirVolume.Memory(cells, room: room + room / 4, device: device)
  }
  func put(_ memory: AirVolume.Memory) {
    lock.lock()
    if rest.count < 4 { rest.append(memory) }
    lock.unlock()
  }
}
