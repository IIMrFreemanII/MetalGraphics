@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import ReactiveUI
import simd
import XCTest
import MetalGraphicsTesting

/// The chat components: a transcript's messages, markdown, thinking, tool calls, diffs, plan and
/// approvals, the composer, reference chips and the @-popup. Behaviour, sizes and setters; their
/// look is in `ComponentGoldenTests`.
@MainActor
final class ChatComponentsTests: XCTestCase {
  private func text(_ h: UIHarness, _ string: String) -> Text {
    try! XCTUnwrap(h.all(Text.self).first { $0.text == string }, "no text “\(string)”")
  }

  private func center(_ text: Text) -> float2 {
    text.position + text.size * 0.5
  }

  private func texts(_ h: UIHarness) -> [String] {
    h.all(Text.self).map(\.text)
  }

  // MARK: - Text.runIndex

  func testRunIndexFindsTheRunUnderAPoint() {
    let bold = TextEnvironment().fontWeight(.bold)
    let text = Text(runs: [TextRun("Hello "), TextRun("world", style: bold), TextRun(" again")])
    let h = UIHarness(size: float2(400, 100)) { text }
    h.settle()
    let y = text.size.y * 0.5
    var found = Set<Int>()
    for x in stride(from: Float(0), to: text.size.x, by: 1) {
      if let run = text.runIndex(atLocal: float2(x, y)) { found.insert(run) }
    }
    XCTAssertEqual(found, [0, 1, 2])
    XCTAssertEqual(text.runIndex(atLocal: float2(1, y)), 0)
    // The last glyphs are the last run's.
    XCTAssertEqual(text.runIndex(atLocal: float2(text.size.x - 1, y)), 2)
    // Past the text, above it, below it: no glyph.
    XCTAssertNil(text.runIndex(atLocal: float2(text.size.x + 40, y)))
    XCTAssertNil(text.runIndex(atLocal: float2(-1, y)))
    XCTAssertNil(text.runIndex(atLocal: float2(5, -1)))
    XCTAssertNil(text.runIndex(atLocal: float2(5, text.size.y + 4)))
  }

  func testRunIndexFollowsTheLinesOfWrappedText() {
    let text = Text(runs: [TextRun("alpha beta gamma "), TextRun("delta epsilon zeta")])
    let h = UIHarness(size: float2(400, 200)) { text.frame(width: 90) }
    h.settle()
    XCTAssertGreaterThan(text.size.y, 30, "wrapped onto several lines")
    // The last line's glyphs belong to the second run.
    XCTAssertEqual(text.runIndex(atLocal: float2(2, text.size.y - 3)), 1)
    XCTAssertEqual(text.runIndex(atLocal: float2(2, 3)), 0)
  }

  // MARK: - ChatMessage

  func testAChatMessageHasATitleADetailAndContent() {
    let message = ChatMessage(role: .assistant, title: "Claude", detail: "sent mid-turn") { Text("Hello") }
    let h = UIHarness(size: float2(400, 200)) { message }
    h.settle()
    XCTAssertEqual(texts(h), ["Claude", "Hello", "sent mid-turn"].sorted { texts(h).firstIndex(of: $0)! < texts(h).firstIndex(of: $1)! })
    XCTAssertTrue(texts(h).contains("sent mid-turn"))
    message.setDetail(nil, h.context)
    message.setTitle("Assistant", h.context)
    message.setContent([Text("Bye")], h.context)
    h.settle()
    XCTAssertEqual(texts(h), ["Assistant", "Bye"])
    message.setDimmed(true, h.context)
    XCTAssertTrue(message.isDimmed)
    XCTAssertTrue(h.context.needsRender)
  }

  func testASystemMessageHasNoTitleRow() {
    let message = ChatMessage(role: .system, title: "System") { Text("Conversation compacted") }
    let h = UIHarness(size: float2(400, 100)) { message }
    h.settle()
    XCTAssertEqual(texts(h), ["Conversation compacted"])
  }

  /// The fade the actions sit in: the parent of their row.
  private func actionsOpacity(_ h: UIHarness) -> Float {
    let button = h.first(Button.self)!
    var element: UIElement? = button.parent
    while let e = element, !(e is EffectElement) { element = e.parent }
    return (element as! EffectElement).opacity
  }

  func testChatMessageActionsShowWhileHoveredAndStayReachable() {
    var copied = 0
    let message = ChatMessage(role: .assistant, title: "Claude") {
      Text("Done.")
    } actions: {
      Button("Copy") { copied += 1 }.buttonStyle(.borderless)
      Button("Retry") {}.buttonStyle(.borderless)
    }
    let h = UIHarness(size: float2(400, 200)) { message.frame(width: 360) }
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(actionsOpacity(h), 0, "hidden at rest")
    XCTAssertEqual(h.all(Button.self).count, 2, "but in the tree, for automation and keys")
    h.move(to: center(text(h, "Done.")))
    XCTAssertNotNil(h.settle())
    XCTAssertTrue(message.isHovered)
    XCTAssertEqual(actionsOpacity(h), 1, "shown while the message is hovered")
    // The pointer moving onto a button keeps the message hovered.
    h.click(at: center(text(h, "Copy")))
    XCTAssertEqual(copied, 1)
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(actionsOpacity(h), 1)
    h.move(to: float2(395, 195))
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(actionsOpacity(h), 0)
    message.setActionsVisibility(.always, h.context)
    XCTAssertEqual(actionsOpacity(h), 1)
    message.setActions([], h.context)
    XCTAssertNotNil(h.settle())
    XCTAssertTrue(h.all(Button.self).isEmpty)
  }

