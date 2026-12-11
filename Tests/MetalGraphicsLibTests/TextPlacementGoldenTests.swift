@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import Foundation
import simd
import XCTest

/// `ParagraphShaper.place` held to what it laid out before it read runs as CFArrays, took face
/// keys once per paragraph and metrics from per-thread tables: a digest of every value of a set
/// of layouts (lines, glyph origins and bounds, decorations, sizes), taken from that code.
/// Atlas uvs are left out: they depend on the order glyphs were baked in. Fallback fonts and
/// the system's metrics decide some values, so the digests belong to the machine they were taken on
/// (macOS 27, JetBrains Mono bundled); `TEXT_GOLDEN_PRINT=1` prints them anew.
@MainActor
final class TextPlacementGoldenTests: XCTestCase {
  private static let sample = "The quick brown fox jumps over the lazy dog, again and again, until it tires. fi ffl -> != 0123456789"

  private func describe(_ layout: TextLayout) -> String {
    func f(_ value: Float) -> String { String(format: "%.3f", value) }
    var out = "size \(f(layout.size.x)) \(f(layout.size.y)) scale \(f(layout.fontScale)) cut \(layout.isTruncated)\n"
    for line in layout.lines {
      out += "L top \(f(line.top)) base \(f(line.baseline)) x \(f(line.x)) w \(f(line.width)) g \(line.glyphs.count)\n"
      for g in line.glyphs {
        out += "G \(f(g.origin.x)) \(f(g.origin.y)) em \(f(g.emSize)) run \(g.run) "
        out += "b \(f(g.metrics.boundsMin.x)) \(f(g.metrics.boundsMin.y)) \(f(g.metrics.boundsMax.x)) \(f(g.metrics.boundsMax.y))\n"
      }
      for d in line.decorations {
        out += "D \(f(d.origin.x)) \(f(d.origin.y)) \(f(d.size.x)) \(f(d.size.y)) run \(d.run) \(d.isStrikethrough)\n"
      }
    }
    return out
  }

