import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// The smoke and the flames of one moment, as a renderer takes them. They never change once made; smoke that moves is a new one.
///
/// It lies in bricks of 32 cells a side with one more cell all around, so that a picture can be read between them. `pages` says for each
/// block of the box which brick it has, counted from 1, or 0 for none. `most` says how dense the smoke is at most, for each 8 cells. Flames lie in bricks
/// of their own, and where there may be some, `pages` and `most` have a second number for them.
///
/// Its numbers are rounded, always in the same way: smoke to 1.6%, the kelvins of flames to 0.2%. So a picture that was kept on disk is the same bit for bit
/// as one that was just made, and takes little room there.
public final class AirVolume: Equatable, @unchecked Sendable {
  /// Cells along a side of a brick, with those around it.
  public static let brick = 34
  /// Bricks along x and along y of `bricks`.
  public static let row = 8

  /// Its own, for whoever keeps its numbers somewhere else.
  public let mark = UUID()
  /// The lowest corner of its box, and the side of a cell, in metres.
  public let origin: SIMD3<Float>
  public let cell: Float
  public let cells: SIMD3<Int>
  /// Grams of soot in a cubic metre.
  public var bricks: any MTLTexture { memory.bricks }
  public var pages: any MTLTexture { memory.pages }
  public var most: any MTLTexture { memory.most }
  /// How many grams of soot there are in a cubic metre of the flames times how many thousand kelvins it has, those grams alone, and how many megawatts burn there.
  /// So a mean of cells is as hot as the flames among them, whatever cold air is beside them. The fourth number is how rich the gas is, 16 plus the power of two of its fuel over
  /// what burns with nothing left, or 0 where nobody said. Nil for smoke without fire.
  public var fire: (any MTLTexture)? { memory.fire }
  /// How fast the air goes on average in each 4 cells, in m/s and without the wind, and how much lighter it is there than the air around, as a part of 1. Only where it was asked
  /// for: `AirMover` needs it.
  public var speeds: (any MTLTexture)? { memory.speeds }
  /// The texture whose fourth number says how much lighter the air is: light bends there (heat shimmer).
  public var lightness: (any MTLTexture)? { memory.speeds ?? source?.lightness }
  /// How the skin of things that burn is: for each point four halves, namely its thousands of kelvins, how far its first layer has turned to char, the kilograms of char that have
  /// burnt off each square metre, and the part of the wood under it that is gone. All points of the first thing in `AirInput.burning` come first. Nil without such things.
  public var skins: (any MTLBuffer)? { memory.skins ?? source?.skins }
  /// How many points `skins` has.
  public let points: Int
  /// The embers that fly, as `Flying` in Skin.metal, and for each 8 cells the first link of those that come through. Nil without things that burn.
  public var embers: (any MTLBuffer)? { memory.embers }
  public var heads: (any MTLTexture)? { memory.heads }
  /// The wind that goes with `speeds`, in m/s.
  public let wind: SIMD3<Float>
  /// The part of what is seen of its smoke that is steam: `SmokeLook.with(steam:)`.
  public let steam: Float
  /// How many bricks there are.
  public let count: Int
  /// How many of flames.
  public let fires: Int
  /// The GPU is through with it once this event has this value, for whoever waits on the GPU. Nil when it always was.
  public var ready: (event: any MTLSharedEvent, value: UInt64)? { made.map { ($0.by.event, $0.piece) } }
  /// Waits until the GPU has written it. Throws when macOS stopped the GPU before that (docs/GPUStops.md): what is in it is nothing to show then, and it has to be made again.
  public func finish() throws { if let made { try made.by.wait(for: made.piece) } }
  /// Whether the GPU is known to have written it: false while it is at it, and for good when it was stopped before that.
  public var isWhole: Bool { made.map { $0.piece <= $0.by.done } ?? true }
  private let made: (by: GPUWork, piece: UInt64)?

  let memory: Memory
  /// The picture that this is a later moment of, for what it leaves as it is.
  private let source: AirVolume?
  private let release: (@Sendable (Memory) -> Void)?

