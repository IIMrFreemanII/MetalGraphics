public import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

extension PictureFile {
  /// A PNG file of a picture given row by row from the top: `channels` 1 grey, 3 red green blue, 4 with alpha. With `deep` each number has 16 bits, little-endian.
  public static func png(width: Int, height: Int, channels: Int, bytes: [UInt8], deep: Bool = false) -> Data {
    let each = channels * (deep ? 2 : 1), row = width * each
    precondition(width > 0 && height > 0 && [1, 3, 4].contains(channels) && bytes.count == row * height, "These are not the numbers of such a picture.")
    // Each row as what it differs from the number to the left (1) or above (2), whichever stays nearer to 0.
    var lines = [UInt8]()
    lines.reserveCapacity((row + 1) * height)
    var line = [UInt8](repeating: 0, count: row), above = line, left = line, up = line
    for y in 0..<height {
      // PNG wants the high byte first.
      for x in 0..<row { line[x] = bytes[y * row + (deep ? x ^ 1 : x)] }
      var (ofLeft, ofUp) = (0, 0)
      for x in 0..<row {
        left[x] = line[x] &- (x < each ? 0 : line[x - each])
        up[x] = line[x] &- above[x]
        ofLeft += Int(Int8(bitPattern: left[x]).magnitude)
        ofUp += Int(Int8(bitPattern: up[x]).magnitude)
      }
      let fromAbove = y > 0 && ofUp < ofLeft
      lines.append(fromAbove ? 2 : 1)
      lines += fromAbove ? up : left
      swap(&line, &above)
    }

    var file = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    func chunk(_ name: String, _ content: [UInt8]) {
      file += bigEndian(UInt32(content.count))
      let named = Array(name.utf8) + content
      file += named
      file += bigEndian(crc(named))
    }
    let kind: UInt8 = channels == 1 ? 0 : channels == 3 ? 2 : 6
    chunk("IHDR", bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [deep ? 16 : 8, kind, 0, 0, 0])
    if channels > 1 { chunk("sRGB", [0]) }
    let packed = packed(lines)
    // Readers need not take longer chunks.
    for start in stride(from: 0, to: packed.count, by: 1 << 30) { chunk("IDAT", Array(packed[start..<min(packed.count, start + 1 << 30)])) }
    chunk("IEND", [])
    return file
  }
}

private func bigEndian(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }

private let crcs: [UInt32] = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xedb8_8320 ^ c >> 1 : c >> 1 } }
private func crc(_ bytes: [UInt8]) -> UInt32 { ~bytes.reduce(~0) { crcs[Int(UInt8(truncatingIfNeeded: $0) ^ $1)] ^ $0 >> 8 } }

/// zlib's `compress2`, from the system's library when there is one.
private typealias Compress = @convention(c) (UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<UInt>, UnsafePointer<UInt8>, UInt, Int32) -> Int32
private let compress: Compress? = {
  #if canImport(Darwin)
  let library = unsafe dlopen("/usr/lib/libz.1.dylib", RTLD_NOW)
  #else
  let library = unsafe dlopen("libz.so.1", RTLD_NOW)
  #endif
  guard let library = unsafe library, let found = unsafe dlsym(library, "compress2") else { return nil }
  return unsafe unsafeBitCast(found, to: Compress.self)
}()

/// A zlib stream of the bytes.
func packed(_ bytes: [UInt8]) -> [UInt8] {
  if let compress = unsafe compress {
    // zlib's own bound.
    var count = UInt(bytes.count + bytes.count >> 12 + bytes.count >> 14 + bytes.count >> 25 + 13)
    var out = [UInt8](repeating: 0, count: Int(count))
    if unsafe compress(&out, &count, bytes, UInt(bytes.count), 4) == 0 {
      out.removeLast(out.count - Int(count))
      return out
    }
  }
  return stored(bytes)
}

/// A zlib stream that holds the bytes as they are, in blocks of up to 65535.
func stored(_ bytes: [UInt8]) -> [UInt8] {
  var out: [UInt8] = [0x78, 0x01], at = 0
  repeat {
    let n = min(65535, bytes.count - at)
    out += [at + n == bytes.count ? 1 : 0, UInt8(n & 255), UInt8(n >> 8), UInt8(~n & 255), UInt8(~n >> 8 & 255)]
    out += bytes[at..<at + n]
    at += n
  } while at < bytes.count
  // Adler's sum of the bytes.
  var a: UInt32 = 1, b: UInt32 = 0
  for byte in bytes {
    a = (a + UInt32(byte)) % 65521
    b = (b + a) % 65521
  }
  return out + bigEndian(b << 16 | a)
}
