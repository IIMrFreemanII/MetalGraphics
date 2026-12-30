import Foundation
import simd

extension VDBFile {
  /// Smoke, a cloud and what burns in it as a file of OpenVDB, in metres with y up: the grid "density" in grams of soot for each cubic metre, each of them `density` times, and, where
  /// something burns, "temperature" in kelvins and "flame" in megawatts. Cells without anything are left out. The same cloud gives the same bytes.
  public static func data(_ numbers: AirNumbers, origin: SIMD3<Float>, cell: Float, cells: SIMD3<Int>, density: Float = 1, creator: String = "MetalGraphics") throws -> Data {
    guard cells.min() > 0, cells.max() <= 1 << 20, cells.x % 32 == 0, cells.y % 32 == 0, cells.z % 32 == 0 else { throw EffectError("A cloud has a multiple of 32 cells a side.") }
    guard cell > 0, cell.isFinite else { throw EffectError("The cells of a cloud have a side above 0.") }
    guard density > 0, density.isFinite else { throw EffectError("The density of a cloud is above 0.") }
    let blocks = cells / 32, count = blocks.x * blocks.y * blocks.z
    let short = EffectError("The numbers of the cloud are shorter than their sizes say.")
    func holds(_ grid: AirNumbers.Grid, _ each: Int) -> Bool {
      grid.size.min() >= 0 && grid.size.max() <= 1 << 16 && grid.bytes.count >= each * grid.size.x * grid.size.y * grid.size.z
    }
    guard numbers.pages.bytes.count / 4 >= count, holds(numbers.bricks, 2), numbers.fire.map({ holds($0, 8) }) ?? true else { throw short }
    // The number of its brick of smoke and of its brick of flames for each block. Without flames the second says nothing.
    let pages = numbers.pages.bytes.withUnsafeBytes { bytes in
      (0..<count).map { i in
        SIMD2(Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 4 * i, as: UInt16.self))),
              numbers.fire == nil ? 0 : Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 4 * i + 2, as: UInt16.self))))
      }
    }
    // Bricks stand in the grid as `AirVolume` places them: 8 in a row along x, 8 rows along y, then layers along z.
    func fits(_ number: Int, _ grid: AirNumbers.Grid) -> Bool {
      guard number > 0 else { return true }
      let end = AirVolume.Memory.place(number - 1) &+ AirVolume.brick
      return end.x <= grid.size.x && end.y <= grid.size.y && end.z <= grid.size.z
    }
    // Without flames no block has one, so their grid may then be an empty one.
    let flames = numbers.fire ?? AirNumbers.Grid(size: .zero, bytes: Data())
    guard pages.allSatisfy({ fits($0.x, numbers.bricks) && fits($0.y, flames) }) else { throw short }

    let used = (0..<count).filter { pages[$0] != .zero }
    var found = [[Leaves]](repeating: [], count: used.count)
    numbers.bricks.bytes.withUnsafeBytes { smoke in
      flames.bytes.withUnsafeBytes { fire in
        found.withUnsafeMutableBufferPointer { found in
          nonisolated(unsafe) let found = found, smoke = smoke, fire = fire
          let size = numbers.bricks.size, fireSize = flames.size
          DispatchQueue.concurrentPerform(iterations: used.count) { u in
            let page = pages[used[u]]
            var all = [Leaves](repeating: Leaves(), count: 3)
            if page.x > 0 {
              all[0] = leaves(page.x - 1, size) { i in half(density * Float(Float16(bitPattern: UInt16(littleEndian: smoke.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self))))) }
            }
            if page.y > 0 {
              func number(_ i: Int) -> Float { Float(Float16(bitPattern: UInt16(littleEndian: fire.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self)))) }
              all[1] = leaves(page.y - 1, fireSize) { i in
                let soot = number(4 * i + 1)
                return soot > 1e-6 ? half(1000 * number(4 * i) / soot) : 0
              }
              all[2] = leaves(page.y - 1, fireSize) { i in Float16(number(4 * i + 2)) }
            }
            found[u] = all
          }
        }
      }
    }

    var out = Data()
    out.reserveCapacity(found.reduce(4096) { sum, all in all.reduce(sum) { $0 + $1.bytes.count + 4096 } })
    out.put(Int64(0x5644_4220))
    // The version of the format, and that of the library which wrote so.
    out.put(UInt32(224))
    out.put(UInt32(11))
    out.put(UInt32(0))
    out.put(UInt8(1))
    let name = out.count, nobody = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)).uuidString.utf8
    out.append(contentsOf: nobody)
    out.put(UInt32(1))
    out.meta("creator", "string", Data(creator.utf8))
    let names = ["density", "temperature", "flame"]
    let there = (0..<3).filter { g in g == 0 || found.contains { !$0[g].isEmpty } }
    out.put(Int32(there.count))
    let blockOf = used.map { SIMD3($0 % blocks.x, $0 / blocks.x % blocks.y, $0 / (blocks.x * blocks.y)) }
    for g in there { write(&out, names[g], found.map { $0[g] }, blockOf, origin: origin, cell: cell, creator: creator) }
    out.replaceSubrange(name..<name + nobody.count, with: id(of: out).uuidString.lowercased().utf8)
    return out
  }

  /// By what others tell files apart: it is another one for other bytes.
  private static func id(of data: Data) -> UUID {
    var a: UInt64 = 0xCBF2_9CE4_8422_2325, b: UInt64 = 0x9E37_79B9_7F4A_7C15
    data.withUnsafeBytes { bytes in
      func mix(_ word: UInt64) {
        a = (a ^ word) &* 0xFF51_AFD7_ED55_8CCD
        a ^= a >> 32
        b = (b &+ word) &* 0xC4CE_B9FE_1A85_EC53
        b ^= b >> 29
      }
      let whole = bytes.count / 8 * 8
      for i in stride(from: 0, to: whole, by: 8) { mix(UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self))) }
      for i in whole..<bytes.count { mix(UInt64(bytes[i])) }
      mix(UInt64(bytes.count))
    }
    var id = UUID().uuid
    withUnsafeMutableBytes(of: &id) {
      $0.storeBytes(of: a.littleEndian, as: UInt64.self)
      $0.storeBytes(of: b.littleEndian, toByteOffset: 8, as: UInt64.self)
      // One that is made in a way of its own (version 8 of RFC 9562).
      $0[6] = $0[6] & 0x0F | 0x80
      $0[8] = $0[8] & 0x3F | 0x80
    }
    return UUID(uuid: id)
  }

  /// The leaves of one block for one grid, of which there are 4 a side.
  private struct Leaves: Sendable {
    /// For each leaf that has something its mask, the byte that says that all others are the background, and its values: as the file has them after the tree.
    var bytes: [UInt8] = []
    /// Where each of them lies in `bytes`, and which of the 64 it is.
    var at: [(leaf: Int, from: Int, to: Int)] = []
    var count = 0
    var low = SIMD3<Int>(repeating: .max), high = SIMD3<Int>(repeating: .min)
    var isEmpty: Bool { at.isEmpty }
  }
  /// What a number counts as in the file: a half float holds no more than 65504.
  private static func half(_ v: Float) -> Float16 { v.isFinite ? Float16(min(v, 65504)) : 0 }

  /// `value` gives the number of a cell by its place in the grid of bricks.
  private static func leaves(_ brick: Int, _ size: SIMD3<Int>, _ value: (Int) -> Float16) -> Leaves {
    let place = AirVolume.Memory.place(brick), row = size.x, layer = size.x * size.y
    // The first cell of the block: one in from the brick's.
    let first = place.x + 1 + row * (place.y + 1) + layer * (place.z + 1)
    var out = Leaves()
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * (65 + 1024), alignment: 8)
    defer { room.deallocate() }
    var used = 0
    for leaf in 0..<64 {
      let corner = 8 &* SIMD3(leaf >> 4, leaf >> 2 & 3, leaf & 3)
      var to = used + 65, mask: UInt64 = 0
      // In the file z goes fastest.
      for x in 0..<8 {
        for y in 0..<8 {
          let start = first + corner.x + x + row * (corner.y + y) + layer * corner.z
          var bits: UInt64 = 0
          for z in 0..<8 {
            let v = value(start + layer * z)
            guard v > 0, v.isFinite else { continue }
            bits |= 1 << z
            room.storeBytes(of: v.bitPattern.littleEndian, toByteOffset: to, as: UInt16.self)
            to += 2
          }
          // One byte of the mask for each run along z, the empty ones too.
          room[used + 8 * x + y] = UInt8(truncatingIfNeeded: bits)
          guard bits != 0 else { continue }
          mask |= bits
          let at = corner &+ SIMD3(x, y, 0)
          out.low = pointwiseMin(out.low, at &+ SIMD3(0, 0, bits.trailingZeroBitCount))
          out.high = pointwiseMax(out.high, at &+ SIMD3(0, 0, 63 - bits.leadingZeroBitCount))
        }
      }
      guard mask != 0 else { continue }
      room[used + 64] = 0
      out.at.append((leaf, used, to))
      out.count += (to - used - 65) / 2
      used = to
    }
    out.bytes = Array(UnsafeRawBufferPointer(rebasing: room[0..<used]).bindMemory(to: UInt8.self))
    return out
  }

  /// One grid: what it is, its tree, and then the values of its leaves.
  private static func write(_ out: inout Data, _ name: String, _ found: [Leaves], _ blocks: [SIMD3<Int>], origin: SIMD3<Float>, cell: Float, creator: String) {
    // Where each leaf comes: by its node of 4096 voxels a side (x, then y, then z), its node of 128 in that one, and its place in that.
    var order: [(key: Int, block: Int, entry: Int)] = []
    order.reserveCapacity(found.reduce(0) { $0 + $1.at.count })
    var count = 0, low = SIMD3<Int>(repeating: .max), high = SIMD3<Int>(repeating: .min)
    for (b, leaves) in found.enumerated() where !leaves.isEmpty {
      let start = 32 &* blocks[b]
      count += leaves.count
      (low, high) = (pointwiseMin(low, start &+ leaves.low), pointwiseMax(high, start &+ leaves.high))
      for (e, entry) in leaves.at.enumerated() {
        let v = start &+ 8 &* SIMD3(entry.leaf >> 4, entry.leaf >> 2 & 3, entry.leaf & 3)
        let root = v &>> 12, upper = v &>> 7 & 31, lower = v &>> 3 & 15
        let top = root.x << 16 | root.y << 8 | root.z, middle = upper.x << 10 | upper.y << 5 | upper.z, bottom = lower.x << 8 | lower.y << 4 | lower.z
        order.append((top << 27 | middle << 12 | bottom, b, e))
      }
    }
    order.sort { $0.key < $1.key }
    if order.isEmpty { (low, high) = (.zero, .zero) }

    out.string(name)
    out.string("Tree_float_5_4_3_HalfFloat")
    out.string("")
    let offsets = out.count
    for _ in 0..<3 { out.put(Int64(0)) }
    func mark(_ i: Int) {
      withUnsafeBytes(of: Int64(out.count).littleEndian) { out.replaceSubrange(offsets + 8 * i..<offsets + 8 * i + 8, with: $0) }
    }
    mark(0)
    // Only active values are written.
    out.put(UInt32(2))
    out.put(UInt32(7))
    out.meta("class", "string", Data("fog volume".utf8))
    out.meta("creator", "string", Data(creator.utf8))
    out.meta("file_bbox_max", "vec3i", three(high))
    out.meta("file_bbox_min", "vec3i", three(low))
    var whole = Data()
    whole.put(Int64(count))
    out.meta("file_voxel_count", "int64", whole)
    out.meta("is_saved_as_half_float", "bool", Data([1]))
    out.meta("name", "string", Data(name.utf8))

    // A voxel's index points at its middle.
    let side = Double(cell), move = SIMD3<Double>(origin) + side / 2
    out.string("UniformScaleTranslateMap")
    for v in [move.x, move.y, move.z] { out.put(v.bitPattern) }
    for v in [side, side, 1 / side, 1 / (side * side), 0.5 / side] {
      for _ in 0..<3 { out.put(v.bitPattern) }
    }

    // One buffer, a background of 0, no tiles.
    out.put(Int32(1))
    out.put(Float(0).bitPattern)
    out.put(UInt32(0))
    var roots = 0
    for (i, leaf) in order.enumerated() where i == 0 || leaf.key >> 27 != order[i - 1].key >> 27 { roots += 1 }
    out.put(UInt32(roots))
    var first = 0
    /// The end of the run of leaves from `i` that share what lies above `bits` of their keys.
    func run(_ i: Int, _ bits: Int) -> Int {
      var j = i + 1
      while j < order.count, order[j].key >> bits == order[i].key >> bits { j += 1 }
      return j
    }
    /// The masks of a node, which has no tiles, and the byte that says so of its values.
    func node(_ size: Int, _ children: Range<Int>, _ place: (Int) -> Int) {
      var mask = [UInt8](repeating: 0, count: size / 8)
      for i in children {
        let n = place(order[i].key)
        mask[n >> 3] |= 1 << (n & 7)
      }
      out.append(contentsOf: mask)
      out.append(Data(count: size / 8 + 1))
    }
    while first < order.count {
      let end = run(first, 27), top = order[first].key >> 27
      for c in [top >> 16, top >> 8 & 255, top & 255] { out.put(Int32(c << 12)) }
      node(32768, first..<end) { $0 >> 12 & 32767 }
      while first < end {
        let next = run(first, 12)
        node(4096, first..<next) { $0 & 4095 }
        for leaf in order[first..<next] {
          let from = found[leaf.block].at[leaf.entry].from
          found[leaf.block].bytes.withUnsafeBufferPointer { out.append($0.baseAddress! + from, count: 64) }
        }
        first = next
      }
    }
    mark(1)
    for leaf in order {
      let entry = found[leaf.block].at[leaf.entry]
      found[leaf.block].bytes.withUnsafeBufferPointer { out.append($0.baseAddress! + entry.from, count: entry.to - entry.from) }
    }
    mark(2)
  }

  private static func three(_ v: SIMD3<Int>) -> Data {
    var data = Data()
    for c in [v.x, v.y, v.z] { data.put(Int32(c)) }
    return data
  }
}

/// Little-endian numbers and words, as the file has them.
private extension Data {
  mutating func put<T: FixedWidthInteger>(_ value: T) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
  mutating func string(_ value: String) {
    put(UInt32(value.utf8.count))
    append(contentsOf: value.utf8)
  }
  mutating func meta(_ name: String, _ type: String, _ value: Data) {
    string(name)
    string(type)
    put(UInt32(value.count))
    append(value)
  }
}
