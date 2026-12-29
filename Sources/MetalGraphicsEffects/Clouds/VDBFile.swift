import Compression
import Foundation
import simd

/// A file of OpenVDB: clouds and smoke as other programs write them.
///
/// The file is not trusted: all that is read of it is checked, so a broken one gives an error and nothing worse.
public struct VDBFile: Sendable {
  /// Which way is up in it. `auto` is z for a file that Blender wrote, and y for any other.
  public enum Up: String, CaseIterable, Sendable { case auto, y, z }
  public struct Grid: Equatable, Sendable {
    public let name: String
    /// What it has for each place: "float", "double", "vec3s", "bool", …
    public let type: String
    /// How many places have something, when the file says.
    public let cells: Int?
    /// One number for each place, and not the surface of a thing.
    public let isCloud: Bool
  }
  public let grids: [Grid]
  /// The program that wrote it, "" when it does not say.
  public let writer: String
  private let file: String, data: Data, entries: [Entry]

  /// Where a grid lies in the file. Its tree of values ends at `values`, where the values of its leaves begin.
  private struct Entry: Sendable {
    let key: String, parent: String, kind: String, half: Bool, start: Int, values: Int, end: Int
    var surface = false
  }
  private enum Fault: Error { case damaged, large, unread(String) }

  /// Reads what the file says of itself, not its cells.
  public init(_ url: URL) throws {
    let file = url.lastPathComponent, data = try Data(contentsOf: url, options: .alwaysMapped)
    self.file = file
    self.data = data
    do {
      (grids, entries, writer) = try data.withUnsafeBytes { bytes in
        var r = Reader(bytes: bytes)
        guard bytes.count >= 8, try r.number(Int64.self) == 0x5644_4220 else { throw EffectError("\(file) is not a file of OpenVDB.") }
        let version = try r.number(UInt32.self)
        guard (222...225).contains(version) else { throw EffectError("\(file) was written by a version of OpenVDB that cannot be read (\(version)).") }
        _ = try r.take(8)
        guard try r.number(UInt8.self) != 0 else { throw Fault.unread("written as a stream") }
        _ = try r.take(36)
        var writer = try r.metadata()["creator"]?.text ?? "", grids = [Grid](), entries = [Entry](), simulated = false
        let count = try r.number(Int32.self)
        guard count >= 0 else { throw Fault.damaged }
        for _ in 0..<count {
          let key = try r.string()
          var kind = try r.string()
          let parent = try r.string(), half = kind.hasSuffix("_HalfFloat")
          if half { kind.removeLast("_HalfFloat".count) }
          let start = try r.offset()
          var values = try r.offset()
          let end = try r.offset()
          // A grid that takes the tree of another has no values of its own, and says 0 for where they begin.
          if !parent.isEmpty { values = end }
          // Each grid comes after what was read before, so no part of the file is read over and over.
          guard start >= r.at, values >= start, end >= values, end > r.at, end <= bytes.count else { throw Fault.damaged }
          var g = Reader(bytes: UnsafeRawBufferPointer(rebasing: bytes[..<values]), at: start)
          _ = try g.number(UInt32.self)
          let metadata = try g.metadata(), surface = metadata["class"]?.text == "level set"
          if writer.isEmpty { writer = metadata["creator"]?.text ?? "" }
          // Blender's smoke and fire do not say who wrote them. Only its simulator says this of a grid.
          if metadata["file_base_resolution"] != nil { simulated = true }
          let parts = kind.split(separator: "_"), type = parts.count > 1 ? String(parts[1]) : kind
          let cloud = (kind == "Tree_float_5_4_3" || kind == "Tree_double_5_4_3") && !surface
          grids.append(Grid(name: String(key.prefix { $0 != "\u{1e}" }), type: type, cells: metadata["file_voxel_count"]?.whole, isCloud: cloud))
          entries.append(Entry(key: key, parent: parent, kind: kind, half: half, start: start, values: values, end: end, surface: surface))
          r.at = end
        }
        return (grids, entries, writer.isEmpty && simulated ? "Blender" : writer)
      }
    } catch let fault as Fault { throw Self.error(fault, file) }
  }
  private static func error(_ fault: Fault, _ file: String) -> EffectError {
    switch fault {
    case .damaged: EffectError("\(file) is damaged.")
    case .large: EffectError("The cloud in \(file) is too large.")
    case .unread(let what): EffectError("\(file) is written in a way that cannot be read (\(what)).")
    }
  }

