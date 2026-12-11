@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import Foundation
import simd
import XCTest

/// A wrapping text under a live resize (benchmark s7, `docs/HotSpotsRound2Plan.md` H14): the
/// breaks it found are held over the range of widths known to give them, so a sweep asks Core
/// Text where lines break only when it leaves one.
@MainActor
final class TextResizeTests: XCTestCase {
  private static let twelveWords = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu"

  private func same(_ a: TextLayout, _ b: TextLayout, _ message: String) {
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

  /// Widths as the hint column of s7 gets them: a third of the window's, swept 600 to 1200 and
  /// back in steps of one to five points.
  private func sweep() -> [Float] {
    var widths: [Float] = []
    var window: Float = 600
    var step: Float = 1
    var rising = true
    while true {
      widths.append((window / 3).rounded(.down))
      step = step == 5 ? 1 : step + 1
      window += rising ? step : -step
      if window >= 1200 { rising = false }
      if !rising, window <= 600 { break }
    }
    return widths
  }

  /// Sweeps one text, comparing each width with a fresh text's; what the swept text alone cost.
  private func runSweep(alignment: TextAlignment) -> (breakCalls: Int, layouts: Int, lineCounts: Set<Int>) {
    let thread = ThreadState.current
    let text = Text(Self.twelveWords).multilineTextAlignment(alignment)
    var counts = Set<Int>()
    var breakCalls = 0
    var layouts = 0
    for (index, width) in self.sweep().enumerated() {
      // What a stack asks: the share, then the final width.
      let before = (thread.textLineBreakCalls, thread.textShapings)
      _ = text.sizeThatFits(ProposedSize(width: width, height: nil))
      _ = text.calcSize(ProposedSize(width: width, height: nil))
      breakCalls += thread.textLineBreakCalls - before.0
      layouts += thread.textShapings - before.1
      let fresh = Text(Self.twelveWords).multilineTextAlignment(alignment)
      _ = fresh.calcSize(ProposedSize(width: width, height: nil))
      self.same(text.currentLayout, fresh.currentLayout, "\(alignment) step \(index) width \(width)")
      counts.insert(text.currentLayout.lines.count)
    }
    return (breakCalls, layouts, counts)
  }

  func testASweepGivesEveryWidthTheLayoutAFreshTextGives() {
    for alignment in [TextAlignment.leading, .center, .trailing] {
      let result = self.runSweep(alignment: alignment)
      XCTAssertGreaterThan(result.lineCounts.count, 1, "the text wraps over the sweep: \(result.lineCounts)")
    }
  }

  func testASweepAsksCoreTextForBreaksOnlyWhereItLeavesTheKnownRange() {
    let widths = self.sweep()
    let result = self.runSweep(alignment: .leading)
    print("TextResizeTests sweep: \(widths.count) widths, lineBreaks calls \(result.breakCalls), layouts placed \(result.layouts), line counts \(result.lineCounts.sorted())")
    XCTAssertLessThan(result.breakCalls, widths.count / 2)
  }

  func testWidthsInAnyOrderGiveAFreshTextsLayout() {
    var generator = SystemRandomNumberGenerator()
    for alignment in [TextAlignment.leading, .center, .trailing] {
      let text = Text(Self.twelveWords).multilineTextAlignment(alignment)
      for step in 0..<300 {
        let width = Float.random(in: 40...420, using: &generator).rounded(.down)
        _ = text.calcSize(ProposedSize(width: width, height: nil))
        let fresh = Text(Self.twelveWords).multilineTextAlignment(alignment)
        _ = fresh.calcSize(ProposedSize(width: width, height: nil))
        self.same(text.currentLayout, fresh.currentLayout, "\(alignment) step \(step) width \(width)")
      }
    }
  }

  /// Why a kept layout's range of widths does not reach down to its widest line (H14.3): a line's
  /// `width` is not exactly the measure Core Text decides a line fits by. The breaks hold at the
  /// widest line's width, but also a hair below it (about 0.0002 pt), so the two measures
  /// differ, and the range stops at the widths actually seen. If Core Text ever agrees to the
  /// float, this fails and the range can be extended.
  func testTheWidestLineIsNotExactlyTheWidthCoreTextNeedsToBreakAsItDid() {
    let body = TextFont.body
    let bold = TextFont.system(size: 15, weight: .bold)
    let sample = "The quick brown fox jumps over the lazy dog, again and again, until it tires. fi ffl -> != 0123456789"
    let texts: [(String, [TextRunInput])] = [
      ("plain", [TextRunInput(string: sample, style: TextRunStyle(font: body))]),
      ("words", [TextRunInput(string: Self.twelveWords, style: TextRunStyle(font: body))]),
      ("mixed", [
        TextRunInput(string: "Hello ", style: TextRunStyle(font: body)),
        TextRunInput(string: "bold world", style: TextRunStyle(font: bold, kerning: 0.5, underline: true)),
        TextRunInput(string: " and struck, raised text that goes on a while", style: TextRunStyle(font: body, baselineOffset: 3, strikethrough: true)),
      ]),
      ("fallback", [TextRunInput(string: "Mixed é 日本語 😀 العربية text", style: TextRunStyle(font: body))]),
      ("serif", [TextRunInput(string: sample, style: TextRunStyle(font: .system(size: 14, design: .serif)))]),
      ("trailing spaces", [TextRunInput(string: "one   two   three   four   five   six   seven", style: TextRunStyle(font: body))]),
    ]
    var checked = 0
    var atFailures: [String] = []
    var belowFailures: [String] = []
    var slack: [Double] = []
    for (name, runs) in texts {
      let source = ShapingSource.shared(runs: runs, scale: 1)!
      for width in stride(from: Float(20), through: 420, by: 1) {
        let layout = layoutText(runs: runs, paragraph: TextParagraph(), maxSize: float2(width, .infinity), keepsFirstLine: true, source: source)
        let breaks = source.lineBreaks(maxWidth: Double(width))
        let widest = layout.lines.map(\.width).max() ?? 0
        // A line wider than the width is one cluster Core Text could not split: no range.
        guard widest <= width, widest > 0 else { continue }
        checked += 1
        if source.lineBreaks(maxWidth: Double(widest)) != breaks { atFailures.append("\(name) \(width) widest \(widest)") }
        if source.lineBreaks(maxWidth: Double(widest.nextDown)) == breaks {
          belowFailures.append("\(name) \(width) widest \(widest)")
          // How far below the widest line the same breaks still hold.
          var low = 0.0, high = Double(widest)
          for _ in 0..<40 {
            let mid = (low + high) / 2
            if source.lineBreaks(maxWidth: mid) == breaks { high = mid } else { low = mid }
          }
          slack.append(Double(widest) - high)
        }
      }
    }
    print("TextResizeTests slack: min \(slack.min() ?? 0) max \(slack.max() ?? 0) mean \(slack.reduce(0, +) / Double(max(slack.count, 1)))")
    print("TextResizeTests widest line: \(checked) widths checked; breaks differ at the widest line in \(atFailures.count) (\(atFailures.prefix(3))), equal one float below in \(belowFailures.count) (\(belowFailures.prefix(3)))")
    XCTAssertGreaterThan(checked, 500)
    XCTAssertEqual(atFailures, [], "the breaks hold at the widest line's width")
    XCTAssertGreaterThan(belowFailures.count, 0, "and a hair below it: the measures are not the same")
    XCTAssertLessThan(slack.max() ?? 0, 0.001, "but only a hair")
  }
}