  func testAStreamingMessageShowsDotsThatStepOnWakesAndIdleOnceOff() {
    let message = ChatMessage(role: .assistant, title: "Claude", isStreaming: true)
    let h = UIHarness(size: float2(400, 120)) { message.frame(width: 360) }
    XCTAssertNotNil(h.settle(), "the dots step on timed wakes, not every frame")
    XCTAssertNotNil(h.first(TypingIndicator.self))
    XCTAssertNotNil(h.context.nextWakeTime)
    let before = h.renders
    h.advance(1)
    let stepped = h.renders - before
    XCTAssertGreaterThan(stepped, 20, "about 30 steps a second")
    XCTAssertLessThanOrEqual(stepped, 31)
    message.setStreaming(false, h.context)
    message.setContent([Text("Here it is.")], h.context)
    XCTAssertNotNil(h.settle())
    XCTAssertNil(h.first(TypingIndicator.self))
    XCTAssertNil(h.context.nextWakeTime, "nothing left to wake for")
    let rest = h.renders
    h.advance(1)
    XCTAssertEqual(h.renders, rest, "idle once the dots are gone")
  }

  func testHoveredActionsAndTypingDotsGolden() {
    let replied = ChatMessage(role: .assistant, title: "Claude") {
      Text("Done. The cube is red now.")
    } actions: {
      return ["Copy", "Retry", "Edit", "Branch"].map { Button($0) {}.buttonStyle(.borderless) }
    }
    let waiting = ChatMessage(role: .assistant, title: "Claude", isStreaming: true)
    let h = UIHarness(size: float2(400, 130)) {
      VStack(alignment: .leading, spacing: 12) { replied; waiting }.frame(width: 380)
    }
    h.move(to: center(text(h, "Done. The cube is red now.")))
    XCTAssertNotNil(h.settle())
    assertSnapshot(h.snapshot(), named: "message-actions-typing-light", testCase: self)
    h.context.setTheme(.dark)
    defer { h.context.setTheme(.light) }
    XCTAssertNotNil(h.settle())
    assertSnapshot(h.snapshot(), named: "message-actions-typing-dark", testCase: self)
  }

  /// A list that reaches "10.": every marker on one line, the markers' column as wide as the
  /// widest of them, and the texts lined up past it (the "." of "10." wrapped onto a line of its
  /// own in a 16 pt column).
  func testANumberedListToTwelveKeepsItsMarkersOnOneLineGolden() throws {
    let source = (1...12).map { "\($0). Step \($0)" }.joined(separator: "\n") + "\n\n- A bullet after it"
    let text = MarkdownText(source)
    let h = UIHarness(size: float2(240, 330)) { text.frame(width: 220, alignment: .leading) }
    XCTAssertNotNil(h.settle())
    let markers = (1...12).map { "\($0)." }
    let one = try XCTUnwrap(h.all(Text.self).first { $0.text == "1." })
    for marker in markers {
      let element = try XCTUnwrap(h.all(Text.self).first { $0.text == marker })
      XCTAssertEqual(element.getSize().y, one.getSize().y, accuracy: 0.5, "\(marker) is one line")
    }
    let first = try XCTUnwrap(h.all(Text.self).first { $0.text == "Step 1" })
    let twelfth = try XCTUnwrap(h.all(Text.self).first { $0.text == "Step 12" })
    XCTAssertEqual(first.position.x, twelfth.position.x, accuracy: 0.5, "the texts of one list line up")
    let ten = try XCTUnwrap(h.all(Text.self).first { $0.text == "10." })
    XCTAssertGreaterThanOrEqual(first.position.x - ten.position.x, ten.getSize().x + MarkdownTextMetrics.itemSpacing - 0.5)
    // A list of its own: the bullet keeps the least column.
    let bullet = try XCTUnwrap(h.all(Text.self).first { $0.text == "A bullet after it" })
    XCTAssertEqual(bullet.position.x - ten.position.x, MarkdownTextMetrics.markerWidth + MarkdownTextMetrics.itemSpacing, accuracy: 0.5)
    assertSnapshot(h.snapshot(), named: "markdown-list-to-twelve-light", testCase: self)
    h.context.setTheme(.dark)
    defer { h.context.setTheme(.light) }
    XCTAssertNotNil(h.settle())
    assertSnapshot(h.snapshot(), named: "markdown-list-to-twelve-dark", testCase: self)
  }

  /// Streamed: the list's columns widen together once "10." arrives, and keep their elements.
  func testAStreamedListWidensItsColumnWhenItReachesTen() throws {
    let nine = (1...9).map { "\($0). Step \($0)" }.joined(separator: "\n")
    let text = MarkdownText(nine)
    let h = UIHarness(size: float2(240, 330)) { text.frame(width: 220, alignment: .leading) }
    XCTAssertNotNil(h.settle())
    let step1 = try XCTUnwrap(h.all(Text.self).first { $0.text == "Step 1" })
    let narrow = step1.position.x
    let kept = text.blockElements
    text.setMarkdown(nine + "\n10. Step 10", h.context)
    XCTAssertNotNil(h.settle())
    XCTAssertTrue(zip(kept, text.blockElements).allSatisfy { $0 === $1 }, "the first nine items are kept")
    let step10 = try XCTUnwrap(h.all(Text.self).first { $0.text == "Step 10" })
    XCTAssertGreaterThan(step1.position.x, narrow, "the column widened")
    XCTAssertEqual(step1.position.x, step10.position.x, accuracy: 0.5)
  }

  func testTypingDotsPulseInTurn() {
    XCTAssertEqual(TypingDots.size, float2(23, 5))
    let a = TypingDots.opacity(0, at: 0.3), b = TypingDots.opacity(1, at: 0.3)
    XCTAssertNotEqual(a, b, "a third of a period apart")
    for t in stride(from: 0.0, to: 2.4, by: 0.05) {
      let o = TypingDots.opacity(0, at: t)
      XCTAssertGreaterThanOrEqual(o, TypingDots.restOpacity - 0.0001)
      XCTAssertLessThanOrEqual(o, 1.0001)
    }
    XCTAssertEqual(TypingDots.opacity(2, at: 1.0), TypingDots.opacity(2, at: 1.01), "sampled at 30 Hz")
  }

  func testAComponentBodyTurnsStreamingOffAndHoldsActions() {
    let view = StreamingReply()
    let h = UIHarness(size: float2(400, 160)) { view }
    XCTAssertNotNil(h.first(TypingIndicator.self))
    XCTAssertNotNil(h.first(Button.self))
    view.streaming = false
    h.step()
    XCTAssertNil(h.first(TypingIndicator.self))
  }

  // MARK: - ThinkingBlock

