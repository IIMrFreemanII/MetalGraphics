import Foundation
import PictureFiles
import Testing

// The files were made with a script: Python's zlib for the PNGs, and `sips` for the JPEG, from a PNG of its own.

/// 3x2, 8-bit RGB.
private let rgb = file("iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAF0lEQVR42mP4z8DAAMFcInIaRjYnUhgANK0E/FBWD/YAAAAASUVORK5CYII=")
/// 2x1, RGBA: a half see-through point and a wholly see-through one.
private let rgba = file("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR42mM4kWLUwMjEzAAADMEB5Xfu8cYAAAAASUVORK5CYII=")
/// 3x2, 8-bit grey.
private let grey = file("iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAAAAAC4HznGAAAAEElEQVR42mNgcGhgOPCfHQAITQKH0PbOkwAAAABJRU5ErkJggg==")
/// 3x1 from a palette of three colours, its points 2, 0 and 1.
private let palette = file("iVBORw0KGgoAAAANSUhEUgAAAAMAAAABCAMAAAAsPuSGAAAACVBMVEUKFB4oMjxGUFoWrIR0AAAADElEQVR42mNgYmAEAAALAARqaB0gAAAAAElFTkSuQmCC")
/// 3x2, 16-bit grey.
private let deep = file("iVBORw0KGgoAAAANSUhEUgAAAAMAAAACEAAAAADoj+WFAAAAFklEQVR42mNgfsH8kn8BQ6lBqeGrBAAiIAUcpiCscAAAAABJRU5ErkJggg==")
/// 2x2, every point 77.
private let even = file("iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAAAAABX3VL4AAAADklEQVR42mPw9WXw9QUAA6IBNe0+w1UAAAAASUVORK5CYII=")
/// 16x16, baseline: red is 40 + 10x, green 60 + 8y, blue 200 - 4(x + y).
private let jpeg = file("/9j/4AAQSkZJRgABAQAASABIAAD/wAARCAAQABADAREAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwABAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB/9sAQwEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB/90ABAAC/9oADAMBAAIRAxEAPwD87fCPwy/1X+j+n8H0/wAPbpjnJNf6w+Ifir/H/wBp/m+1/wAH/gR3fM9D8V8HuONcL++60+ve3T/g/dY+ovCPwx/1X+jen8P/AOr/ADt69a/hTxE8VL+3/wBp/m+3/wAPv978r2P9VPB7jjTC/vukOvZpH//QZ4R+GX+q/wBHx0/g/wA/Xvk5HH8X3HiJ4qfx/wDaf5vtevS/zsn6vqf5p+DvG/8Aun77/n119D6i8I/DL/Vf6P6fw/59MdeSB0r+E/EPxV/j/wC0/wA32/v6/e/kl1P9VfB7jf8A3X990j181/XX9Y//2Q==")

private func file(_ base64: String) -> Data { Data(base64Encoded: base64)! }

@Test func colorsOfAnRGBFile() throws {
  let picture = try PictureFile.colors(rgb)
  #expect((picture.width, picture.height) == (3, 2))
  #expect(picture.bytes == [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 10, 20, 30, 255, 40, 50, 60, 255, 200, 100, 0, 255])
}

@Test func seeThroughDoesNotCount() throws {
  #expect(try PictureFile.colors(rgba).bytes == [200, 100, 50, 255, 1, 2, 3, 255])
}

@Test func howMuchIsThere() throws {
  // How solid each point is, and of a picture that is solid all over how bright, as in a mask.
  #expect(try PictureFile.cover(rgba).bytes == [128, 0])
  #expect(try PictureFile.isClear(rgba))
  #expect(try PictureFile.cover(grey).bytes == PictureFile.numbers(grey).bytes)
  #expect(try PictureFile.cover(rgb).bytes == [255, 0, 0, 10, 40, 200])
  #expect(try PictureFile.isClear(rgb) == false)
  #expect(try PictureFile.isClear(jpeg) == false)
}

@Test func aGreyFile() throws {
  let colors = try PictureFile.colors(grey), numbers = try PictureFile.numbers(grey)
  #expect(colors.bytes == [0, 64, 128, 192, 255, 7].flatMap { [$0, $0, $0, 255] })
  #expect((numbers.width, numbers.height) == (3, 2))
  #expect(numbers.bytes == [0, 64, 128, 192, 255, 7])
}

@Test func numbersAreRed() throws {
  #expect(try PictureFile.numbers(rgb).bytes == [255, 0, 0, 10, 40, 200])
  #expect(try PictureFile.numbers(rgba).bytes == [200, 1])
}

@Test func aPaletteFile() throws {
  #expect(try PictureFile.colors(palette).bytes == [70, 80, 90, 255, 10, 20, 30, 255, 40, 50, 60, 255])
  #expect(try PictureFile.numbers(palette).bytes == [70, 10, 40])
}

/// The rule of the Mac's app, on the values as they are read.
private func stretched(_ values: [UInt16]) -> [UInt8] {
  let low = Float(values.min()!), high = Float(values.max()!)
  let scale: Float = high > low ? 65535 / (high - low) : 0
  return values.flatMap { v -> [UInt8] in
    let value = UInt16(min(max(Float(v) * scale - low * scale, 0), 65535).rounded(.toNearestOrEven))
    return [UInt8(value & 255), UInt8(value >> 8)]
  }
}