  struct Memory: @unchecked Sendable {
    let bricks, pages, most: any MTLTexture
    let fire, speeds, heads: (any MTLTexture)?
    let skins, embers: (any MTLBuffer)?
    var textures: [any MTLTexture] { [bricks, pages, most] + [fire, speeds, heads].compactMap { $0 } }
    var all: [any MTLResource] { textures + [skins, embers].compactMap { $0 } }
    /// The texture for so many bricks. Few take little room, for many pictures are kept.
    private static func size(_ room: Int) -> SIMD3<Int> {
      let row = AirVolume.row, layers = max(1, (room + row * row - 1) / (row * row))
      return AirVolume.brick &* SIMD3(row, layers > 1 ? row : max(1, (room + row - 1) / row), layers)
    }
    /// Whether it is large enough for so much of a box, and hardly larger.
    func fits(_ cells: SIMD3<Int>, _ room: Int, _ fires: Int?, moves: Bool, points: Int, embers: Bool) -> Bool {
      func fits(_ texture: any MTLTexture, _ room: Int) -> Bool {
        let has = SIMD3(texture.width, texture.height, texture.depth)
        return has == Self.size(room) || has == Self.size(room + AirVolume.row)
      }
      guard pages.width == cells.x / 32, pages.height == cells.y / 32, pages.depth == cells.z / 32, fits(bricks, room), (fire == nil) == (fires == nil),
            (speeds != nil) == moves, (skins?.length ?? 0) == 8 * points, (heads != nil) == embers else { return false }
      return fire.map { fits($0, fires!) } ?? true
    }

    /// `fires` is nil for smoke without fire. `moves` makes room for the speeds, `points` for so much skin.
    init(_ cells: SIMD3<Int>, room: Int, fires: Int?, moves: Bool = false, points: Int = 0, embers: Bool = false, device: any MTLDevice) throws {
      func texture(_ format: MTLPixelFormat, _ size: SIMD3<Int>) throws -> any MTLTexture {
        let shape = MTLTextureDescriptor()
        (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, format, .shared, [.shaderRead, .shaderWrite])
        (shape.width, shape.height, shape.depth) = (size.x, size.y, size.z)
        guard let texture = device.makeTexture(descriptor: shape) else { throw EffectError("There is no memory for the smoke.") }
        return texture
      }
      func bricks(_ format: MTLPixelFormat, _ room: Int) throws -> any MTLTexture {
        let size = Self.size(room)
        guard size.z <= 2048 else { throw EffectError("There is too much smoke to show.") }
        return try texture(format, size)
      }
      self.bricks = try bricks(.r16Float, room)
      fire = try fires.map { try bricks(.rgba16Float, $0) }
      pages = try texture(fires == nil ? .r16Uint : .rg16Uint, cells / 32)
      most = try texture(fires == nil ? .r16Float : .rg16Float, cells / 8)
      speeds = moves ? try texture(.rgba16Float, cells / 4) : nil
      heads = embers ? try texture(.r16Uint, cells / 8) : nil
      func buffer(_ length: Int) throws -> any MTLBuffer {
        guard let made = device.makeBuffer(length: length, options: .storageModeShared) else { throw EffectError("There is no memory for the smoke.") }
        return made
      }
      skins = points > 0 ? try buffer(8 * points) : nil
      self.embers = embers ? try buffer(Embers.bytes) : nil
    }
    /// Where a brick lies, counted from 0.
    static func place(_ index: Int) -> SIMD3<Int> {
      let row = AirVolume.row
      return AirVolume.brick &* SIMD3(index % row, index / row % row, index / (row * row))
    }
  }

  /// How `Flying` in Skin.metal lies in memory: two times four floats, four whole numbers of which the first says how many embers there are, those, and the links.
  enum Embers {
    static let most = 2048, links = 6144, head = 48, stride = 32
    static let bytes = head + most * stride + links * 4
    /// Seconds that a camera sees of the way of each.
    static let streak: Float = 0.01
  }