  /// One of its grids as a cloud, in metres with y up. "" is the one named "density", or else the first that is a cloud. A cloud with more than `most` bricks gets cells twice as large, until it fits;
  /// `halvings` says how many times.
  public func cloud(_ name: String = "", up: Up = .auto, most: Int = CloudBricks.most) throws -> (cloud: CloudBricks, halvings: Int) {
    let found = name.isEmpty ? grids.firstIndex { $0.name == "density" } ?? grids.firstIndex { $0.isCloud } : grids.firstIndex { $0.name == name }
    guard let found else {
      let all = grids.map { "\"\($0.name)\"" }, list = all.count < 2 ? all.joined() : all.dropLast().joined(separator: ", ") + " and " + all[all.count - 1]
      if all.isEmpty { throw EffectError("\(file) has no grid.") }
      throw EffectError(name.isEmpty ? "\(file) has no cloud in it. It has \(list)." : "\(file) has no grid \"\(name)\". It has \(list).")
    }
    let grid = grids[found], entry = entries[found]
    guard grid.type == "float" || grid.type == "double" else { throw EffectError("The grid \"\(grid.name)\" of \(file) has no single number for each place.") }
    guard !entry.surface else { throw EffectError("The grid \"\(grid.name)\" of \(file) is a surface, not a cloud.") }
    do {
      guard grid.isCloud else { throw Fault.unread(entry.kind) }
      let turned = up == .z || up == .auto && writer.hasPrefix("Blender")
      return try data.withUnsafeBytes { try read(entry, turned: turned, most: min(most, CloudBricks.most), $0) }
    } catch let fault as Fault { throw Self.error(fault, file) }
  }

  // MARK: The tree