  private func digest(_ text: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
      hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
    }
    return String(hash, radix: 16)
  }

  private func cases() -> [(name: String, layout: TextLayout)] {
    let body = TextFont.body
    let bold = TextFont.system(size: 15, weight: .bold)
    let plain = [TextRunInput(string: Self.sample, style: TextRunStyle(font: body))]
    let mixed = [
      TextRunInput(string: "Hello ", style: TextRunStyle(font: body)),
      TextRunInput(string: "bold world", style: TextRunStyle(font: bold, kerning: 0.5, underline: true)),
      TextRunInput(string: " and struck, raised text that goes on a while", style: TextRunStyle(font: body, baselineOffset: 3, strikethrough: true)),
    ]
    let fallback = [TextRunInput(string: "Mixed é 日本語 😀 العربية text", style: TextRunStyle(font: body))]
    let sanFrancisco = [TextRunInput(string: Self.sample, style: TextRunStyle(font: .system(size: 14, design: .serif)))]
    var result: [(String, TextLayout)] = []
    for (name, runs) in [("plain", plain), ("mixed", mixed), ("fallback", fallback), ("serif", sanFrancisco)] {
      for width: Float in [.infinity, 300, 120, 40] {
        for alignment in [TextAlignment.leading, .center, .trailing] {
          let layout = layoutText(
            runs: runs, paragraph: TextParagraph(alignment: alignment), maxSize: float2(width, .infinity), keepsFirstLine: true
          )
          result.append(("\(name) w\(width) \(alignment)", layout))
        }
      }
    }
    for truncation in [TextTruncationMode.tail, .head, .middle] {
      result.append(("limit \(truncation)", layoutText(
        runs: plain, paragraph: TextParagraph(lineLimit: 2, truncation: truncation, lineSpacing: 2),
        maxSize: float2(160, .infinity), keepsFirstLine: true
      )))
    }
    result.append(("shrunk", layoutText(
      runs: plain, paragraph: TextParagraph(lineLimit: 1, minimumScaleFactor: 0.5), maxSize: float2(300, 30), keepsFirstLine: true
    )))
    result.append(("newline", layoutText(
      runs: [TextRunInput(string: "one\ntwo\n", style: TextRunStyle(font: body))], paragraph: TextParagraph(),
      maxSize: float2(100, .infinity), keepsFirstLine: true
    )))
    result.append(("empty", layoutText(
      runs: [TextRunInput(string: "", style: TextRunStyle(font: body))], paragraph: TextParagraph(),
      maxSize: float2(100, .infinity), keepsFirstLine: true
    )))
    return result
  }

  func testLayoutsMatchTheOnesTakenBeforeThePlacementChanges() {
    let digests = Dictionary(uniqueKeysWithValues: self.cases().map { ($0.name, self.digest(self.describe($0.layout))) })
    if ProcessInfo.processInfo.environment["TEXT_GOLDEN_PRINT"] != nil {
      for name in digests.keys.sorted() { print("GOLDEN \"\(name)\": \"\(digests[name]!)\",") }
    }
    for (name, expected) in Self.expected {
      XCTAssertEqual(digests[name], expected, name)
    }
    XCTAssertEqual(digests.count, Self.expected.count, "every case has a digest")
  }

  private static let expected: [String: String] = [
    "empty": "7b955ee9511eef01",
    "fallback w120.0 center": "45298705d94ab729",
    "fallback w120.0 leading": "449a6ce7f922a20a",
    "fallback w120.0 trailing": "93e44dbb7bbb2ef",
    "fallback w300.0 center": "2c9fdc2239194c49",
    "fallback w300.0 leading": "2c9fdc2239194c49",
    "fallback w300.0 trailing": "2c9fdc2239194c49",
    "fallback w40.0 center": "b9b315e96384fce4",
    "fallback w40.0 leading": "fd6911e1e2477d84",
    "fallback w40.0 trailing": "35e7fe91f9e78b5",
    "fallback winf center": "2c9fdc2239194c49",
    "fallback winf leading": "2c9fdc2239194c49",
    "fallback winf trailing": "2c9fdc2239194c49",
    "limit head": "5c8ba32f23f505b0",
    "limit middle": "65b9f976af97aeda",
    "limit tail": "b77593ccd40eaec5",
    "mixed w120.0 center": "8f49c1ec5e759949",
    "mixed w120.0 leading": "3f304f87071f3eb9",
    "mixed w120.0 trailing": "cd62feb1ca9790bb",
    "mixed w300.0 center": "afaa93f28f8d6f24",
    "mixed w300.0 leading": "ba30e7dee89dabfc",
    "mixed w300.0 trailing": "79e8c365f94f55f4",
    "mixed w40.0 center": "916a6313a094bf17",
    "mixed w40.0 leading": "47bdc76c3d664dc2",
    "mixed w40.0 trailing": "58c1a6eed393e7c5",
    "mixed winf center": "9f48341dcc0475b8",
    "mixed winf leading": "9f48341dcc0475b8",
    "mixed winf trailing": "9f48341dcc0475b8",
    "newline": "e39967575057d2d6",
    "plain w120.0 center": "98d17ae8b298c7a4",
    "plain w120.0 leading": "2e6511bf8aca5294",
    "plain w120.0 trailing": "40bf5a9457222494",
    "plain w300.0 center": "14da3611b01085fc",
    "plain w300.0 leading": "add2096e22841471",
    "plain w300.0 trailing": "52b11fff35e67e3a",
    "plain w40.0 center": "a5424fafe7c18c3b",
    "plain w40.0 leading": "a97a4c496163d1ed",
    "plain w40.0 trailing": "7ad5ce5546942b64",
    "plain winf center": "4ff8d6c09d94fc89",
    "plain winf leading": "4ff8d6c09d94fc89",
    "plain winf trailing": "4ff8d6c09d94fc89",
    "serif w120.0 center": "80e1282fffefde7b",
    "serif w120.0 leading": "cfe72803f6a0507f",
    "serif w120.0 trailing": "3a9a4b72e87ec64b",
    "serif w300.0 center": "29e31cc38bbb1bd8",
    "serif w300.0 leading": "ee4fd1e7fe9bd271",
    "serif w300.0 trailing": "dd6e028cf069ddef",
    "serif w40.0 center": "386b4c0014a4f393",
    "serif w40.0 leading": "1247e0129c75abec",
    "serif w40.0 trailing": "3871e8eef820c112",
    "serif winf center": "897519b7904b3d58",
    "serif winf leading": "897519b7904b3d58",
    "serif winf trailing": "897519b7904b3d58",
    "shrunk": "c3da82d84b17fded",
  ]
}
