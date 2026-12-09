import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// `MarkdownDocument`, `markdownText`, `richText`, `DiffDocument` and `diffView`.
@MainActor
final class ImmediateChatTextTests: XCTestCase {
  private static let source = """
    # Plan
    I moved **Cube** next to [Key Light](ref:light) and set its `color` to *red*.

    - Updated [Cube](ref:cube)
    - Checked [Old Sphere](ref:gone)
      - nested note

    > Shaders compile on save.

    ```
    let shade = 1.0
    ```
    """

  final class Log: @unchecked Sendable {
    var events: [MarkdownLinkEvent] = []
    var asked = 0
    var reverted = 0
  }

  private static func look(_ url: URL) -> MarkdownLinkLook? {
    switch url.path {
    case "cube": MarkdownLinkLook(hue: .orange, help: "Object Cube")
    case "light": MarkdownLinkLook(hue: .yellow, help: "Light Key Light")
    case "gone": MarkdownLinkLook(hue: .gray, isStruck: true, help: "Deleted in this turn")
    default: nil
    }
  }

  // MARK: Parsing

  func testBlocksAreHeadingParagraphNestedItemsQuoteAndCode() {
    let document = MarkdownDocument(Self.source, linkLook: Self.look)
    let blocks = document.blockSources
    XCTAssertEqual(blocks.count, 7)
    XCTAssertEqual(blocks[0], .heading(level: 1, text: "Plan"))
    guard case .paragraph = blocks[1] else { return XCTFail("\(blocks[1])") }
    XCTAssertEqual(blocks[2], .item(level: 0, marker: "\u{2022}", text: "Updated [Cube](ref:cube)"))
    XCTAssertEqual(blocks[4], .item(level: 1, marker: "\u{2022}", text: "nested note"))
    XCTAssertEqual(blocks[5], .quote("Shaders compile on save."))
    XCTAssertEqual(blocks[6], .code("let shade = 1.0"))
  }

  func testInlineRunsAreBoldItalicCodeAndLinks() {
    let document = MarkdownDocument(Self.source, linkLook: Self.look)
    let runs = document.runs(ofBlock: 1)
    XCTAssertEqual(runs.map(\.text), ["I moved ", "Cube", " next to ", "Key Light", " and set its ", "color", " to ", "red", "."])
    XCTAssertEqual(runs.filter(\.bold).map(\.text), ["Cube"])
    XCTAssertEqual(runs.filter(\.italic).map(\.text), ["red"])
    XCTAssertEqual(runs.filter(\.code).map(\.text), ["color"])
    XCTAssertEqual(runs.filter(\.link).map(\.text), ["Key Light"])
    XCTAssertEqual(document.linkCount, 3)
    XCTAssertEqual(document.url(ofLink: 0).absoluteString, "ref:light")
    XCTAssertEqual(document.label(ofLink: 2), "Old Sphere")
  }

  func testAStreamingHalfWrittenBoldStaysAsTyped() {
    let document = MarkdownDocument("Working on it: **bol")
    XCTAssertEqual(document.runs(ofBlock: 0).map(\.text).joined(), "Working on it: **bol")
    XCTAssertTrue(document.runs(ofBlock: 0).allSatisfy { !$0.bold })
    document.setText("Working on it: **bold**")
    XCTAssertEqual(document.runs(ofBlock: 0).filter(\.bold).map(\.text), ["bold"])
  }

  func testTheSameTextIsNotParsedAgainAndABlockThatDidNotChangeIsKept() {
    let document = MarkdownDocument("First\n\nSecond", linkLook: nil)
    XCTAssertEqual(document.parseCount, 1)
    document.setText("First\n\nSecond")
    XCTAssertEqual(document.parseCount, 1)
    let first = document.blocks[0]
    document.setText("First\n\nSecond and more")
    XCTAssertEqual(document.parseCount, 2)
    XCTAssertTrue(document.blocks[0] === first, "the block that did not change keeps its runs")
  }

  func testTheLinkLookIsAskedAtParseTimeOnly() {
    let log = Log()
    let document = MarkdownDocument("See [Cube](ref:cube).") { url in
      log.asked += 1
      return Self.look(url)
    }
    XCTAssertEqual(log.asked, 1)
    let h = ImmediateHarness(size: float2(400, 200)) { ui in ui.markdownText(document, .frame(width: 300)) }
    h.step(frames: 5)
    XCTAssertEqual(log.asked, 1)
  }

  // MARK: Links

  func testALinkIsFoundByItsTextAndAClickReturnsItsEvent() {
    let document = MarkdownDocument(Self.source, linkLook: Self.look)
    let log = Log()
    let h = ImmediateHarness(size: float2(500, 400)) { ui in
      ui.vstack(.padding(10).alignment(.topLeading).fill()) {
        if let event = ui.markdownText(document, .frame(width: 420)) { log.events.append(event) }
      }
    }
    h.step(frames: 3)
    XCTAssertNotNil(h.rect("Cube"), "a link is an automation item by its text")
    XCTAssertNotNil(h.rect("Key Light"))
    h.tap("Cube")
    h.step(frames: 2)
    XCTAssertTrue(log.events.contains(.tapped(1)), "\(log.events)")
    XCTAssertEqual(document.url(ofLink: 1).absoluteString, "ref:cube")
  }