  func testAThinkingBlockOpensOnATapOnItsHeader() {
    let block = ThinkingBlock(text: "Compare the options", isStreaming: true)
    let h = UIHarness(size: float2(400, 200)) { block }
    h.settle()
    XCTAssertEqual(texts(h), ["Thinking\u{2026}"])
    XCTAssertFalse(block.isExpanded)
    h.click(at: center(text(h, "Thinking\u{2026}")))
    XCTAssertTrue(block.isExpanded)
    XCTAssertEqual(texts(h), ["Thinking\u{2026}", "Compare the options"])
    block.setStreaming(false, summary: "Thought for 4 s", h.context)
    block.setText("", h.context)
    h.settle()
    XCTAssertEqual(texts(h), ["Thought for 4 s", "No thinking text was shared."])
    block.setIsExpanded(false, h.context)
    XCTAssertEqual(texts(h), ["Thought for 4 s"])
  }

  // MARK: - ToolCallCard

  func testAToolCallCardTogglesOnItsHeaderAndReportsIt() {
    var reported: [Bool] = []
    let card = ToolCallCard(name: "update_objects", summary: "Cube \u{2192} red", status: .succeeded)
    card.onExpandedChange = { reported.append($0) }
    card.setDuration(0.4, UIHarness(size: .one) { EmptyElement() }.context)
    let h = UIHarness(size: float2(500, 300)) { card }
    h.settle()
    card.setDetail(arguments: "{\"id\": 1}", result: "ok", h.context)
    h.settle()
    XCTAssertEqual(texts(h), ["update_objects", "Cube \u{2192} red", "0.4 s"])
    h.click(at: center(text(h, "update_objects")))
    XCTAssertTrue(card.isExpanded)
    XCTAssertEqual(reported, [true])
    XCTAssertTrue(texts(h).contains("Arguments"))
    XCTAssertTrue(texts(h).contains("Result"))
    XCTAssertTrue(texts(h).contains("{\"id\": 1}"))
    h.click(at: center(text(h, "update_objects")))
    XCTAssertFalse(card.isExpanded)
    XCTAssertEqual(reported, [true, false])
    XCTAssertFalse(texts(h).contains("Arguments"))
    // Set from outside, it reports nothing.
    card.setIsExpanded(true, h.context)
    XCTAssertEqual(reported, [true, false])
  }

  func testAToolCallCardFormatsItsDurationAndHidesItWhenNil() {
    XCTAssertEqual(ToolCallCardMetrics.durationText(0.4), "0.4 s")
    XCTAssertEqual(ToolCallCardMetrics.durationText(12), "12 s")
    let card = ToolCallCard(name: "run", summary: "x")
    let h = UIHarness(size: float2(400, 100)) { card }
    card.setDuration(12, h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("12 s"))
    card.setDuration(nil, h.context)
    h.settle()
    XCTAssertFalse(texts(h).contains("12 s"))
  }

  func testOnlyARunningToolCallAnimates() {
    let card = ToolCallCard(name: "run", summary: "x", status: .running)
    let h = UIHarness(size: float2(400, 100)) { card }
    h.settle()
    XCTAssertEqual(h.all(AnimatedIcon.self).filter { $0.glyph == .spinner && $0.isLooping }.count, 1)
    card.setStatus(.succeeded, h.context)
    h.settle()
    XCTAssertEqual(h.all(AnimatedIcon.self).filter { $0.glyph == .spinner }.count, 0, "the spinner leaves the tree")
    XCTAssertNotNil(h.settle(), "nothing keeps the window drawing")
    XCTAssertTrue(h.isIdle)
  }

  func testAToolCallCardShowsItsFooterAndMedia() {
    let card = ToolCallCard(name: "run", summary: "x", status: .succeeded)
    let h = UIHarness(size: float2(400, 200)) { card }
    h.settle()
    let height = card.getSize().y
    card.setFooter([Text("chip")], h.context)
    card.setMedia(Rectangle(.clear).frame(width: 40, height: 40), h.context)
    h.settle()
    XCTAssertGreaterThan(card.getSize().y, height + 40)
    card.setFooter([], h.context)
    card.setMedia(nil, h.context)
    h.settle()
    XCTAssertEqual(card.getSize().y, height, accuracy: 0.5)
  }

  // MARK: - PlanChecklist

  func testAPlanChecklistCountsTheCompletedSteps() {
    let plan = PlanChecklist(items: [
      PlanItem("one", status: .completed), PlanItem("two", status: .completed), PlanItem("three", status: .inProgress),
      PlanItem("four"), PlanItem("five"),
    ])
    let h = UIHarness(size: float2(400, 300)) { plan }
    h.settle()
    XCTAssertEqual(texts(h), ["Plan", "2 of 5", "one", "two", "three", "four", "five"])
    let rowText = text(h, "four")
    plan.setItems(
      [PlanItem("one", status: .completed), PlanItem("two", status: .completed), PlanItem("three", status: .completed),
       PlanItem("four", status: .inProgress), PlanItem("five")], h.context
    )
    h.settle()
    XCTAssertEqual(text(h, "3 of 5").text, "3 of 5")
    XCTAssertTrue(text(h, "four") === rowText, "rows are reused by index")
    plan.setItems([PlanItem("one", status: .completed)], h.context)
    h.settle()
    XCTAssertEqual(texts(h), ["Plan", "1 of 1", "one"])
  }

  // MARK: - DiffView.lines

  func testADiffOfAnInsertion() {
    let lines = DiffLine.lines(old: "a\nb\nc", new: "a\nb\nX\nc")
    XCTAssertEqual(lines, [
      DiffLine(kind: .hunk, text: "@@ -1,3 +1,4 @@"),
      DiffLine(kind: .context, text: "a", oldLine: 1, newLine: 1),
      DiffLine(kind: .context, text: "b", oldLine: 2, newLine: 2),
      DiffLine(kind: .added, text: "X", newLine: 3),
      DiffLine(kind: .context, text: "c", oldLine: 3, newLine: 4),
    ])
  }

