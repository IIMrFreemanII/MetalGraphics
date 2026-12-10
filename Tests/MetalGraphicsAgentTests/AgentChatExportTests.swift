import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// Markdown export of a chat, its renders in a folder beside it, `chat.export`, and the text search
/// behind find in chat and the chat list.
@MainActor
final class AgentChatExportTests: XCTestCase {
  private var store: AgentChatStore!
  private var directory: URL!

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("AgentChatExportTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func block(_ block: AgentBlock) -> AgentBlockEntry { AgentBlockEntry(block: block) }

  private func handMade(render: String? = nil) -> AgentChat {
    var first = AgentTurn(number: 1, message: AgentUserMessage(text: "Make the cube red"), status: .completed, mode: .auto)
    first.blocks = [
      block(.text("Done, it is red.")),
      block(.tool(AgentToolRecord(callID: "c1", name: "scene_edit", arguments: .null, summary: "Set colour", status: .succeeded, started: Date()))),
      block(.diff(AgentDiffRecord(file: "Cube.swift", oldText: "a\ncolor = blue\nz", newText: "a\ncolor = red\nz"))),
      block(.check(AgentCheckRecord(index: 1, title: "Colour", items: [.init(title: "red", passed: true)]))),
      block(.check(AgentCheckRecord(index: 2, title: "Lights", items: [.init(title: "on", passed: false)]))),
      block(.thinking(text: "hmm", tokens: nil, seconds: nil, streaming: false)),
    ]
    if let render {
      first.blocks.append(block(.render(AgentRenderRecord(index: 1, title: "Front", image: render, camera: .null))))
    }
    first.summary = AgentTurnSummary(files: [.init(path: "Cube.swift", added: 1, removed: 1, created: false)],
                                     checks: [.init(tool: "ui_audit", title: "Audit", passed: true, detail: "")])
    var rewound = AgentTurn(number: 2, message: AgentUserMessage(text: "Undone message"), status: .completed, mode: .auto)
    rewound.rewound = true
    var chat = AgentChat(customTitle: "Red cube", turns: [first, rewound])
    chat.id = UUID()
    return chat
  }

  func testMarkdownOfAHandMadeChat() {
    let markdown = AgentChatExport.markdown(handMade()) { _ in nil }
    XCTAssertTrue(markdown.hasPrefix("# Red cube\n"), markdown)
    XCTAssertTrue(markdown.contains("## Turn 1\n\n**You:** Make the cube red\n\nDone, it is red."), markdown)
    XCTAssertTrue(markdown.contains("- `scene_edit`: Set colour (succeeded)"), markdown)
    XCTAssertTrue(markdown.contains("```diff\n--- Cube.swift\n+++ Cube.swift\n-color = blue\n+color = red\n```"), markdown)
    XCTAssertTrue(markdown.contains("- Check Colour: passed\n- Check Lights: failed"), markdown)
    XCTAssertTrue(markdown.contains("**Summary:**\n- `Cube.swift` (+1 -1)\n- Check Audit: passed"), markdown)
    XCTAssertFalse(markdown.contains("hmm"), "thinking is skipped")
    XCTAssertFalse(markdown.contains("Turn 2"), "a rewound turn is left out")
    XCTAssertFalse(markdown.contains("Undone message"))
  }

  func testWriteCopiesRendersBesideTheFileAndLinksThemRelatively() throws {
    var chat = handMade()
    chat.id = store.newChat()
    let name = try store.writeFile(chat: chat.id, data: Data([1, 2, 3]))
    chat = { var c = handMade(render: name); c.id = chat.id; return c }()
    let written = try AgentChatExport.write(chat, store: store, to: directory.appendingPathComponent("Red cube"))
    XCTAssertEqual(written.lastPathComponent, "Red cube.md", "an extension is added")
    let text = try String(contentsOf: written, encoding: .utf8)
    XCTAssertTrue(text.contains("![Front](Red%20cube%20files/\(name))"), text)
    let copy = directory.appendingPathComponent("Red cube files").appendingPathComponent(name)
    XCTAssertEqual(try Data(contentsOf: copy), Data([1, 2, 3]))
  }

  func testAMissingImageIsLeftOut() throws {
    let chat = handMade(render: "gone.png")
    let written = try AgentChatExport.write(chat, store: store, to: directory.appendingPathComponent("out.md"))
    XCTAssertFalse(try String(contentsOf: written, encoding: .utf8).contains("!["))
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("out files").path))
  }

  func testChatExportCommandWritesTheFileAndRejectsARelativePath() async throws {
    let session = AgentSession(store: store, host: FakeApp(),
                               environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                               transportFactory: { FakeClaude({ @Sendable agent in agent.finish() }) })
    let id = store.selectedChatID
    store.update(id) { $0.turns = [AgentTurn(number: 1, message: AgentUserMessage(text: "Hello"), status: .completed, mode: .auto)] }
    let path = directory.appendingPathComponent("chat.md").path
    let result = try await AgentAutomation.perform("export", ["path": .string(path)], controller: session)
    XCTAssertEqual(result["path"].string, path)
    XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("**You:** Hello"))
    do {
      _ = try await AgentAutomation.perform("export", ["path": "relative.md"], controller: session)
      XCTFail("a relative path is invalid")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_arguments")
    }
    XCTAssertTrue(AgentAutomation.chatCommands.contains("export"))
  }

  // MARK: - Search

  func testMatchesFindsTurnsByTextCaseInsensitivelyAndTheTitleCountsForTurnOne() {
    var one = AgentTurn(number: 1, message: AgentUserMessage(text: "Hello"), status: .completed, mode: .auto)
    one.blocks = [block(.tool(AgentToolRecord(callID: "c", name: "t", arguments: .null, summary: "Moved the Zebra", status: .succeeded, started: Date())))]
    var two = AgentTurn(number: 2, message: AgentUserMessage(text: "Next"), status: .completed, mode: .auto)
    two.blocks = [block(.notice("a zebra notice", isError: false)), block(.interjection(AgentUserMessage(text: "and a ZEBRA")))]
    let three = AgentTurn(number: 3, message: AgentUserMessage(text: "Nothing"), status: .completed, mode: .auto)
    let chat = AgentChat(customTitle: "Giraffe", turns: [one, two, three])
    XCTAssertEqual(AgentChatSearch.matches(chat, query: "zebra"), [1, 2])
    XCTAssertEqual(AgentChatSearch.matches(chat, query: "giraffe"), [1], "the title counts for turn 1 only")
    XCTAssertEqual(AgentChatSearch.matches(chat, query: "  "), [])
    XCTAssertEqual(AgentChatSearch.matches(chat, query: "nope"), [])
    XCTAssertEqual(AgentChatSearch.text(of: two), "Next\na zebra notice\nand a ZEBRA")
  }

  func testChatIDsMatchingSearchesTitlesAndTextAndFollowsChanges() {
    let first = store.selectedChatID
    store.update(first) { $0.turns = [AgentTurn(number: 1, message: AgentUserMessage(text: "Crème brûlée"), status: .completed, mode: .auto)] }
    let second = store.newChat()
    store.update(second) { chat in
      chat.title = "Lights"
      chat.turns = [AgentTurn(number: 1, message: AgentUserMessage(text: "A lamp"), status: .completed, mode: .auto)]
    }
    XCTAssertEqual(store.chatIDs(matching: "creme"), [first], "diacritics and case are ignored")
    XCTAssertEqual(store.chatIDs(matching: "LIGHTS"), [second], "titles too")
    XCTAssertEqual(store.chatIDs(matching: ""), [])
    XCTAssertEqual(store.chatIDs(matching: "lamp"), [second])
    store.update(second) { $0.turns[0].message.text = "A zebra" }
    XCTAssertEqual(store.chatIDs(matching: "lamp"), [], "the index follows the chat's revision")
    XCTAssertEqual(store.chatIDs(matching: "zebra"), [second])
    store.rename(second, to: "Stripes")
    XCTAssertEqual(store.chatIDs(matching: "stripes"), [second], "and its title")
  }
}
