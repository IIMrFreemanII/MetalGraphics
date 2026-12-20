@testable import MetalGraphicsCore
import XCTest

/// The core's markdown parser (`MarkdownBlock`, `MarkdownInline`, `MarkdownCode`), which both
/// UIs draw from: fences with languages, tables, rules, task lists, images, three list levels,
/// strikethrough, and what streaming text looks like half-way.
final class MarkdownParserTests: XCTestCase {
  func testAFenceKeepsItsLanguageAndAnUnclosedOneRunsToTheEnd() {
    XCTAssertEqual(MarkdownBlock.parse("```swift\nlet a = 1\n```\nafter"), [
      .code(language: "swift", text: "let a = 1"), .paragraph("after"),
    ])
    XCTAssertEqual(MarkdownBlock.parse("~~~ python extra\nx = 1\n~~~"), [.code(language: "python", text: "x = 1")])
    XCTAssertEqual(MarkdownBlock.parse("```\nstill streaming\nmore"), [.code(language: "", text: "still streaming\nmore")])
    // A shorter or other fence inside does not close it.
    XCTAssertEqual(MarkdownBlock.parse("````md\n```swift\ninner\n```\n````"), [
      .code(language: "md", text: "```swift\ninner\n```"),
    ])
  }

  func testHeadingsToSixLevels() {
    XCTAssertEqual(MarkdownBlock.parse("# One\n#### Four ##\n####### seven"), [
      .heading(level: 1, text: "One"), .heading(level: 4, text: "Four"), .paragraph("####### seven"),
    ])
    XCTAssertEqual(MarkdownBlock.parse("#hashtag"), [.paragraph("#hashtag")])
  }

  func testRules() {
    XCTAssertEqual(MarkdownBlock.parse("above\n\n---\n***\n_ _ _\nbelow"), [
      .paragraph("above"), .rule, .rule, .rule, .paragraph("below"),
    ])
    XCTAssertEqual(MarkdownBlock.parse("--"), [.paragraph("--")])
  }

  func testAPipeTableWithAlignments() {
    let source = """
      | Name | Count | Note |
      |:-----|:-----:|-----:|
      | a | 1 | x \\| y |
      | b | 2 |
      not a row
      """
    XCTAssertEqual(MarkdownBlock.parse(source), [
      .table(MarkdownTable(
        header: ["Name", "Count", "Note"], alignments: [.leading, .center, .trailing],
        rows: [["a", "1", "x | y"], ["b", "2", ""]])),
      .paragraph("not a row"),
    ])
    // Without its delimiter row yet (streaming), the header is a paragraph.
    XCTAssertEqual(MarkdownBlock.parse("| a | b |"), [.paragraph("| a | b |")])
    // A delimiter with another column count is not a table.
    XCTAssertEqual(MarkdownBlock.parse("| a | b |\n|---|"), [.paragraph("| a | b | |---|")])
    XCTAssertEqual(MarkdownBlock.parse("a | b\n--- | ---\n1 | 2"), [
      .table(MarkdownTable(header: ["a", "b"], alignments: [.leading, .leading], rows: [["1", "2"]])),
    ])
  }

  func testTaskItems() {
    XCTAssertEqual(MarkdownBlock.parse("- [ ] todo\n- [x] done\n  - [X] nested\n- [y] not a box\n- []"), [
      .task(level: 0, checked: false, text: "todo"), .task(level: 0, checked: true, text: "done"),
      .task(level: 1, checked: true, text: "nested"), .item(level: 0, marker: "\u{2022}", text: "[y] not a box"),
      .item(level: 0, marker: "\u{2022}", text: "[]"),
    ])
  }

  func testThreeListLevelsByIndentWhateverItsStep() {
    let twos = MarkdownBlock.parse("- a\n  - b\n    - c\n      - d\n  - e\n- f")
    XCTAssertEqual(twos.map(Self.level), [0, 1, 2, 2, 1, 0])
    let fours = MarkdownBlock.parse("1. a\n    - b\n        - c\n2) d")
    XCTAssertEqual(fours.map(Self.level), [0, 1, 2, 0])
    XCTAssertEqual(fours.last, .item(level: 0, marker: "2.", text: "d"))
    // A stray space is not a level.
    XCTAssertEqual(MarkdownBlock.parse("- a\n - b").map(Self.level), [0, 0])
    // A paragraph between lists starts the next one afresh.
    XCTAssertEqual(MarkdownBlock.parse("  - a\n\ntext\n\n  - b").map(Self.level), [0, -1, 0])
  }

  private static func level(_ block: MarkdownBlock) -> Int {
    switch block {
    case .item(let level, _, _), .task(let level, _, _): level
    default: -1
    }
  }

  func testAnImageOnALineOfItsOwn() {
    XCTAssertEqual(MarkdownBlock.parse("![The cube](renders/cube.png)\n\ntext ![inline](x.png)"), [
      .image(alt: "The cube", source: "renders/cube.png"), .paragraph("text ![inline](x.png)"),
    ])
    XCTAssertEqual(MarkdownBlock.parse("![no source]()"), [.paragraph("![no source]()")])
  }

  func testStrikethroughNestsWithTheOtherStyles() {
    let spans = MarkdownInline.parse("a ~~b **c**~~ ~~open")
    XCTAssertEqual(spans.map(\.text), ["a ", "b ", "c", " ~~open"])
    XCTAssertEqual(spans.map(\.strikethrough), [false, true, true, false])
    XCTAssertEqual(spans.map(\.bold), [false, false, true, false])
  }

  func testCodeRunsFollowTheStylerAcrossLines() {
    let runs = MarkdownCode.runs("let a = 1 /* x\ny */ \"s\"", styler: MarkdownCode.builtInStyler("Swift"))
    XCTAssertEqual(runs.map(\.text).joined(), "let a = 1 /* x\ny */ \"s\"", "the runs are the code")
    XCTAssertEqual(runs.first, MarkdownCode.Run("let", .keyword))
    XCTAssertTrue(runs.contains(MarkdownCode.Run("/* x", .comment)))
    XCTAssertTrue(runs.contains(MarkdownCode.Run("y */", .comment)), "the comment's state carries to the next line")
    XCTAssertTrue(runs.contains { $0.token == .string })
    XCTAssertEqual(MarkdownCode.runs("x = 1", styler: MarkdownCode.builtInStyler("python")), [MarkdownCode.Run("x = 1", .plain)])
    XCTAssertNotNil(MarkdownCode.builtInStyler("markdown"))
    XCTAssertEqual(MarkdownCode.runs("", styler: nil), [])
  }

  func testStreamingAReplyOnlyChangesItsLastBlocks() {
    let reply = "Intro.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```swift\nlet x = 1\n```"
    var previous: [MarkdownBlock] = []
    for end in stride(from: 1, through: reply.count, by: 3) {
      let blocks = MarkdownBlock.parse(String(reply.prefix(end)))
      // Every block but the last two (one being typed, one it may turn into) stays as it was.
      for (index, block) in previous.dropLast(2).enumerated() {
        XCTAssertEqual(blocks[index], block, "at \(end)")
      }
      previous = blocks
    }
    XCTAssertEqual(MarkdownBlock.parse(reply).count, 3)
  }
}
