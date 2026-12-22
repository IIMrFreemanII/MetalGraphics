import Foundation
import XCTest

@testable import MetalGraphicsRendering

/// The reader for height pictures that the system cannot open. The files were written with Blender
/// from made-up numbers, and what Blender read back from each is beside it.
final class OpenEXRTests: XCTestCase {
  private func fixture(_ name: String, _ kind: String = "exr") throws -> Data {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/OpenEXR")
    return try Data(contentsOf: folder.appendingPathComponent(name + "." + kind))
  }

  /// Every channel against what Blender read from the same file: planes in channel order, rows from the top.
  private func check(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let exr = try OpenEXR(fixture(name))
    let expected = try fixture(name, "f32").withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let pixels = exr.width * exr.height
    XCTAssertEqual(expected.count, pixels * exr.channels.count, name, file: file, line: line)
    guard expected.count == pixels * exr.channels.count else { return }
    for (index, channel) in exr.channels.enumerated() {
      let values = try exr.channel(channel)
      XCTAssertEqual(values.count, pixels, name, file: file, line: line)
      var worst: Float = 0
      for (value, wanted) in zip(values, expected[index * pixels..<(index + 1) * pixels]) {
        worst = max(worst, abs(value - wanted) / max(1, abs(wanted)))
        if !value.isFinite { worst = .infinity }
      }
      XCTAssertLessThanOrEqual(worst, 0.002, "\(name) \(channel)", file: file, line: line)
    }
  }

  func testDWA() throws {
    for packing in ["dwaa", "dwab"] {
      for type in ["half", "float"] {
        for layout in ["y", "rgb"] { try check("\(packing)_\(type)_\(layout)") }
      }
    }
  }

  /// Alpha as run lengths, unmatched and whole-number channels, a layered colour, a moved window, a chunk stored raw.
  func testDWAChannelKinds() throws {
    for name in ["dwaa_half_ya", "dwaa_mixed", "dwaa_offset", "dwaa_raw"] { try check(name) }
  }

  /// Deflated AC values, a file without channel rules, and channels marked as linear.
  func testDWAVariants() throws {
    for name in ["dwaa_deflate_y", "dwaa_legacy_ya", "dwaa_plinear_y", "dwaa_plinear_rgb"] { try check(name) }
  }

  func testLosslessPackings() throws {
    for name in ["none_half_y", "rle_half_y", "zips_half_y", "zip_half_y", "zip_float_rgb"] { try check(name) }
  }

  func testHeader() throws {
    let exr = try OpenEXR(fixture("dwaa_mixed"))
    XCTAssertEqual(exr.width, 37)
    XCTAssertEqual(exr.height, 35)
    XCTAssertEqual(exr.channels, ["A", "Z", "id", "skin.B", "skin.G", "skin.R"])
    XCTAssertEqual(exr.grey, "Z")
    XCTAssertEqual(try OpenEXR(fixture("dwaa_half_ya")).grey, "Y")
    XCTAssertEqual(try OpenEXR(fixture("dwaa_half_rgb")).grey, "R")
    XCTAssertThrowsError(try exr.channel("Y"))
  }

  /// A slice of a larger buffer does not start at index 0.
  func testDataSlice() throws {
    let whole = Data([1, 2, 3]) + (try fixture("dwaa_half_y"))
    let exr = try OpenEXR(whole.dropFirst(3))
    XCTAssertEqual(try exr.channel("Y"), try OpenEXR(fixture("dwaa_half_y")).channel("Y"))
  }

  private func message(_ data: Data) -> String {
    do {
      let exr = try OpenEXR(data)
      for channel in exr.channels { _ = try exr.channel(channel) }
      return ""
    } catch {
      return error.localizedDescription
    }
  }

  func testUnsupportedKindsAreNamed() throws {
    for (name, word) in [("piz", "PIZ"), ("pxr24", "PXR24"), ("b44", "B44"), ("tiled", "tiles"), ("parts", "several parts")] {
      let text = message(try fixture("unsupported_\(name)"))
      XCTAssert(text.contains(word), "\(name): \(text)")
    }
    var deep = try fixture("zip_half_y")
    deep[5] |= 0x08
    XCTAssert(message(deep).contains("deep data"), message(deep))
    XCTAssert(message(Data("not a picture at all".utf8)).contains("not an OpenEXR"))
    XCTAssert(message(Data()).contains("damaged"))
  }

  func testHugeSizesAreRefused() throws {
    let good = try fixture("zip_half_y")
    let key = try XCTUnwrap(good.range(of: Data("dataWindow\0box2i\0".utf8)))
    // The window's far corner: after the name, the type, the size and the near corner.
    for side: Int32 in [16383, 100_000, .max, -5] {
      var bad = good
      var corner = [side, side].map(\.littleEndian)
      bad.replaceSubrange(key.upperBound + 12..<key.upperBound + 20, with: Data(bytes: &corner, count: 8))
      XCTAssertNotEqual(message(bad), "", "\(side)")
    }
  }

  private static let damageable = [
    "dwaa_half_y", "dwab_float_rgb", "dwaa_mixed", "dwaa_half_ya", "dwaa_deflate_y", "dwaa_legacy_ya", "zip_half_y", "rle_half_y",
    "none_half_y",
  ]

  func testEveryCutOffFileThrows() throws {
    for name in Self.damageable {
      let good = try fixture(name)
      for length in stride(from: 0, to: good.count, by: 61) {
        XCTAssertNotEqual(message(good.prefix(length)), "", "\(name) cut to \(length)")
      }
      XCTAssertNotEqual(message(good.dropLast()), "", name)
    }
  }

  /// Flipped bits may go unnoticed in the pixel data; they must only never crash or hang.
  func testCorruptedFilesDoNotCrash() throws {
    var random = Seeded(state: 1)
    for name in Self.damageable {
      let good = try fixture(name)
      var refused = 0
      for round in 0..<60 {
        var bad = good
        switch round % 3 {
        case 0:
          for _ in 0..<Int.random(in: 1...8, using: &random) {
            bad[Int.random(in: 0..<bad.count, using: &random)] ^= 1 << Int.random(in: 0..<8, using: &random)
          }
        case 1:
          // A run of one value, for sizes and offsets that are huge or negative.
          let start = Int.random(in: 0..<bad.count, using: &random)
          let value: UInt8 = [0, 0x7f, 0x80, 0xff].randomElement(using: &random)!
          for i in start..<min(bad.count, start + Int.random(in: 1...16, using: &random)) { bad[i] = value }
        default:
          for i in Int.random(in: 0..<bad.count, using: &random)..<bad.count { bad[i] = .random(in: 0...255, using: &random) }
        }
        if !message(bad).isEmpty { refused += 1 }
      }
      XCTAssertGreaterThan(refused, 0, name)
    }
  }
}

/// SplitMix64, so that a failing corruption can be made again.
private struct Seeded: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }
}
