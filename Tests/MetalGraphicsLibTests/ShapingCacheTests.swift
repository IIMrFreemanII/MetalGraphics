@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import CoreText
import Foundation
import simd
import XCTest

/// The per-thread shaping cache, the glyph tables and the reuse of lines across widths that break
/// alike (`docs/HotSpotsPlan.md`, H1 and H4).
@MainActor
final class ShapingCacheTests: XCTestCase {
  private func runs(
    _ string: String = "Shaped once", font: TextFont = .body, kerning: Float = 0, tracking: Float = 0,
    baselineOffset: Float = 0, underline: Bool = false, strikethrough: Bool = false
  ) -> [TextRunInput] {
    [TextRunInput(string: string, style: TextRunStyle(
      font: font, kerning: kerning, tracking: tracking, baselineOffset: baselineOffset,
      underline: underline, strikethrough: strikethrough
    ))]
  }

  // MARK: - Runs set as one stretch

  /// Neighbouring runs that shape alike are one stretch of the typesetter's string (a code
  /// block's tokens differ only in colour), and every glyph still gets the run its character is
  /// in; a decorated run, or one in another font, is a stretch of its own.
  func testRunsThatShapeAlikeAreOneStretchAndEachGlyphKeepsItsRun() throws {
    let plain = TextRunStyle(font: .body)
    var bold = TextFont.body
    bold.weight = .bold
    let pieces: [(String, TextRunStyle)] = [
      ("let", plain), (" ", plain), ("", plain), ("value", plain), (" = ", plain),
      ("link", TextRunStyle(font: .body, underline: true)), (" ", plain), ("Bold", TextRunStyle(font: bold)), ("(1)", plain), ("é", plain),
    ]
    let runs = pieces.map { TextRunInput(string: $0.0, style: $0.1) }
    let source = try XCTUnwrap(ShapingSource(runs: runs, scale: 1))
    XCTAssertFalse(source.runStarts.isEmpty, "runs were merged")
    // Stretches: "let value = ", "link", " ", "Bold", "(1)é".
    var stretches = 0
    source.string.enumerateAttribute(runAttribute, in: NSRange(location: 0, length: source.string.length)) { _, _, _ in stretches += 1 }
    XCTAssertEqual(stretches, 5)
    let layout = layoutText(runs: runs, paragraph: TextParagraph(), maxSize: nil, keepsFirstLine: true, source: source)
    var offsets: [Int] = []
    var offset = 0
    for piece in pieces {
      offsets.append(offset)
      offset += piece.0.utf16.count
    }
    let glyphs = layout.lines.flatMap(\.glyphs)
    XCTAssertFalse(glyphs.isEmpty)
    for glyph in glyphs {
      let cluster = Int(glyph.cluster)
      let expected = offsets.indices.last { offsets[$0] <= cluster && !pieces[$0].0.isEmpty }!
      XCTAssertEqual(Int(glyph.run), expected, "the glyph at \(cluster) is run \(expected)'s")
    }
    XCTAssertEqual(ShapingSource(runs: [runs[0]], scale: 1)?.runStarts.isEmpty, true, "a single run needs no table")
  }

  // MARK: - Glyph tables

  func testMetricsFromTheTablesEqualTheSharedPath() {
    let sample = "The quick brown fox, 0123 -> é ffi"
    for font in [TextFont.body, TextFont.system(size: 14, design: .serif)] {
      let face = FontManager.shared.face(for: font)
      let ctFont = face.font
      let key = FontManager.shared.faceKey(for: ctFont, oblique: face.oblique)
      var glyphs = [CGGlyph](repeating: 0, count: sample.utf16.count)
      let characters = Array(sample.utf16)
      XCTAssertTrue(CTFontGetGlyphsForCharacters(ctFont, characters, &glyphs, characters.count))

      // This thread's tables, filled by the first call and read by the second.
      let first = glyphs.map { FontManager.shared.glyphMetrics(face: key, font: ctFont, glyph: $0, oblique: face.oblique) }
      let second = glyphs.map { FontManager.shared.glyphMetrics(face: key, font: ctFont, glyph: $0, oblique: face.oblique) }
      // Another thread's tables start empty: its values come from the shared dictionary.
      var other: [GlyphMetrics] = []
      let done = expectation(description: "other thread")
      Thread.detachNewThread {
        other = glyphs.map { FontManager.shared.glyphMetrics(face: key, font: ctFont, glyph: $0, oblique: face.oblique) }
        done.fulfill()
      }
      wait(for: [done], timeout: 10)
      for index in glyphs.indices {
        for metrics in [second[index], other[index]] {
          XCTAssertEqual(metrics.boundsMin, first[index].boundsMin)
          XCTAssertEqual(metrics.boundsMax, first[index].boundsMax)
          XCTAssertEqual(metrics.uvMin, first[index].uvMin)
          XCTAssertEqual(metrics.uvMax, first[index].uvMax)
          XCTAssertEqual(metrics.hasOutline, first[index].hasOutline)
        }
      }
      XCTAssertTrue(first.contains { $0.hasOutline })
    }
  }

