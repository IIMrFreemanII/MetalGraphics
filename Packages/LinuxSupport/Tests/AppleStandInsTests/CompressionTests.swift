import AppleStandIns
import Foundation
import Testing
#if canImport(Darwin)
import Compression
#endif

private func decode(_ packed: [UInt8], room: Int, _ algorithm: AppleStandIns.compression_algorithm) -> (written: Int, bytes: [UInt8]) {
  var out = [UInt8](repeating: 0, count: room)
  let written = AppleStandIns.compression_decode_buffer(&out, room, packed, packed.count, nil, algorithm)
  return (written, Array(out.prefix(max(0, written))))
}
private func encode(_ plain: [UInt8], room: Int, _ algorithm: AppleStandIns.compression_algorithm) -> [UInt8] {
  var out = [UInt8](repeating: 0, count: room)
  let written = plain.withUnsafeBufferPointer { p in
    AppleStandIns.compression_encode_buffer(&out, room, p.baseAddress ?? UnsafePointer(bitPattern: 1)!, p.count, nil, algorithm)
  }
  return Array(out.prefix(written))
}

/// Fixed streams, so that Linux is held to something too.
@Suite struct FixedStreams {
  let hello = Array("hello hello hello hello\n".utf8)

  @Test func lzfseStored() {
    let packed = encode(hello, room: 100, AppleStandIns.COMPRESSION_LZFSE)
    #expect(packed == Array("bvx-".utf8) + [24, 0, 0, 0] + hello + Array("bvx$".utf8))
    #expect(decode(packed, room: 24, AppleStandIns.COMPRESSION_LZFSE).bytes == hello)
    #expect(decode(packed, room: 10, AppleStandIns.COMPRESSION_LZFSE).written == 10)
    #expect(decode(Array(packed.dropLast()), room: 100, AppleStandIns.COMPRESSION_LZFSE).written == 0)
    #expect(encode(hello, room: 35, AppleStandIns.COMPRESSION_LZFSE).isEmpty)
  }
  /// Small and large, of every kind, and with too little room.
  @Test(arguments: [AppleStandIns.COMPRESSION_LZFSE, AppleStandIns.COMPRESSION_LZ4]) func comesBack(_ algorithm: AppleStandIns.compression_algorithm) {
    var random = Random(5), wrong: [Int] = [], all = 0, packedAll = 0
    for i in 0..<400 {
      let plain = sample(i < 40 ? i : i % 50 == 0 ? 300_000 : random.below(9000), kind: i, &random), packed = encode(plain, room: plain.count + 12, algorithm)
      if packed.isEmpty || decode(packed, room: plain.count + 1, algorithm).bytes != plain { wrong.append(i) }
      let room = random.below(max(1, packed.count))
      if room > 0, !encode(plain, room: room, algorithm).isEmpty { wrong.append(-i) }
      (all, packedAll) = (all + plain.count, packedAll + packed.count)
    }
    #expect(wrong.isEmpty, "\(wrong.prefix(10))")
    #expect(packedAll < all / 2, "\(packedAll) of \(all)")
  }
  /// A megabyte of nothing takes no longer than anything else.
  @Test func nothing() {
    let plain = [UInt8](repeating: 0, count: 1 << 20), packed = encode(plain, room: plain.count, AppleStandIns.COMPRESSION_LZFSE)
    #expect(packed.count < 1000)
    #expect(decode(packed, room: plain.count, AppleStandIns.COMPRESSION_LZFSE).bytes == plain)
  }
  @Test func lzvn() {
    // 6 literals "hello "; 10 bytes from 6 back; 7 more from there; the literal "\n"; the end.
    let ops: [UInt8] = [0xe6] + Array("hello ".utf8) + [0x38, 0x06, 0xf7, 0xe1, 0x0a, 0x06, 0, 0, 0, 0, 0, 0, 0]
    let packed = Array("bvxn".utf8) + [24, 0, 0, 0, UInt8(ops.count), 0, 0, 0] + ops + Array("bvx$".utf8)
    #expect(decode(packed, room: 100, AppleStandIns.COMPRESSION_LZFSE).bytes == hello)
  }
  @Test func zlib() {
    let packed = encode(hello, room: 100, AppleStandIns.COMPRESSION_ZLIB)
    #expect(!packed.isEmpty && packed.count < hello.count)
    #expect(decode(packed, room: 100, AppleStandIns.COMPRESSION_ZLIB).bytes == hello)
    #expect(decode(packed, room: 7, AppleStandIns.COMPRESSION_ZLIB).written == 7)
    #expect(decode([0x03, 0x00], room: 7, AppleStandIns.COMPRESSION_ZLIB).written == 0)
    #expect(decode(Array(packed.dropLast(3)), room: 100, AppleStandIns.COMPRESSION_ZLIB).written == 0)
    #expect(encode(hello, room: 4, AppleStandIns.COMPRESSION_ZLIB).isEmpty)
    // Apple's own answer for this text, a bare deflate stream.
    #expect(decode([0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0xc8, 0x40, 0x27, 0xb9, 0x00], room: 100, AppleStandIns.COMPRESSION_ZLIB).bytes == hello)
  }
}

