import Compression
import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import os
import simd

/// Packs a picture of smoke and flames, and unpacks it bit for bit.
///
/// Every channel of every brick is packed on its own: its bits that are 0 everywhere are dropped, then each number is told as what it differs from what its
/// neighbours before it say, and LZFSE does the rest. On an M4 Max, a fire with 125 bricks of smoke and 85 of flames takes 2.4 MB of 30, and is packed at
/// 1.8 GB/s and unpacked at 8.8 GB/s. LZ4, for `quick`, makes it 4.4 MB, packed three times as fast.
enum AirPacking {
  /// What comes before the packed picture: numbers, what was saved with it and how long each packed part is.
  struct Header {
    static let magic: UInt32 = 0x5249_414D
    /// Raised by hand when the format changes.
    static let version: UInt32 = 3
    /// How many numbers of 4 bytes it begins with.
    static let words = 19

    var fire, moves, quick, embers: Bool
    var cells: SIMD3<Int>
    var count, fires, points: Int
    var origin: SIMD3<Float>, cell: Float, wind: SIMD3<Float>, steam: Float
    var info: Data
    var lengths: [Int]
    /// Of the whole file.
    var size = 0

    init(_ volume: AirVolume, info: Data, quick: Bool, lengths: [Int]) {
      (fire, moves, self.quick, cells, count, fires) = (volume.fire != nil, volume.speeds != nil, quick, volume.cells, volume.count, volume.fires)
      (points, embers) = (volume.points, volume.embers != nil)
      (origin, cell, wind, steam, self.info, self.lengths) = (volume.origin, volume.cell, volume.wind, volume.steam, info, lengths)
    }

    var data: Data {
      var words: [UInt32] = [Self.magic, Self.version, (fire ? 1 : 0) | (moves ? 2 : 0) | (quick ? 4 : 0) | (embers ? 8 : 0), UInt32(info.count), UInt32(lengths.count)]
      words += [cells.x, cells.y, cells.z, count, fires, points].map { UInt32($0) }
      words += [origin.x, origin.y, origin.z, cell, wind.x, wind.y, wind.z, steam].map(\.bitPattern)
      var data = words.withUnsafeBytes { Data($0) }
      data.append(info)
      lengths.map { UInt32($0) }.withUnsafeBytes { data.append(contentsOf: $0) }
      return data
    }

