import Foundation
import Metal
import simd

/// The smoke and the flames of one moment, as a renderer takes them. They never change once made; smoke that moves is a new one.
///
/// It lies in bricks of 32 cells a side with one more cell all around, so that a picture can be read between them. `pages` says for each
/// block of the box which brick it has, counted from 1, or 0 for none. `most` says how dense the smoke is at most, for each 8 cells. Flames lie in bricks
/// of their own, and where there may be some, `pages` and `most` have a second number for them.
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
  /// How many kelvins the soot in the flames has, how many grams of it there are in a cubic metre, and how many megawatts burn in it. Nil for smoke without
  /// fire.
  public var fire: (any MTLTexture)? { memory.fire }
  /// How many bricks there are.
  public let count: Int
  /// How many of flames.
  public let fires: Int
  /// The GPU has written it once this event has this value. Nil when it always has.
  public let ready: (event: any MTLSharedEvent, value: UInt64)?

  let memory: Memory
  private let release: (@Sendable (Memory) -> Void)?

  struct Memory: @unchecked Sendable {
    let bricks, pages, most: any MTLTexture
    let fire: (any MTLTexture)?
    var all: [any MTLTexture] { [bricks, pages, most] + (fire.map { [$0] } ?? []) }
    private static func room(_ texture: any MTLTexture) -> Int { texture.depth / AirVolume.brick * AirVolume.row * AirVolume.row }
    /// Whether it is large enough for so much, and not much too large.
    func fits(_ room: Int, _ fires: Int?) -> Bool {
      func fits(_ texture: any MTLTexture, _ room: Int) -> Bool { Self.room(texture) >= room && Self.room(texture) <= 4 * room + 128 }
      guard fits(bricks, room), (fire == nil) == (fires == nil) else { return false }
      return fire.map { fits($0, fires!) } ?? true
    }

    /// `fires` is nil for smoke without fire.
    init(_ cells: SIMD3<Int>, room: Int, fires: Int?, device: any MTLDevice) throws {
      func texture(_ format: MTLPixelFormat, _ size: SIMD3<Int>) throws -> any MTLTexture {
        let shape = MTLTextureDescriptor()
        (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, format, .shared, [.shaderRead, .shaderWrite])
        (shape.width, shape.height, shape.depth) = (size.x, size.y, size.z)
        guard let texture = device.makeTexture(descriptor: shape) else { throw EffectError("There is no memory for the smoke.") }
        return texture
      }
      func bricks(_ format: MTLPixelFormat, _ room: Int) throws -> any MTLTexture {
        let side = AirVolume.brick, row = AirVolume.row, layers = max(1, (room + row * row - 1) / (row * row))
        guard layers * side <= 2048 else { throw EffectError("There is too much smoke to show.") }
        return try texture(format, [side * row, side * row, side * layers])
      }
      self.bricks = try bricks(.r16Float, room)
      fire = try fires.map { try bricks(.rgba16Float, $0) }
      pages = try texture(fires == nil ? .r16Uint : .rg16Uint, cells / 32)
      most = try texture(fires == nil ? .r16Float : .rg16Float, cells / 8)
    }
    /// Where a brick lies, counted from 0.
    static func place(_ index: Int) -> SIMD3<Int> {
      let row = AirVolume.row
      return AirVolume.brick &* SIMD3(index % row, index / row % row, index / (row * row))
    }
  }

  init(_ box: AirBox, _ memory: Memory, count: Int, fires: Int, ready: (event: any MTLSharedEvent, value: UInt64)?, release: @escaping @Sendable (Memory) -> Void) {
    (origin, cell, cells) = (box.origin, box.cell, box.cells)
    self.memory = memory
    (self.count, self.fires) = (count, fires)
    self.ready = ready
    self.release = release
  }

  /// Smoke that a function gives, in grams for each cubic metre: `density` is asked for the middle of every cell of the box. `fire` gives flames: the kelvins
  /// of their soot, the grams of it and the megawatts that burn, both for each cubic metre.
  public init(_ box: AirBox, on device: any MTLDevice, density: (SIMD3<Float>) -> Float, fire: ((SIMD3<Float>) -> SIMD3<Float>)? = nil) throws {
    (origin, cell, cells) = (box.origin, box.cell, box.cells)
    (ready, release) = (nil, nil)
    let n = box.cells, blocks = n / 32, count = blocks.x * blocks.y * blocks.z
    func values<T>(_ value: (SIMD3<Float>) -> T) -> [T] {
      (0..<n.x * n.y * n.z).map { i in value(box.origin + box.cell * (SIMD3(Float(i % n.x), Float(i / n.x % n.y), Float(i / (n.x * n.y))) + 0.5)) }
    }
    /// The bricks in which there is anything, the number of each block's, and the most of each 8 cells and the one more around them.
    func packed<T>(_ values: [T], _ nothing: T, _ size: (T) -> Float16) -> (bricks: [[T]], pages: [UInt16], most: [Float16]) {
      let side = Self.brick
      var pages = [UInt16](repeating: 0, count: count), most = [Float16](repeating: 0, count: count * 64), bricks = [[T]]()
      for i in 0..<count {
        let at = SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y))
        let brick = (0..<side * side * side).map { k -> T in
          let c = at &* 32 &+ SIMD3(k % side, k / side % side, k / (side * side)) &- 1
          return c.min() < 0 || c.x >= n.x || c.y >= n.y || c.z >= n.z ? nothing : values[c.x + n.x * (c.y + n.y * c.z)]
        }
        guard brick.contains(where: { size($0) > 0 }) else { continue }
        bricks.append(brick)
        pages[i] = UInt16(bricks.count)
        for k in 0..<64 {
          let c = SIMD3(k % 4, k / 4 % 4, k / 16)
          var top = Float16(0)
          for z in 0..<10 { for y in 0..<10 { for x in 0..<10 { top = max(top, size(brick[8 * c.x + x + side * (8 * c.y + y + side * (8 * c.z + z))])) } } }
          let to = at &* 4 &+ c
          most[to.x + 4 * blocks.x * (to.y + 4 * blocks.y * to.z)] = top
        }
      }
      return (bricks, pages, most)
    }
    let smoke = packed(values { Float16(max(0, density($0))) }, 0) { $0 }
    let flames = fire.map { fire in packed(values { p -> SIMD4<Float16> in SIMD4(SIMD4(fire(p), 0)) }, SIMD4(293, 0, 0, 0)) { max($0.y, $0.z) } }
    (self.count, fires) = (smoke.bricks.count, flames?.bricks.count ?? 0)
    memory = try Memory(n, room: max(1, smoke.bricks.count), fires: flames.map { max(1, $0.bricks.count) }, device: device)
    func put<T>(_ values: [T], _ texture: any MTLTexture, _ at: SIMD3<Int>, _ size: SIMD3<Int>) {
      let row = size.x * MemoryLayout<T>.stride
      values.withUnsafeBytes {
        texture.replace(region: MTLRegionMake3D(at.x, at.y, at.z, size.x, size.y, size.z), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!,
                        bytesPerRow: row, bytesPerImage: row * size.y)
      }
    }
    if let flames, let texture = memory.fire {
      put(zip(smoke.pages, flames.pages).map { SIMD2($0, $1) }, memory.pages, .zero, blocks)
      put(zip(smoke.most, flames.most).map { SIMD2($0, $1) }, memory.most, .zero, blocks &* 4)
      for (i, brick) in flames.bricks.enumerated() { put(brick, texture, Memory.place(i), SIMD3(repeating: Self.brick)) }
    } else {
      put(smoke.pages, memory.pages, .zero, blocks)
      put(smoke.most, memory.most, .zero, blocks &* 4)
    }
    for (i, brick) in smoke.bricks.enumerated() { put(brick, memory.bricks, Memory.place(i), SIMD3(repeating: Self.brick)) }
  }

  deinit { release?(memory) }

  public static func == (a: AirVolume, b: AirVolume) -> Bool { a === b }

  public var bytes: Int { memory.all.reduce(0) { $0 + $1.allocatedSize } }
}

/// Memory of volumes that nobody shows any more, for the next ones.
final class VolumePool: @unchecked Sendable {
  private let lock = NSLock()
  private var rest = [AirVolume.Memory]()

  func take(_ cells: SIMD3<Int>, room: Int, fires: Int?, device: any MTLDevice) throws -> AirVolume.Memory {
    lock.lock()
    let last = rest.popLast()
    lock.unlock()
    if let last, last.fits(room, fires) { return last }
    // Smoke that grows would need more each time.
    return try AirVolume.Memory(cells, room: room + room / 4, fires: fires.map { $0 + $0 / 4 }, device: device)
  }
  func put(_ memory: AirVolume.Memory) {
    lock.lock()
    if rest.count < 4 { rest.append(memory) }
    lock.unlock()
  }
}
