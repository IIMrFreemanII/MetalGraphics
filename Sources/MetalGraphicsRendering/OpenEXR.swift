import Compression
import Foundation

struct OpenEXRError: LocalizedError, Sendable {
  let message: String
  var errorDescription: String? { message }
}

private func damaged(_ what: String) -> OpenEXRError {
  OpenEXRError(message: "The OpenEXR file is damaged: \(what).")
}

private func unsupported(_ what: String) -> OpenEXRError {
  OpenEXRError(message: "OpenEXR \(what) not supported.")
}

/// What of an OpenEXR file ImageIO cannot read: one part, scan lines, compression none, RLE, ZIPS, ZIP, DWAA or DWAB.
struct OpenEXR: Sendable {
  /// The size of the data window.
  let width, height: Int
  /// Names, as in the file.
  let channels: [String]

  private let data: Data
  private let layout: [Channel]
  private let packing: Packing
  private let minY: Int
  private let tableStart: Int

  // Bounds what one chunk may unpack to, so that a header cannot ask for any amount of memory.
  private static let maxChunkBytes = 1 << 28

  /// Reads the header only.
  init(_ data: Data) throws {
    let header = try data.withUnsafeBytes { try Header($0) }
    self.data = data
    width = header.width
    height = header.height
    layout = header.channels
    channels = header.channels.map(\.name)
    packing = header.packing
    minY = header.minY
    tableStart = header.tableStart
    let rowBytes = layout.reduce(0) { $0 + $1.type.size * width }
    guard rowBytes * min(packing.linesPerChunk, height) <= Self.maxChunkBytes else {
      throw unsupported("chunks over 256 MB are")
    }
  }

  /// The channel that holds a height or a grey picture: "Y", else "R", else the first that is not "A".
  var grey: String? {
    if channels.contains("Y") { return "Y" }
    if channels.contains("R") { return "R" }
    return channels.first { $0 != "A" }
  }

  /// One channel's values, row by row from the top. Half, float and uint channels all come as Float.
  func channel(_ name: String) throws -> [Float] {
    guard let wanted = channels.firstIndex(of: name) else {
      throw OpenEXRError(message: "The OpenEXR file has no channel \"\(name)\".")
    }
    return try data.withUnsafeBytes { bytes in
      // Every chunk is found before the picture is allocated, so a cut-off file costs nothing.
      let chunks = try findChunks(bytes)
      var values = [Float](repeating: 0, count: width * height)
      let failure = Failure()
      try values.withUnsafeMutableBufferPointer { out in
        let shared = Shared(file: bytes, out: out)
        let lines = packing.linesPerChunk
        DispatchQueue.concurrentPerform(iterations: chunks.count) { index in
          let first = index * lines
          let rows = min(lines, height - first)
          let chunk = UnsafeRawBufferPointer(rebasing: shared.file[chunks[index]])
          let part = UnsafeMutableBufferPointer(rebasing: shared.out[first * width..<(first + rows) * width])
          do {
            try decode(chunk, rows: rows, wanted: wanted, into: part)
          } catch {
            failure.set(error)
          }
        }
        if let error = failure.error { throw error }
      }
      return values
    }
  }

  /// Where each chunk's packed bytes lie, in order from the top.
  private func findChunks(_ bytes: UnsafeRawBufferPointer) throws -> [Range<Int>] {
    let lines = packing.linesPerChunk
    let count = (height + lines - 1) / lines
    var table = Reader(bytes, at: tableStart)
    return try (0..<count).map { index in
      let offset = try table.u64()
      guard offset >= UInt64(tableStart), offset <= UInt64(bytes.count) else { throw damaged("a chunk lies outside it") }
      var chunk = Reader(bytes, at: Int(offset))
      guard try chunk.i32() == minY + index * lines else { throw damaged("a chunk is out of place") }
      let size = try chunk.i32()
      let start = chunk.position
      try chunk.skip(size)
      return start..<start + size
    }
  }

