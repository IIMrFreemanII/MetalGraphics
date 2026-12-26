import Foundation
import PictureFiles
import Testing
#if canImport(Darwin)
import CoreGraphics
import ImageIO
#endif

/// A slope with some noise on it, so that both filters are chosen.
private func picture(_ width: Int, _ height: Int, _ channels: Int, deep: Bool) -> [UInt8] {
  var state: UInt32 = 7
  return (0..<width * height * channels * (deep ? 2 : 1)).map { i in
    state = state &* 1_664_525 &+ 1_013_904_223
    let row = i / (width * channels * (deep ? 2 : 1))
    return row % 3 == 0 ? UInt8(truncatingIfNeeded: state >> 24) : UInt8(truncatingIfNeeded: i / 5 + row)
  }
}

@Suite struct PNGs {
  @Test(arguments: [(1, 1), (17, 9), (640, 480)]) func readBack(_ width: Int, _ height: Int) throws {
    let grey = picture(width, height, 1, deep: false)
    #expect(try PictureFile.numbers(PictureFile.png(width: width, height: height, channels: 1, bytes: grey)).bytes == grey)
    for channels in [3, 4] {
      let bytes = picture(width, height, channels, deep: false)
      let read = try PictureFile.colors(PictureFile.png(width: width, height: height, channels: channels, bytes: bytes))
      #expect((read.width, read.height) == (width, height))
      var expected: [UInt8] = []
      for p in 0..<width * height { expected += [bytes[p * channels], bytes[p * channels + 1], bytes[p * channels + 2], 255] }
      #expect(read.bytes == expected)
    }
  }

  @Test func deep() throws {
    // All of 16 bits, so that `heights` has nothing to stretch.
    let values = (0..<65536).map { UInt16($0) }, bytes = values.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }
    let file = PictureFile.png(width: 256, height: 256, channels: 1, bytes: bytes, deep: true)
    #expect(try PictureFile.heights(file).bytes == bytes)
  }

  #if canImport(Darwin)
  @Test(arguments: [(1, false), (3, false), (4, false), (1, true), (3, true), (4, true)]) func imageIOReads(_ channels: Int, _ deep: Bool) throws {
    let width = 61, height = 40
    var bytes = picture(width, height, channels, deep: deep)
    // ImageIO gives colours as they are only where nothing is see-through.
    if channels == 4 { for p in 0..<width * height { for k in 0..<(deep ? 2 : 1) { bytes[(p * 4 + 3) * (deep ? 2 : 1) + k] = 255 } } }
    let file = PictureFile.png(width: width, height: height, channels: channels, bytes: bytes, deep: deep)
    let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == width && image.height == height && image.bitsPerComponent == (deep ? 16 : 8))
    let data = try #require(image.dataProvider?.data) as Data
    let number = deep ? 2 : 1, step = image.bitsPerPixel / 8, little = image.byteOrderInfo == .order16Little
    var read: [UInt8] = []
    for y in 0..<height {
      for x in 0..<width {
        for c in 0..<channels {
          let at = y * image.bytesPerRow + x * step + c * number
          if !deep { read.append(data[at]) } else { read += little ? [data[at], data[at + 1]] : [data[at + 1], data[at]] }
        }
      }
    }
    #expect(read == bytes)
  }
  #endif
}
