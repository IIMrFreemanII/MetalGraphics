#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// Which blocks of a box are worked out, and where each keeps its pressure.
struct CellTiles {
  static let block = AirBox.block
  /// A neighbour that is not worked out: air goes in and out freely there.
  static let open = UInt32.max
  /// How long a block stays after nothing needs it any more, in steps.
  static let patience = 24

  let blocks: SIMD3<Int>
  let closed: AirSides
  /// The place in the pressure for each block of the box, or -1.
  private(set) var slots: [Int32]
  /// The blocks that are worked out, in the order of the box: by x, then y, then z.
  private(set) var used = [Int]()
  /// How many places the pressure needs.
  private(set) var room = 0
  /// Goes up whenever `used` changes.
  private(set) var generation = 0
  private var free = [Int32]()
  private var idle: [UInt16]

  init(_ box: AirBox) {
    blocks = box.cells / Self.block
    closed = box.closed
    let count = blocks.x * blocks.y * blocks.z
    slots = Array(repeating: -1, count: count)
    idle = Array(repeating: 0, count: count)
  }

  func index(_ at: SIMD3<Int>) -> Int { at.x + blocks.x * (at.y + blocks.y * at.z) }
  func place(_ index: Int) -> SIMD3<Int> { [index % blocks.x, index / blocks.x % blocks.y, index / (blocks.x * blocks.y)] }
  func isInside(_ at: SIMD3<Int>) -> Bool { at.min() >= 0 && at.x < blocks.x && at.y < blocks.y && at.z < blocks.z }

  /// Takes in the blocks that are needed and lets go of those that have not been for a while. Beyond `most` blocks no more come in.
  /// Returns what came and what went.
  mutating func take(_ needed: [Bool], most: Int = .max) -> (new: [Int], gone: [Int]) {
    var new = [Int](), gone = [Int](), count = used.count
    for i in slots.indices {
      if needed[i] {
        idle[i] = 0
        if slots[i] < 0, count < most {
          slots[i] = free.popLast() ?? Int32(room)
          room = max(room, Int(slots[i]) + 1)
          new.append(i)
          count += 1
        }
      } else if slots[i] >= 0 {
        idle[i] += 1
        if idle[i] > Self.patience {
          free.append(slots[i])
          slots[i] = -1
          idle[i] = 0
          gone.append(i)
          count -= 1
        }
      }
    }
    if !new.isEmpty || !gone.isEmpty {
      used = slots.indices.filter { slots[$0] >= 0 }
      generation += 1
    }
    return (new, gone)
  }

  /// The same blocks for a box that has moved on by so many: they stay where they are in the world and keep their pressure. Those outside of it are gone.
  func moved(by way: SIMD3<Int>) -> CellTiles {
    var next = self
    next.slots = Array(repeating: -1, count: slots.count)
    next.idle = Array(repeating: 0, count: slots.count)
    for i in used {
      let at = place(i) &- way
      if isInside(at) { (next.slots[index(at)], next.idle[index(at)]) = (slots[i], idle[i]) } else { next.free.append(slots[i]) }
    }
    next.used = next.slots.indices.filter { next.slots[$0] >= 0 }
    next.generation += 1
    return next
  }

  /// The 27 neighbours of a block, itself among them, as `Near` in Air.metal takes them.
  func neighbours(_ index: Int, _ write: (Int, UInt32) -> Void) {
    let at = place(index)
    let sides: [(low: AirSides, high: AirSides)] = [(.left, .right), (.floor, .ceiling), (.back, .front)]
    for k in 0..<27 {
      var other = at &+ SIMD3(k % 3 - 1, k / 3 % 3 - 1, k / 9 - 1), held: UInt32 = 0
      for a in 0..<3 where other[a] != at[a] {
        if (other[a] < 0 && closed.contains(sides[a].low)) || (other[a] >= blocks[a] && closed.contains(sides[a].high)) {
          other[a] = at[a]
          held |= 1 << UInt32(a)
        }
      }
      let slot = isInside(other) ? slots[self.index(other)] : -1
      write(k, slot < 0 ? Self.open : UInt32(slot) | held << 28)
    }
  }
}

/// Textures that hold the cells of a box. A small box has memory for all of its cells. A large one gets it in chunks for the blocks that are used,
/// two that lie side by side at a time, since a tile of such a texture is 64 cells wide.
final class CellStore {
  /// Boxes up to so many cells have all of their memory at once. Without Metal that is 5 GB, for no texture gets its memory in tiles there.
#if METAL_STAND_IN
  static let whole = 128 << 20
#else
  static let whole = 4 << 20
#endif
  private static let chunk = 32
  private static let tile = 16 << 10
  /// The tiles that one pair of blocks takes in one texture.
  private static let tiles = 32

  let textures: [any MTLTexture]
  let isSparse: Bool
  private let device: any MTLDevice
  private let queue: any MTL4CommandQueue
  private let residency: any MTLResidencySet
  private let pairs: SIMD3<Int>
  private var heaps = [any MTLHeap]()
  private var free = [Int]()
  /// Where the memory of a pair is, and how many of its blocks are used.
  private var held = [Int: (place: Int, blocks: Int)]()
  /// Pairs that nothing uses any more. They are emptied first and lose their memory once that is done: what was just taken away can still be read for a
  /// moment, and has to read as nothing.
  private var leaving = [(pair: Int, place: Int, step: Int)]()
  /// Memory that frames still under way may use.
  private var resting = [(place: Int, step: Int)]()

