@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import Foundation
import simd
import XCTest
import MetalGraphicsTesting

/// What a long chat costs in a `ChatTranscript`: 2,000 turns of Markdown and tool cards, built,
/// scrolled a page at a time, a reply streaming into the last row at 20 Hz, and at rest. Prints
/// its timings (run in release for numbers worth comparing:
/// `swift test -c release -Xswiftc -enable-testing --filter TranscriptMeasureTests`) and holds the
/// counts that do not depend on the machine: what is built, shaped and laid out.
@MainActor
final class TranscriptMeasureTests: XCTestCase {
  struct Turn: Identifiable {
    let id: Int
    var text: String
    var isTool: Bool { self.id % 5 == 4 }
    var isUser: Bool { self.id % 2 == 0 && !self.isTool }
  }

  static func reply(_ n: Int) -> String {
    """
    ### Step \(n)
    I moved **Cube \(n)** next to the light and set its `color` to *red*.

    - Updated the material
    - Checked the shadow
      - and the bounce

    ```swift
    let shade\(n) = max(dot(normal, light), 0.0)
    ```
    """
  }

  /// The transcript, with each row's `MarkdownText` by turn id as rows are made.
  final class Rows {
    var markdown: [Int: MarkdownText] = [:]
    var made = 0
  }

  private func transcript(_ turns: [Turn], _ rows: Rows) -> ChatTranscript<Turn> {
    ChatTranscript(items: turns) { turn in
      rows.made += 1
      if turn.isTool {
        return ToolCallCard(name: "Edit", summary: "Scene.swift: line \(turn.id)", status: .succeeded)
      }
      let text = MarkdownText(turn.text)
      rows.markdown[turn.id] = text
      return ChatMessage(role: turn.isUser ? .user : .assistant, title: turn.isUser ? "You" : "Claude") { text }
    }
  }

  private static func ms(_ start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
  }

  private static func format(_ value: Double) -> String { String(format: "%.2f", value) }

  func testTwoThousandTurnsBuildScrollStreamAndRest() throws {
    let turns = (0..<2000).map { i in Turn(id: i, text: i % 2 == 0 ? "Question \(i): how does step \(i) work?" : Self.reply(i)) }
    let rows = Rows()
    var report: [String] = []
    let state = ThreadState.current

    // Build: the transcript made, laid out and drawn until it rests at the bottom.
    var start = DispatchTime.now().uptimeNanoseconds
    let t = self.transcript(turns, rows)
    let h = UIHarness(size: float2(720, 900)) { t }
    XCTAssertNotNil(h.settle())
    let build = Self.ms(start)
    report.append("build 2,000 turns: \(Self.format(build)) ms, \(rows.made) rows made, built \(t.builtRows)")
    XCTAssertLessThan(rows.made, 60, "only the rows near the bottom are made")
    XCTAssertTrue(t.isPinnedToBottom)

    // Scroll up a page at a time: 40 pages, each one wheel move and the frames it takes.
    let page = Float(900 - 120)
    var pageTimes: [Double] = []
    var pageShapings = 0, pagePasses = 0
    for _ in 0..<40 {
      let shapings = state.textShapings, passes = h.context.layoutPasses
      start = DispatchTime.now().uptimeNanoseconds
      h.scroll(by: float2(0, page), at: float2(360, 450))
      _ = h.settle()
      pageTimes.append(Self.ms(start))
      pageShapings += state.textShapings - shapings
      pagePasses += h.context.layoutPasses - passes
    }
    let mean = pageTimes.reduce(0, +) / Double(pageTimes.count)
    report.append(
      "scroll by pages (40): mean \(Self.format(mean)) ms, max \(Self.format(pageTimes.max() ?? 0)) ms, "
        + "\(pageShapings / 40) texts shaped and \(Self.format(Double(pagePasses) / 40)) layout passes a page")
    XCTAssertFalse(t.isPinnedToBottom)

    // Back to the bottom, a new reply, and 100 tokens at 20 Hz (three 60 Hz frames each).
    t.scrollToBottom(h.context)
    _ = h.settle()
    let replyID = 2000
    t.insertRow(Turn(id: replyID, text: ""), at: t.rowCount, h.context)
    _ = h.settle()
    let streaming = try XCTUnwrap(rows.markdown[replyID])
    let words = Self.reply(replyID).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    var text = ""
    var tokenTimes: [Double] = []
    var tokenShapings = 0, tokenSizings = 0, tokenPasses = 0
    var kept = 0, checked = 0
    for index in 0..<100 {
      text += (index == 0 ? "" : " ") + words[index % words.count]
      let before = streaming.blockElements
      let shapings = state.textShapings, sizings = state.layoutSizings, passes = h.context.layoutPasses
      start = DispatchTime.now().uptimeNanoseconds
      streaming.setMarkdown(text, h.context)
      h.step(frames: 3)
      tokenTimes.append(Self.ms(start))
      tokenShapings += state.textShapings - shapings
      tokenSizings += state.layoutSizings - sizings
      tokenPasses += h.context.layoutPasses - passes
      let after = streaming.blockElements
      if before.count > 1, after.count >= before.count {
        for i in 0..<(before.count - 1) {
          checked += 1
          if after[i] === before[i] { kept += 1 }
        }
      }
      XCTAssertEqual(t.offset, t.scrollableHeight, accuracy: 0.5, "the streaming row stays in view at token \(index)")
    }
    let tokenMean = tokenTimes.reduce(0, +) / Double(tokenTimes.count)
    report.append(
      "stream 100 tokens at 20 Hz: mean \(Self.format(tokenMean)) ms a token (setMarkdown and 3 frames), max "
        + "\(Self.format(tokenTimes.max() ?? 0)) ms, \(Self.format(Double(tokenShapings) / 100)) texts shaped and "
        + "\(Self.format(Double(tokenSizings) / 100)) elements sized and \(Self.format(Double(tokenPasses) / 100)) layout passes a token")
    report.append("earlier blocks kept while streaming: \(kept) of \(checked)")
    XCTAssertEqual(kept, checked, "only the block being typed is made again")
    // The block being typed is made again: its texts (a paragraph's one; a code block's code,
    // language and Copy) are shaped, no other row's. Its replacement marks only the streaming
    // row's content and its containers (`replaceChildren` calls `invalidateLayout(of:)`), so the
    // other built rows are skipped: about 37 elements are sized a token, against about 284 when
    // a replacement laid the whole window out again.
    XCTAssertLessThan(Double(tokenShapings) / 100, 10, "a token reshapes the last block's texts, not the transcript's")
    XCTAssertLessThan(Double(tokenSizings) / 100, 80, "a token sizes the streaming row and its containers, not every built row")

    // At rest: no frame drawn, nothing to wake for.
    XCTAssertNotNil(h.settle())
    let renders = h.renders
    h.step(frames: 60)
    report.append("at rest: \(h.renders - renders) frames drawn in 60, next wake \(h.context.nextWakeTime.map { "\($0)" } ?? "none")")
    XCTAssertEqual(h.renders, renders)
    XCTAssertNil(h.context.nextWakeTime)

    #if DEBUG
    let build_ = "debug"
    #else
    let build_ = "release"
    #endif
    print("TranscriptMeasureTests (\(build_), 720 × 900 at 2×):\n  " + report.joined(separator: "\n  "))
  }
}