  func testHoveringALinkReportsItAndLeavingReportsNil() {
    let document = MarkdownDocument(Self.source, linkLook: Self.look)
    let log = Log()
    let h = ImmediateHarness(size: float2(500, 400)) { ui in
      ui.vstack(.padding(10).alignment(.topLeading).fill()) {
        if let event = ui.markdownText(document, .frame(width: 420)) { log.events.append(event) }
      }
    }
    h.step(frames: 3)
    let cube = h.rect("Cube")!
    h.move(to: float2(cube.x + cube.z / 2, cube.y + cube.w / 2))
    h.step(frames: 2)
    XCTAssertEqual(log.events.last, .hovered(1))
    h.move(to: float2(490, 390))
    h.step(frames: 2)
    XCTAssertEqual(log.events.last, .hovered(nil))
  }

  func testHoveringALinkChangesWhatIsDrawn() {
    let document = MarkdownDocument("Open [Cube](ref:cube) now", linkLook: Self.look)
    let h = ImmediateHarness(size: float2(300, 80)) { ui in
      ui.vstack(.padding(10).alignment(.topLeading).fill()) { ui.markdownText(document, .frame(width: 280)) }
    }
    h.step(frames: 3)
    h.context.requestFrame()
    let before = h.renders
    let cube = h.rect("Cube")!
    h.move(to: float2(cube.x + cube.z / 2, cube.y + cube.w / 2))
    h.step(frames: 3)
    XCTAssertGreaterThan(h.renders, before, "the underline under the pointer is a new frame to draw")
  }

  func testALongParagraphWrapsAtTheWidth() {
    let long = String(repeating: "word ", count: 60)
    let document = MarkdownDocument(long)
    let h = ImmediateHarness(size: float2(400, 400)) { ui in
      ui.vstack(.alignment(.topLeading).fill()) { ui.markdownText(document, .frame(width: 200)) }
    }
    h.step(frames: 3)
    let rect = h.rect(String(long.dropLast()))
    XCTAssertNotNil(rect)
    XCTAssertLessThanOrEqual(rect!.z, 200.5)
    XCTAssertGreaterThan(rect!.w, 40, "several lines")
  }

  // MARK: Rich text

  func testRichTextDrawsRunsInOneParagraphAndKeepsItsLayoutAcrossFrames() {
    let runs = RichTextRuns()
    runs.append("Plain ", color: .label)
    runs.append("bold", weight: .bold, color: .label)
    runs.append(" and italic", italic: true, color: .accent)
    let h = ImmediateHarness(size: float2(300, 100)) { ui in
      ui.vstack(.padding(10).alignment(.topLeading).fill()) { ui.richText(runs, id: "rich") }
    }
    h.step(frames: 3)
    XCTAssertNotNil(h.rect("Plain bold and italic"))
    h.context.textCache.resetStats()
    h.step(frames: 5)
    XCTAssertEqual(h.context.textCache.misses, 0, "the cache answers an unchanged rich text")
  }

  // MARK: Diff

  private func longDiff() -> DiffDocument {
    DiffDocument(
      old: (0..<30).map { "let value\($0) = \($0)" }.joined(separator: "\n"),
      new: (0..<30).map { "let value\($0) = \($0 + 1)" }.joined(separator: "\n"))
  }

  func testALongDiffFoldsBehindAButtonThatShowsTheRest() {
    let document = longDiff()
    XCTAssertGreaterThan(document.rows.count, 12)
    let h = ImmediateHarness(size: float2(600, 800)) { ui in
      ui.vstack(.padding(10).alignment(.topLeading).fill()) {
        ui.diffView("diff", title: "Scene.metal", document: document, maxVisibleLines: 12, .frame(width: 520))
      }
    }
    h.step(frames: 3)
    let hidden = document.rows.count - 12
    XCTAssertNotNil(h.rect("Show \(hidden) more lines"))
    let folded = h.rect("Scene.metal")!
    h.tap("Show \(hidden) more lines")
    h.step(frames: 3)
    XCTAssertNil(h.rect("Show \(hidden) more lines"), "the button is gone once the rest is shown")
    XCTAssertEqual(h.rect("Scene.metal")!.y, folded.y)
    let nodes = h.context.automationNodes()
    XCTAssertTrue(nodes.contains { $0.label.contains("value29") }, "the last line is recorded")
  }

  func testAShortDiffHasNoButtonAndHeaderActionsAreRecorded() {
    let document = DiffDocument(old: "a\nb\nc", new: "a\nB\nc")
    let log = Log()
    let h = ImmediateHarness(size: float2(600, 300)) { ui in
      ui.vstack(.padding(10).alignment(.topLeading).fill()) {
        ui.diffView("diff", title: "File.swift", document: document, .frame(width: 400)) {
          if ui.button("Revert") { log.reverted += 1 }
        }
      }
    }
    h.step(frames: 3)
    XCTAssertNil(h.context.automationNodes().first { $0.label.hasPrefix("Show ") })
    h.tap("Revert")
    h.step(frames: 2)
    XCTAssertEqual(log.reverted, 1)
  }

  func testTheSameLinesAreNotParsedAgain() {
    let document = DiffDocument(old: "a", new: "b")
    XCTAssertEqual(document.parseCount, 1)
    document.setLines(DiffLine.lines(old: "a", new: "b"))
    XCTAssertEqual(document.parseCount, 1)
    document.setLines(DiffLine.lines(old: "a", new: "c"))
    XCTAssertEqual(document.parseCount, 2)
  }
}