#if canImport(Darwin)
private func apple(_ plain: [UInt8], _ algorithm: Compression.compression_algorithm) -> [UInt8] {
  var out = [UInt8](repeating: 0, count: plain.count + plain.count / 8 + 4096)
  let written = plain.withUnsafeBufferPointer { p in
    Compression.compression_encode_buffer(&out, out.count, p.baseAddress ?? UnsafePointer(bitPattern: 1)!, p.count, nil, algorithm)
  }
  return Array(out.prefix(written))
}
private func appleDecode(_ packed: [UInt8], room: Int, _ algorithm: Compression.compression_algorithm) -> (written: Int, bytes: [UInt8]) {
  var out = [UInt8](repeating: 0, count: room)
  let written = Compression.compression_decode_buffer(&out, room, packed, packed.count, nil, algorithm)
  return (written, Array(out.prefix(written)))
}
private let algorithms: [(Compression.compression_algorithm, AppleStandIns.compression_algorithm)] = [
  (Compression.COMPRESSION_LZFSE, AppleStandIns.COMPRESSION_LZFSE), (Compression.COMPRESSION_LZ4, AppleStandIns.COMPRESSION_LZ4),
]

/// Small sizes often, a megabyte now and then.
private func size(_ i: Int, _ random: inout Random) -> Int {
  switch i % 20 {
  case 0: return i / 20
  case 1: return 1 << (4 + random.below(17))
  case 2: return i % 200 == 2 ? 1 << 20 : 40_000 + random.below(150_000)
  case 3...6: return random.below(12_000)
  default: return random.below(4500)
  }
}

@Suite struct AppleAgrees {
  @Test func rawValues() {
    #expect(AppleStandIns.COMPRESSION_LZFSE.rawValue == Compression.COMPRESSION_LZFSE.rawValue)
    #expect(AppleStandIns.COMPRESSION_LZ4.rawValue == Compression.COMPRESSION_LZ4.rawValue)
    #expect(AppleStandIns.COMPRESSION_ZLIB.rawValue == Compression.COMPRESSION_ZLIB.rawValue)
    #expect(AppleStandIns.COMPRESSION_LZMA.rawValue == Compression.COMPRESSION_LZMA.rawValue)
  }

