import Foundation
@testable import PictureFiles
import Testing

@Suite struct PictureColorsTests {
  private typealias Colors = PictureFile.Colors

  @Test func theTurnToACEScgIsThatOfItsChromaticities() throws {
    let turn = try #require(ColorTurn(from: Colors.rec709.chromaticities, to: Colors.acescg.chromaticities))
    let expected: [SIMD3<Float>] = [[0.61310, 0.33952, 0.04738], [0.07019, 0.91635, 0.01345], [0.02062, 0.10957, 0.86981]]
    for (row, wanted) in zip([turn.red, turn.green, turn.blue], expected) {
      for c in 0..<3 { #expect(abs(row[c] - wanted[c]) < 1e-4, "\(row), not \(wanted)") }
    }
    // White stays white, w stays as it is, and the usual colours are left alone.
    let white = Colors.acescg.turned([1, 1, 1, 7])
    #expect((0..<3).allSatisfy { abs(white[$0] - 1) < 1e-6 } && white.w == 7)
    #expect(Colors.rec709.turned([0.1, 0.2, 0.3, 4]) == [0.1, 0.2, 0.3, 4])
  }

  private func light(_ count: Int) -> [SIMD4<Float>] { (0..<count).map { SIMD4(Float($0 % 7) / 8 + 0.125, Float($0 % 3) / 4, Float($0 % 11) / 2, 0.5) } }

  private func layers(_ count: Int) -> [PictureFile.Layer] {
    let ids = light(count).map { $0 + 3 }
    return [
      .init(channels: "RGBA", light(count)), .init("lamp", light(count)), .init(channels: "Z", isFine: true, light(count)),
      .init("CryptoObject00", channels: "RGBA", isFine: true, ids, isColor: false),
    ]
  }
  private let notes = ["cryptomatte/1234567/name": "CryptoObject"]

  private func close(_ one: SIMD4<Float>, _ other: SIMD4<Float>) -> Bool {
    let most = max(other.x, other.y, other.z)
    return (0..<3).allSatisfy { abs(one[$0] - other[$0]) <= most * 0.002 + 1e-6 }
  }

  @Test func aFileInACEScgIsReadBackAsTheSameLight() throws {
    // More than one piece of 16 rows.
    let (width, height) = (9, 37), made = layers(width * height)
    let file = PictureFile.exr(width: width, height: height, layers: made, about: notes, colors: .acescg)
    let read = try PictureFile.layers(file)
    #expect(read.about == notes)
    for layer in read.layers {
      let was = try #require(made.first { $0.name == layer.name && $0.channels == layer.channels })
      #expect(layer.isColor == was.isColor)
      if layer.isColor { #expect(zip(layer.pixels, was.pixels).allSatisfy { close($0, $1) }, "\(layer.name)") }
      // Masks and depth hold the numbers that they were given.
      if !layer.isColor { #expect(zip(layer.pixels, was.pixels).allSatisfy { one, other in (0..<layer.channels.count).allSatisfy { one[$0] == other[$0] } }, "\(layer.name)") }
    }
    // Without its name in the header the file holds other numbers than were given.
    var untold = file
    let chromaticities = try #require(untold.range(of: Data("chromaticities\0chromaticities\0".utf8)))
    untold.replaceSubrange(chromaticities.lowerBound..<chromaticities.lowerBound + 1, with: Data("x".utf8))
    let name = try #require(untold.range(of: Data("colorInteropID\0".utf8)))
    untold.replaceSubrange(name.lowerBound..<name.lowerBound + 1, with: Data("x".utf8))
    let raw = try #require(try PictureFile.layers(untold).layers.first { $0.name == "lamp" }).pixels
    #expect(zip(raw, made[1].pixels).allSatisfy { close($0, Colors.acescg.turned($1)) })
    // Its name alone says enough.
    var named = file
    named.replaceSubrange(chromaticities.lowerBound..<chromaticities.lowerBound + 1, with: Data("x".utf8))
    let lamp = try #require(try PictureFile.layers(named).layers.first { $0.name == "lamp" }).pixels
    #expect(zip(lamp, made[1].pixels).allSatisfy { close($0, $1) })
  }

  private func numbers(_ values: [Float]) -> Data { values.reduce(into: Data()) { data, value in for i in 0..<4 { data.append(UInt8(truncatingIfNeeded: value.bitPattern >> (8 * i))) } } }

  @Test func theHeaderSaysWhichColorsTheyAre() throws {
    let file = PictureFile.exr(width: 2, height: 2, light: light(4), colors: .acescg)
    let values: [Float] = [0.713, 0.293, 0.165, 0.830, 0.128, 0.044, 0.32168, 0.33767]
    #expect(file.range(of: Data("chromaticities\0chromaticities\0".utf8) + Data([32, 0, 0, 0]) + numbers(values)) != nil)
    #expect(file.range(of: Data("colorInteropID\0string\0".utf8) + Data([13, 0, 0, 0]) + Data("lin_ap1_scene".utf8)) != nil)
    let usual = PictureFile.exr(width: 2, height: 2, light: light(4))
    #expect(usual.range(of: Data("chromaticities".utf8)) == nil && usual.range(of: Data("colorInteropID".utf8)) == nil)
    #expect(PictureFile.exr(width: 2, height: 2, light: light(4), colors: .rec709) == usual)
    #expect(PictureFile.exr(width: 2, height: 2, layers: layers(4), about: notes, colors: .rec709) == PictureFile.exr(width: 2, height: 2, layers: layers(4), about: notes))
  }

  /// A file of one pixel that says these chromaticities.
  private func file(_ values: [Float], _ pixel: SIMD4<Float>) throws -> Data {
    var file = PictureFile.exr(width: 1, height: 1, light: [pixel], colors: .acescg)
    let name = try #require(file.range(of: Data("chromaticities\0chromaticities\0".utf8)))
    // The file of one pixel, which `acescg` turned: what it holds is put back as given.
    file.replaceSubrange(name.upperBound + 4..<name.upperBound + 36, with: numbers(values))
    return file
  }

  @Test(arguments: [
    [0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290],
    [0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290],
    [0.713, 0.293, 0.165, 0.830, 0.128, 0.044, 0.32168, 0.33767],
  ] as [[Float]]) func otherPrimariesAreTurnedAndAWhiteStaysWhite(_ values: [Float]) throws {
    let white = try #require(try PictureFile.layers(file(values, [0.5, 0.5, 0.5, 0])).layers.first).pixels[0]
    #expect((0..<3).allSatisfy { abs(white[$0] - 0.5) < 0.001 }, "\(white)")
    // A red of these is a redder red than that of a display.
    let held = Colors.acescg.turned([1, 0, 0, 0]), red = try #require(try PictureFile.layers(file(values, [1, 0, 0, 0])).layers.first).pixels[0]
    let turn = try #require(ColorTurn(from: values.map(Double.init), to: Colors.rec709.chromaticities)), wanted = turn(held)
    #expect((0..<3).allSatisfy { abs(red[$0] - wanted[$0]) < 0.002 } && turn([1, 0, 0, 0]).x > 1.1, "\(red), not \(wanted)")
  }

  @Test func chromaticitiesThatMakeNoSenseAreRefused() throws {
    let good: [Float] = [0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290]
    var noY = good, notFinite = good, onALine = good
    noY[1] = 0
    notFinite[4] = .nan
    onALine.replaceSubrange(0..<6, with: [0.1, 0.1, 0.2, 0.2, 0.3, 0.3])
    for bad in [noY, notFinite, onALine] {
      #expect(throws: PictureFile.Failure.self) { try PictureFile.layers(file(bad, [1, 1, 1, 0])) }
    }
  }
}