  func testADiffOfADeletion() {
    let lines = DiffLine.lines(old: "a\nb\nc\n", new: "a\nc\n")
    XCTAssertEqual(lines, [
      DiffLine(kind: .hunk, text: "@@ -1,3 +1,2 @@"),
      DiffLine(kind: .context, text: "a", oldLine: 1, newLine: 1),
      DiffLine(kind: .removed, text: "b", oldLine: 2),
      DiffLine(kind: .context, text: "c", oldLine: 3, newLine: 2),
    ])
  }

  func testADiffOfAChangeKeepsOnlyTheContextAroundIt() {
    let old = (1...20).map { "line \($0)" }.joined(separator: "\n")
    let new = (1...20).map { $0 == 10 ? "LINE 10" : "line \($0)" }.joined(separator: "\n")
    let lines = DiffLine.lines(old: old, new: new, context: 2)
    XCTAssertEqual(lines.first, DiffLine(kind: .hunk, text: "@@ -8,5 +8,5 @@"))
    XCTAssertEqual(lines.map(\.kind), [.hunk, .context, .context, .removed, .added, .context, .context])
    // A changed pair marks the word that differs.
    XCTAssertEqual(lines[3], DiffLine(kind: .removed, text: "line 10", oldLine: 10, changes: [0..<4]))
    XCTAssertEqual(lines[4], DiffLine(kind: .added, text: "LINE 10", newLine: 10, changes: [0..<4]))
    XCTAssertEqual(lines.last, DiffLine(kind: .context, text: "line 12", oldLine: 12, newLine: 12))
  }

  func testFarApartChangesMakeTwoHunksAndEqualTextsNone() {
    let old = (1...30).map { "l\($0)" }.joined(separator: "\n")
    let new = (1...30).map { $0 == 3 || $0 == 28 ? "x\($0)" : "l\($0)" }.joined(separator: "\n")
    let lines = DiffLine.lines(old: old, new: new, context: 1)
    XCTAssertEqual(lines.filter { $0.kind == .hunk }.map(\.text), ["@@ -2,3 +2,3 @@", "@@ -27,3 +27,3 @@"])
    XCTAssertEqual(DiffLine.lines(old: old, new: old), [])
    // From nothing: all added, hunk starts before line 1.
    XCTAssertEqual(DiffLine.lines(old: "", new: "a\nb").first, DiffLine(kind: .hunk, text: "@@ -0,0 +1,2 @@"))
  }