  @Test(arguments: 0..<2) func oursUnpacksApples(_ which: Int) {
    let (theirs, ours) = algorithms[which]
    var random = Random(1), marks: [String: Int] = [:], wrong: [Int] = []
    for i in 0..<2500 {
      let plain = sample(size(i, &random), kind: i / 3, &random), packed = apple(plain, theirs)
      guard !packed.isEmpty else { continue }
      marks[String(decoding: packed.prefix(4), as: UTF8.self), default: 0] += 1
      if decode(packed, room: plain.count + 1, ours).bytes != plain { wrong.append(i) }
      // Cut off: full room, and what fits is the start.
      if plain.count > 1 && i % 7 == 0 {
        let room = 1 + random.below(plain.count - 1), cut = decode(packed, room: room, ours)
        #expect(cut.written == room && cut.bytes == Array(plain.prefix(room)), "case \(i)")
        #expect(cut.written == appleDecode(packed, room: room, theirs).written, "case \(i)")
      }
    }
    #expect(wrong.isEmpty, "\(wrong.prefix(10))")
    print("Apple's blocks by first mark:", marks)
    if which == 0 { #expect(marks["bvxn", default: 0] > 100 && marks["bvx2", default: 0] > 100 && marks["bvx-", default: 0] > 10) }
  }

  @Test(arguments: 0..<2) func applesUnpacksOurs(_ which: Int) {
    let (theirs, ours) = algorithms[which]
    var random = Random(2)
    var bytes = [Int](repeating: 0, count: 5), applesBytes = bytes, wrong: [Int] = []
    for i in 0..<1500 {
      let plain = sample(1 + size(i, &random), kind: i / 3, &random), packed = encode(plain, room: plain.count + 100, ours)
      if appleDecode(packed, room: plain.count + 1, theirs).bytes != plain { wrong.append(i) }
      if plain.count > 5000 { (bytes[i / 3 % 5], applesBytes[i / 3 % 5]) = (bytes[i / 3 % 5] + packed.count, applesBytes[i / 3 % 5] + apple(plain, theirs).count) }
    }
    #expect(wrong.isEmpty, "\(wrong.prefix(10))")
    print("ours and Apple's by kind:", bytes, applesBytes)
    for (ours, theirs) in zip(bytes, applesBytes) { #expect(Double(ours) < 1.1 * Double(theirs)) }
  }

  @Test(arguments: 0..<3) func damaged(_ which: Int) {
    let (theirs, ours) = (algorithms + [(Compression.COMPRESSION_ZLIB, AppleStandIns.COMPRESSION_ZLIB)])[which]
    var random = Random(3)
    var sources: [(packed: [UInt8], count: Int)] = []
    for i in 0..<60 {
      let plain = sample(i % 6 == 0 ? 100_000 : 100 + random.below(8000), kind: i, &random)
      sources.append((apple(plain, theirs), plain.count))
    }
    for i in 0..<4000 {
      var (packed, count) = sources[i % sources.count]
      switch i % 5 {
      case 0: packed = Array(packed.prefix(random.below(packed.count)))
      case 1: for _ in 0..<1 + random.below(8) { packed[random.below(packed.count)] ^= 1 << random.below(8) }
      case 2: for _ in 0..<1 + random.below(4) { packed[random.below(min(packed.count, 64))] = UInt8(truncatingIfNeeded: random.next()) }
      case 3: packed = Array(packed.prefix(4 + random.below(8))) + (0..<random.below(900)).map { _ in UInt8(truncatingIfNeeded: random.next()) }
      default:
        let at = random.below(packed.count)
        packed.replaceSubrange(at..<min(packed.count, at + 4), with: [0xff, 0xff, 0xff, 0xff])
      }
      // Guards on both sides of the room show a write past it.
      let room = i % 3 == 0 ? random.below(count + 1) : count + 16
      var out = [UInt8](repeating: 0xa5, count: room + 64)
      let written = out.withUnsafeMutableBufferPointer { o in
        packed.withUnsafeBufferPointer { p in
          AppleStandIns.compression_decode_buffer(o.baseAddress! + 32, room, p.baseAddress ?? UnsafePointer(bitPattern: 1)!, p.count, nil, ours)
        }
      }
      #expect(written >= 0 && written <= room)
      #expect(out[..<32].allSatisfy { $0 == 0xa5 } && out[(32 + room)...].allSatisfy { $0 == 0xa5 }, "case \(i)")
    }
  }

  @Test(arguments: [NSData.CompressionAlgorithm.zlib, .lzma]) func systemCodecs(_ theirs: NSData.CompressionAlgorithm) throws {
    let ours = theirs == .zlib ? AppleStandIns.COMPRESSION_ZLIB : AppleStandIns.COMPRESSION_LZMA
    var random = Random(4)
    for i in 0..<200 {
      let plain = sample(1 + size(i, &random), kind: i / 3, &random), packed = try [UInt8]((Data(plain) as NSData).compressed(using: theirs) as Data)
      #expect(decode(packed, room: plain.count, ours).bytes == plain, "case \(i)")
      #expect(decode(packed, room: plain.count + 100, ours).bytes == plain, "case \(i)")
      if plain.count > 1 { #expect(decode(packed, room: plain.count / 2, ours).written == plain.count / 2, "case \(i)") }
      #expect(decode(Array(packed.prefix(packed.count / 2)), room: plain.count + 100, ours).written < plain.count, "case \(i)")
      if ours == AppleStandIns.COMPRESSION_ZLIB {
        let mine = encode(plain, room: plain.count + 1000, ours)
        #expect(try (Data(mine) as NSData).decompressed(using: theirs) as Data == Data(plain), "case \(i)")
      }
    }
    #expect(encode([1, 2, 3], room: 100, AppleStandIns.COMPRESSION_LZMA).isEmpty)
  }
}
#endif