  init(_ box: AirBox, count: Int, sparse: Bool, device: any MTLDevice, queue: any MTL4CommandQueue, residency: any MTLResidencySet) throws {
    self.device = device
    self.queue = queue
    self.residency = residency
    isSparse = sparse
    pairs = [(box.cells.x + 63) / 64, box.cells.y / 32, box.cells.z / 32]
    let shape = MTLTextureDescriptor()
    (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, .rgba16Float, .private, [.shaderRead, .shaderWrite])
    (shape.width, shape.height, shape.depth) = (isSparse ? pairs.x * 64 : box.cells.x, box.cells.y, box.cells.z)
    if isSparse { shape.placementSparsePageSize = .size16 }
    textures = try (0..<count).map { _ in
      guard let texture = device.makeTexture(descriptor: shape) else { throw EffectError("There is no memory for the air.") }
      residency.addAllocation(texture)
      return texture
    }
    residency.commit()
  }

  /// Whether a box gets its memory with its blocks, which goes by its size where nobody `asked` for one or the other. Throws when it has to and this GPU cannot.
  static func isSparse(_ box: AirBox, asked: Bool?, on device: any MTLDevice) throws -> Bool {
    guard asked ?? (box.cells.x * box.cells.y * box.cells.z > whole) else { return false }
    guard hasTiles(device) else { throw EffectError("This GPU cannot hold so large an effect.") }
    return true
  }

  /// Whether textures of the GPU can get their memory in tiles of the size that this is made for.
  static func hasTiles(_ device: any MTLDevice) -> Bool {
    let size = device.sparseTileSize(textureType: .type3D, pixelFormat: .rgba16Float, sampleCount: 1, sparsePageSize: .size16)
    return size.width == 64 && size.height == 32 && size.depth == 1
  }

  var bytes: Int { isSparse ? heaps.reduce(0) { $0 + $1.size } : textures.reduce(0) { $0 + $1.allocatedSize } }

  /// Gives memory to blocks that came and takes it from those that went. `step` is the one that is about to be worked out, `done` the last one that is.
  /// Returns every block that has to be emptied.
  func follow(_ tiles: CellTiles, new: [Int], gone: [Int], step: Int, done: Int) throws -> [SIMD3<Int>] {
    let left = gone.map(tiles.place)
    guard isSparse else { return left }
    free += resting.filter { $0.step <= done }.map(\.place)
    resting.removeAll { $0.step <= done }
    var away = leaving.filter { $0.step <= done }
    leaving.removeAll { $0.step <= done }
    func pair(_ at: SIMD3<Int>) -> Int { at.x / 2 + pairs.x * (at.y + pairs.y * at.z) }
    var empty = left, fresh = [Int: [Int]]()
    for at in new.map(tiles.place) {
      let p = pair(at)
      if held[p] != nil { held[p]!.blocks += 1; continue }
      if let i = (leaving.firstIndex { $0.pair == p }) {
        held[p] = (leaving.remove(at: i).place, 1)
      } else if let i = (away.firstIndex { $0.pair == p }) {
        held[p] = (away.remove(at: i).place, 1)
      } else {
        if free.isEmpty { try grow() }
        let place = free.removeLast()
        held[p] = (place, 1)
        fresh[place / Self.chunk, default: []].append(p)
      }
      let first = SIMD3(at.x / 2 * 2, at.y, at.z)
      empty += [first, first &+ [1, 0, 0]]
    }
    for at in left {
      let p = pair(at)
      guard let was = held[p] else { continue }
      if was.blocks > 1 { held[p]!.blocks -= 1; continue }
      held[p] = nil
      leaving.append((p, was.place, step))
    }
    resting += away.map { ($0.place, step) }
    func operation(_ p: Int, _ mode: MTLSparseTextureMappingMode, _ offset: Int) -> MTL4UpdateSparseTextureMappingOperation {
      var o = MTL4UpdateSparseTextureMappingOperation()
      o.mode = mode
      o.textureRegion = MTLRegionMake3D(p % pairs.x, p / pairs.x % pairs.y, p / (pairs.x * pairs.y) * Self.tiles, 1, 1, Self.tiles)
      o.heapOffset = offset
      return o
    }
    for (n, texture) in textures.enumerated() {
      if !away.isEmpty { queue.updateMappings(texture: texture, heap: nil, operations: away.map { operation($0.pair, .unmap, 0) }) }
      for (chunk, list) in fresh.sorted(by: { $0.key < $1.key }) {
        queue.updateMappings(texture: texture, heap: heaps[chunk], operations: list.map {
          operation($0, .map, (held[$0]!.place % Self.chunk * textures.count + n) * Self.tiles)
        })
      }
    }
    return empty
  }

  private func grow() throws {
    let shape = MTLHeapDescriptor()
    (shape.type, shape.storageMode, shape.hazardTrackingMode) = (.placement, .private, .untracked)
    shape.size = Self.chunk * textures.count * Self.tiles * Self.tile
    shape.maxCompatiblePlacementSparsePageSize = .size16
    guard let heap = device.makeHeap(descriptor: shape) else { throw EffectError("There is no memory for the air.") }
    residency.addAllocation(heap)
    residency.commit()
    let first = heaps.count * Self.chunk
    heaps.append(heap)
    free += (first..<first + Self.chunk).reversed()
  }
}