@Test func heightsOfA16BitFile() throws {
  let picture = try PictureFile.heights(deep)
  #expect((picture.width, picture.height) == (3, 2))
  #expect(picture.bytes == stretched([1000, 1001, 4000, 30000, 30001, 60000]))
  #expect(Array(picture.bytes.prefix(2)) == [0, 0])
  #expect(Array(picture.bytes.suffix(2)) == [255, 255])
}

@Test func heightsOfAn8BitColourFileAreItsRed() throws {
  #expect(try PictureFile.heights(rgb).bytes == stretched([255, 0, 0, 10, 40, 200].map { $0 * 257 }))
}

@Test func anEvenPictureHasNoHeights() throws {
  #expect(try PictureFile.heights(even).bytes == [UInt8](repeating: 0, count: 8))
}

@Test func aJPEG() throws {
  let picture = try PictureFile.colors(jpeg)
  try #require((picture.width, picture.height) == (16, 16))
  var worst = 0
  for y in 0..<16 {
    for x in 0..<16 {
      let source = [40 + x * 10, 60 + y * 8, 200 - (x + y) * 4, 255]
      for c in 0..<4 { worst = max(worst, abs(Int(picture.bytes[(y * 16 + x) * 4 + c]) - source[c])) }
    }
  }
  #expect(worst <= 6)
}

@Test func howFarOtherNumbersAre() throws {
  let numbers = try PictureFile.numbers(grey), wide = try PictureFile.heights(deep)
  #expect(numbers.difference(from: numbers.bytes) == 0 && wide.difference(from: wide.bytes, wide: true) == 0)
  #expect(abs(numbers.difference(from: numbers.bytes.map { $0 ^ 1 }) - 1.0 / 255) < 1e-9)
  #expect(numbers.difference(from: []) == 1)
  // The low byte of a wide number hardly counts.
  var other = wide.bytes
  other[2] ^= 0xff
  #expect(wide.difference(from: other, wide: true) < 0.001)
}

@Test func sizes() {
  #expect(PictureFile.size(rgb).map { [$0.width, $0.height] } == [3, 2])
  #expect(PictureFile.size(deep).map { [$0.width, $0.height] } == [3, 2])
  #expect(PictureFile.size(jpeg).map { [$0.width, $0.height] } == [16, 16])
  #expect(PictureFile.size(Data()) == nil)
  #expect(PictureFile.size(Data("GIF89a, not one of the two".utf8)) == nil)
}

@Test func aSliceOfMoreData() throws {
  let whole = Data(repeating: 9, count: 5) + rgb + Data(repeating: 9, count: 3)
  let slice = whole[5..<5 + rgb.count]
  #expect(slice.startIndex == 5)
  #expect(try PictureFile.colors(slice) == PictureFile.colors(rgb))
  #expect(PictureFile.size(slice).map { [$0.width, $0.height] } == [3, 2])
}

@Test func whatCannotBeRead() {
  var random = SystemRandomNumberGenerator()
  let noise = Data((0..<4096).map { _ in UInt8.random(in: .min ... .max, using: &random) })
  // With a right beginning too, so that the noise gets past it.
  let bad = [Data(), rgb.prefix(rgb.count / 2), deep.prefix(deep.count / 2), jpeg.prefix(100), noise, rgb.prefix(8) + noise, jpeg.prefix(2) + noise]
  for file in bad {
    fails { _ = try PictureFile.colors(file) }
    fails { _ = try PictureFile.numbers(file) }
    fails { _ = try PictureFile.heights(file) }
  }
}

/// It has to throw, and say why.
private func fails(_ read: () throws -> Void) {
  let failure = #expect(throws: PictureFile.Failure.self) { try read() }
  let text = failure?.errorDescription ?? ""
  #expect(text.hasPrefix("This is not a JPEG or PNG file that can be read: "))
  #expect(text.hasSuffix(".") && text.count > 52)
}

/// A grey PNG whose numbers are stored, not compressed. Point (x, y) is x + y, cut to 8 bits.
private func large(side: Int) -> Data {
  func bigEndian(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0) } }
  let table = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 } }
  func chunk(_ name: String, _ body: [UInt8]) -> [UInt8] {
    let named = Array(name.utf8) + body
    let check = ~named.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 255)] ^ ($0 >> 8) }
    return bigEndian(UInt32(body.count)) + named + bigEndian(check)
  }
  var rows: [UInt8] = []
  for y in 0..<side { rows.append(0); rows += (0..<side).map { UInt8(truncatingIfNeeded: $0 + y) } }
  var stream: [UInt8] = [0x78, 0x01]
  for start in stride(from: 0, to: rows.count, by: 65535) {
    let block = rows[start..<min(start + 65535, rows.count)], count = UInt16(block.count)
    stream += [block.endIndex == rows.count ? 1 : 0, UInt8(count & 255), UInt8(count >> 8), UInt8(~count & 255), UInt8(~count >> 8)]
    stream += block
  }
  var a: UInt32 = 1, b: UInt32 = 0
  for byte in rows { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
  stream += bigEndian(b << 16 | a)
  let header = bigEndian(UInt32(side)) + bigEndian(UInt32(side)) + [8, 0, 0, 0, 0]
  return Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a] + chunk("IHDR", header) + chunk("IDAT", stream) + chunk("IEND", []))
}

@Test func aLargeFile() throws {
  let picture = try PictureFile.numbers(large(side: 2048))
  #expect((picture.width, picture.height) == (2048, 2048))
  #expect(picture.bytes.count == 2048 * 2048)
  #expect(picture.bytes[2048 * 1000 + 30] == UInt8(truncatingIfNeeded: 1030))
}