    /// Nil when the file is cut off, of another version or not one of these at all. What follows is then as long as the lengths say.
    init?(reading file: FileHandle) throws {
      let size = Int(try file.seekToEnd())
      try file.seek(toOffset: 0)
      try self.init(size: size) { length in
        if length == 0 { return Data() }
        guard let data = try file.read(upToCount: length), data.count == length else { return nil }
        return data
      }
    }
    /// `read` gives the next so many bytes of `size`, or nil when there are fewer.
    init?(size: Int, read: (Int) throws -> Data?) throws {
      func numbers(_ data: Data) -> [UInt32] {
        data.withUnsafeBytes { bytes in (0..<bytes.count / 4).map { bytes.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self) } }
      }
      guard let start = try read(4 * Self.words) else { return nil }
      let words = numbers(start)
      let infoLength = Int(words[3]), parts = Int(words[4])
      guard words[0] == Self.magic, words[1] == Self.version, words[2] < 16, 4 * Self.words + infoLength + 4 * parts <= size,
            let info = try read(infoLength), let table = try read(4 * parts) else { return nil }
      (fire, moves, quick, embers, self.info) = (words[2] & 1 != 0, words[2] & 2 != 0, words[2] & 4 != 0, words[2] & 8 != 0, info)
      cells = SIMD3(Int(words[5]), Int(words[6]), Int(words[7]))
      (count, fires, points) = (Int(words[8]), Int(words[9]), Int(words[10]))
      let floats = words[11...].map { Float(bitPattern: $0) }
      (origin, cell, wind, steam) = (SIMD3(floats[0], floats[1], floats[2]), floats[3], SIMD3(floats[4], floats[5], floats[6]), floats[7])
      lengths = numbers(table).map { Int($0) }
      self.size = size
      guard (0..<3).allSatisfy({ cells[$0] >= 32 && cells[$0] <= 2048 && cells[$0] % 32 == 0 }),
            cells.x * cells.y * cells.z <= AirBox.mostCells else { return nil }
      let blocks = cells.x * cells.y * cells.z / (32 * 32 * 32)
      guard count <= blocks, fires <= blocks, fire || fires == 0, points <= BurningSkin.most, 4 * Self.words + infoLength + 4 * parts + lengths.reduce(0, +) == size else { return nil }
    }
  }

  /// A box of texels that is packed on its own: each of the first `channels` of its `components` is one part of the file. The others are 0. A buffer is one row of them.
  private struct Box: @unchecked Sendable {
    enum Place { case texture(any MTLTexture), buffer(any MTLBuffer) }
    let place: Place
    let at, size: SIMD3<Int>
    let components, channels: Int
    var texels: Int { size.x * size.y * size.z }
    var region: MTLRegion { MTLRegionMake3D(at.x, at.y, at.z, size.x, size.y, size.z) }
    var row: Int { 2 * components * size.x }
    func read(_ to: UnsafeMutableRawPointer) {
      switch place {
      case .texture(let t): t.getBytes(to, bytesPerRow: row, bytesPerImage: row * size.y, from: region, mipmapLevel: 0, slice: 0)
      case .buffer(let b): memcpy(to, b.contents(), row)
      }
    }
    func write(_ from: UnsafeRawPointer) {
      switch place {
      case .texture(let t): t.replace(region: region, mipmapLevel: 0, slice: 0, withBytes: from, bytesPerRow: row, bytesPerImage: row * size.y)
      case .buffer(let b): memcpy(b.contents(), from, row)
      }
    }
  }

  /// The pages and the densest of each few cells.
  private static func maps(_ memory: AirVolume.Memory, _ cells: SIMD3<Int>) -> [Box] {
    let components = memory.fire == nil ? 1 : 2
    return [(memory.pages, cells / 32), (memory.most, cells / 8)].map {
      Box(place: .texture($0.0), at: .zero, size: $0.1, components: components, channels: components)
    }
  }

  /// The bricks, the skin and the embers of things that burn, and the speeds of each block: none of those of a block without a brick are kept, for they are 0.
  private static func rest(_ memory: AirVolume.Memory, _ cells: SIMD3<Int>, count: Int, fires: Int, pages: [UInt16]) -> [Box] {
    let brick = SIMD3<Int>(repeating: AirVolume.brick)
    var boxes = (0..<count).map { Box(place: .texture(memory.bricks), at: AirVolume.Memory.place($0), size: brick, components: 1, channels: 1) }
    if let fire = memory.fire { boxes += (0..<fires).map { Box(place: .texture(fire), at: AirVolume.Memory.place($0), size: brick, components: 4, channels: 4) } }
    if let skins = memory.skins { boxes.append(Box(place: .buffer(skins), at: .zero, size: [skins.length / 8, 1, 1], components: 4, channels: 4)) }
    if let embers = memory.embers, let heads = memory.heads {
      boxes.append(Box(place: .buffer(embers), at: .zero, size: [embers.length / 2, 1, 1], components: 1, channels: 1))
      boxes.append(Box(place: .texture(heads), at: .zero, size: cells / 8, components: 1, channels: 1))
    }
    if let speeds = memory.speeds {
      let blocks = cells / 32, components = memory.fire == nil ? 1 : 2
      boxes += (0..<blocks.x * blocks.y * blocks.z).map { i in
        let at = 8 &* SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y))
        let used = (components * i..<components * (i + 1)).contains { pages[$0] > 0 }
        return Box(place: .texture(speeds), at: at, size: SIMD3(repeating: 8), components: 4, channels: used ? 4 : 0)
      }
    }
    return boxes
  }

  private static func pages(_ box: Box) -> [UInt16] {
    var pages = [UInt16](repeating: 0, count: box.texels * box.components)
    pages.withUnsafeMutableBytes { box.read($0.baseAddress!) }
    return pages
  }

  /// The number of each box's first part.
  private static func parts(_ boxes: [Box]) -> [Int] { places(boxes.map(\.channels)) }
  /// Where each of so many lengths begins when they lie one after the other, and at the end how long they are together.
  private static func places(_ lengths: [Int]) -> [Int] { lengths.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1) } }

  /// The whole file. It waits until the GPU has written the picture, and throws when that was stopped. `quick` takes a third of the time and half as much room again.
  static func pack(_ volume: AirVolume, info: Data = Data(), quick: Bool = false) throws -> Data {
    try volume.finish()
    let maps = maps(volume.memory, volume.cells)
    let boxes = maps + rest(volume.memory, volume.cells, count: volume.count, fires: volume.fires, pages: pages(maps[0]))
    // Each part has a place of its own, as large as it may get; then they move together.
    let parts = parts(boxes), sizes = boxes.flatMap { [Int](repeating: 2 * $0.texels, count: $0.channels) }
    let places = places(sizes), count = sizes.count, room = places[count]
    let packed = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, room)), lengths = UnsafeMutablePointer<Int>.allocate(capacity: max(1, count))
    defer {
      packed.deallocate()
      lengths.deallocate()
    }
    let target = Shared(pointer: packed), long = Shared(pointer: lengths)
    spread(boxes, quick) { i, box, worker in
      guard box.channels > 0 else { return }
      box.read(worker.texels)
      for channel in 0..<box.channels {
        for k in 0..<box.texels { worker.plane[k] = worker.texels[k * box.components + channel] }
        long.pointer[parts[i] + channel] = worker.pack(box.size, into: target.pointer + places[parts[i] + channel])
      }
    }
    var data = Header(volume, info: info, quick: quick, lengths: (0..<count).map { lengths[$0] }).data
    data.reserveCapacity(data.count + (0..<count).reduce(0) { $0 + lengths[$1] })
    for part in 0..<count { data.append(packed + places[part], count: lengths[part]) }
    return data
  }

  /// The picture of a file, or nil when what is in it cannot be.
  static func unpack(_ header: Header, _ packed: Data, from pool: VolumePool, on device: any MTLDevice) throws -> AirVolume? {
    let memory = try pool.take(header.cells, room: max(1, header.count), fires: header.fire ? max(1, header.fires) : nil, moves: header.moves, points: header.points,
                               embers: header.embers, device: device)
    let places = places(header.lengths)
    guard places[header.lengths.count] == packed.count else { return nil }
    var next = 0
    func fill(_ boxes: [Box]) -> Bool {
      let parts = parts(boxes).map { $0 + next }
      next += boxes.reduce(0) { $0 + $1.channels }
      guard next <= header.lengths.count else { return false }
      let damaged = OSAllocatedUnfairLock(initialState: false)
      packed.withUnsafeBytes { bytes in
        // Every picture has pages, so none is empty.
        guard let start = bytes.bindMemory(to: UInt8.self).baseAddress else { return damaged.withLock { $0 = true } }
        let source = Shared(pointer: UnsafeMutablePointer(mutating: start))
        spread(boxes, header.quick) { i, box, worker in
          worker.texels.initialize(repeating: 0, count: box.texels * box.components)
          for channel in 0..<box.channels {
            let part = parts[i] + channel
            guard worker.unpack(box.size, from: source.pointer + places[part], length: header.lengths[part]) else { return damaged.withLock { $0 = true } }
            for k in 0..<box.texels { worker.texels[k * box.components + channel] = worker.plane[k] }
          }
          box.write(worker.texels)
        }
      }
      return !damaged.withLock { $0 }
    }
    let maps = maps(memory, header.cells)
    guard fill(maps) else { return nil }
    let pages = pages(maps[0])
    // No block may have a brick that there is not.
    guard pages.indices.allSatisfy({ pages[$0] <= (header.fire && $0 % 2 == 1 ? header.fires : header.count) }),
          fill(rest(memory, header.cells, count: header.count, fires: header.fires, pages: pages)), next == header.lengths.count else { return nil }
    return AirVolume(origin: header.origin, cell: header.cell, cells: header.cells, memory, count: header.count, fires: header.fires, points: header.points, wind: header.wind, steam: header.steam) {
      pool.put($0)
    }
  }
  /// The same for what is in memory.
  static func unpack(_ data: Data, from pool: VolumePool, on device: any MTLDevice) throws -> AirVolume? {
    var at = 0
    guard let header = try Header(size: data.count, read: { length in
      defer { at += length }
      return at + length <= data.count ? data.subdata(in: at..<at + length) : nil
    }) else { return nil }
    return try unpack(header, data.subdata(in: at..<data.count), from: pool, on: device)
  }

  /// Memory that the workers share, each at places of its own.
  private struct Shared<Value>: @unchecked Sendable { let pointer: UnsafeMutablePointer<Value> }

  /// Calls `body` for every box, spread over the processors; each of them has a worker of its own with the memory that it needs.
  private static func spread(_ boxes: [Box], _ quick: Bool, _ body: @Sendable (Int, Box, Worker) -> Void) {
    let texels = boxes.map(\.texels).max() ?? 0, components = boxes.map(\.components).max() ?? 1
    let next = OSAllocatedUnfairLock(initialState: 0), workers = min(boxes.count, ProcessInfo.processInfo.activeProcessorCount)
    DispatchQueue.concurrentPerform(iterations: workers) { _ in
      let worker = Worker(texels: texels, components: components, quick: quick)
      while true {
        let i = next.withLock { at in
          at += 1
          return at - 1
        }
        guard i < boxes.count else { return }
        body(i, boxes[i], worker)
      }
    }
  }

  /// The memory to pack and unpack a part of up to so many texels, one after the other.
  private final class Worker {
    private let algorithm: compression_algorithm

    /// All components of a box, as its texture has them.
    let texels: UnsafeMutablePointer<UInt16>
    /// One channel of it.
    let plane: UnsafeMutablePointer<UInt16>
    private let turned: UnsafeMutablePointer<UInt16>
    private let split, scratch: UnsafeMutablePointer<UInt8>

    init(texels count: Int, components: Int, quick: Bool) {
      algorithm = quick ? COMPRESSION_LZ4 : COMPRESSION_LZFSE
      texels = .allocate(capacity: count * components)
      plane = .allocate(capacity: count)
      turned = .allocate(capacity: count)
      split = .allocate(capacity: 2 * count)
      scratch = .allocate(capacity: max(1, compression_encode_scratch_buffer_size(algorithm), compression_decode_scratch_buffer_size(algorithm)))
    }
    deinit {
      texels.deallocate()
      plane.deallocate()
      turned.deallocate()
      split.deallocate()
      scratch.deallocate()
    }

    /// Writes the plane to `target`, which has room for it as it is, and returns how long it got. As long as before means as it was; anything shorter is
    /// the number of bits that were dropped and then what LZFSE or LZ4 made of the rest.
    func pack(_ size: SIMD3<Int>, into target: UnsafeMutablePointer<UInt8>) -> Int {
      let count = size.x * size.y * size.z, row = size.x, image = size.x * size.y, length = 2 * count
      var any: UInt16 = 0
      for i in 0..<count { any |= plane[i] }
      let shift = any == 0 ? 0 : any.trailingZeroBitCount
      for i in 0..<count { turned[i] = plane[i] &>> UInt16(shift) }
      // Differences along z, then y, then x: together what a number differs from x+y+z-xy-xz-yz+xyz of those before it.
      for i in stride(from: count - 1, through: image, by: -1) { turned[i] &-= turned[i - image] }
      for start in stride(from: 0, to: count, by: image) {
        for i in stride(from: start + image - 1, through: start + row, by: -1) { turned[i] &-= turned[i - row] }
      }
      for start in stride(from: 0, to: count, by: row) {
        for i in stride(from: start + row - 1, through: start + 1, by: -1) { turned[i] &-= turned[i - 1] }
      }
      for i in 0..<count {
        let difference = turned[i], folded = (difference &<< 1) ^ (0 &- (difference &>> 15))
        split[i] = UInt8(truncatingIfNeeded: folded)
        split[count + i] = UInt8(truncatingIfNeeded: folded &>> 8)
      }
      let packed = length > 2 ? compression_encode_buffer(target + 1, length - 2, split, length, scratch, algorithm) : 0
      guard packed > 0 else {
        memcpy(target, plane, length)
        return length
      }
      target[0] = UInt8(shift)
      return packed + 1
    }

    /// Fills the plane, or returns false when those bytes cannot be.
    func unpack(_ size: SIMD3<Int>, from source: UnsafeMutablePointer<UInt8>, length packed: Int) -> Bool {
      let count = size.x * size.y * size.z, row = size.x, image = size.x * size.y, length = 2 * count
      if packed == length {
        memcpy(plane, source, length)
        return true
      }
      guard packed > 1, packed < length, source[0] < 16,
            compression_decode_buffer(split, length, source + 1, packed - 1, scratch, algorithm) == length else { return false }
      for i in 0..<count {
        let folded = UInt16(split[i]) | UInt16(split[count + i]) &<< 8
        plane[i] = (folded &>> 1) ^ (0 &- (folded & 1))
      }
      for start in stride(from: 0, to: count, by: row) {
        var sum: UInt16 = 0
        for i in start..<start + row {
          sum &+= plane[i]
          plane[i] = sum
        }
      }
      for start in stride(from: 0, to: count, by: image) {
        for i in start + row..<start + image { plane[i] &+= plane[i - row] }
      }
      for i in stride(from: image, to: count, by: 1) { plane[i] &+= plane[i - image] }
      let shift = UInt16(source[0])
      for i in 0..<count { plane[i] &<<= shift }
      return true
    }
  }
}