  func testTheTablesKeepUnresolvedSlotsApart() {
    let tables = GlyphTables()
    XCTAssertNil(tables.metrics(face: 3, glyph: 7))
    var empty = GlyphMetrics()
    empty.hasOutline = false
    tables.store(empty, face: 3, glyph: 7)
    XCTAssertNotNil(tables.metrics(face: 3, glyph: 7), "a glyph with no outline is resolved too")
    XCTAssertNil(tables.metrics(face: 3, glyph: 8))
    XCTAssertNil(tables.metrics(face: 2, glyph: 7))
    XCTAssertNil(tables.metrics(face: 3, glyph: 65535))
    XCTAssertNil(tables.metrics(face: 99, glyph: 7))
  }

  // MARK: - Shaping cache

  func testEqualRunsShareASourceAndAnyDifferentFieldMakesAnother() {
    var cache = ShapingCache()
    let base = cache.source(runs: self.runs(), scale: 1)!
    XCTAssertTrue(cache.source(runs: self.runs(), scale: 1)! === base)
    XCTAssertEqual(cache.count, 1)

    let variants: [([TextRunInput], Float)] = [
      (self.runs("Shaped twice"), 1),
      (self.runs(font: .headline), 1),
      (self.runs(font: .system(size: 21)), 1),
      (self.runs(kerning: 0.5), 1),
      (self.runs(tracking: 0.5), 1),
      (self.runs(baselineOffset: 2), 1),
      (self.runs(underline: true), 1),
      (self.runs(strikethrough: true), 1),
      (self.runs(), 0.5),
      (self.runs() + self.runs(" more"), 1),
    ]
    var seen = [base]
    for (runs, scale) in variants {
      let source = cache.source(runs: runs, scale: scale)!
      XCTAssertFalse(seen.contains { $0 === source })
      XCTAssertTrue(source.matches(runs, scale: scale))
      seen.append(source)
    }
    XCTAssertTrue(cache.source(runs: self.runs(), scale: 1)! === base, "still there")
  }

  func testTheLeastRecentlyUsedEntryGoesFirstAtCapacity() {
    var cache = ShapingCache(capacity: 3)
    let a = cache.source(runs: self.runs("a"), scale: 1)!
    let b = cache.source(runs: self.runs("b"), scale: 1)!
    let c = cache.source(runs: self.runs("c"), scale: 1)!
    XCTAssertTrue(cache.source(runs: self.runs("a"), scale: 1)! === a, "a is now the most recent")
    let d = cache.source(runs: self.runs("d"), scale: 1)!
    XCTAssertEqual(cache.count, 3)
    XCTAssertTrue(cache.source(runs: self.runs("a"), scale: 1)! === a)
    XCTAssertTrue(cache.source(runs: self.runs("c"), scale: 1)! === c)
    XCTAssertTrue(cache.source(runs: self.runs("d"), scale: 1)! === d)
    XCTAssertFalse(cache.source(runs: self.runs("b"), scale: 1)! === b, "b was the least recently used")
    XCTAssertEqual(cache.count, 3)
  }

  func testTheDefaultCapacityIs512() {
    var cache = ShapingCache()
    for index in 0..<600 { _ = cache.source(runs: self.runs("text \(index)"), scale: 1) }
    XCTAssertEqual(cache.count, 512)
  }

  func testRunsThatCannotBeShapedAreNotKept() {
    var cache = ShapingCache()
    XCTAssertNil(cache.source(runs: [], scale: 1))
    XCTAssertNil(cache.source(runs: self.runs(font: .system(size: 0)), scale: 1))
    XCTAssertEqual(cache.count, 0)
  }

