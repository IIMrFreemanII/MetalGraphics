@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import CoreText
import Foundation
import simd
import XCTest

/// The fast path past Core Text (`fastLayoutText`, docs/HotSpotsPlan.md H1.3): what it lays out
/// equals what Core Text does, field for field, over a corpus, for every face it is used with.
@MainActor
final class FastShapingTests: XCTestCase {
  // MARK: - Corpus

  /// About 2,000 dictionary words, capitalised too; numbers, dates and hex values; identifiers;
  /// a string per ASCII punctuation mark; a few non-ASCII ones.
  private static let corpus: [String] = {
    var strings: [String] = []
    let words = ((try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
    let step = max(words.count / 2000, 1)
    for index in stride(from: 0, to: words.count, by: step) {
      let word = words[index]
      strings.append(word.lowercased())
      if index % (step * 4) == 0 { strings.append(word.capitalized) }
      if index % (step * 16) == 0 { strings.append(word.uppercased()) }
    }
    for n in stride(from: 0, to: 100_000, by: 137) { strings.append("\(n)") }
    for n in stride(from: 1, to: 1_000_000, by: 7919) { strings.append(n.formatted()) }
    for n in stride(from: 0, to: 4096, by: 61) { strings.append(String(format: "0x%04X", n)) }
    for n in stride(from: 0.0, to: 100.0, by: 3.7) { strings.append(String(format: "%.2f", n)) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    for format in ["yyyy-MM-dd", "d MMM yyyy", "MMM d, yyyy", "HH:mm", "EEEE"] {
      formatter.dateFormat = format
      for day in stride(from: 0, to: 365, by: 23) {
        strings.append(formatter.string(from: Date(timeIntervalSince1970: Double(day) * 86_400 + 3_600 * 13)))
      }
    }
    strings += [
      "camelCaseName", "snake_case_name", "kMaxCount", "URLSession", "view2D", "self.size", "Int32",
      "TextLayout", "fooBar", "x1", "Hello world", "Hello ", "Mixed Case Words", "  padded  ", " ",
    ]
    for scalar in (0x21...0x7E).compactMap(Unicode.Scalar.init) where !CharacterSet.alphanumerics.contains(scalar) {
      strings += ["a\(scalar)b", "\(scalar)", "12\(scalar)34", "word\(scalar)"]
    }
    strings += ["café", "naïve", "Ünïcödé", "über straße", "€12", "5 €", "±3", "a–b", "“quoted”", "Привет", "αβγ", "→", "1 kB"]
    return strings
  }()

  /// Strings around JetBrains Mono's contextual triggers (`:` `.` `-` `=` `<` `>` `/`), then 2,000
  /// random ones from their alphabet (seeded). Each takes the fast path and equals Core Text, or
  /// goes to Core Text.
  private static let contextCorpus: [String] = {
    var strings = [
      "::", ":=", "=:", "..", "...", ".=", "..<", "x:", "a.b", "1.5", "12:30", "0: 1", "12: 345", "-->", "<-", "://",
      "a::b", "1..2", "v1.2.3", ":)", ".:", "www.example.com", "a: b", "key: value", "3.14159", "10:20:30", "a...b",
      "x = y", "<=>", "=>", "->", "a-b", "-", ":", ".", " : ", "ab: cd.ef",
    ]
    var generator = SplitMix64(seed: 0x5EED)
    let alphabet = Array("0123456789 :.-=<>/abcxyz")
    for _ in 0..<2000 {
      let length = 1 + Int(generator.next() % 12)
      strings.append(String((0..<length).map { _ in alphabet[Int(generator.next() % UInt64(alphabet.count))] }))
    }
    return strings
  }()

  private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
      self.state &+= 0x9E37_79B9_7F4A_7C15
      var z = self.state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  private struct Face {
    let name: String
    let font: TextFont
    let sanFrancisco: Bool
  }

  private static let faces: [Face] = {
    var faces: [Face] = []
    for weight in [TextFont.Weight.regular, .medium, .semibold, .bold] {
      faces.append(Face(name: "JetBrains Mono \(weight)", font: .system(size: 13, weight: weight), sanFrancisco: false))
      faces.append(Face(name: "JetBrains Mono \(weight) italic", font: .system(size: 13, weight: weight).italic(), sanFrancisco: false))
    }
    faces.append(Face(name: "JetBrains Mono monospaced digits", font: TextFont.system(size: 13).monospacedDigit(), sanFrancisco: false))
    faces.append(Face(name: "SF serif 14", font: .system(size: 14, design: .serif), sanFrancisco: false))
    faces.append(Face(name: "SF 13", font: .system(size: 13), sanFrancisco: true))
    faces.append(Face(name: "SF 28 bold", font: .system(size: 28, weight: .bold), sanFrancisco: true))
    return faces
  }()

  private func withSystemFamily<T>(_ sanFrancisco: Bool, _ body: () -> T) -> T {
    let old = TextFont.systemFamily
    TextFont.systemFamily = sanFrancisco ? .sanFrancisco : .jetBrainsMono
    defer { TextFont.systemFamily = old }
    return body()
  }

  // MARK: - Comparing

  /// Core Text's layout: the fast path switched off.
  private func slow(_ runs: [TextRunInput], _ paragraph: TextParagraph = TextParagraph(), _ maxSize: float2?, keepsFirstLine: Bool = true) -> TextLayout {
    let state = CoreThreadState.current.fastShaping
    state.isEnabled = false
    defer { state.isEnabled = true }
    return layoutText(runs: runs, paragraph: paragraph, maxSize: maxSize, keepsFirstLine: keepsFirstLine)
  }

  private func fast(_ runs: [TextRunInput], _ paragraph: TextParagraph = TextParagraph(), _ maxSize: float2?, keepsFirstLine: Bool = true) -> FastShapingResult {
    fastLayoutText(runs: runs, paragraph: paragraph, maxSize: maxSize ?? float2(repeating: .greatestFiniteMagnitude), keepsFirstLine: keepsFirstLine)
  }

  /// The first field that differs, or nil.
  private func difference(_ a: TextLayout, _ b: TextLayout) -> String? {
    func near(_ x: Float, _ y: Float) -> Bool { abs(x - y) <= 1e-4 }
    func near(_ x: float2, _ y: float2) -> Bool { near(x.x, y.x) && near(x.y, y.y) }
    guard near(a.size, b.size) else { return "size \(a.size) \(b.size)" }
    guard a.isTruncated == b.isTruncated, a.fontScale == b.fontScale else { return "truncation or scale" }
    guard a.lines.count == b.lines.count else { return "lines \(a.lines.count) \(b.lines.count)" }
    for (l, m) in zip(a.lines, b.lines) {
      guard near(l.top, m.top), near(l.baseline, m.baseline), near(l.x, m.x), near(l.width, m.width) else {
        return "line \(l.top) \(l.baseline) \(l.x) \(l.width) / \(m.top) \(m.baseline) \(m.x) \(m.width)"
      }
      guard l.glyphs.count == m.glyphs.count else { return "glyphs \(l.glyphs.count) \(m.glyphs.count)" }
      for (index, (g, h)) in zip(l.glyphs, m.glyphs).enumerated() {
        // A glyph's atlas region names it: equal regions, equal glyph ids.
        guard g.metrics.uvMin == h.metrics.uvMin, g.metrics.uvMax == h.metrics.uvMax,
              g.metrics.boundsMin == h.metrics.boundsMin, g.metrics.boundsMax == h.metrics.boundsMax,
              g.metrics.hasOutline == h.metrics.hasOutline
        else { return "glyph \(index) differs" }
        guard near(g.origin, h.origin), g.emSize == h.emSize, g.run == h.run else {
          return "glyph \(index) at \(g.origin) \(h.origin) em \(g.emSize) \(h.emSize) run \(g.run) \(h.run)"
        }
      }
      guard l.decorations.count == m.decorations.count else { return "decorations" }
      for (d, e) in zip(l.decorations, m.decorations) {
        guard near(d.origin, e.origin), near(d.size, e.size), d.run == e.run, d.isStrikethrough == e.isStrikethrough else {
          return "decoration \(d.origin) \(d.size) / \(e.origin) \(e.size)"
        }
      }
    }
    return nil
  }

  // MARK: - Tests

  func testTheFastPathEqualsCoreTextOverTheCorpusForEveryFace() {
    var report: [String] = []
    for face in Self.faces {
      let (taken, strictlyTaken, total, contextTaken) = self.withSystemFamily(face.sanFrancisco) { () -> (Int, Int, Int, Int) in
        var taken = 0
        var contextTaken = 0
        // What the path would take if every lookup counted, opt-in features' too.
        var strictlyTaken = 0
        let ctFont = FontManager.shared.face(for: face.font).font
        let strict = FastShapingTriggers.make(font: ctFont, excludingOptInFeatures: false)
        for (position, string) in (Self.corpus + Self.contextCorpus).enumerated() {
          let inCorpus = position < Self.corpus.count
          let runs = [TextRunInput(string: string, style: TextRunStyle(font: face.font))]
          let expected = self.slow(runs, TextParagraph(), nil)
          switch self.fast(runs, TextParagraph(), nil) {
          case .layout(let layout):
            if inCorpus { taken += 1 } else { contextTaken += 1 }
            let characters = Array(string.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            CTFontGetGlyphsForCharacters(ctFont, characters, &glyphs, characters.count)
            if inCorpus, !glyphs.contains(where: strict.contains) { strictlyTaken += 1 }
            if let difference = self.difference(layout, expected) {
              XCTFail("\(face.name) \"\(string)\": \(difference)")
            }
            // At its own width, a point narrower, a point wider; centred; and cut by a height.
            for width in [expected.size.x, expected.size.x + 1, expected.size.x - 1] {
              let paragraph = TextParagraph(alignment: .center)
              let maxSize = float2(width, .infinity)
              if case .layout(let atWidth) = self.fast(runs, paragraph, maxSize),
                 let difference = self.difference(atWidth, self.slow(runs, paragraph, maxSize)) {
                XCTFail("\(face.name) \"\(string)\" at \(width): \(difference)")
              }
            }
            for keeps in [true, false] {
              let maxSize = float2(.infinity, 4)
              if case .layout(let cut) = self.fast(runs, TextParagraph(), maxSize, keepsFirstLine: keeps),
                 let difference = self.difference(cut, self.slow(runs, TextParagraph(), maxSize, keepsFirstLine: keeps)) {
                XCTFail("\(face.name) \"\(string)\" cut, keeps \(keeps): \(difference)")
              }
            }
          case .ineligible, .tooWide:
            // Declined: `layoutText` takes Core Text, so it equals it.
            let layout = layoutText(runs: runs, paragraph: TextParagraph(), maxSize: nil, keepsFirstLine: true)
            XCTAssertNil(self.difference(layout, expected), "\(face.name) \"\(string)\" declined")
          }
        }
        return (taken, strictlyTaken, Self.corpus.count, contextTaken)
      }
      report.append("\(face.name): \(taken) of \(total) (\(taken * 100 / max(total, 1)) %); every lookup counted: \(strictlyTaken) (\(strictlyTaken * 100 / max(total, 1)) %); contextual corpus: \(contextTaken) of \(Self.contextCorpus.count)")
    }
    print("FAST SHAPING share of the corpus:\n  " + report.joined(separator: "\n  "))
  }

  /// A label whose only triggers are contextual takes the fast path when no rule matches there.
  func testLabelsWithContextualTriggersTakeTheFastPathWhenNoRuleMatches() {
    let font = TextFont.system(size: 13)
    let ctFont = FontManager.shared.face(for: font).font
    let triggers = FontManager.shared.fastShapingTriggers(for: ctFont)
    var fast: [String] = []
    var slowOnes: [String] = []
    for string in ["12: 345", "0: 1", "1.5", "12:30", "v1.2.3", "a.b", "x: y", "3.14", "::", "...", "->", "www.example.com"] {
      let runs = [TextRunInput(string: string, style: TextRunStyle(font: font))]
      if case .layout = self.fast(runs, TextParagraph(), nil) { fast.append(string) } else { slowOnes.append(string) }
    }
    for string in ["12: 345", "0: 1", "1.5"] {
      XCTAssertTrue(fast.contains(string), "\(string.debugDescription) takes the fast path")
    }
    for string in ["::", "...", "->"] {
      XCTAssertTrue(slowOnes.contains(string), "\(string.debugDescription) goes to Core Text")
    }
    var ascii: [String] = []
    var conditional: [String] = []
    var unconditional: [String] = []
    for code in 0x20...0x7E {
      var glyph = CGGlyph(0)
      var unit = UniChar(code)
      CTFontGetGlyphsForCharacters(ctFont, &unit, &glyph, 1)
      guard triggers.contains(glyph) else { continue }
      ascii.append(String(UnicodeScalar(UInt8(code))))
      if triggers.containsUnconditional(glyph) { unconditional.append(String(UnicodeScalar(UInt8(code)))) } else { conditional.append(String(UnicodeScalar(UInt8(code)))) }
    }
    print("FAST SHAPING JetBrains Mono: \(triggers.count) trigger glyphs, \(triggers.unconditionalCount) unconditional, \(triggers.count - triggers.unconditionalCount) conditional; \(triggers.contextRuleCount) rules; ASCII conditional \(conditional.joined()) unconditional \(unconditional.joined()); fast: \(fast) core text: \(slowOnes)")
    XCTAssertFalse(conditional.isEmpty, "some ASCII glyphs are conditional")
  }

  func testRunsInSeveralStylesEqualCoreText() {
    let body = TextFont.system(size: 13)
    let cases: [[TextRunInput]] = [
      [TextRunInput(string: "Hello ", style: TextRunStyle(font: body)),
       TextRunInput(string: "bold world", style: TextRunStyle(font: .system(size: 15, weight: .bold), underline: true))],
      [TextRunInput(string: "upper", style: TextRunStyle(font: body, baselineOffset: 3, strikethrough: true)),
       TextRunInput(string: "", style: TextRunStyle(font: .system(size: 20))),
       TextRunInput(string: " lower", style: TextRunStyle(font: .system(size: 11), baselineOffset: -2, underline: true))],
      [TextRunInput(string: "under", style: TextRunStyle(font: body, underline: true)),
       TextRunInput(string: "lens ", style: TextRunStyle(font: body, underline: true, strikethrough: true))],
    ]
    for runs in cases {
      for alignment in [TextAlignment.leading, .center, .trailing] {
        let paragraph = TextParagraph(alignment: alignment)
        guard case .layout(let layout) = self.fast(runs, paragraph, float2(300, .infinity)) else {
          return XCTFail("\(runs.map(\.string)) takes the fast path")
        }
        XCTAssertNil(self.difference(layout, self.slow(runs, paragraph, float2(300, .infinity))), "\(runs.map(\.string))")
      }
    }
    // Kerning or tracking is Core Text's to apply.
    for style in [TextRunStyle(font: body, kerning: 1), TextRunStyle(font: body, tracking: 1)] {
      guard case .ineligible = self.fast([TextRunInput(string: "Hello", style: style)], TextParagraph(), nil) else {
        return XCTFail("kerning and tracking decline")
      }
    }
  }

  func testOperatorsAndOtherSubstitutionsDeclineInJetBrainsMono() {
    let font = TextFont.system(size: 13)
    XCTAssertTrue(FontManager.shared.fastShapingTriggers(for: FontManager.shared.face(for: font).font).isEligible)
    var report: [String] = []
    for string in ["->", "!=", "==", "www", "0xFF", "a\tb", "one\ntwo", "fi\u{301}", "日本", "😀", "שלום", "a\u{2044}b", ""] {
      let runs = [TextRunInput(string: string, style: TextRunStyle(font: font))]
      let declined: Bool
      if case .layout(let layout) = self.fast(runs, TextParagraph(), nil) {
        declined = false
        // Taken only when Core Text draws it as its characters.
        XCTAssertNil(self.difference(layout, self.slow(runs, TextParagraph(), nil)), string)
      } else {
        declined = true
      }
      report.append("\(string.debugDescription) \(declined ? "declines" : "takes the fast path")")
      if ["->", "!=", "==", "a\tb", "one\ntwo", "fi\u{301}", "日本", "😀", "שלום", "a\u{2044}b", ""].contains(string) {
        XCTAssertTrue(declined, "\(string.debugDescription) declines")
      }
    }
    print("FAST SHAPING substitutions: " + report.joined(separator: ", "))
  }

  func testAFastPathTextNeverMakesAShapingSource() {
    let thread = CoreThreadState.current
    let before = thread.shapingSourcesMade
    let text = Text("Total 42 MB")
    for proposal in [ProposedSize(width: nil, height: nil), ProposedSize(width: 500, height: nil), ProposedSize(width: 500, height: 5)] {
      _ = text.sizeThatFits(proposal)
      _ = text.calcSize(proposal)
    }
    _ = layoutText(runs: [TextRunInput(string: "Another 17", style: TextRunStyle(font: .body))], paragraph: TextParagraph(), maxSize: nil, keepsFirstLine: true)
    XCTAssertEqual(thread.shapingSourcesMade, before, "no attributed string, no typesetter")

    // One that wraps makes its source once.
    _ = text.sizeThatFits(ProposedSize(width: 40, height: nil))
    XCTAssertEqual(thread.shapingSourcesMade, before + 1)
    let ligature = Text("a -> b")
    _ = ligature.sizeThatFits(ProposedSize(width: nil, height: nil))
    XCTAssertEqual(thread.shapingSourcesMade, before + 2)
  }

  func testATableThatDoesNotParseMakesTheFaceIneligible() {
    // A face with a legacy `kern` table or AAT shaping is Core Text's; JetBrains Mono is not.
    let face = FontManager.shared.face(for: .system(size: 13))
    let strict = FastShapingTriggers.make(font: face.font, excludingOptInFeatures: false)
    let usual = FastShapingTriggers.make(font: face.font)
    XCTAssertTrue(strict.isEligible && usual.isEligible)
    XCTAssertGreaterThan(strict.count, usual.count, "every lookup counts more glyphs than those that fire")
    XCTAssertFalse(FastShapingTriggers.ineligible.isEligible)
  }

  // MARK: - Micro-measure

  /// Shapes 4,000 distinct short labels with the fast path on and off. A release build with
  /// `PRINT_BUDGETS=1` prints µs per label.
  func testShapingDistinctLabelsWithAndWithoutTheFastPath() {
    guard ProcessInfo.processInfo.environment["PRINT_BUDGETS"] == "1" else { return }
    let words = Self.corpus.filter { $0.count >= 2 && $0.allSatisfy { $0.isLetter } }
    var labels: [String] = []
    var n = 0
    while labels.count < 4000 {
      labels.append(n.isMultiple(of: 2) ? words[n / 2 % words.count] + " \(n)" : "\(n * 37)")
      n += 1
    }
    let font = TextFont.body
    func pass(_ suffix: String, _ labels: [String] = labels) -> Double {
      CoreThreadState.current.shapingCache = ShapingCache()
      let start = DispatchTime.now().uptimeNanoseconds
      for label in labels {
        _ = layoutText(runs: [TextRunInput(string: label + suffix, style: TextRunStyle(font: font))], paragraph: TextParagraph(), maxSize: nil, keepsFirstLine: true)
      }
      return Double(DispatchTime.now().uptimeNanoseconds - start) / 1000 / Double(labels.count)
    }
    let state = CoreThreadState.current.fastShaping
    _ = pass("")  // bakes the glyphs
    state.isEnabled = false
    let off = pass("")
    state.isEnabled = true
    let on = pass("")
    let plain = labels.filter {
      if case .layout = self.fast([TextRunInput(string: $0, style: TextRunStyle(font: font))], TextParagraph(), nil) { return true }
      return false
    }
    state.isEnabled = false
    let plainOff = pass("", plain)
    state.isEnabled = true
    let plainOn = pass("", plain)
    print(String(format: "FAST SHAPING %d labels: on %.2f µs/label, off %.2f µs/label (%d took the fast path: on %.2f, off %.2f µs/label)", labels.count, on, off, plain.count, plainOn, plainOff))
  }
}