  private func decode(_ chunk: UnsafeRawBufferPointer, rows: Int, wanted: Int, into out: UnsafeMutableBufferPointer<Float>) throws {
    let rowBytes = layout.reduce(0) { $0 + $1.type.size * width }
    let size = rowBytes * rows
    // A chunk that packing would not have made smaller is stored as it is.
    if chunk.count == size {
      extract(chunk, rowBytes: rowBytes, wanted: wanted, into: out)
      return
    }
    guard chunk.count < size else { throw damaged("a chunk is too long") }
    switch packing {
    case .none:
      throw damaged("a chunk is too short")
    case .rle:
      let plain = unpredict(try unrle(chunk, count: size))
      plain.withUnsafeBytes { extract($0, rowBytes: rowBytes, wanted: wanted, into: out) }
    case .zips, .zip:
      let plain = unpredict(try inflate(chunk, count: size))
      plain.withUnsafeBytes { extract($0, rowBytes: rowBytes, wanted: wanted, into: out) }
    case .dwaa, .dwab:
      try DWA(chunk, channels: layout, width: width, rows: rows).decode(wanted, into: out)
    }
  }

  /// Takes one channel out of unpacked scan lines, where each line holds the channels one after another.
  private func extract(_ lines: UnsafeRawBufferPointer, rowBytes: Int, wanted: Int, into out: UnsafeMutableBufferPointer<Float>) {
    let before = layout[..<wanted].reduce(0) { $0 + $1.type.size * width }
    let type = layout[wanted].type
    Half.floats.withUnsafeBufferPointer { floats in
      for i in out.indices {
        let at = (i / width) * rowBytes + before + (i % width) * type.size
        switch type {
        case .half: out[i] = floats[Int(UInt16(littleEndian: lines.loadUnaligned(fromByteOffset: at, as: UInt16.self)))]
        case .float: out[i] = Float(bitPattern: UInt32(littleEndian: lines.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        case .uint: out[i] = Float(UInt32(littleEndian: lines.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        }
      }
    }
  }
}

// MARK: - Header

private enum PixelType: Int, Sendable {
  case uint, half, float
  var size: Int { self == .half ? 2 : 4 }
}

private struct Channel: Sendable {
  let name: String
  let type: PixelType
  let pLinear: Bool
}

private enum Packing: Sendable {
  case none, rle, zips, zip, dwaa, dwab

  var linesPerChunk: Int {
    switch self {
    case .none, .rle, .zips: 1
    case .zip: 16
    case .dwaa: 32
    case .dwab: 256
    }
  }

  init(code: UInt8) throws {
    switch code {
    case 0: self = .none
    case 1: self = .rle
    case 2: self = .zips
    case 3: self = .zip
    case 4: throw unsupported("PIZ compression is")
    case 5: throw unsupported("PXR24 compression is")
    case 6, 7: throw unsupported("B44 compression is")
    case 8: self = .dwaa
    case 9: self = .dwab
    default: throw unsupported("compression \(code) is")
    }
  }
}

private struct Header {
  var width = 0, height = 0, minY = 0, tableStart = 0
  var channels: [Channel] = []
  var packing = Packing.none

  init(_ bytes: UnsafeRawBufferPointer) throws {
    var reader = Reader(bytes)
    guard try reader.i32() == 20000630 else { throw OpenEXRError(message: "This is not an OpenEXR file.") }
    let version = try reader.i32()
    guard version & 0xff == 2 else { throw unsupported("file version \(version & 0xff) is") }
    if version & 0x800 != 0 { throw unsupported("deep data is") }
    if version & 0x1000 != 0 { throw unsupported("files with several parts are") }
    if version & 0x200 != 0 { throw unsupported("tiles are") }
    guard version & ~0x4ff == 0 else { throw unsupported("files with these flags are") }

    var list: [Channel]?
    var code: Packing?
    var window: (x: Int, y: Int, width: Int, height: Int)?
    while true {
      let name = try reader.string()
      if name.isEmpty { break }
      _ = try reader.string()  // The type follows from the name for the three read here.
      let size = try reader.i32()
      let start = reader.position
      try reader.skip(size)
      var value = Reader(UnsafeRawBufferPointer(rebasing: bytes[start..<start + size]))
      switch name {
      case "channels": list = try Self.channelList(&value)
      case "compression": code = try Packing(code: value.u8())
      case "dataWindow":
        let x = try value.i32(), y = try value.i32(), right = try value.i32(), bottom = try value.i32()
        window = (x, y, right - x + 1, bottom - y + 1)
      default: break
      }
    }
    guard let list, !list.isEmpty, let code, let window else { throw damaged("its header lacks channels, compression or size") }
    guard window.width > 0, window.height > 0 else { throw damaged("its picture is empty") }
    guard window.width <= 16384, window.height <= 16384 else { throw unsupported("pictures over 16384 pixels a side are") }
    channels = list
    packing = code
    width = window.width
    height = window.height
    minY = window.y
    tableStart = reader.position
  }

  private static func channelList(_ reader: inout Reader) throws -> [Channel] {
    var list: [Channel] = []
    var names = Set<String>()
    while true {
      let name = try reader.string()
      if name.isEmpty { return list }
      guard let type = PixelType(rawValue: try reader.i32()) else { throw damaged("a channel has an unknown type") }
      let pLinear = try reader.u8() != 0
      try reader.skip(3)
      let x = try reader.i32(), y = try reader.i32()
      guard x == 1, y == 1 else { throw unsupported("subsampled channels are") }
      guard names.insert(name).inserted else { throw damaged("two channels share a name") }
      guard list.count < 1024 else { throw unsupported("files with over 1024 channels are") }
      list.append(Channel(name: name, type: type, pLinear: pLinear))
    }
  }
}

/// Reads little-endian values and never past the end.
private struct Reader {
  let bytes: UnsafeRawBufferPointer
  private(set) var position: Int

  init(_ bytes: UnsafeRawBufferPointer, at position: Int = 0) {
    self.bytes = bytes
    self.position = position
  }

  var remaining: Int { max(0, bytes.count - position) }

  mutating func skip(_ count: Int) throws {
    guard count >= 0, count <= remaining else { throw damaged("it ends too soon") }
    position += count
  }

  mutating func take(_ count: Int) throws -> UnsafeRawBufferPointer {
    let start = position
    try skip(count)
    return UnsafeRawBufferPointer(rebasing: bytes[start..<start + count])
  }

  private mutating func value<T: FixedWidthInteger>(_: T.Type) throws -> T {
    let part = try take(MemoryLayout<T>.size)
    return T(littleEndian: part.loadUnaligned(as: T.self))
  }

  mutating func u8() throws -> UInt8 { try value(UInt8.self) }
  mutating func u16() throws -> UInt16 { try value(UInt16.self) }
  mutating func i32() throws -> Int { Int(try value(Int32.self)) }
  mutating func u32() throws -> Int { Int(try value(UInt32.self)) }
  mutating func u64() throws -> UInt64 { try value(UInt64.self) }

  /// A NUL-terminated name. OpenEXR allows 255 bytes.
  mutating func string() throws -> String {
    var text: [UInt8] = []
    while true {
      let byte = try u8()
      if byte == 0 { return String(decoding: text, as: UTF8.self) }
      guard text.count < 255 else { throw damaged("a name is too long") }
      text.append(byte)
    }
  }
}

/// The pointers the chunk threads share. Each thread writes its own rows only.
private struct Shared: @unchecked Sendable {
  let file: UnsafeRawBufferPointer
  let out: UnsafeMutableBufferPointer<Float>
}

private final class Failure: @unchecked Sendable {
  private let lock = NSLock()
  private var first: (any Error)?
  var error: (any Error)? { lock.withLock { first } }
  func set(_ error: any Error) { lock.withLock { first = first ?? error } }
}

// MARK: - Byte packing

/// Unpacks a zlib stream that must give exactly `count` bytes.
private func inflate(_ packed: UnsafeRawBufferPointer, count: Int) throws -> [UInt8] {
  if count == 0 { return [] }
  // Apple's decoder wants bare deflate, so the two-byte zlib header is checked and left out.
  guard packed.count > 2, packed[0] & 0x0f == 8, (Int(packed[0]) << 8 | Int(packed[1])) % 31 == 0, packed[1] & 0x20 == 0,
    let source = packed.bindMemory(to: UInt8.self).baseAddress
  else { throw damaged("a compressed block has a bad header") }
  // One byte of room more shows a stream that is longer than it should be.
  var plain = [UInt8](repeating: 0, count: count + 1)
  let written = plain.withUnsafeMutableBufferPointer { out -> Int in
    guard let target = out.baseAddress else { return 0 }
    return compression_decode_buffer(target, out.count, source + 2, packed.count - 2, nil, COMPRESSION_ZLIB)
  }
  guard written == count else { throw damaged("a compressed block does not unpack") }
  plain.removeLast()
  return plain
}

/// OpenEXR's byte run lengths: a negative count copies that many bytes, another repeats one byte count + 1 times.
private func unrle(_ packed: UnsafeRawBufferPointer, count: Int) throws -> [UInt8] {
  var plain: [UInt8] = []
  plain.reserveCapacity(count)
  var reader = Reader(packed)
  while reader.remaining > 0 {
    let run = Int(Int8(bitPattern: try reader.u8()))
    let length = run < 0 ? -run : run + 1
    guard length <= count - plain.count else { throw damaged("a run is too long") }
    if run < 0 {
      plain.append(contentsOf: try reader.take(length))
    } else {
      plain.append(contentsOf: repeatElement(try reader.u8(), count: length))
    }
  }
  guard plain.count == count else { throw damaged("a run-length block is too short") }
  return plain
}

/// Undoes what ZIP and RLE do before packing: byte differences, and even and odd bytes kept apart.
private func unpredict(_ input: [UInt8]) -> [UInt8] {
  var differences = input
  let count = differences.count
  differences.withUnsafeMutableBufferPointer { bytes in
    for i in bytes.indices.dropFirst() { bytes[i] = bytes[i &- 1] &+ bytes[i] &- 128 }
  }
  return [UInt8](unsafeUninitializedCapacity: count) { out, written in
    differences.withUnsafeBufferPointer { bytes in
      let half = (count + 1) / 2
      for i in 0..<count { out[i] = bytes[(i & 1) * half + i / 2] }
    }
    written = count
  }
}

// MARK: - Half floats

private enum Half {
  /// Every half as a float. Done by hand, since Float16 is missing on Intel Macs.
  static let floats: [Float] = (0..<65536).map { bits in
    let sign: Float = bits & 0x8000 == 0 ? 1 : -1
    let exponent = (bits >> 10) & 0x1f, mantissa = bits & 0x3ff
    if exponent == 0 { return sign * Float(mantissa) * 0x1p-24 }
    if exponent == 31 { return mantissa == 0 ? sign * .infinity : .nan }
    return Float(bitPattern: UInt32(bits & 0x8000) << 16 | UInt32(exponent + 112) << 23 | UInt32(mantissa) << 13)
  }

  /// The nearest half, ties to even.
  @inline(__always) static func bits(_ value: Float) -> UInt16 {
    let x = value.bitPattern
    let sign = UInt16(truncatingIfNeeded: x >> 16) & 0x8000
    var a = x & 0x7fff_ffff
    if a >= 0x477f_f000 {
      return sign | (a > 0x7f80_0000 ? 0x7e00 : 0x7c00)
    }
    if a < 0x3880_0000 {
      return sign | UInt16((Float(bitPattern: a) * 0x1p24).rounded(.toNearestOrEven))
    }
    a &+= 0x0fff &+ ((a >> 13) & 1)
    return sign | UInt16(truncatingIfNeeded: (a &- 0x3800_0000) >> 13)
  }

  /// DWA codes values on a perceptual curve. This takes each half back to linear light.
  static let toLinear: [Float] = floats.map { value in
    guard value.isFinite else { return 0 }
    let size = abs(value)
    let base = powf(2.7182818, 2.2)
    let linear = size <= 1 ? powf(size, 2.2) : powf(base, size - 1)
    return floats[Int(bits(value < 0 ? -linear : linear))]
  }
}

// MARK: - DWAA and DWAB

private enum Scheme: Int {
  case unknown, dct, rle
}

private struct Rule {
  let suffix: String
  let scheme: Scheme
  let type: PixelType
  /// 0, 1 or 2 for the red, green or blue of a colour triple, else -1.
  let csc: Int
  let ignoresCase: Bool

  /// What files before version 2 go by, as they carry no rules.
  static let legacy: [Rule] = {
    let colours = [("r", 0), ("red", 0), ("g", 1), ("grn", 1), ("green", 1), ("b", 2), ("blu", 2), ("blue", 2), ("y", -1), ("by", -1), ("ry", -1)]
    var rules = colours.flatMap { suffix, csc in
      [PixelType.half, .float].map { Rule(suffix: suffix, scheme: .dct, type: $0, csc: csc, ignoresCase: true) }
    }
    rules += [PixelType.uint, .half, .float].map { Rule(suffix: "a", scheme: .rle, type: $0, csc: -1, ignoresCase: true) }
    return rules
  }()
}

/// One chunk: up to four packed blocks, and the rules that say which channel lies in which.
private struct DWA {
  private let channels: [Channel]
  private let width, rows: Int
  private var unknownSize = 0, rleSize = 0, rleRawSize = 0, acCount = 0, dcCount = 0
  private var acDeflated = false
  private var unknown, ac, dc, rle: UnsafeRawBufferPointer
  private var schemes: [Scheme] = []
  /// Lossy channels in the order their coefficients are stored: colour triples first, then the rest one by one.
  private var groups: [[Int]] = []

  private var blocksX: Int { (width + 7) / 8 }
  private var blocksY: Int { (rows + 7) / 8 }

  init(_ chunk: UnsafeRawBufferPointer, channels: [Channel], width: Int, rows: Int) throws {
    self.channels = channels
    self.width = width
    self.rows = rows
    var reader = Reader(chunk)
    let fields = try (0..<11).map { _ in try reader.u64() }
    guard fields[0] <= 2 else { throw unsupported("DWA version \(fields[0]) is") }

    // No size may pass what the picture itself could need.
    func bounded(_ field: Int, _ limit: Int) throws -> Int {
      guard fields[field] <= UInt64(limit) else { throw damaged("a DWA size is too large") }
      return Int(fields[field])
    }
    let pixelBytes = channels.reduce(0) { $0 + $1.type.size } * width * rows
    let blocks = (width + 7) / 8 * ((rows + 7) / 8) * channels.count
    unknownSize = try bounded(1, pixelBytes)
    rleSize = try bounded(6, 2 * pixelBytes + 1024)
    rleRawSize = try bounded(7, pixelBytes)
    acCount = try bounded(8, blocks * 64)
    dcCount = try bounded(9, blocks)
    let acKind = try bounded(10, 1)
    acDeflated = acKind == 1

    var rules = Rule.legacy
    if fields[0] >= 2 {
      let size = Int(try reader.u16())
      guard size >= 2 else { throw damaged("the DWA rules are too short") }
      var list = Reader(try reader.take(size - 2))
      rules = []
      while list.remaining > 0 {
        let suffix = try list.string()
        let value = try list.u8()
        let type = try list.u8()
        guard let scheme = Scheme(rawValue: Int(value >> 2 & 3)), let pixel = PixelType(rawValue: Int(type)), value >> 4 <= 3,
          rules.count < 256
        else { throw damaged("a DWA rule is wrong") }
        rules.append(Rule(suffix: suffix, scheme: scheme, type: pixel, csc: Int(value >> 4) - 1, ignoresCase: value & 1 != 0))
      }
    }

    let packed = try (2...5).map { field in try reader.take(try bounded(field, chunk.count)) }
    unknown = packed[0]
    ac = packed[1]
    dc = packed[2]
    rle = packed[3]
    classify(rules)
  }

  /// A rule matches the last dot-separated part of a name, and the pixel type.
  private mutating func classify(_ rules: [Rule]) {
    var triples: [[UInt8]: [Int]] = [:]
    schemes = channels.enumerated().map { index, channel in
      let dot = channel.name.lastIndex(of: ".")
      let suffix = dot.map { String(channel.name[channel.name.index(after: $0)...]) } ?? channel.name
      let prefix = dot.map { Array(channel.name[..<$0].utf8) } ?? []
      var scheme = Scheme.unknown
      for rule in rules where rule.type == channel.type {
        guard rule.ignoresCase ? rule.suffix.lowercased() == suffix.lowercased() : rule.suffix == suffix else { continue }
        scheme = rule.scheme
        if rule.csc >= 0 { triples[prefix, default: [-1, -1, -1]][rule.csc] = index }
      }
      return scheme
    }
    var grouped = Set<Int>()
    for prefix in triples.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
      guard let triple = triples[prefix], Set(triple).count == 3, triple.allSatisfy({ $0 >= 0 && schemes[$0] == .dct })
      else { continue }
      groups.append(triple)
      grouped.formUnion(triple)
    }
    for index in channels.indices where schemes[index] == .dct && !grouped.contains(index) { groups.append([index]) }
  }

  func decode(_ wanted: Int, into out: UnsafeMutableBufferPointer<Float>) throws {
    switch schemes[wanted] {
    case .unknown: try decodeUnknown(wanted, into: out)
    case .rle: try decodeRLE(wanted, into: out)
    case .dct: try decodeDCT(wanted, into: out)
    }
  }

  /// Where a channel starts in a block that holds channels of one scheme one after another.
  private func start(of wanted: Int) -> Int {
    (0..<wanted).filter { schemes[$0] == schemes[wanted] }.reduce(0) { $0 + channels[$1].type.size * width * rows }
  }

  private func decodeUnknown(_ wanted: Int, into out: UnsafeMutableBufferPointer<Float>) throws {
    let type = channels[wanted].type
    let first = start(of: wanted)
    guard first + out.count * type.size <= unknownSize else { throw damaged("a DWA block is too short") }
    let plain = try inflate(unknown, count: unknownSize)
    plain.withUnsafeBytes { bytes in
      for i in out.indices {
        let at = first + i * type.size
        switch type {
        case .half: out[i] = Half.floats[Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self)))]
        case .float: out[i] = Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        case .uint: out[i] = Float(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        }
      }
    }
  }

  private func decodeRLE(_ wanted: Int, into out: UnsafeMutableBufferPointer<Float>) throws {
    let type = channels[wanted].type
    let first = start(of: wanted)
    guard first + out.count * type.size <= rleRawSize else { throw damaged("a DWA block is too short") }
    let runs = try inflate(rle, count: rleSize)
    let plain = try runs.withUnsafeBytes { try unrle($0, count: rleRawSize) }
    for i in out.indices {
      // The bytes of a value are kept in planes, lowest first.
      var bits: UInt32 = 0
      for byte in 0..<type.size { bits |= UInt32(plain[first + byte * out.count + i]) << (8 * byte) }
      switch type {
      case .half: out[i] = Half.floats[Int(bits)]
      case .float: out[i] = Float(bitPattern: bits)
      case .uint: out[i] = Float(bits)
      }
    }
  }

  private func decodeDCT(_ wanted: Int, into out: UnsafeMutableBufferPointer<Float>) throws {
    guard channels[wanted].type != .uint else { throw damaged("whole numbers cannot be DCT coded") }
    let blocks = blocksX * blocksY
    let needed = groups.reduce(0) { $0 + $1.count } * blocks
    guard dcCount >= needed else { throw damaged("the DC block is too short") }

    let dcBytes = unpredict(try inflate(dc, count: dcCount * 2))
    let dcValues = dcBytes.withUnsafeBytes { bytes in
      (0..<dcCount).map { UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) }
    }
    let acValues: [UInt16]
    if acCount == 0 {
      acValues = []
    } else if acDeflated {
      let bytes = try inflate(ac, count: acCount * 2)
      acValues = (0..<acCount).map { UInt16(bytes[2 * $0]) | UInt16(bytes[2 * $0 + 1]) << 8 }
    } else {
      acValues = try Huffman.decode(ac, count: acCount)
    }

    var acNext = 0
    var dcStart = 0
    for group in groups {
      if let component = group.firstIndex(of: wanted) {
        // A colour triple is always on the curve, whatever its channels are marked.
        let linear = group.count == 3 || !channels[wanted].pLinear
        try decodeBlocks(dcValues, dcStart, acValues, &acNext, components: group.count, wanted: component,
          table: linear ? Half.toLinear : Half.floats, into: out)
        return
      }
      // Earlier channels are only walked over, to find where the wanted one starts.
      for _ in 0..<blocks * group.count { try walk(acValues, &acNext) { _, _ in } }
      dcStart += blocks * group.count
    }
    throw damaged("a channel is missing from the DWA rules")
  }

