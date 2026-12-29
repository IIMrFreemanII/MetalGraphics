import Foundation
@testable import PictureFiles
import Testing

@Suite struct EXRTests {
  @Test func halvesGoTowardsZero() {
    #expect(PictureFile.half(1) == Float16(1).bitPattern)
    #expect(PictureFile.half(1e9) == Float16(65504).bitPattern)
    #expect(PictureFile.half(.infinity) == 0x7bff)
    #expect(PictureFile.half(.nan) == 0)
    // 1.0009 lies nearer to 1 + 2^-10 than to 1.
    #expect(PictureFile.half(1.0009) == Float16(1).bitPattern)
    #expect(PictureFile.half(-1.0009) == Float16(-1).bitPattern)
  }

  /// The same numbers on every run: `next` of a xorshift generator.
  struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
  }

  /// Numbers of any bits, always the same ones.
  private func anyBits(_ count: Int) -> [SIMD4<Float>] {
    var state: UInt32 = 1
    func next() -> Float {
      state = state &* 1_664_525 &+ 1_013_904_223
      return Float(bitPattern: state)
    }
    return (0..<count).map { _ in SIMD4(next(), next(), next(), next()) }
  }

  // The files that the writer of one layer made before there were more.
  @Test func theFileOfLightIsAsItWas() {
    let file = PictureFile.exr(width: 5, height: 3, light: anyBits(15))
    #expect(file.base64EncodedString() == "di8xAQIAAABjaGFubmVscwBjaGxpc3QANwAAAEIAAQAAAAAAAAABAAAAAQAAAEcAAQAAAAAAAAABAAAAAQAAAFIAAQAAAAAAAAABAAAAAQAAAABjb21wcmVzc2lvbgBjb21wcmVzc2lvbgABAAAAA2RhdGFXaW5kb3cAYm94MmkAEAAAAAAAAAAAAAAABAAAAAIAAABkaXNwbGF5V2luZG93AGJveDJpABAAAAAAAAAAAAAAAAQAAAACAAAAbGluZU9yZGVyAGxpbmVPcmRlcgABAAAAAHBpeGVsQXNwZWN0UmF0aW8AZmxvYXQABAAAAAAAgD9zY3JlZW5XaW5kb3dDZW50ZXIAdjJmAAgAAAAAAAAAAAAAAHNjcmVlbldpbmRvd1dpZHRoAGZsb2F0AAQAAAAAAIA/AEEBAAAAAAAAAAAAAFoAAAAAgLby7EBvIQCA/3v/ewCA//v/e0IkAAAAAACA//sAAACA//v/e//7AAAIgNrB//v/+8cAAACEWv97/3sAAP97/3v/+/97//sAAP/7xBgAAP/7AIAAgP/7/3s=")
  }

  #if canImport(Darwin)
  // Packed pieces are those of the system's zlib, which is another on Linux.
  @Test func thePackedFileOfLightIsAsItWas() {
    // Two pieces, of the numbers that follow those of the file above.
    let two = PictureFile.exr(width: 3, height: 18, light: Array(anyBits(15 + 54).dropFirst(15)))
    #expect(two.base64EncodedString() == "di8xAQIAAABjaGFubmVscwBjaGxpc3QANwAAAEIAAQAAAAAAAAABAAAAAQAAAEcAAQAAAAAAAAABAAAAAQAAAFIAAQAAAAAAAAABAAAAAQAAAABjb21wcmVzc2lvbgBjb21wcmVzc2lvbgABAAAAA2RhdGFXaW5kb3cAYm94MmkAEAAAAAAAAAAAAAAAAgAAABEAAABkaXNwbGF5V2luZG93AGJveDJpABAAAAAAAAAAAAAAAAIAAAARAAAAbGluZU9yZGVyAGxpbmVPcmRlcgABAAAAAHBpeGVsQXNwZWN0UmF0aW8AZmxvYXQABAAAAAAAgD9zY3JlZW5XaW5kb3dDZW50ZXIAdjJmAAgAAAAAAAAAAAAAAHNjcmVlbldpbmRvd1dpZHRoAGZsb2F0AAQAAAAAAIA/AEkBAAAAAAAAOwIAAAAAAAAAAAAA6gAAAHheTY0xS8JhEMYv8GhrlBqSQHAzEKGtEOe+hZ/A+c3e56h3EdpaXVraWqKxggwhJQIVwkEIBIkGh6CW+w/d/V06bnme53fPESLyIZIoQBTTsrPE3gcktnpijm1lVlp2IhzJKWNMrTO/uXnP5FSw/Wlyd/HQjGednLg9/gd5tc94X14OJHLmhfgq0obn2Pp+qx0+Q0EOleesiRCS6dTuIiuA9emISdnM1cVmfaTgwDCKlIiVLEtQd/SyNzWKGo2Q8FqvTpQDnLgbJIR1B1u1fSLQyTkPaxweBwYEzK6vWt5D3d/7/s8fBqGJcRAAAAAkAAAAAID/e//7/3v/e0Vc//sAAACA//v/e/97AABq0f97//sAAACA")
    let even = PictureFile.exr(width: 40, height: 20, light: (0..<800).map { SIMD4(Float($0 % 40) / 8, 0.5, 2, 9) })
    #expect(even.base64EncodedString() == "di8xAQIAAABjaGFubmVscwBjaGxpc3QANwAAAEIAAQAAAAAAAAABAAAAAQAAAEcAAQAAAAAAAAABAAAAAQAAAFIAAQAAAAAAAAABAAAAAQAAAABjb21wcmVzc2lvbgBjb21wcmVzc2lvbgABAAAAA2RhdGFXaW5kb3cAYm94MmkAEAAAAAAAAAAAAAAAJwAAABMAAABkaXNwbGF5V2luZG93AGJveDJpABAAAAAAAAAAAAAAACcAAAATAAAAbGluZU9yZGVyAGxpbmVPcmRlcgABAAAAAHBpeGVsQXNwZWN0UmF0aW8AZmxvYXQABAAAAAAAgD9zY3JlZW5XaW5kb3dDZW50ZXIAdjJmAAgAAAAAAAAAAAAAAHNjcmVlbldpbmRvd1dpZHRoAGZsb2F0AAQAAAAAAIA/AEkBAAAAAAAArwEAAAAAAAAAAAAAXgAAAHheY2igEWCAggNoYAEUoKunFhi1d9ReWoBRe0ftpQUYtXdE2/sAXT0OUIEugAN4bGhpamoEggYYbMDAIFAD14EfjNqLHYzaO2ovCIzaix2M2osdjNo7uOwFAOMykC4QAAAAPwAAAHheY2igEWCAggNoYAEUoKunFhi1F8XeB+jqcYAKdAEcwGNDS1NTIxA0wGADBgaBGrgO/GDUXuyAWHsBWJPj1A==")
  }
  #endif

  /// Layers as a render has them, in no order.
  private func manyLayers(_ count: Int) -> [PictureFile.Layer] {
    var dice = Dice(state: 7)
    func pixels(_ make: () -> Float) -> [SIMD4<Float>] { (0..<count).map { _ in SIMD4(make(), make(), make(), make()) } }
    // Halves, so that they come back as they were.
    func half() -> Float { Float(Float16(Int.random(in: -4000...4000, using: &dice)) / 8) }
    func bits() -> Float { Float(bitPattern: UInt32.random(in: .min ... .max, using: &dice)) }
    var crypto = pixels(bits)
    crypto[0] = SIMD4(Float(bitPattern: 0x7fc0_1234), Float(bitPattern: 0x7f80_0001), Float(bitPattern: 1), Float(bitPattern: 0xffff_ffff))
    return [
      PictureFile.Layer(channels: "RGBA", pixels(half)),
      PictureFile.Layer(channels: "Z", isFine: true, pixels(bits)),
      PictureFile.Layer("light_Key", pixels(half)),
      PictureFile.Layer("normal", channels: "XYZ", pixels(half)),
      PictureFile.Layer("CryptoObject00", channels: "RGBA", isFine: true, crypto),
    ]
  }

  private let texts = [
    "short": "plain", "a name that has forty bytes, no fewer!!!": "long", "Überschrift ☀︎": "Grüße, \"world\"\n", "empty": "",
  ]

  private func bits(_ layer: PictureFile.Layer) -> [UInt32] { layer.pixels.flatMap { pixel in (0..<4).map { pixel[$0].bitPattern } } }

  @Test(arguments: [(1, 1), (7, 1), (64, 40), (33, 17)]) func layersComeBackAsTheyWere(size: (width: Int, height: Int)) throws {
    let written = manyLayers(size.width * size.height)
    let read = try PictureFile.layers(PictureFile.exr(width: size.width, height: size.height, layers: written, about: texts))
    #expect((read.width, read.height) == size)
    #expect(read.about == texts)
    // By name, and what no channel holds is 0.
    let expected = [0, 1, 4, 2, 3].map { index in
      var layer = written[index]
      for i in layer.pixels.indices { for c in layer.channels.count..<4 { layer.pixels[i][c] = 0 } }
      return layer
    }
    #expect(read.layers.map(\.name) == expected.map(\.name))
    #expect(read.layers.map(\.channels) == expected.map(\.channels))
    #expect(read.layers.map(\.isFine) == expected.map(\.isFine))
    #expect(read.layers.map(bits) == expected.map(bits))
  }

  @Test func otherChannelsAreLayersOfTheirOwn() throws {
    let one = [SIMD4<Float>(1, 2, 3, 4)]
    let file = PictureFile.exr(width: 1, height: 1, layers: [PictureFile.Layer("depth", channels: "Z", one), PictureFile.Layer("flow", channels: "UV", one),
      PictureFile.Layer("p", channels: "ZYX", one)])
    let read = try PictureFile.layers(file).layers
    #expect(read.map(\.name) == ["depth", "flow", "flow", "p"])
    #expect(read.map(\.channels) == ["Z", "U", "V", "XYZ"])
    #expect(read.map { $0.pixels[0] } == [SIMD4(1, 0, 0, 0), SIMD4(1, 0, 0, 0), SIMD4(2, 0, 0, 0), SIMD4(3, 2, 1, 0)])
    // A last part of several letters stays in the name.
    var renamed = PictureFile.exr(width: 1, height: 1, layers: [PictureFile.Layer("id", channels: "ab", one)])
    let entry = try #require(renamed.range(of: Data("id.b\0".utf8)))
    renamed.replaceSubrange(entry, with: Data("i.bb\0".utf8))
    let layers = try PictureFile.layers(renamed).layers
    #expect(layers.map(\.name) == ["i.bb", "id"])
    #expect(layers.map(\.channels) == ["V", "a"])
  }

  @Test func longNamesAreSaidInTheVersion() {
    let pixel = [SIMD4<Float>.zero]
    func flags(_ layer: String, _ about: [String: String]) -> UInt8 { PictureFile.exr(width: 1, height: 1, layers: [PictureFile.Layer(layer, pixel)], about: about)[5] }
    #expect(flags("", [:]) == 0)
    // With ".R" these are 31 and 32 bytes.
    #expect(flags(String(repeating: "n", count: 29), [:]) == 0)
    #expect(flags(String(repeating: "n", count: 30), [:]) == 4)
    #expect(flags("", [String(repeating: "n", count: 31): ""]) == 0)
    #expect(flags("", [String(repeating: "n", count: 32): ""]) == 4)
  }

  /// A small file with layers of both kinds, packed and not.
  private func small() -> Data {
    let even = [SIMD4<Float>](repeating: SIMD4(1, 2, 3, 4), count: 5 * 18)
    return PictureFile.exr(width: 5, height: 18, layers: [PictureFile.Layer(channels: "RGBA", even), PictureFile.Layer("id", channels: "R", isFine: true, anyBits(90))],
      about: ["note": "small"])
  }

  @Test func aFileCutShortIsNotRead() throws {
    let file = small()
    _ = try PictureFile.layers(file)
    for length in 0..<file.count {
      #expect(throws: PictureFile.Failure.self) { try PictureFile.layers(file.prefix(length)) }
    }
  }

  @Test func aSpoiledFileNeverCrashes() {
    let file = small()
    var dice = Dice(state: 12345)
    var refused = 0
    for round in 0..<6000 {
      var spoiled = file
      for _ in 0..<1 + round % 4 {
        let at = Int.random(in: 0..<file.count, using: &dice)
        spoiled[at] = round % 3 == 0 ? [0, 1, 0x7f, 0x80, 0xff].randomElement(using: &dice) ?? 0 : UInt8.random(in: 0...255, using: &dice)
      }
      do { _ = try PictureFile.layers(spoiled) } catch { refused += 1 }
    }
    #expect(refused > 0)
  }

  @Test func saysWhyItIsNotRead() throws {
    func why(_ file: Data) -> String {
      do {
        _ = try PictureFile.layers(file)
        return ""
      } catch { return error.localizedDescription }
    }
    #expect(why(Data("no picture".utf8)) == "This is not an OpenEXR file.")
    var file = small()
    let name = try #require(file.range(of: Data("compression\0compression\0".utf8)))
    file[name.upperBound + 4] = 4
    #expect(why(file) == "This OpenEXR file is packed in a way that is not read (PIZ).")
    var tiles = small()
    tiles[5] = 2
    #expect(why(tiles).contains("tiles"))
  }

  @Test func saysHowLargeItIs() {
    let file = PictureFile.exr(width: 5, height: 33, light: (0..<165).map { SIMD4(Float($0), 0.5, 2, 9) })
    #expect(file.prefix(4) == Data([0x76, 0x2f, 0x31, 0x01]))
    let name = try! #require(file.range(of: Data("dataWindow\0box2i\0".utf8)))
    let box = file[(name.upperBound + 4)..<(name.upperBound + 20)]
    #expect(Array(box) == [0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 32, 0, 0, 0])
  }

  /// A part of a picture says where in it it lies, and its rows are counted as those of the whole.
  @Test func aPartSaysWhereItLies() throws {
    let (width, height) = (33, 21), layers = manyLayers(width * height), frame = PictureFile.Frame(left: 100, top: 7, width: 640, height: 360)
    let file = PictureFile.exr(width: width, height: height, layers: layers, about: texts, in: frame), whole = PictureFile.exr(width: width, height: height, layers: layers, about: texts)
    func box(_ name: String) throws -> [Int32] {
      let at = try #require(file.range(of: Data("\(name)\0box2i\0".utf8))).upperBound + 4
      return (0..<4).map { i in (0..<4).reduce(0) { $0 | Int32(file[at + 4 * i + $1]) << (8 * Int32($1)) } }
    }
    #expect(try box("dataWindow") == [100, 7, 132, 27] && box("displayWindow") == [0, 0, 639, 359])
    let (read, plain) = try (PictureFile.layers(file), PictureFile.layers(whole))
    #expect((read.width, read.height) == (width, height) && read.about == texts && read.layers.map(bits) == plain.layers.map(bits))
    #expect(PictureFile.exr(width: width, height: height, layers: layers, in: .init(left: 0, top: 0, width: width, height: height)) == PictureFile.exr(width: width, height: height, layers: layers))
  }

  #if canImport(ImageIO)
  /// What the system's own reader makes of it.
  @Test func theSystemReadsTheSame() throws {
    for (width, height) in [(7, 1), (64, 40), (33, 16)] {
      var random = SystemRandomNumberGenerator()
      let light = (0..<width * height).map { i in SIMD4<Float>(Float(i % width) / 7, Float.random(in: 0...40, using: &random), i % 3 == 0 ? 0 : 1000, 1) }
      let read = try EXRReader.read(PictureFile.exr(width: width, height: height, light: light))
      #expect((read.width, read.height) == (width, height))
      for i in light.indices { for c in 0..<3 { #expect(abs(read.light[i][c] - light[i][c]) <= light[i][c] / 1000 + 1e-6) } }
    }
  }

  /// A file of many layers is still the picture to the system's reader.
  @Test func theSystemReadsThePictureAmongLayers() throws {
    let (width, height) = (33, 17)
    var layers = manyLayers(width * height)
    layers[0].pixels = (0..<width * height).map { SIMD4(Float($0 % width) / 4, Float($0 / width) / 4, 8, 1) }
    let read = try EXRReader.read(PictureFile.exr(width: width, height: height, layers: layers, about: texts))
    #expect((read.width, read.height) == (width, height))
    for i in layers[0].pixels.indices { for c in 0..<3 { #expect(abs(read.light[i][c] - layers[0].pixels[i][c]) <= layers[0].pixels[i][c] / 1000 + 1e-6) } }
  }
  #endif
}

#if canImport(ImageIO)
import CoreGraphics
import ImageIO

enum EXRReader {
  static func read(_ file: Data) throws -> (width: Int, height: Int, light: [SIMD4<Float>]) {
    let source = try #require(CGImageSourceCreateWithData(file as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldAllowFloat: true] as CFDictionary))
    var light = [SIMD4<Float>](repeating: .zero, count: image.width * image.height)
    let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
    light.withUnsafeMutableBytes {
      let context = CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 32, bytesPerRow: image.width * 16, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (image.width, image.height, light)
  }
}
#endif
