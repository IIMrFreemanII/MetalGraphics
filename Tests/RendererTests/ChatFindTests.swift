import AppKit
import MetalGraphicsAgent
@testable import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// Find in chat (⌘F), the chat list's search over messages, ⌘K's palette of chats and ⌘L, through a real
/// `ChatPanel`. Keys go through `window.press` with ⌘, as AppKit sends them.
@MainActor
final class ChatFindTests: XCTestCase {
  private final class PanelBox: @unchecked Sendable { var panel: ChatPanel? }
  private var directory: URL!
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var store: AgentChatStore!
  private var panel: ChatPanel!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChatFindTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    app?.close()
    try? FileManager.default.removeItem(at: directory)
  }

  private func turn(_ number: Int, _ reply: String) -> AgentTurn {
    var turn = AgentTurn(number: number, message: AgentUserMessage(text: "Message \(number)"),
                         blocks: [AgentBlockEntry(block: .text(reply))], status: .completed, finished: Date(), mode: .auto)
    turn.folded = nil
    return turn
  }

  private func launchPanel() async throws {
    store = AgentChatStore(directory: directory)
    let cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    let document = SceneDocument(cameras: cameras)
    let controller = AgentChatController(store: store, document: document, cameras: cameras,
                                         environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport { @Sendable agent in agent.finish() } }
    let store = self.store!
    let made = PanelBox()
    let scene = RetainedScene("Chat", id: "chatFindTest", defaultSize: CGSize(width: 380, height: 700)) { _ in
      let panel = ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
      made.panel = panel
      return panel.frame(maxWidth: .infinity, maxHeight: .infinity).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    panel = try XCTUnwrap(made.panel)
    app.step(frames: 6)
  }

  /// A chat of 6 turns, long enough to scroll; "zebra" is in the replies of turns 2 and 5.
  @discardableResult
  private func addSixTurnChat() -> UUID {
    let filler = (1...4).map { _ in "A paragraph of a long reply that wraps over a few lines in this narrow chat column, so it is tall." }
      .joined(separator: " ")
    let id = store.newChat()
    store.update(id) { chat in
      chat.title = "Six"
      chat.turns = (1...6).map { number in
        turn(number, (number == 2 || number == 5 ? "A zebra crossed. " : "Nothing here. ") + filler)
      }
    }
    app.step(frames: 6)
    return id
  }

  private func settle(until condition: @autoclosure () -> Bool, timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      if Date() > deadline { XCTFail("Timed out", file: file, line: line); return }
      app.step()
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    app.step(frames: 4)
  }

  private func transcript() throws -> ScrollView {
    try XCTUnwrap(window.all(ScrollView.self).max { $0.scrollableSize.y < $1.scrollableSize.y })
  }

  private func commandKey(_ key: Character) {
    window.press(KeyEquivalent(key), modifiers: [.command])
    app.step(frames: 4)
  }

  func testCommandFShowsTheFindBarAndTypingCountsMatchingTurns() async throws {
    try await launchPanel()
    addSixTurnChat()
    XCTAssertFalse(window.shows("1 of 2"))
    commandKey("f")
    XCTAssertTrue(window.find(TextField.self).contains { ($0.element as? TextField)?.prompt == "Find in chat" }, "\(window.shownTexts)")
    window.type("zebra")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("1 of 2"), "\(window.shownTexts)")
  }

  func testCommandFWinsWhileTheComposerIsFocused() async throws {
    try await launchPanel()
    addSixTurnChat()
    try XCTUnwrap(window.find(TextEditor.self).first).tap()
    commandKey("f")
    XCTAssertTrue(window.find(TextField.self).contains { ($0.element as? TextField)?.prompt == "Find in chat" })
    window.type("zebra")
    app.step(frames: 4)
    XCTAssertEqual(panel.composerDocument.string, "", "the text went to the find field")
    XCTAssertTrue(window.shows("1 of 2"))
  }

  func testNextGoesToTheNextMatchingTurnUnfoldsItAndWrapsAround() async throws {
    try await launchPanel()
    let id = addSixTurnChat()
    let scroll = try transcript()
    commandKey("f")
    window.type("zebra")
    await settle(until: self.window.shows("1 of 2"))
    await settle(until: self.store.chat(id)?.turns[1].folded == false)
    let atSecond = scroll.offset.y
    XCTAssertEqual(store.chat(id)?.turns[4].folded, nil, "turn 5 is folded by default")
    XCTAssertTrue(store.chat(id)!.isFolded(store.chat(id)!.turns[4]))
    panel.stepFind(forward: true)
    await settle(until: self.store.chat(id)?.turns[4].folded == false)
    XCTAssertTrue(window.shows("2 of 2"))
    XCTAssertNotEqual(scroll.offset.y, atSecond, "the transcript scrolled to turn 5")
    panel.stepFind(forward: true)
    await settle(until: self.window.shows("1 of 2"))
    panel.stepFind(forward: false)
    await settle(until: self.window.shows("2 of 2"))
  }

  func testReturnInTheFieldGoesToTheNextMatch() async throws {
    try await launchPanel()
    addSixTurnChat()
    commandKey("f")
    window.type("zebra")
    app.step(frames: 4)
    window.press(.return)
    app.step(frames: 4)
    XCTAssertTrue(window.shows("2 of 2"), "\(window.shownTexts)")
  }

  func testNoMatchesAndEscapeClosesTheBar() async throws {
    try await launchPanel()
    addSixTurnChat()
    commandKey("f")
    window.type("qqqq")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("No matches"))
    window.press(.escape)
    app.step(frames: 4)
    XCTAssertFalse(window.find(TextField.self).contains { ($0.element as? TextField)?.prompt == "Find in chat" && $0.isShown })
    XCTAssertFalse(window.shows("No matches"))
    window.type("hello")
    app.step(frames: 3)
    XCTAssertEqual(panel.composerDocument.string, "hello", "the composer has the keys again")
  }

  func testTheChatListSearchFindsAWordOnlyInMessages() async throws {
    try await launchPanel()
    addSixTurnChat()
    let other = store.newChat()
    store.update(other) { chat in
      chat.title = "Lights"
      chat.turns = [turn(1, "Added a lamp.")]
    }
    app.step(frames: 4)
    try window.tap(store.selectedChat.displayTitle)
    app.step(frames: 3)
    try window.type("zebra", into: "Search chats")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("Six"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("in messages"))
    XCTAssertTrue(window.find(ListRow.self) { $0.label == "Lights" }.filter(\.isShown).isEmpty, "the header still names it, the list does not")
  }

  func testCommandKOpensThePaletteWithChatsAndChoosingOneSelectsIt() async throws {
    try await launchPanel()
    let six = addSixTurnChat()
    let other = store.newChat()
    store.update(other) { chat in
      chat.title = "Lights"
      chat.turns = [turn(1, "Added a lamp.")]
    }
    app.step(frames: 4)
    XCTAssertEqual(store.selectedChatID, other)
    commandKey("k")
    XCTAssertEqual(panel.composerDocument.string, "/")
    XCTAssertTrue(window.shows("Chat: Six"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Chats"))
    XCTAssertTrue(window.shows("/new"), "the commands follow")
    try window.tap("Chat: Six")
    await settle(until: self.store.selectedChatID == six)
    XCTAssertEqual(panel.composerDocument.string, "")
    XCTAssertFalse(window.shows("Chat: Six"), "the popup closed")
  }

  func testCommandKKeepsTheTextOfANonEmptyComposer() async throws {
    try await launchPanel()
    addSixTurnChat()
    try XCTUnwrap(window.find(TextEditor.self).first).tap()
    window.type("hello")
    commandKey("k")
    XCTAssertEqual(panel.composerDocument.string, "hello")
    XCTAssertFalse(window.shows("Start a new chat"))
  }

  func testCommandLFocusesTheComposer() async throws {
    try await launchPanel()
    addSixTurnChat()
    commandKey("f")
    commandKey("l")
    window.type("typed")
    app.step(frames: 3)
    XCTAssertEqual(panel.composerDocument.string, "typed")
  }
}