  /// Goes through one block's run-length coded AC coefficients.
  @inline(__always) private func walk(_ ac: [UInt16], _ next: inout Int, _ body: (Int, UInt16) -> Void) throws {
    var i = 1
    while i < 64 {
      guard next < ac.count else { throw damaged("the AC block is too short") }
      let value = ac[next]
      next += 1
      if value == 0xff00 { return }
      if value >> 8 == 0xff {
        i += Int(value & 0xff)
      } else {
        body(i, value)
        i += 1
      }
    }
  }

  private static let zigzag: [Int] = [
    0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55,
    62, 63,
  ]

  private func decodeBlocks(
    _ dc: [UInt16], _ dcStart: Int, _ ac: [UInt16], _ acNext: inout Int, components: Int, wanted: Int,
    table: [Float], into out: UnsafeMutableBufferPointer<Float>
  ) throws {
    let blocks = blocksX * blocksY
    var block = [Float](repeating: 0, count: 64 * components)
    var flat = [Bool](repeating: true, count: components)
    try block.withUnsafeMutableBufferPointer { block in
      try Half.floats.withUnsafeBufferPointer { floats in
        try table.withUnsafeBufferPointer { table in
          try Self.zigzag.withUnsafeBufferPointer { zigzag in
            guard let base = block.baseAddress else { return }
            for by in 0..<blocksY {
              for bx in 0..<blocksX {
                block.update(repeating: 0)
                for c in 0..<components {
                  let values = base + 64 * c
                  values[0] = floats[Int(dc[dcStart + c * blocks + by * blocksX + bx])]
                  var onlyDC = true
                  try walk(ac, &acNext) { i, value in
                    values[zigzag[i]] = floats[Int(value)]
                    onlyDC = false
                  }
                  flat[c] = onlyDC
                }
                for c in 0..<components { inverseDCT(base + 64 * c, onlyDC: flat[c]) }
                for y in 0..<min(8, rows - by * 8) {
                  for x in 0..<min(8, width - bx * 8) {
                    let i = y * 8 + x
                    var value = base[i]
                    if components == 3 {
                      // Rec. 709 luma and chroma back to red, green and blue.
                      let l = base[i], cb = base[64 + i], cr = base[128 + i]
                      switch wanted {
                      case 0: value = l + 1.5747 * cr
                      case 1: value = l - 0.1873 * cb - 0.4682 * cr
                      default: value = l + 1.8556 * cb
                      }
                    }
                    out[(by * 8 + y) * width + bx * 8 + x] = table[Int(Half.bits(value))]
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

/// The orthonormal inverse DCT of an 8×8 block in place, rows then columns, with OpenEXR's own constants.
private func inverseDCT(_ data: UnsafeMutablePointer<Float>, onlyDC: Bool) {
  if onlyDC {
    let value = data[0] * 3.535536e-01 * 3.535536e-01
    for i in 0..<64 { data[i] = value }
    return
  }
  let pi: Float = 3.14159
  let a = 0.5 * cosf(pi / 4), b = 0.5 * cosf(pi / 16), c = 0.5 * cosf(pi / 8), d = 0.5 * cosf(3 * pi / 16)
  let e = 0.5 * cosf(5 * pi / 16), f = 0.5 * cosf(3 * pi / 8), g = 0.5 * cosf(7 * pi / 16)

  @inline(__always) func line(_ p: UnsafeMutablePointer<Float>, _ step: Int) {
    let v0 = p[0], v1 = p[step], v2 = p[2 * step], v3 = p[3 * step]
    let v4 = p[4 * step], v5 = p[5 * step], v6 = p[6 * step], v7 = p[7 * step]
    let beta0 = b * v1 + d * v3 + e * v5 + g * v7
    let beta1 = d * v1 - g * v3 - b * v5 - e * v7
    let beta2 = e * v1 - b * v3 + g * v5 + d * v7
    let beta3 = g * v1 - e * v3 + d * v5 - b * v7
    let theta0 = a * (v0 + v4), theta3 = a * (v0 - v4)
    let theta1 = c * v2 + f * v6, theta2 = f * v2 - c * v6
    let gamma0 = theta0 + theta1, gamma1 = theta3 + theta2, gamma2 = theta3 - theta2, gamma3 = theta0 - theta1
    p[0] = gamma0 + beta0
    p[step] = gamma1 + beta1
    p[2 * step] = gamma2 + beta2
    p[3 * step] = gamma3 + beta3
    p[4 * step] = gamma3 - beta3
    p[5 * step] = gamma2 - beta2
    p[6 * step] = gamma1 - beta1
    p[7 * step] = gamma0 - beta0
  }
  for row in 0..<8 { line(data + 8 * row, 1) }
  for column in 0..<8 { line(data + column, 8) }
}

// MARK: - Huffman

/// The Huffman coding of 16-bit values that OpenEXR uses for PIZ and for DWA's AC coefficients.
private enum Huffman {
  private static let symbols = 65537
  private static let longest = 58
  private static let fastBits = 14

  static func decode(_ packed: UnsafeRawBufferPointer, count: Int) throws -> [UInt16] {
    var header = Reader(packed)
    let first = try header.u32(), last = try header.u32()
    try header.skip(4)  // The table's length, which its own run lengths already give.
    let bitCount = try header.u32()
    try header.skip(4)
    guard first < symbols, last < symbols, first <= last else { throw damaged("the Huffman table's range is wrong") }

    // Code lengths, six bits each, with runs of unused symbols shortened.
    var lengths = [UInt8](repeating: 0, count: symbols)
    var buffer = 0, held = 0
    func bits(_ n: Int) throws -> Int {
      while held < n {
        buffer = (buffer << 8 | Int(try header.u8())) & 0xff_ffff
        held += 8
      }
      held -= n
      return buffer >> held & (1 << n - 1)
    }
    var symbol = first
    while symbol <= last {
      let length = try bits(6)
      if length >= 59 {
        let run = length == 63 ? try bits(8) + 6 : length - 59 + 2
        guard run <= last + 1 - symbol else { throw damaged("the Huffman table is too long") }
        symbol += run
      } else {
        lengths[symbol] = UInt8(length)
        symbol += 1
      }
    }

    // Canonical codes: the longest codes are numbered first.
    var counts = [Int](repeating: 0, count: longest + 1)
    for s in first...last { counts[Int(lengths[s])] += 1 }
    counts[0] = 0
    var bases = [UInt64](repeating: 0, count: longest + 1)
    var code: UInt64 = 0
    for length in stride(from: longest, through: 1, by: -1) {
      bases[length] = code
      let end = code + UInt64(counts[length])
      guard end <= 1 << UInt64(length) else { throw damaged("the Huffman codes do not fit") }
      code = end >> 1
    }
    // Symbols sorted by code length, and a table that resolves short codes at once.
    var offsets = [Int](repeating: 0, count: longest + 1)
    for length in 2...longest { offsets[length] = offsets[length - 1] + counts[length - 1] }
    var sorted = [Int](repeating: 0, count: offsets[longest] + counts[longest])
    var fast = [UInt32](repeating: 0, count: 1 << fastBits)
    var filled = [Int](repeating: 0, count: longest + 1)
    for s in first...last where lengths[s] > 0 {
      let length = Int(lengths[s])
      sorted[offsets[length] + filled[length]] = s
      if length <= fastBits {
        let start = (Int(bases[length]) + filled[length]) << (fastBits - length)
        let entry = UInt32(s) << 6 | UInt32(length)
        for i in start..<start + (1 << (fastBits - length)) { fast[i] = entry }
      }
      filled[length] += 1
    }

    let available = header.remaining
    guard bitCount <= available * 8 else { throw damaged("the Huffman data is cut off") }
    // Padding lets eight bytes and one more be read from any bit of the data.
    var stream = [UInt8](repeating: 0, count: (bitCount + 7) / 8 + 9)
    let used = try header.take((bitCount + 7) / 8)
    stream.withUnsafeMutableBytes { $0.copyMemory(from: used) }

    var out = [UInt16](repeating: 0, count: count)
    try out.withUnsafeMutableBufferPointer { out in
      try stream.withUnsafeBytes { stream in
        var bit = 0, written = 0
        @inline(__always) func peek() -> UInt64 {
          let byte = bit >> 3, shift = bit & 7
          let word = UInt64(bigEndian: stream.loadUnaligned(fromByteOffset: byte, as: UInt64.self))
          return word << shift | UInt64(stream[byte + 8]) >> (8 - shift)
        }
        while bit < bitCount {
          let window = peek()
          let entry = fast[Int(window >> (64 - fastBits))]
          var found = Int(entry >> 6)
          var length = Int(entry & 63)
          if length == 0 {
            for longer in (fastBits + 1)...longest where counts[longer] > 0 {
              let value = window >> (64 - longer)
              if value >= bases[longer], value - bases[longer] < UInt64(counts[longer]) {
                found = sorted[offsets[longer] + Int(value - bases[longer])]
                length = longer
                break
              }
            }
          }
          guard length > 0, length <= bitCount - bit else { throw damaged("the Huffman data has an unknown code") }
          bit += length
          // The last symbol of the table says: repeat the previous value, as often as the next eight bits say.
          if found == last {
            guard 8 <= bitCount - bit, written > 0 else { throw damaged("a Huffman run is wrong") }
            let run = Int(peek() >> 56)
            bit += 8
            guard run <= count - written else { throw damaged("a Huffman run is too long") }
            let previous = out[written - 1]
            for _ in 0..<run {
              out[written] = previous
              written += 1
            }
          } else {
            guard written < count, found <= 0xffff else { throw damaged("the Huffman data is too long") }
            out[written] = UInt16(found)
            written += 1
          }
        }
        guard written == count else { throw damaged("the Huffman data is too short") }
      }
    }
    return out
  }
}
