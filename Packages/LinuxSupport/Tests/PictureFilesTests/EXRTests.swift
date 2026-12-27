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

  @Test func saysHowLargeItIs() {
    let file = PictureFile.exr(width: 5, height: 33, light: (0..<165).map { SIMD4(Float($0), 0.5, 2, 9) })
    #expect(file.prefix(4) == Data([0x76, 0x2f, 0x31, 0x01]))
    let name = try! #require(file.range(of: Data("dataWindow\0box2i\0".utf8)))
    let box = file[(name.upperBound + 4)..<(name.upperBound + 20)]
    #expect(Array(box) == [0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 32, 0, 0, 0])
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