  func testADiffViewFoldsLongDiffsBehindAButton() {
    let lines = (1...10).map { DiffLine(kind: .added, text: "row \($0)", newLine: $0) }
    let view = DiffView(title: "File.swift", lines: lines, maxVisibleLines: 4)
    let h = UIHarness(size: float2(500, 400)) { view }
    h.settle()
    XCTAssertTrue(texts(h).contains("Show 6 more lines"))
    XCTAssertEqual(texts(h).filter { $0.contains("row ") }.count, 4)
    h.click(at: center(text(h, "Show 6 more lines")))
    XCTAssertFalse(texts(h).contains("Show 6 more lines"))
    XCTAssertEqual(texts(h).filter { $0.contains("row ") }.count, 10)
    view.setActions([Text("Revert")], h.context)
    view.setTitle("Other.swift", h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Revert"))
    XCTAssertTrue(texts(h).contains("Other.swift"))
  }

  // MARK: - ApprovalCard

  func testAnApprovalCardReportsEachDecision() {
    var decisions: [ApprovalDecision] = []
    let card = ApprovalCard(title: "Run it?", detail: "rm -rf build") { decisions.append($0) }
    let h = UIHarness(size: float2(600, 200)) { card }
    h.settle()
    h.click(at: center(text(h, "Allow")))
    h.click(at: center(text(h, "Allow for This Turn")))
    h.click(at: center(text(h, "Deny")))
    XCTAssertEqual(decisions, [.allowOnce, .allowForTurn, .deny])

    card.setResolved(.allowForTurn, h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Allowed for this turn"))
    XCTAssertFalse(texts(h).contains("Deny"))
    card.setResolved(.deny, h.context)
    XCTAssertTrue(texts(h).contains("Denied"))
    card.setResolved(.allowOnce, h.context)
    XCTAssertTrue(texts(h).contains("Allowed"))
    card.setResolved(nil, h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Deny"))
    XCTAssertFalse(texts(h).contains("Allowed"))
    decisions.removeAll()
    h.click(at: center(text(h, "Deny")))
    XCTAssertEqual(decisions, [.deny])
  }

  // MARK: - ChoiceCard

  func testAChoiceCardWaitsForAPickAndReportsIt() {
    var answers: [ChoiceAnswer] = []
    let card = ChoiceCard(question: "Which style?", options: [ChoiceOption("Bordered"), ChoiceOption("Prominent", description: "Filled")]) {
      answers.append($0)
    }
    let h = UIHarness(size: float2(600, 300)) { card }
    h.settle()
    XCTAssertTrue(texts(h).contains("Choose one"))
    XCTAssertTrue(texts(h).contains("Filled"))
    // Submit waits for a pick.
    h.click(at: center(text(h, "Submit")))
    XCTAssertEqual(answers, [])
    h.click(at: center(text(h, "Bordered")))
    h.click(at: center(text(h, "Prominent")))
    XCTAssertEqual(card.selection, ["Prominent"], "one pick replaces the other")
    h.click(at: center(text(h, "Submit")))
    XCTAssertEqual(answers, [ChoiceAnswer(choices: ["Prominent"])])

    card.setResolved(.answered(ChoiceAnswer(choices: ["Prominent"])), h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Answered: Prominent"))
    XCTAssertFalse(texts(h).contains("Submit"))
    card.setResolved(.cancelled, h.context)
    XCTAssertTrue(texts(h).contains("Cancelled"))
  }

  func testAChoiceCardTakesSeveralPicksInOrder() {
    var answers: [ChoiceAnswer] = []
    let card = ChoiceCard(question: "Which?", options: [ChoiceOption("A"), ChoiceOption("B"), ChoiceOption("C")], multiSelect: true) {
      answers.append($0)
    }
    let h = UIHarness(size: float2(600, 300)) { card }
    h.settle()
    XCTAssertTrue(texts(h).contains("Choose any"))
    h.click(at: center(text(h, "C")))
    h.click(at: center(text(h, "A")))
    h.click(at: center(text(h, "Submit")))
    XCTAssertEqual(answers, [ChoiceAnswer(choices: ["A", "C"])])
  }

  func testAChoiceCardWrapsALongQuestionUnderAOneLineLimit() {
    let question = "Which style should be the default for the restyled Button stories in both Storybooks?"
    let card = ChoiceCard(question: question, options: [ChoiceOption("A"), ChoiceOption("B")])
    let h = UIHarness(size: float2(260, 400)) { VStack { card }.lineLimit(1) }
    h.settle()
    XCTAssertGreaterThan(text(h, question).size.y, ChoiceCardMetrics.titleFont.size * 2, "the question wraps onto several lines")
  }

  func testAChoiceCardResolvedTextSaysWhatWasAnswered() {
    XCTAssertEqual(ChoiceCardMetrics.resolvedText(.answered(ChoiceAnswer(choices: ["A"], text: "mine"))), "Answered: A, \u{201C}mine\u{201D}")
    XCTAssertEqual(ChoiceCardMetrics.resolvedText(.cancelled), "Cancelled")
  }

  // MARK: - InlinePrompt

  func testAnInlinePromptWalksItsStatesAndReportsItsButtons() {
    var sent: [String] = []
    var log: [String] = []
    let prompt = InlinePrompt(
      onSend: { sent.append($0) }, onStop: { log.append("stop") }, onAccept: { log.append("accept") },
      onReject: { log.append("reject") }, onOpenInChat: { log.append("chat") })
    let h = UIHarness(size: float2(600, 500)) { prompt }
    h.settle()
    XCTAssertTrue(texts(h).contains("Send"))
    XCTAssertFalse(texts(h).contains("Stop"))
    // Send waits for text.
    h.click(at: center(text(h, "Send")))
    XCTAssertEqual(sent, [])

    prompt.setState(.running(status: "Reading Scene.metal"), h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Reading Scene.metal"))
    XCTAssertFalse(texts(h).contains("Send"))
    h.click(at: center(text(h, "Stop")))
    XCTAssertEqual(log, ["stop"])

    prompt.setState(.proposal(.diff(file: "Scene.metal", old: "a\nb", new: "a\nc")), h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Scene.metal"))
    h.click(at: center(text(h, "Accept")))
    h.click(at: center(text(h, "Reject")))
    h.click(at: center(text(h, "Open in Chat")))
    XCTAssertEqual(log, ["stop", "accept", "reject", "chat"])

    prompt.setState(.proposal(.values(title: "Cube", rows: [InlineValueRow(name: "color", before: "grey", after: "red")])), h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("color") && texts(h).contains("red") && texts(h).contains("Cube"))

    prompt.setState(.resolved(accepted: true), h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Accepted"))
    XCTAssertTrue(texts(h).contains("Send"))
    XCTAssertEqual(prompt.text, "")
    prompt.setState(.idle, h.context)
    h.settle()
    XCTAssertFalse(texts(h).contains("Accepted"))
  }

  // MARK: - ChatComposer

  func testAComposerClampsItsEditorAndSwapsSendForStop() {
    var sent = 0
    var stopped = 0
    let editor = Rectangle(.clear)
    let composer = ChatComposer(editor: editor, accessories: [Text("Sonnet")], onSend: { sent += 1 }, onStop: { stopped += 1 })
    let h = UIHarness(size: float2(500, 400)) { composer }
    h.settle()
    XCTAssertEqual(editor.getSize().y, ChatComposer.minEditorHeight)
    composer.setEditorHeight(1000, h.context)
    h.settle()
    XCTAssertEqual(editor.getSize().y, ChatComposer.maxEditorHeight)
    composer.setEditorHeight(2, h.context)
    h.settle()
    XCTAssertEqual(editor.getSize().y, ChatComposer.minEditorHeight)

    XCTAssertTrue(texts(h).contains("Sonnet"))
    XCTAssertFalse(texts(h).contains("Stop"))
    // Send is disabled until the app says it can send.
    h.click(at: center(text(h, "Send")))
    XCTAssertEqual(sent, 0)
    composer.setCanSend(true, h.context)
    h.settle()
    h.click(at: center(text(h, "Send")))
    XCTAssertEqual(sent, 1)

    composer.setRunning(true, h.context)
    h.settle()
    h.click(at: center(text(h, "Stop")))
    XCTAssertEqual(stopped, 1)
    XCTAssertTrue(texts(h).contains("Send"))
    composer.setRunning(false, h.context)
    XCTAssertFalse(texts(h).contains("Stop"))
  }

  func testAComposerShowsItsNoticeAndAttachmentsOnlyWhenGiven() {
    let composer = ChatComposer(editor: Rectangle(.clear), onSend: {}, onStop: {})
    let h = UIHarness(size: float2(500, 400)) { composer }
    h.settle()
    let height = composer.getSize().y
    composer.setNotice("Drop to attach", h.context)
    composer.setAttachments([Text("chip")], h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("Drop to attach"))
    XCTAssertTrue(texts(h).contains("chip"))
    XCTAssertGreaterThan(composer.getSize().y, height)
    composer.setNotice(nil, h.context)
    composer.setAttachments([], h.context)
    h.settle()
    XCTAssertEqual(composer.getSize().y, height, accuracy: 0.5)
    composer.setTargeted(true, h.context)
    XCTAssertTrue(composer.isTargeted)
    XCTAssertTrue(h.context.needsRender)
  }

  // MARK: - ReferenceChip

  func testAReferenceChipLaysOutAtItsAnnouncedSize() {
    for (label, removable) in [("Cube", false), ("Key Light", true), (String(repeating: "Very long name ", count: 12), false)] {
      let chip = ReferenceChip(letter: "O", hue: .orange, label: label)
      if removable { chip.onRemove = {} }
      let h = UIHarness(size: float2(600, 100)) { chip }
      h.settle()
      let expected = ReferenceChip.size(letter: "O", label: label, removable: removable)
      XCTAssertEqual(chip.getSize().x, expected.x, accuracy: 0.01, label)
      XCTAssertEqual(chip.getSize().y, ReferenceChip.height, accuracy: 0.01, label)
      XCTAssertEqual(expected.y, 18)
    }
    XCTAssertLessThanOrEqual(ReferenceChip.size(letter: "O", label: String(repeating: "W", count: 100)).x, 5 + 12 + 4 + 180 + 5)
  }

  func testAReferenceChipReportsTapsHoverAndRemove() {
    var taps = 0
    var removed = 0
    var hovers: [Bool] = []
    let chip = ReferenceChip(letter: "L", hue: .yellow, label: "Key Light")
    chip.onTap = { taps += 1 }
    chip.onRemove = { removed += 1 }
    chip.onHoverChange = { hovers.append($0) }
    let h = UIHarness(size: float2(300, 100)) { chip }
    h.settle()
    let label = text(h, "Key Light")
    h.move(to: center(label))
    XCTAssertEqual(hovers, [true])
    XCTAssertEqual(h.pointerStyle, .link)
    h.click(at: center(label))
    XCTAssertEqual(taps, 1)
    XCTAssertEqual(removed, 0)
    h.mouseExit()
    XCTAssertEqual(hovers, [true, false])

    // The cross is the trailing 8 points; a tap on it removes and does not tap the chip.
    let size = chip.getSize()
    let origin = label.position - float2(5 + 12 + 4, (size.y - label.size.y) * 0.5)
    h.click(at: origin + float2(size.x - 5 - 4, size.y * 0.5))
    XCTAssertEqual(removed, 1)
    XCTAssertEqual(taps, 1)
  }

  func testADeletedChipIsStruckAndSaysWhy() {
    let chip = ReferenceChip(letter: "S", hue: .indigo, label: "Old")
    let h = UIHarness(size: float2(300, 100)) { chip }
    h.settle()
    chip.setState(.deleted(note: "Deleted in this turn"), h.context)
    h.settle()
    let label = text(h, "Old")
    XCTAssertEqual(label.style.strikethrough?.isActive, true)
    XCTAssertEqual(label.displayedColor, .secondaryLabel)
    chip.setState(.renamed(previous: "Older"), h.context)
    h.settle()
    XCTAssertNil(label.style.strikethrough)
    chip.setLabel("Newer", h.context)
    h.settle()
    XCTAssertEqual(chip.getSize().x, ReferenceChip.size(letter: "S", label: "Newer").x, accuracy: 0.01)
  }

  // MARK: - MentionPopup

  private let mentionItems = [
    MentionItem(id: "cube", group: "Objects", letter: "O", hue: .orange, label: "Cube", detail: "Mesh"),
    MentionItem(id: "key", group: "Lights", letter: "L", hue: .yellow, label: "Key Light"),
    MentionItem(id: "sphere", group: "Objects", letter: "O", hue: .orange, label: "Sphere"),
    MentionItem(id: "scene", group: "Shaders", letter: "S", hue: .indigo, label: "Scene.metal"),
  ]

  func testAMentionPopupGroupsItsItemsAndWrapsItsSelection() {
    var chosen: [String] = []
    let popup = MentionPopup(items: mentionItems) { chosen.append($0.id) }
    let h = UIHarness(size: float2(500, 500)) { popup }
    h.settle()
    // Grouped by first appearance: Objects, Lights, Shaders.
    XCTAssertEqual(texts(h).filter { ["Objects", "Lights", "Shaders"].contains($0) }, ["Objects", "Lights", "Shaders"])
    XCTAssertEqual(popup.selectedItem?.id, "cube")
    popup.moveSelection(by: 1, h.context)
    XCTAssertEqual(popup.selectedItem?.id, "sphere", "the display order, not the given one")
    popup.moveSelection(by: 2, h.context)
    XCTAssertEqual(popup.selectedItem?.id, "scene")
    popup.moveSelection(by: 1, h.context)
    XCTAssertEqual(popup.selectedItem?.id, "cube", "wraps past the end")
    popup.moveSelection(by: -1, h.context)
    XCTAssertEqual(popup.selectedItem?.id, "scene", "and past the start")
    popup.chooseSelected()
    XCTAssertEqual(chosen, ["scene"])
  }

  func testAMentionPopupSelectsOnHoverAndChoosesOnClick() {
    var chosen: [String] = []
    let popup = MentionPopup(items: mentionItems) { chosen.append($0.id) }
    let h = UIHarness(size: float2(500, 500)) { popup }
    h.settle()
    h.move(to: center(text(h, "Key Light")))
    XCTAssertEqual(popup.selectedItem?.id, "key")
    h.click(at: center(text(h, "Scene.metal")))
    XCTAssertEqual(chosen, ["scene"])
  }

  func testAMentionPopupSetItemsResetsTheSelectionAndSizesToItsContent() {
    let popup = MentionPopup(items: mentionItems) { _ in }
    let h = UIHarness(size: float2(500, 700)) { popup }
    h.settle()
    popup.moveSelection(by: 2, h.context)
    popup.setItems([mentionItems[3]], h.context)
    h.settle()
    XCTAssertEqual(popup.selectedItem?.id, "scene")
    let small = popup.getSize().y
    XCTAssertEqual(popup.getSize().x, MentionPopup.width)
    popup.setItems((0..<30).map { MentionItem(id: "\($0)", group: "G", letter: "O", hue: .blue, label: "Item \($0)") }, h.context)
    h.settle()
    XCTAssertEqual(popup.getSize().y, MentionPopup.maxHeight, "scrolls past the maximum")
    XCTAssertGreaterThan(popup.getSize().y, small)
    popup.setItems([], h.context)
    h.settle()
    XCTAssertTrue(texts(h).contains("No matches"))
    XCTAssertNil(popup.selectedItem)
    popup.chooseSelected()
  }

  // MARK: - MarkdownText

  func testMarkdownBlocksAndInlineMarkup() {
    let blocks = MarkdownBlock.parse("# Title\nsome *text*\nmore\n\n- one\n  - nested\n2. two\n> quoted\n```\ncode\n```")
    XCTAssertEqual(blocks, [
      .heading(level: 1, text: "Title"), .paragraph("some *text* more"),
      .item(level: 0, marker: "\u{2022}", text: "one"), .item(level: 1, marker: "\u{2022}", text: "nested"),
      .item(level: 0, marker: "2.", text: "two"), .quote("quoted"), .code(language: "", text: "code"),
    ])
    let spans = MarkdownInline.parse("a **b** *c* `d` [e](ref:x)")
    XCTAssertEqual(spans.map(\.text), ["a ", "b", " ", "c", " ", "d", " ", "e"])
    XCTAssertEqual(spans.map(\.bold), [false, true, false, false, false, false, false, false])
    XCTAssertEqual(spans.map(\.italic), [false, false, false, true, false, false, false, false])
    XCTAssertEqual(spans[5].code, true)
    XCTAssertEqual(spans[7].url, URL(string: "ref:x"))
  }

  func testACodeBlockIsHighlightedHasCopyAndTheAppsActions() {
    let copies = CopiedCode()
    let saved = Pasteboard.write
    Pasteboard.write = { text in copies.add(text) }
    defer { Pasteboard.write = saved }
    var ran: [MarkdownCodeBlock] = []
    var copied: [MarkdownCodeBlock] = []
    let markdown = MarkdownText("Intro\n\n```swift\nlet x = 1\n```\n\n```\nplain\n```")
    markdown.codeActions = { block in [Button("Run") { ran.append(block) }.buttonStyle(.borderless)] }
    markdown.onCopyCode = { copied.append($0) }
    let h = UIHarness(size: float2(460, 400)) { markdown.frame(width: 420) }
    XCTAssertNotNil(h.settle())
    let views = markdown.codeViews
    XCTAssertEqual(views.map(\.block), [
      MarkdownCodeBlock(index: 0, language: "swift", code: "let x = 1"), MarkdownCodeBlock(index: 1, language: "", code: "plain"),
    ])
    XCTAssertTrue(texts(h).contains("swift"))
    XCTAssertTrue(texts(h).contains("code"), "a block with no language says code")
    // Swift is highlighted: `let` is a run of its own, in the keyword's colour.
    let swift = views[0].text
    XCTAssertEqual(swift.runs.first?.string, "let")
    XCTAssertEqual(swift.runs.first?.style.foreground, Theme.current.editor[.keyword]?.foreground)
    XCTAssertEqual(views[1].text.runs.count, 1, "no styler, one plain run")
    // Copy writes the code through `Pasteboard.write`, says so, and goes back.
    let copyButtons = h.all(Text.self).filter { $0.text == "Copy" }
    XCTAssertEqual(copyButtons.count, 2)
    h.click(at: center(copyButtons[0]))
    XCTAssertEqual(copies.texts, ["let x = 1"])
    XCTAssertEqual(copied.map(\.index), [0])
    XCTAssertTrue(texts(h).contains("Copied"))
    h.advance(MarkdownBlockMetrics.copiedDuration + 0.1)
    XCTAssertNotNil(h.settle())
    XCTAssertFalse(texts(h).contains("Copied"))
    h.click(at: center(h.all(Text.self).filter { $0.text == "Run" }[1]))
    XCTAssertEqual(ran.map(\.index), [1])
    XCTAssertNotNil(h.settle())
    let renders = h.renders
    h.step(frames: 30)
    XCTAssertEqual(h.renders, renders, "idle at rest")
  }

  func testACodeBlockTakesTheEditorColoursOfANewAppearance() {
    let markdown = MarkdownText("```swift\nlet x = 1\n```")
    let h = UIHarness(size: float2(400, 160)) { markdown.frame(width: 360) }
    h.context.setTheme(.light)
    h.settle()
    let text = markdown.codeViews[0].text
    XCTAssertEqual(text.runs.first?.style.foreground, Theme.light.editor[.keyword]?.foreground)
    h.context.setTheme(.dark)
    defer { h.context.setTheme(.light) }
    h.settle()
    XCTAssertEqual(text.runs.first?.style.foreground, Theme.dark.editor[.keyword]?.foreground)
    XCTAssertNotEqual(Theme.light.editor[.keyword]?.foreground, Theme.dark.editor[.keyword]?.foreground)
  }

  func testStreamingIntoACodeBlockRemakesOnlyIt() {
    let markdown = MarkdownText("Intro\n\n```swift\nlet")
    let h = UIHarness(size: float2(400, 300)) { markdown.frame(width: 360) }
    h.settle()
    let before = markdown.blockElements
    markdown.setMarkdown("Intro\n\n```swift\nlet x", h.context)
    h.settle()
    XCTAssertTrue(markdown.blockElements[0] === before[0])
    XCTAssertFalse(markdown.blockElements[1] === before[1])
    XCTAssertEqual(markdown.codeViews.first?.block.code, "let x")
  }

  func testTablesTasksRulesAndImages() throws {
    final class Images : TextAttachmentProvider {
      var made: [String] = []
      var widths: [Float] = []
      func makeElement(for id: TextAttachmentID, source: String?) -> UIElement {
        self.made.append(source ?? "")
        return Rectangle(.accent)
      }
      func size(for id: TextAttachmentID, source: String?, maxWidth: Float) -> float2 {
        self.widths.append(maxWidth)
        return float2(min(200, maxWidth), 100)
      }
    }
    let images = Images()
    let markdown = MarkdownText("""
      | Pass | Time |
      |:--|--:|
      | Layout | 0.4 ms |

      - [x] done
      - [ ] ~~todo~~

      ---

      ![cube](cube.png)
      """)
    markdown.attachments = images
    let h = UIHarness(size: float2(460, 500)) { markdown.frame(width: 420) }
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(h.all(Grid.self).count, 1)
    for word in ["Pass", "Time", "Layout", "0.4 ms", "done", "todo"] { XCTAssertTrue(texts(h).contains(word), word) }
    // A trailing column's cells sit at its trailing edge.
    let header = text(h, "Time"), cell = text(h, "0.4 ms")
    XCTAssertEqual(header.position.x + header.size.x, cell.position.x + cell.size.x, accuracy: 0.5)
    XCTAssertNotNil(text(h, "todo").runs.first?.style.strikethrough)
    XCTAssertEqual(h.all(Divider.self).count, 2, "the table's row line and the rule")
    XCTAssertEqual(images.made, ["cube.png"])
    XCTAssertEqual(images.widths.last ?? 0, 420, accuracy: 0.5, "offered the text's width")
    let image = try XCTUnwrap(h.all(Rectangle.self).first { $0.size == float2(200, 100) }, "sized by the provider")
    XCTAssertGreaterThan(image.position.y, text(h, "todo").position.y)
    assertSnapshot(h.snapshot(), named: "markdown-rich-light", testCase: self)
    h.context.setTheme(.dark)
    defer { h.context.setTheme(.light) }
    h.settle()
    assertSnapshot(h.snapshot(), named: "markdown-rich-dark", testCase: self)
  }

  func testUnterminatedMarkupIsPlainText() {
    for source in ["**bol", "*it", "`code", "[label](http", "[label", "a ** b", "```\nunclosed code"] {
      let markdown = MarkdownText(source)
      let h = UIHarness(size: float2(400, 200)) { markdown }
      h.settle()
      XCTAssertFalse(texts(h).isEmpty, source)
    }
    let markdown = MarkdownText("**bol and `code and [link](http")
    let h = UIHarness(size: float2(400, 200)) { markdown }
    h.settle()
    XCTAssertEqual(texts(h), ["**bol and `code and [link](http"])
  }

  func testStreamingTextKeepsTheBlocksThatDidNotChange() {
    let markdown = MarkdownText("First paragraph.\n\nSecond")
    let h = UIHarness(size: float2(400, 300)) { markdown }
    h.settle()
    let before = markdown.blockElements
    XCTAssertEqual(before.count, 2)
    markdown.setMarkdown("First paragraph.\n\nSecond para", h.context)
    var after = markdown.blockElements
    XCTAssertTrue(after[0] === before[0], "an unchanged block keeps its element")
    XCTAssertFalse(after[1] === before[1])
    markdown.setMarkdown("First paragraph.\n\nSecond para\n\n- item", h.context)
    h.settle()
    after = markdown.blockElements
    XCTAssertEqual(after.count, 3)
    XCTAssertTrue(after[0] === before[0])
    XCTAssertEqual(texts(h), ["First paragraph.", "Second para", "\u{2022}", "item"])
  }

  /// A point over the link's glyphs, and one over the plain text before it, in window coordinates.
  private func points(_ h: UIHarness, in text: Text, run: Int) -> (link: float2, plain: float2) {
    let y = text.size.y * 0.5
    var link: float2?
    var plain: float2?
    for x in stride(from: Float(0), to: text.size.x, by: 1) {
      let index = text.runIndex(atLocal: float2(x, y))
      if index == run, link == nil { link = text.position + float2(x + 1, y) }
      if index == 0, plain == nil { plain = text.position + float2(x + 1, y) }
    }
    return (try! XCTUnwrap(link), try! XCTUnwrap(plain))
  }

  func testALinkReportsTapsAndHovers() {
    let markdown = MarkdownText("See [Cube](ref:cube) now")
    var tapped: [URL] = []
    var hovered: [URL?] = []
    markdown.onLinkTap = { tapped.append($0) }
    markdown.onLinkHover = { hovered.append($0) }
    markdown.linkStyle = { _ in MarkdownLinkStyle(hue: .orange) }
    let h = UIHarness(size: float2(400, 100)) { markdown }
    h.settle()
    let text = try! XCTUnwrap(h.all(Text.self).first)
    XCTAssertEqual(text.runs.map(\.string), ["See ", "Cube", " now"])
    let (link, plain) = points(h, in: text, run: 1)

    h.move(to: plain)
    XCTAssertEqual(hovered, [])
    h.move(to: link)
    XCTAssertEqual(hovered, [URL(string: "ref:cube")])
    XCTAssertEqual(h.pointerStyle, .link)
    XCTAssertEqual(text.runs[1].style.underline?.isActive, true, "a hovered link is underlined")
    h.move(to: plain)
    XCTAssertEqual(hovered, [URL(string: "ref:cube"), nil])
    XCTAssertNil(text.runs[1].style.underline)
    h.click(at: link)
    XCTAssertEqual(tapped, [URL(string: "ref:cube")])
    h.click(at: plain)
    XCTAssertEqual(tapped.count, 1)
  }

  func testALinkStyleColoursStrikesAndRefreshes() {
    let markdown = MarkdownText("[Old](ref:gone) and [Plain](https://example.com)")
    var struck = true
    markdown.linkStyle = { url in
      url.scheme == "ref" ? MarkdownLinkStyle(hue: .gray, isStruck: struck, help: "Deleted") : nil
    }
    let h = UIHarness(size: float2(400, 100)) { markdown }
    h.settle()
    let text = try! XCTUnwrap(h.all(Text.self).first)
    XCTAssertEqual(text.runs[0].style.strikethrough?.isActive, true)
    XCTAssertEqual(text.runs[0].style.foreground, .secondaryLabel)
    // A link with no style: the accent, underlined.
    XCTAssertEqual(text.runs[2].style.foreground, .accent)
    XCTAssertEqual(text.runs[2].style.underline?.isActive, true)
    struck = false
    markdown.refreshLinks(h.context)
    XCTAssertNil(text.runs[0].style.strikethrough)
    XCTAssertEqual(text.runs[0].style.foreground, .hue(.gray))
    XCTAssertEqual(text.runs[0].style.weight, .medium)
    XCTAssertNil(text.runs[0].style.underline)
  }
}

/// A reply in a body: `isStreaming` from state, actions in their closure.
@Component
final class StreamingReply : SingleChildElement {
  @State var streaming: Bool = true

  @UIElementBuilder var body: [UIElement] {
    ChatMessage(role: .assistant, title: "Claude", isStreaming: self.streaming) {
      Text("Working")
    } actions: {
      Button("Copy") {}
    }
    .frame(width: 360)
  }
}

/// What a test's `Pasteboard.write` received.
final class CopiedCode : @unchecked Sendable {
  private(set) var texts: [String] = []
  func add(_ text: String) { self.texts.append(text) }
}