  func testTwoThreadsHaveCachesOfTheirOwn() {
    let mine = ShapingSource.shared(runs: self.runs("per thread"), scale: 1)!
    XCTAssertTrue(ShapingSource.shared(runs: self.runs("per thread"), scale: 1)! === mine)
    nonisolated(unsafe) var theirs: [ShapingSource] = []
    nonisolated(unsafe) let input = self.runs("per thread")
    let done = expectation(description: "other thread")
    Thread.detachNewThread {
      theirs = [ShapingSource.shared(runs: input, scale: 1)!, ShapingSource.shared(runs: input, scale: 1)!]
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    XCTAssertTrue(theirs[0] === theirs[1])
    XCTAssertFalse(theirs[0] === mine)
  }

  func testTheImmediatePathSharesASourceAcrossWidths() {
    // No source passed, as the immediate UI calls it: the second width takes the cached one.
    let runs = self.runs("A sentence long enough to wrap onto several lines at narrow widths")
    CoreThreadState.current.shapingCache = ShapingCache()
    let before = 0
    for width: Float in [200, 150, 100] {
      _ = layoutText(runs: runs, paragraph: TextParagraph(), maxSize: float2(width, .infinity), keepsFirstLine: true)
    }
    XCTAssertEqual(CoreThreadState.current.shapingCache.count, before + 1)
  }

  // MARK: - Reusing lines

  private func sameLines(_ a: TextLayout, _ b: TextLayout, _ message: String) {
    XCTAssertEqual(a.size, b.size, message)
    XCTAssertEqual(a.isTruncated, b.isTruncated, message)
    XCTAssertEqual(a.lines.count, b.lines.count, message)
    for (x, y) in zip(a.lines, b.lines) {
      XCTAssertEqual([x.top, x.baseline, x.x, x.width], [y.top, y.baseline, y.x, y.width], message)
      XCTAssertEqual(x.glyphs.count, y.glyphs.count, message)
      for (g, h) in zip(x.glyphs, y.glyphs) {
        XCTAssertEqual(g.origin, h.origin, message)
        XCTAssertEqual(g.run, h.run, message)
      }
      XCTAssertEqual(x.decorations.count, y.decorations.count, message)
    }
  }

  func testAWidthThatBreaksTheSameWayTakesTheLinesOfAFreshLayout() {
    let runs = self.runs("alpha beta gamma delta epsilon zeta eta theta iota kappa lambda", underline: true)
    let source = ShapingSource.shared(runs: runs, scale: 1)!
    let widths: [Float] = [300, 290, 280, 270, 200, 190, 180, 175]
    for alignment in [TextAlignment.leading, .center, .trailing] {
      let paragraph = TextParagraph(alignment: alignment)
      var matched = 0
      for (a, b) in zip(widths, widths.dropFirst()) {
        let breaksA = source.lineBreaks(maxWidth: Double(a))
        guard breaksA == source.lineBreaks(maxWidth: Double(b)) else { continue }
        matched += 1
        var reused = layoutText(runs: runs, paragraph: paragraph, maxSize: float2(a, .infinity), keepsFirstLine: true)
        reused.align(to: b, alignment)
        let fresh = layoutText(runs: runs, paragraph: paragraph, maxSize: float2(b, .infinity), keepsFirstLine: true)
        self.sameLines(reused, fresh, "\(alignment) \(a) -> \(b)")
      }
      XCTAssertGreaterThan(matched, 2)
    }
  }

  func testTextTakesLinesFromAWidthThatBrokeTheSameWayAndShapesWhenItDidNot() {
    let string = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda"
    for alignment in [TextAlignment.leading, .center, .trailing] {
      let text = Text(string).multilineTextAlignment(alignment)
      let first = text.sizeThatFits(ProposedSize(width: 200, height: nil))
      let shapings = ThreadState.current.textShapings
      // 2 points less: every line still fits where it did.
      let same = text.sizeThatFits(ProposedSize(width: 199, height: nil))
      XCTAssertEqual(ThreadState.current.textShapings, shapings, "\(alignment): the lines are reused")
      XCTAssertGreaterThan(first.y, 30, "it wraps")
      let fresh = Text(string).multilineTextAlignment(alignment).sizeThatFits(ProposedSize(width: 199, height: nil))
      XCTAssertEqual(same, fresh)
      XCTAssertEqual(same.y, first.y)
      let before = ThreadState.current.textShapings
      let narrower = text.sizeThatFits(ProposedSize(width: 90, height: nil))
      XCTAssertEqual(ThreadState.current.textShapings, before + 1, "\(alignment): other breaks are laid out")
      XCTAssertEqual(narrower, Text(string).multilineTextAlignment(alignment).sizeThatFits(ProposedSize(width: 90, height: nil)))
    }
  }
}
