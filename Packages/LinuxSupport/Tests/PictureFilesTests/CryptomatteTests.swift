import Foundation
@testable import PictureFiles
import Testing

@Suite struct CryptomatteTests {
  @Test func theNumbersOfNames() {
    // MurmurHash3_x86_32 with seed 0; that of nothing is 0, whose exponent is turned.
    #expect(Cryptomatte.number("") == 0x0080_0000)
    #expect(Cryptomatte.number("hello") == 0x248b_fa47)
    #expect(Cryptomatte.number("hello, world") == 0x149b_bb7f)
    #expect(Cryptomatte.number("The quick brown fox jumps over the lazy dog") == 0x2e4f_f723)
    for i in 0..<5000 {
      let exponent = Cryptomatte.number("thing \(i)") >> 23 & 255
      #expect(exponent != 0 && exponent != 255)
    }
  }

  /// The pairs of number and cover that a pixel holds, in the order of their ranks.
  private func ranks(_ layers: [PictureFile.Layer], _ point: Int) -> [(UInt32, Float)] {
    layers.flatMap { layer in
      let pixel = layer.pixels[point]
      return [(pixel.x.bitPattern, pixel.y), (pixel.z.bitPattern, pixel.w)]
    }
  }

  @Test func theMostCoveredComesFirstAndOnlySixStay() {
    let names = (1...8).map { "thing \($0)" }
    // Seven things, thing k in k samples, out of order.
    let seen: [SIMD2<UInt32>] = [3, 7, 1, 5, 2, 6, 4].map { SIMD2($0, $0) }
    let made = Cryptomatte.layers("CryptoObject", seen: seen, slots: 7, samples: [28], names: names)
    #expect(made.layers.map(\.name) == ["CryptoObject00", "CryptoObject01", "CryptoObject02"])
    #expect(made.layers.allSatisfy { $0.isFine && $0.channels == "RGBA" })
    let found = ranks(made.layers, 0)
    #expect(found.map(\.0) == [7, 6, 5, 4, 3, 2].map { Cryptomatte.number("thing \($0)") })
    #expect(found.map(\.1) == [7, 6, 5, 4, 3, 2].map { Float($0) / 28 })
  }

  @Test func equalOnesGoByTheirNumber() {
    let names = ["a", "b", "c"]
    let made = Cryptomatte.layers("K", seen: [SIMD2(1, 2), SIMD2(2, 2), SIMD2(3, 2)], slots: 3, samples: [6], names: names)
    #expect(ranks(made.layers, 0).prefix(3).map(\.0) == names.map(Cryptomatte.number).sorted())
  }

  @Test func slotsOfOneNameAreAddedAndNamelessAndEmptyOnesLeftOut() {
    // Things 1 and 3 have one name, thing 2 has none. The second pixel has no samples, the third only empty slots.
    let seen: [SIMD2<UInt32>] = [
      SIMD2(1, 1), SIMD2(2, 4), SIMD2(3, 2), SIMD2(1, 1),
      SIMD2(1, 3), .zero, .zero, .zero,
      .zero, .zero, .zero, .zero,
    ]
    let made = Cryptomatte.layers("K", seen: seen, slots: 4, samples: [8, 0, 8], names: ["a", nil, "a"])
    let first = ranks(made.layers, 0)
    #expect(first[0] == (Cryptomatte.number("a"), 0.5))
    #expect(first.dropFirst().allSatisfy { $0 == (0, 0) })
    for point in [1, 2] { #expect(ranks(made.layers, point).allSatisfy { $0 == (0, 0) }) }
  }

  @Test func manyPixelsAreAllThere() {
    let count = 10_000
    let seen = (0..<count).map { SIMD2<UInt32>(UInt32($0 % 3 + 1), 2) }
    let made = Cryptomatte.layers("K", seen: seen, slots: 1, samples: [UInt32](repeating: 2, count: count), names: ["a", "b", "c"])
    for point in 0..<count { #expect(ranks(made.layers, point)[0] == (Cryptomatte.number(["a", "b", "c"][point % 3]), 1)) }
  }

  @Test func theHeaderTellsTheNames() throws {
    let names = ["b \"quoted\" \\ and\nmore\u{1}", "Ärger", nil, "b \"quoted\" \\ and\nmore\u{1}"]
    let made = Cryptomatte.layers("CryptoObject", seen: [.zero], slots: 1, samples: [1], names: names)
    let hex = String(Cryptomatte.number("CryptoObject"), radix: 16)
    let key = "cryptomatte/" + String((String(repeating: "0", count: 8 - hex.count) + hex).prefix(7)) + "/"
    #expect(Set(made.about.keys) == Set(["name", "hash", "conversion", "manifest"].map { key + $0 }))
    #expect(made.about[key + "name"] == "CryptoObject")
    #expect(made.about[key + "hash"] == "MurmurHash3_32")
    #expect(made.about[key + "conversion"] == "uint32_to_float32")

    let manifest = try #require(made.about[key + "manifest"])
    let read = try #require(try JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? [String: String])
    #expect(read.count == 2)
    for name in names.compactMap({ $0 }) { #expect(try UInt32(#require(read[name]), radix: 16) == Cryptomatte.number(name)) }
    #expect(manifest.hasPrefix("{\"b \\\"quoted\\\" \\\\ and\\nmore\\u0001\":\""))
    #expect(manifest.contains(",\"Ärger\":\""))
    #expect(read.values.allSatisfy { $0.count == 8 && $0 == $0.lowercased() })
  }
}