  init(origin: SIMD3<Float>, cell: Float, cells: SIMD3<Int>, _ memory: Memory, count: Int, fires: Int, points: Int = 0, wind: SIMD3<Float> = .zero, steam: Float = 0, source: AirVolume? = nil,
       made: (by: GPUWork, piece: UInt64)? = nil, release: (@Sendable (Memory) -> Void)? = nil) {
    (self.origin, self.cell, self.cells, self.wind, self.steam) = (origin, cell, cells, wind, steam)
    self.memory = memory
    (self.count, self.fires, self.points, self.source) = (count, fires, points, source)
    self.made = made
    self.release = release
  }

  /// Smoke that a function gives, in grams for each cubic metre: `density` is asked for the middle of every cell of the box. `fire` gives flames: the kelvins
  /// of their soot, the grams of it and the megawatts that burn, both for each cubic metre. `rich` is the fourth number of `fire`. `speed` says how fast the air goes, in m/s, and `heat` how hot it is, in kelvins.
  /// `skins` is what `skins` will hold, and an ember is a place, its thousands of kelvins and its speed.
  public init(_ box: AirBox, on device: any MTLDevice, density: (SIMD3<Float>) -> Float, fire: ((SIMD3<Float>) -> SIMD3<Float>)? = nil, rich: ((SIMD3<Float>) -> Float)? = nil,
              speed: ((SIMD3<Float>) -> SIMD3<Float>)? = nil, heat: ((SIMD3<Float>) -> Float)? = nil, skins: [SIMD4<Float>] = [],
              embers: [(at: SIMD3<Float>, heat: Float, speed: SIMD3<Float>)]? = nil, steam: Float = 0) throws {
    (origin, cell, cells, wind, self.steam) = (box.origin, box.cell, box.cells, .zero, steam)
    (made, release, source, points) = (nil, nil, nil, skins.count)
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
    let flames = fire.map { fire in packed(values { p -> SIMD4<Float16> in
      // As the shaders keep it: thousands of kelvins times grams, so that a place between a flame and cold air is as hot as the flame.
      let f = fire(p)
      return SIMD4(SIMD4(f.x / 1000 * f.y, f.y, f.z, rich?(p) ?? 0))
    }, .zero) { max($0.y, $0.z) } }
    (self.count, fires) = (smoke.bricks.count, flames?.bricks.count ?? 0)
    memory = try Memory(n, room: max(1, smoke.bricks.count), fires: flames.map { max(1, $0.bricks.count) }, moves: speed != nil || heat != nil, points: skins.count,
                        embers: embers != nil, device: device)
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
    if let texture = memory.speeds {
      let m = n / 4
      let values = (0..<m.x * m.y * m.z).map { i -> SIMD4<Float16> in
        let p = box.origin + 4 * box.cell * (SIMD3(Float(i % m.x), Float(i / m.x % m.y), Float(i / (m.x * m.y))) + 0.5)
        return SIMD4(SIMD4(speed?(p) ?? .zero, heat.map { 1 - 293 / max($0(p), 293) } ?? 0))
      }
      put(values, texture, .zero, m)
    }
    if let buffer = memory.skins { skins.map { SIMD4<Float16>($0) }.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) } }
    if let embers, let buffer = memory.embers, let texture = memory.heads {
      let all = buffer.contents(), g = n / 8
      memset(all, 0, buffer.length)
      var heads = [UInt16](repeating: 0, count: g.x * g.y * g.z), links = 0
      for (i, e) in embers.prefix(Embers.most).enumerated() {
        let to = all + Embers.head + i * Embers.stride, at = (e.at - origin) / cell, wide = simd_abs(e.speed) * (0.5 * Embers.streak / cell) + 1
        to.storeBytes(of: SIMD4(e.at, e.heat), as: SIMD4<Float>.self)
        (to + 16).storeBytes(of: SIMD4(e.speed, 1), as: SIMD4<Float>.self)
        let low = simd_max(SIMD3<Int>(((at - wide) / 8).rounded(.down)), .zero), high = simd_min(SIMD3<Int>(((at + wide) / 8).rounded(.down)), g &- 1)
        guard low.x <= high.x, low.y <= high.y, low.z <= high.z else { continue }
        for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x where links < Embers.links {
          let k = x + g.x * (y + g.y * z)
          all.storeBytes(of: UInt32(i) | UInt32(heads[k]) << 16, toByteOffset: Embers.head + Embers.most * Embers.stride + 4 * links, as: UInt32.self)
          links += 1
          heads[k] = UInt16(links)
        } } }
      }
      all.storeBytes(of: SIMD4(UInt32(min(embers.count, Embers.most)), UInt32(links), 0, 0), toByteOffset: 32, as: SIMD4<UInt32>.self)
      put(heads, texture, .zero, g)
    }
  }

  /// All that it holds, once the GPU has written it.
  public func numbers() throws -> AirNumbers {
    try finish()
    /// The first points of a texture, whose each takes `bytes`, and with `alone` one more number of nothing after each.
    func read(_ texture: any MTLTexture, _ bytes: Int, _ size: SIMD3<Int>? = nil, alone: Bool = false) -> AirNumbers.Grid {
      let size = size ?? SIMD3(texture.width, texture.height, texture.depth), count = size.x * size.y * size.z
      var all = Data(count: count * bytes)
      all.withUnsafeMutableBytes {
        texture.getBytes($0.baseAddress!, bytesPerRow: size.x * bytes, bytesPerImage: size.x * size.y * bytes, from: MTLRegionMake3D(0, 0, 0, size.x, size.y, size.z), mipmapLevel: 0, slice: 0)
      }
      guard alone else { return .init(size: size, bytes: all) }
      var two = Data(count: 2 * all.count)
      two.withUnsafeMutableBytes { to in all.withUnsafeBytes { from in for i in 0..<count { to.storeBytes(of: from.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self), toByteOffset: 4 * i, as: UInt16.self) } } }
      return .init(size: size, bytes: two)
    }
    /// The bricks in use: whole layers, or whole rows where one layer is enough, or a part of one row.
    func bricks(_ texture: any MTLTexture, _ bytes: Int, _ count: Int) -> AirNumbers.Grid {
      let row = Self.row, count = max(1, count), rows = (count + row - 1) / row
      return read(texture, bytes, Self.brick &* SIMD3(min(count, row), min(rows, row), (rows + row - 1) / row))
    }
    func read(_ buffer: any MTLBuffer) -> Data { Data(bytes: buffer.contents(), count: buffer.length) }
    let isAlone = fire == nil
    return AirNumbers(
      bricks: bricks(self.bricks, 2, count), pages: read(pages, isAlone ? 2 : 4, alone: isAlone), most: read(most, isAlone ? 2 : 4, alone: isAlone), fire: fire.map { bricks($0, 8, fires) },
      lightness: lightness.map { read($0, 8) }, heads: heads.map { read($0, 2) }, embers: embers.map(read), skins: skins.map(read))
  }

  deinit { release?(memory) }

  public static func == (a: AirVolume, b: AirVolume) -> Bool { a === b }

  public var bytes: Int { memory.all.reduce(0) { $0 + $1.allocatedSize } }
}

/// Memory of volumes that nobody shows any more, for the next ones.
final class VolumePool: @unchecked Sendable {
  private let lock = NSLock()
  private var rest = [AirVolume.Memory]()

  func take(_ cells: SIMD3<Int>, room: Int, fires: Int?, moves: Bool = false, points: Int = 0, embers: Bool = false, device: any MTLDevice) throws -> AirVolume.Memory {
    lock.lock()
    let last = rest.lastIndex { $0.fits(cells, room, fires, moves: moves, points: points, embers: embers) }.map { rest.remove(at: $0) }
    lock.unlock()
    if let last { return last }
    return try AirVolume.Memory(cells, room: room, fires: fires, moves: moves, points: points, embers: embers, device: device)
  }
  func put(_ memory: AirVolume.Memory) {
    lock.lock()
    if rest.count == 4 { rest.removeFirst() }
    rest.append(memory)
    lock.unlock()
  }
}