  /// How the values of a grid are written.
  private struct Format {
    let flags: UInt32, half: Bool, wide: Int
    func number(_ bytes: UnsafeRawBufferPointer, _ i: Int, half: Bool = false) -> Float {
      if half { return Float(Float16(bitPattern: UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self)))) }
      if wide == 4 { return Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self))) }
      return Float(Double(bitPattern: UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8 * i, as: UInt64.self))))
    }
  }
  /// The values of one node as they lie in the file, still packed.
  private struct Packed {
    var inactive: (Float, Float), selection: UnsafeRawBufferPointer?, data: UnsafeRawBufferPointer
    /// How many values `data` has, and by what it is packed: 0 for nothing.
    var stored: Int, packing: UInt32, masked: Bool
  }
  private struct Node {
    /// Leaves in the order of the file, and the tiles that have something.
    var leaves: [SIMD3<Int32>] = [], tiles: [(corner: SIMD3<Int32>, size: Int32, value: Float)] = []
  }

  private static func packed(_ r: inout Reader, _ f: Format, _ background: Float, _ mask: UnsafeRawBufferPointer) throws -> Packed {
    let code = try r.number(UInt8.self), count = 8 * mask.count
    guard code <= 6 else { throw Fault.damaged }
    var p = Packed(inactive: (code == 0 ? background : -background, background), selection: nil, data: UnsafeRawBufferPointer(start: nil, count: 0),
                   stored: count, packing: 0, masked: f.flags & 2 != 0 && code != 6)
    if code == 2 || code == 4 || code == 5 { p.inactive.0 = try f.number(r.take(f.wide), 0) }
    if code == 5 { p.inactive.1 = try f.number(r.take(f.wide), 0) }
    if (3...5).contains(code) { p.selection = try r.take(mask.count) }
    if p.masked { p.stored = mask.reduce(0) { $0 + $1.nonzeroBitCount } }
    if f.half, p.stored == 0 { return p }
    var size = p.stored * (f.half ? 2 : f.wide)
    if f.flags & 5 != 0 {
      let length = try r.number(Int64.self)
      if length > 0 {
        (size, p.packing) = (Int(length), f.flags & 4 != 0 ? 4 : 1)
      } else {
        guard length >= -Int64(r.left), -length >= size else { throw Fault.damaged }
        size = Int(-length)
      }
    }
    p.data = try r.take(size)
    return p
  }
  /// All values of a node, those that were left out too.
  private static func unpack(_ p: Packed, _ f: Format, _ mask: UnsafeRawBufferPointer, into values: inout [Float], _ room: inout Unpacker) throws {
    let bytes = try p.packing == 0 ? p.data : room.unpack(p.data, p.packing, to: p.stored * (f.half ? 2 : f.wide))
    var next = 0
    for i in values.indices {
      if !p.masked || mask[i >> 3] & 1 << (i & 7) != 0 {
        values[i] = f.number(bytes, next, half: f.half)
        next += 1
      } else {
        values[i] = p.selection.map { $0[i >> 3] & 1 << (i & 7) != 0 } == true ? p.inactive.1 : p.inactive.0
      }
    }
  }
  /// What a value counts as: a cloud has nothing below nothing, and no more than its numbers hold.
  private static func dense(_ v: Float) -> Float { v > 0 ? min(v, 65504) : 0 }

  /// The nodes of a tree, without the values of its leaves.
  private static func topology(_ r: inout Reader, _ f: Format) throws -> (Node, background: Float) {
    var tree = Node(), room = Unpacker()
    guard try r.number(Int32.self) == 1 else { throw Fault.unread("more than one buffer") }
    let background = try f.number(r.take(f.wide), 0), tiles = try r.number(UInt32.self), children = try r.number(UInt32.self)
    for _ in 0..<tiles {
      _ = try r.take(12)
      let value = try f.number(r.take(f.wide), 0)
      _ = try r.take(1)
      guard dense(value) == 0 else { throw Fault.large }
    }
    var upper = [Float](repeating: 0, count: 32768), lower = [Float](repeating: 0, count: 4096), seen = Set<SIMD3<Int32>>()
    /// One node of 2^bits entries a side, each `size` voxels wide. Calls `child` for those that are nodes themselves.
    func node(_ r: inout Reader, _ corner: SIMD3<Int32>, _ bits: Int, _ size: Int32, _ values: inout [Float], child: (inout Reader, SIMD3<Int32>) throws -> Void) throws {
      let length = 1 << (3 * bits - 3), nodes = try r.take(length), active = try r.take(length)
      try unpack(packed(&r, f, background, active), f, active, into: &values, &room)
      let low = (1 << bits) - 1
      func place(_ n: Int) -> SIMD3<Int32> { corner &+ size &* SIMD3(Int32(n >> (2 * bits)), Int32(n >> bits & low), Int32(n & low)) }
      for n in values.indices where nodes[n >> 3] & 1 << (n & 7) == 0 && values[n] > 0 {
        guard tree.tiles.count < 1 << 22 else { throw Fault.large }
        tree.tiles.append((place(n), size, dense(values[n])))
      }
      for (i, byte) in nodes.enumerated() where byte != 0 {
        for bit in 0..<8 where byte & 1 << bit != 0 { try child(&r, place(8 * i + bit)) }
      }
    }
    for _ in 0..<children {
      let corner = try SIMD3(r.number(Int32.self), r.number(Int32.self), r.number(Int32.self))
      // Far enough from the ends of the numbers that nothing done with a corner runs over.
      guard corner & 4095 == .zero, corner.max() < 1 << 30, corner.min() >= -1 << 30, seen.insert(corner).inserted else { throw Fault.damaged }
      try node(&r, corner, 5, 128, &upper) { r, corner in
        try node(&r, corner, 4, 8, &lower) { r, corner in
          _ = try r.take(64)
          tree.leaves.append(corner)
        }
      }
    }
    return (tree, background)
  }

  // MARK: The cloud

  private func read(_ entry: Entry, turned: Bool, most: Int, _ bytes: UnsafeRawBufferPointer) throws -> (cloud: CloudBricks, halvings: Int) {
    // A grid may have no tree of its own and take that of another.
    var source = entry
    if !entry.parent.isEmpty {
      guard let parent = entries.first(where: { $0.key == entry.parent && $0.parent.isEmpty && $0.kind == entry.kind }) else { throw Fault.damaged }
      source = parent
    }
    func head(_ e: Entry) throws -> (Reader, flags: UInt32, simd_double4x4) {
      var r = Reader(bytes: UnsafeRawBufferPointer(rebasing: bytes[..<e.values]), at: e.start)
      let flags = try r.number(UInt32.self)
      _ = try r.metadata()
      let map = try r.map()
      return (r, flags, map)
    }
    let map = try head(entry).2
    var (r, flags, _) = try head(source)
    guard flags & ~7 == 0 else { throw Fault.unread("compression \(flags)") }
    let format = Format(flags: flags, half: source.half, wide: source.kind.hasPrefix("Tree_double") ? 8 : 4)
    let (tree, background) = try Self.topology(&r, format)

    var values = Reader(bytes: UnsafeRawBufferPointer(rebasing: bytes[..<source.end]), at: source.values), leaves = [(mask: UnsafeRawBufferPointer, values: Packed)]()
    leaves.reserveCapacity(tree.leaves.count)
    for _ in tree.leaves {
      let mask = try values.take(64)
      leaves.append((mask, try Self.packed(&values, format, background, mask)))
    }

    // From metres of the file to metres with y up.
    let up = turned ? simd_double4x4([1, 0, 0, 0], [0, 0, -1, 0], [0, 1, 0, 0], [0, 0, 0, 1]) : matrix_identity_double4x4
    let m = up * map, s = map.columns.0.x
    let straight = s > 0 && (0..<3).allSatisfy { i in (0..<3).allSatisfy { j in abs(map[i][j] - (i == j ? s : 0)) <= 1e-9 * s } }
    let axes = (0..<3).map { simd_length(SIMD3(m[$0].x, m[$0].y, m[$0].z)) }, thin = axes.min()!, size = abs(m.determinant)
    guard thin > 1e-6, axes.max()! < 1e6, size > 1e-4 * axes[0] * axes[1] * axes[2], (0..<3).allSatisfy({ abs(m[3][$0]) < 1e7 }) else { throw Fault.damaged }

    // A cloud that is only moved and made larger evenly keeps its numbers, so it is made upright here. Any other is made as the file has it, and then put in its place.
    let swapped = straight && turned
    func corner(_ c: SIMD3<Int32>, _ size: Int32) -> SIMD3<Int> { swapped ? SIMD3(Int(c.x), Int(c.z), -Int(c.y) - Int(size)) : SIMD3(truncatingIfNeeded: c) }
    let things = tree.leaves.map { (corner($0, 8), 8, Float(0)) } + tree.tiles.map { (corner($0.corner, $0.size), Int($0.size), $0.value) }

    for halvings in 0...3 {
      let f = 1 << halvings
      // What reaches into the brick of each block.
      var touching = [SIMD3<Int>: [Int32]](), fits = true
      for (i, thing) in things.enumerated() where fits {
        let cell = thing.0 &>> halvings, first = (cell &- 1) &>> 5, last = (cell &+ thing.1 >> halvings) &>> 5
        for z in first.z...last.z { for y in first.y...last.y { for x in first.x...last.x { touching[SIMD3(x, y, z), default: []].append(Int32(i)) } } }
        fits = touching.count <= most
      }
      guard fits else { continue }
      var lowest = touching.keys.first ?? .zero, high = lowest
      for block in touching.keys { (lowest, high) = (pointwiseMin(lowest, block), pointwiseMax(high, block)) }
      let low = lowest
      let blocks = high &- low &+ 1
      guard blocks.max() <= 512, blocks.x * blocks.y * blocks.z <= 1 << 20 else { continue }
      if !straight {
        // So far from where it begins, against the size of a cell, that the numbers of the renderer no longer tell its cells apart.
        guard (0..<3).allSatisfy({ abs(m[3][$0]) < 1e6 * thin }), (simd_abs(SIMD3<Double>(low &* (32 &* f))).max()) < 1e6 else { throw Fault.large }
        // Where it would lie in the world, to see before the work is done that it does not get too large there.
        var box = SIMD3<Double>.zero
        for i in 0..<3 {
          let axis = SIMD3(m[i].x, m[i].y, m[i].z), length = Double(32 * f * blocks[i])
          box += simd_abs(axis) * length
        }
        let count = (box / (thin * Double(32 * f))).rounded(.up)
        guard count.x * count.y * count.z <= Double(1 << 20), Double(touching.count) * size / (thin * thin * thin) <= Double(most) else { continue }
      }

      let cells = try Self.cells(leaves, format, halvings: halvings, turned: swapped)
      let start = 32 &* f &* low, offset = SIMD3<Double>(-0.5, -0.5, swapped ? 0.5 : -0.5), at = SIMD3<Double>(start) + offset
      let origin: SIMD3<Float>, side: Float
      if straight {
        let move = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        (origin, side) = (SIMD3<Float>(s * at + move), Float(s * Double(f)))
      } else {
        (origin, side) = (SIMD3<Float>(at), Float(f))
      }
      let holds = touching, leafCount = tree.leaves.count, each = 8 >> halvings
      var cloud = try CloudBricks(origin: origin, cell: side, blocks: blocks, holds: { holds[low &+ $0] != nil }) { block, brick in
        let from = 32 &* (low &+ block) &- 1
        for i in holds[low &+ block] ?? [] {
          let thing = things[Int(i)], corner = thing.0 &>> halvings
          let a = pointwiseMax(corner &- from, .zero), b = pointwiseMin(corner &+ thing.1 >> halvings &- from, SIMD3(repeating: CloudBricks.side))
          guard a.x < b.x, a.y < b.y, a.z < b.z else { continue }
          for z in a.z..<b.z {
            for y in a.y..<b.y {
              let row = CloudBricks.side * (y + CloudBricks.side * z)
              if Int(i) < leafCount {
                let p = from &+ SIMD3(0, y, z) &- corner, first = Int(i) * each * each * each + each * (p.y + each * p.z) + p.x
                for x in a.x..<b.x { brick[row + x] = cells[first + x] }
              } else {
                for x in a.x..<b.x { brick[row + x] = Float16(thing.2) }
              }
            }
          }
        }
      }
      if !straight {
        let columns = (0..<4).map { SIMD4<Float>(m[$0]) }, matrix = simd_float4x4(columns[0], columns[1], columns[2], columns[3])
        if cloud.isEmpty {
          cloud = try CloudBricks(origin: SIMD3(columns[3].x, columns[3].y, columns[3].z), cell: Float(thin), blocks: .one) { _, _ in }
        } else {
          do { cloud = try cloud.placed(matrix) } catch { throw Fault.large }
        }
        guard cloud.count <= most else { continue }
      }
      return (cloud, halvings)
    }
    throw Fault.large
  }

  /// The values of all leaves, leaf by leaf, each cell the average of its voxels. x goes fastest.
  private static func cells(_ leaves: [(mask: UnsafeRawBufferPointer, values: Packed)], _ format: Format, halvings: Int, turned: Bool) throws -> [Float16] {
    let each = 8 >> halvings, size = each * each * each, share = 1 / Float(1 << (3 * halvings))
    // Where each voxel of a leaf goes. In the file z goes fastest.
    let to = (0..<512).map { n in
      let v = SIMD3(n >> 6, n >> 3 & 7, n & 7), c = (turned ? SIMD3(v.x, v.z, 7 - v.y) : v) &>> halvings
      return c.x + each * (c.y + each * c.z)
    }
    var cells = [Float16](repeating: 0, count: size * leaves.count)
    let chunk = 64, chunks = (leaves.count + chunk - 1) / chunk
    var failed = [Bool](repeating: false, count: chunks)
    cells.withUnsafeMutableBufferPointer { cells in
      failed.withUnsafeMutableBufferPointer { failed in
        nonisolated(unsafe) let cells = cells, failed = failed, leaves = leaves
        DispatchQueue.concurrentPerform(iterations: chunks) { c in
          var values = [Float](repeating: 0, count: 512), sums = [Float](repeating: 0, count: size), room = Unpacker()
          for leaf in chunk * c..<min(chunk * (c + 1), leaves.count) {
            do { try unpack(leaves[leaf].values, format, leaves[leaf].mask, into: &values, &room) } catch { failed[c] = true; return }
            for i in sums.indices { sums[i] = 0 }
            for n in 0..<512 { sums[to[n]] += dense(values[n]) }
            for i in 0..<size { cells[size * leaf + i] = Float16(sums[i] * share) }
          }
        }
      }
    }
    guard !failed.contains(true) else { throw Fault.damaged }
    return cells
  }

  // MARK: Bytes

  /// Reads little-endian numbers and words, never past the end.
  private struct Reader {
    let bytes: UnsafeRawBufferPointer
    var at = 0
    var left: Int { bytes.count - at }
    mutating func take(_ count: Int) throws -> UnsafeRawBufferPointer {
      guard at >= 0, count >= 0, count <= left else { throw Fault.damaged }
      defer { at += count }
      return UnsafeRawBufferPointer(rebasing: bytes[at..<at + count])
    }
    mutating func number<T: FixedWidthInteger>(_: T.Type) throws -> T { T(littleEndian: try take(MemoryLayout<T>.size).loadUnaligned(as: T.self)) }
    mutating func double() throws -> Double { Double(bitPattern: try number(UInt64.self)) }
    mutating func string() throws -> String { String(decoding: try take(Int(number(UInt32.self))), as: UTF8.self) }
    /// A place in the file.
    mutating func offset() throws -> Int {
      let at = try number(Int64.self)
      guard at >= 0 else { throw Fault.damaged }
      return Int(at)
    }
    mutating func metadata() throws -> [String: (text: String?, whole: Int?)] {
      var all = [String: (text: String?, whole: Int?)]()
      for _ in 0..<(try number(UInt32.self)) {
        let name = try string(), type = try string(), value = try take(Int(number(UInt32.self)))
        if type == "string" { all[name] = (String(decoding: value, as: UTF8.self), nil) }
        else if type == "int64", value.count == 8 { all[name] = (nil, Int(Int64(littleEndian: value.loadUnaligned(as: Int64.self)))) }
        else { all[name] = (nil, nil) }
      }
      return all
    }
    /// The matrix from a place in the grid to metres.
    mutating func map() throws -> simd_double4x4 {
      func three() throws -> SIMD3<Double> { try SIMD3(double(), double(), double()) }
      var m = matrix_identity_double4x4
      let type = try string()
      switch type {
      case "UniformScaleMap", "ScaleMap", "UniformScaleTranslateMap", "ScaleTranslateMap":
        let move = type.hasSuffix("TranslateMap") ? try three() : .zero, scale = try three()
        // What follows is worked out of the scale.
        _ = try take(4 * 24)
        m = simd_double4x4(diagonal: [scale.x, scale.y, scale.z, 1])
        m.columns.3 = SIMD4(move, 1)
      case "TranslationMap":
        m.columns.3 = SIMD4(try three(), 1)
      case "AffineMap", "UnitaryMap":
        // Its rows are our columns.
        for i in 0..<4 {
          let row = try three()
          m[i] = SIMD4(row, i == 3 ? 1 : 0)
          _ = try double()
        }
      default:
        throw Fault.unread(type)
      }
      guard (0..<4).allSatisfy({ i in (0..<4).allSatisfy { m[i][$0].isFinite } }) else { throw Fault.damaged }
      return m
    }
  }

  // MARK: Unpacking

  /// Undoes zlib and blosc, into room that it uses again and again.
  private struct Unpacker {
    private var out = [UInt8](), shuffled = [UInt8]()

    /// `count` bytes or more of what `data` holds.
    mutating func unpack(_ data: UnsafeRawBufferPointer, _ packing: UInt32, to count: Int) throws -> UnsafeRawBufferPointer {
      if packing == 1 {
        // Zlib without its 2 first and 4 last bytes is what Apple's library takes.
        guard data.count > 6, count > 0 else { throw Fault.damaged }
        grow(&out, count)
        let made = out.withUnsafeMutableBytes { out in
          compression_decode_buffer(out.baseAddress!.assumingMemoryBound(to: UInt8.self), count,
                                    data.baseAddress!.assumingMemoryBound(to: UInt8.self) + 2, data.count - 6, nil, COMPRESSION_ZLIB)
        }
        guard made == count else { throw Fault.damaged }
        return out.withUnsafeBytes { UnsafeRawBufferPointer(rebasing: $0[..<count]) }
      }
      return try blosc(data, count)
    }
    private func grow(_ buffer: inout [UInt8], _ count: Int) {
      if buffer.count < count { buffer = [UInt8](repeating: 0, count: count) }
    }
    private mutating func blosc(_ data: UnsafeRawBufferPointer, _ needed: Int) throws -> UnsafeRawBufferPointer {
      var r = Reader(bytes: data)
      let header = try r.take(4), flags = header[2], width = Int(header[3])
      let count = Int(try r.number(Int32.self)), block = Int(try r.number(Int32.self))
      _ = try r.take(4)
      // Small inputs are padded, but never by much.
      guard count >= needed, count <= needed + 4096, width > 0 else { throw Fault.damaged }
      if flags & 2 != 0 { return try r.take(count) }
      guard flags & 4 == 0 else { throw Fault.unread("bit shuffle") }
      guard flags >> 5 == 1 else { throw Fault.unread("blosc codec \(flags >> 5)") }
      guard block > 0 else { throw Fault.damaged }
      grow(&out, count)
      grow(&shuffled, min(block, count))
      for b in 0..<(count + block - 1) / block {
        r.at = 16 + 4 * b
        r.at = Int(try r.number(Int32.self))
        // A block is cut in as many pieces as a value has bytes, unless the file says otherwise, the block is the short one at the end, or the pieces would be tiny.
        let size = min(block, count - b * block), splits = flags & 0x10 == 0 && size == block && width <= 16 && block / width >= 128 ? width : 1, part = size / splits
        guard part * splits == size else { throw Fault.damaged }
        let shuffle = flags & 1 != 0 && width > 1
        try out.withUnsafeMutableBytes { out in
          try shuffled.withUnsafeMutableBytes { shuffled in
            let target = UnsafeMutableRawBufferPointer(rebasing: out[b * block..<b * block + size])
            let into = shuffle ? UnsafeMutableRawBufferPointer(rebasing: shuffled[..<size]) : target
            for s in 0..<splits {
              let packed = try r.take(Int(r.number(Int32.self))), piece = UnsafeMutableRawBufferPointer(rebasing: into[s * part..<(s + 1) * part])
              if packed.count == part { piece.copyMemory(from: packed) } else { try Self.lz4(packed, into: piece) }
            }
            guard shuffle else { return }
            let elements = size / width
            for j in 0..<width {
              for i in 0..<elements { target[i * width + j] = into[j * elements + i] }
            }
            for i in elements * width..<size { target[i] = into[i] }
          }
        }
      }
      return out.withUnsafeBytes { UnsafeRawBufferPointer(rebasing: $0[..<count]) }
    }
    /// A raw block of LZ4, which has to fill `out` exactly.
    private static func lz4(_ data: UnsafeRawBufferPointer, into out: UnsafeMutableRawBufferPointer) throws {
      var i = 0, o = 0
      func byte() throws -> Int {
        guard i < data.count else { throw Fault.damaged }
        defer { i += 1 }
        return Int(data[i])
      }
      func length(_ first: Int) throws -> Int {
        var length = first, more = first == 15
        while more {
          let next = try byte()
          (length, more) = (length + next, next == 255)
        }
        return length
      }
      while i < data.count {
        let token = try byte(), plain = try length(token >> 4)
        guard plain <= data.count - i, plain <= out.count - o else { throw Fault.damaged }
        for k in 0..<plain { out[o + k] = data[i + k] }
        (i, o) = (i + plain, o + plain)
        if i == data.count { break }
        let back = try byte() | byte() << 8, again = try length(token & 15) + 4
        guard back > 0, back <= o, again <= out.count - o else { throw Fault.damaged }
        // Byte by byte: what is copied may be what was just written.
        for k in o..<o + again { out[k] = out[k - back] }
        o += again
      }
      guard o == out.count else { throw Fault.damaged }
    }
  }
}
