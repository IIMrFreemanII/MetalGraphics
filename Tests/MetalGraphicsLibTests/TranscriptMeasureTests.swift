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
    var isUserTurn: Bool { self.id % 2 == 0 }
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

  /// A long reply like AIStudio's `--perf-chats` (`perfAnswer`): headings, a numbered list to 8,
  /// a bulleted one with a nested item, a 22-line code block, a table and a quote, about 3 kB.
  static func longReply(_ n: Int) -> String {
    var s = "## Part \(n): the plan\n\nHere is a **structured** approach with `concrete` steps, trade-offs and a sample. "
      + "Each step builds on the previous one, so work through them in order and *check* the result before moving on.\n\n"
    s += "### Steps\n\n"
    for k in 1...8 {
      s += "\(k). **Step \(k)**: read the `section_\(k)` notes, write a short summary, and link it to [the docs](https://example.com/\(n)/\(k)).\n"
    }
    s += "\n### Things to watch\n\n"
    for k in 1...6 { s += "- Item \(k): keep the *scope* small and measure `metric_\(k)` weekly.\n" }
    s += "  - A nested point that is long enough to wrap onto a second line, so the indent of wrapped list lines shows how it lines up under the text.\n"
    s += "\n```swift\n"
    for k in 0..<22 { s += "let value\(k) = compute(step: \(k), seed: \(n)) // keeps the pipeline \(k) deterministic\n" }
    s += "```\n\n| Option | Cost | Time | Risk |\n|---|---|---|---|\n"
    for k in 1...6 { s += "| Option \(k) | $\(k * 10) | \(k) weeks | \(k % 3 == 0 ? "high" : "low") |\n" }
    s += "\n> Tip: revisit this part after two weeks and adjust the plan.\n\nIn short, start small, measure, and iterate."
    return s
  }

  /// Scrolling a chat of long replies top to bottom, 120 pt a step as the wheel does: each step
  /// timed from the scroll to its frame drawn, rows built as they come into view. What AIStudio's
  /// `--perf-chats` times (30 pairs of turns), in memory.
  func testScrollingLongRepliesTopToBottom() throws {
    let turns = (0..<60).map { i in
      Turn(id: i, text: i % 2 == 0 ? "Question \(i): how should I structure part \(i / 2) of the plan, and what are the trade-offs?" : Self.longReply(i))
    }
    XCTAssertGreaterThan(Self.longReply(1).utf8.count, 2000)
    let rows = Rows()
    let state = ThreadState.current
    let t = ChatTranscript(items: turns) { (turn: Turn) -> UIElement in
      rows.made += 1
      let text = MarkdownText(turn.text)
      rows.markdown[turn.id] = text
      return ChatMessage(role: turn.isUserTurn ? .user : .assistant, title: turn.isUserTurn ? "You" : "Claude") { text }
    }
    // The rest of an app's window beside it, as AIStudio's has (a sidebar of chats, a panel):
    // what any work done for the whole window, not the transcript, pays for.
    let sidebar = ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 4) {
        return (0..<300).map { i in
          HStack(spacing: 6) {
            Image(icon: .chevronRight).frame(width: 12, height: 12)
            Text("Chat \(i): a title long enough to be cut").lineLimit(1)
            Spacer(minLength: 0)
            Button("Open") {}.buttonStyle(.borderless)
          }
          .padding(4)
          .background(.fill, in: .rect(cornerRadius: 6))
        }
      }
    }
    .frame(width: 380)
    let h = UIHarness(size: float2(1100, 900)) { HStack(spacing: 0) { sidebar; t } }
    XCTAssertNotNil(h.settle())
    t.scrollToRow(at: 0, anchor: .top, h.context)
    XCTAssertNotNil(h.settle())
    XCTAssertLessThanOrEqual(t.offset, ChatTranscriptMetrics.contentInset + 0.5)

    let rebuilds0 = h.context.treeRebuilds
    var times: [Double] = []
    var built: [Int] = []
    var sizings: [Int] = [], shapings: [Int] = [], passes: [Int] = [], epochs: [Int] = [], frames: [Int] = []
    var steps = 0
    while t.offset < t.scrollableHeight - 1, steps < 2000 {
      steps += 1
      let made = rows.made
      let s0 = state.layoutSizings, x0 = state.textShapings, p0 = h.context.layoutPasses, e0 = state.layoutEpoch
      let start = DispatchTime.now().uptimeNanoseconds
      t.scroll(by: 120, h.context)
      h.step()
      times.append(Self.ms(start))
      // What the step left for later frames (the scroll bar fading out, and any layout a frame
      // put off past `layoutPassesPerFrame`): not timed, but its layout passes are counted.
      let p1 = h.context.layoutPasses
      _ = h.settle()
      frames.append(h.context.layoutPasses - p1)
      built.append(rows.made - made)
      sizings.append(state.layoutSizings - s0)
      shapings.append(state.textShapings - x0)
      passes.append(h.context.layoutPasses - p0)
      epochs.append(Int(state.layoutEpoch &- e0))
    }
    XCTAssertEqual(t.offset, t.scrollableHeight, accuracy: 1)
    XCTAssertEqual(rows.made, 60, "every row built once on the way down")
    let sorted = times.sorted()
    let median = sorted[sorted.count / 2]
    let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    var report = [
      "scroll \(steps) steps of 120 pt, document \(Int(t.scrollableHeight)) pt: median \(Self.format(median)) ms, p95 \(Self.format(p95)) ms, "
        + "max \(Self.format(sorted.last ?? 0)) ms, total \(Self.format(times.reduce(0, +))) ms, \(times.filter { $0 > 16 }.count) over 16 ms"
    ]
    let buildSteps = built.indices.filter { built[$0] > 0 }
    let quiet = built.indices.filter { built[$0] == 0 }
    func mean(_ xs: [Int], _ at: [Int]) -> String { at.isEmpty ? "-" : Self.format(Double(at.map { xs[$0] }.reduce(0, +)) / Double(at.count)) }
    func meanTime(_ at: [Int]) -> String { at.isEmpty ? "-" : Self.format(at.map { times[$0] }.reduce(0, +) / Double(at.count)) }
    report.append("steps that build a row (\(buildSteps.count)): mean \(meanTime(buildSteps)) ms, \(mean(sizings, buildSteps)) sized, "
      + "\(mean(shapings, buildSteps)) shaped, \(mean(passes, buildSteps)) passes, \(mean(epochs, buildSteps)) whole-window layouts, \(mean(frames, buildSteps)) passes left to later frames")
    report.append("steps that build none (\(quiet.count)): mean \(meanTime(quiet)) ms, \(mean(sizings, quiet)) sized, "
      + "\(mean(shapings, quiet)) shaped, \(mean(passes, quiet)) passes, \(mean(epochs, quiet)) whole-window layouts")
    for i in buildSteps.prefix(6) {
      report.append("  step \(i): \(Self.format(times[i])) ms, \(built[i]) built, \(sizings[i]) sized, \(shapings[i]) shaped, \(passes[i]) passes, \(epochs[i]) epochs, \(frames[i]) passes later")
    }
    #if DEBUG
    let build_ = "debug"
    #else
    let build_ = "release"
    #endif
    report.append("tree order rebuilds: \(h.context.treeRebuilds - rebuilds0)")
    // What does not depend on the machine. About 71 texts are shaped a step that builds a reply,
    // not 128 (2026-12-21): a list item's text is no longer shaped again at no width for its
    // marker column. The rest are the heights nested stacks offer their texts as they share
    // out what they measured (a stack sizes its children at the lengths they came to).
    // Nothing lays the whole window out again.
    let shapedPerBuild = Double(buildSteps.map { shapings[$0] }.reduce(0, +)) / Double(max(buildSteps.count, 1))
    XCTAssertLessThan(shapedPerBuild, 80, "a list item's text is not shaped at no width")
    if !UIContext.verifiesLayout {  // which lays it out whole after each pass, to compare
      XCTAssertEqual(epochs.reduce(0, +), 0, "no step lays the whole window out again")
    }
    XCTAssertEqual(frames.reduce(0, +), 0, "no step leaves layout to a later frame")
    print("TranscriptMeasureTests long replies (\(build_), 1100 × 900 at 2×, the transcript 720 wide beside a 300-row sidebar):\n  " + report.joined(separator: "\n  "))
  }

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
