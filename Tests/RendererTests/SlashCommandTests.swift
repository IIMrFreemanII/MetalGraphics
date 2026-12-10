import AppKit
import MetalGraphicsAgent
@testable import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// `/` in the composer: the entries (`SlashCommands.items`), the popup in a real `ChatPanel`, and saving a
/// message as a prompt from the turn footer's "⋯" menu.
@MainActor
final class SlashCommandTests: XCTestCase {
  private var directory: URL!
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var store: AgentChatStore!
  private var controller: AgentChatController!
  private var panel: ChatPanel!
  private var chatID: UUID!

  private final class PanelBox: @unchecked Sendable { var panel: ChatPanel? }

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("SlashCommandTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    app?.close()
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Entries

  private let models: [(id: String, title: String)] = [("claude-opus-5-5", "Opus 5.5"), ("claude-sonnet-5-5", "Sonnet 5.5")]

  private func finished(_ number: Int, unchecked: Bool = false) -> AgentTurn {
    var turn = AgentTurn(number: number, message: AgentUserMessage(text: "Turn \(number)"), blocks: [AgentBlockEntry(block: .text("Reply."))],
                         status: .completed, finished: Date(), mode: .auto)
    if unchecked {
      turn.summary = AgentTurnSummary(unchecked: [.init(tool: "capture", title: "Screenshot", reason: "not run")])
    }
    return turn
  }

  private func labels(_ query: String, turns: [AgentTurn] = [], actions: [String] = [], prompts: [AgentSavedPrompt] = []) -> [String] {
    SlashCommands.items(query: query, chat: AgentChat(turns: turns), actions: actions, prompts: prompts, models: models).map(\.label)
  }

  func testFilteringIsCaseInsensitiveOnTheLabelWithoutTheSlash() {
    XCTAssertTrue(labels("pl").contains("/mode plan"))
    XCTAssertTrue(labels("PL").contains("/mode plan"))
    XCTAssertEqual(labels("mode pl"), ["/mode plan"])
    XCTAssertFalse(labels("new").contains("/mode auto"))
    XCTAssertEqual(labels("zzz"), [])
  }

  func testAnEmptyQueryKeepsTheBuiltInsInOrder() {
    XCTAssertEqual(labels(""), [
      "/new", "/mode auto", "/mode ask", "/mode plan", "/model Opus 5.5", "/model Sonnet 5.5", "/model default",
      "/effort low", "/effort medium", "/effort high", "/effort xhigh", "/effort max", "/effort default",
    ])
  }

  func testVerifyOnlyShowsWhenTheLastTurnHasUncheckedEntries() {
    XCTAssertFalse(labels("verify", turns: [finished(1)]).contains("/verify"))
    XCTAssertFalse(labels("verify", turns: [finished(1, unchecked: true), finished(2)]).contains("/verify"), "only the last turn counts")
    XCTAssertEqual(labels("verify", turns: [finished(1, unchecked: true)]), ["/verify"])
  }

  func testTurnCommandsNeedTurns() {
    XCTAssertTrue(labels("branch").isEmpty)
    XCTAssertTrue(labels("fold").isEmpty)
    XCTAssertEqual(labels("branch", turns: [finished(1)]), ["/branch"])
    XCTAssertEqual(labels("summarize", turns: [finished(1)]), ["/summarize"])
    XCTAssertEqual(labels("fold", turns: [finished(1)]), ["/fold all", "/unfold all"])
  }

  func testActionsAndPromptsAppearWhenGivenAndFilterByName() {
    XCTAssertFalse(labels("").contains("/Fix with Claude"))
    let prompts = [AgentSavedPrompt(name: "Round corners", text: "Round the corners\nof every card"), AgentSavedPrompt(name: "Dark", text: "Make it dark")]
    let items = SlashCommands.items(query: "", chat: AgentChat(), actions: ["Fix with Claude"], prompts: prompts, models: models)
    XCTAssertEqual(items.filter { $0.group == "Actions" }.map(\.label), ["/Fix with Claude"])
    XCTAssertEqual(items.first { $0.group == "Actions" }?.detail, "On the items in the message")
    XCTAssertEqual(items.filter { $0.group == "Prompts" }.map(\.label), ["/Round corners", "/Dark"])
    XCTAssertEqual(items.last?.detail, "Make it dark")
    XCTAssertEqual(items.first { $0.label == "/Round corners" }?.detail, "Round the corners", "the first line")
    XCTAssertEqual(labels("round", prompts: prompts), ["/Round corners"])
    XCTAssertEqual(labels("fix", actions: ["Fix with Claude"]), ["/Fix with Claude"])
  }

  func testAtMostFortyItemsAndPromptDetailsAreCutTo60() {
    let prompts = (0..<60).map { AgentSavedPrompt(name: "Prompt \($0)", text: String(repeating: "y", count: 100)) }
    let items = SlashCommands.items(query: "", chat: AgentChat(), actions: [], prompts: prompts, models: models)
    XCTAssertEqual(items.count, 40)
    XCTAssertEqual(items.last?.detail?.count, 60)
    XCTAssertEqual(SlashCommands.items(query: "prompt", chat: AgentChat(), actions: [], prompts: prompts, models: models).count, 40)
  }

  // MARK: - The panel

  private func launchPanel(turns: [AgentTurn] = [], prompts: [AgentSavedPrompt] = []) async throws {
    store = AgentChatStore(directory: directory)
    chatID = store.newChat()
    store.update(chatID) { chat in
      chat.title = "Slash"
      chat.turns = turns
    }
    let cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    let document = SceneDocument(cameras: cameras)
    let controller = AgentChatController(store: store, document: document, cameras: cameras,
                                         environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport { @Sendable agent in agent.finish() } }
    self.controller = controller
    for prompt in prompts { controller.session.prompts.save(name: prompt.name, text: prompt.text) }
    let store = self.store!
    let made = PanelBox()
    let scene = RetainedScene("Chat", id: "slashTest", defaultSize: CGSize(width: 380, height: 700)) { _ in
      let panel = ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
      made.panel = panel
      return panel.frame(maxWidth: .infinity, maxHeight: .infinity).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    panel = try XCTUnwrap(made.panel)
    app.step(frames: 6)
    // The panel takes the prompt library from the main actor when it mounts.
    for _ in 0..<20 { try await Task.sleep(nanoseconds: 5_000_000); app.step() }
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

  private var chat: AgentChat { store.selectedChat }

  private func focusComposer() throws {
    try XCTUnwrap(window.find(TextEditor.self).first).tap()
  }

  func testTypingASlashShowsTheCommandsPopup() async throws {
    try await launchPanel()
    try focusComposer()
    window.type("/")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("/new"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Start a new chat"))
    XCTAssertTrue(window.shows("Commands"))
  }

  func testTypingModePlAndReturnSwitchesToPlanAndClearsTheComposer() async throws {
    try await launchPanel()
    try focusComposer()
    window.type("/mode pl")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("/mode plan"))
    window.press(.return)
    await settle(until: self.chat.mode == .plan)
    XCTAssertEqual(panel.composerDocument.string, "")
    XCTAssertFalse(window.shows("/mode plan"), "the popup closed")
    XCTAssertTrue(chat.turns.isEmpty, "nothing was sent")
  }

  func testNewStartsANewChat() async throws {
    // An untouched chat is reused by `newChat`, so this one has a turn.
    try await launchPanel(turns: [finished(1)])
    try focusComposer()
    window.type("/new")
    app.step(frames: 4)
    window.press(.return)
    await settle(until: self.store.selectedChatID != self.chatID)
    XCTAssertEqual(panel.composerDocument.string, "")
  }

  func testModelAndEffortCommandsSetTheChat() async throws {
    try await launchPanel()
    try focusComposer()
    window.type("/model Sonnet")
    app.step(frames: 4)
    window.press(.return)
    await settle(until: self.chat.model == "claude-sonnet-5-5")
    window.type("/effort xhigh")
    app.step(frames: 4)
    window.press(.return)
    await settle(until: self.chat.effort == .xhigh)
  }

  func testFoldAllFoldsFinishedTurns() async throws {
    try await launchPanel(turns: [finished(1), finished(2)])
    try focusComposer()
    window.type("/unfold")
    app.step(frames: 4)
    window.press(.return)
    await settle(until: self.chat.turns.allSatisfy { $0.folded == false })
    window.type("/fold all")
    app.step(frames: 4)
    window.press(.return)
    await settle(until: self.chat.turns.allSatisfy { $0.folded == true })
  }

  func testEscapeClosesThePopupUntilTheTextChanges() async throws {
    try await launchPanel()
    try focusComposer()
    window.type("/mo")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("/mode plan"))
    window.press(.escape)
    app.step(frames: 4)
    XCTAssertFalse(window.shows("/mode plan"))
    XCTAssertEqual(panel.composerDocument.string, "/mo", "Escape keeps the text")
    window.type("d")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("/mode plan"), "a change of text opens it again")
  }

  func testWithNothingToChooseReturnSendsTheMessage() async throws {
    try await launchPanel()
    try focusComposer()
    window.type("/usr/bin broke")
    app.step(frames: 4)
    window.press(.return)
    await settle(until: self.chat.turns.last?.message.text == "/usr/bin broke")
  }

  func testAtStillOpensTheReferencePopup() async throws {
    try await launchPanel(turns: [finished(1)])
    try focusComposer()
    window.type("@")
    app.step(frames: 4)
    XCTAssertFalse(window.shows("Start a new chat"), "not the slash popup")
    XCTAssertTrue(window.shows("Turns") || window.shows("Turn 1") || window.shows("Turn 1: Turn 1") || window.shows("No matches"), "\(window.shownTexts)")
    window.type(" and /")
    app.step(frames: 4)
    XCTAssertFalse(window.shows("Start a new chat"), "a slash in the middle is not a command")
  }

  func testChoosingASavedPromptPutsItsTextInTheComposer() async throws {
    try await launchPanel(prompts: [AgentSavedPrompt(name: "Round corners", text: "Round the corners of every card")])
    try focusComposer()
    window.type("/round")
    app.step(frames: 4)
    XCTAssertTrue(window.shows("/Round corners"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Prompts"))
    window.press(.return)
    await settle(until: self.panel.composerDocument.string == "Round the corners of every card")
    XCTAssertFalse(window.shows("/Round corners"))
    XCTAssertTrue(chat.turns.isEmpty, "nothing was sent")
  }

  func testAPromptWithAReferenceLinkBecomesAChip() async throws {
    let link = "[Turn 1](\(AgentReference.turn(1).uri))"
    try await launchPanel(turns: [finished(1)], prompts: [AgentSavedPrompt(name: "Look", text: "Look at \(link) again")])
    try focusComposer()
    window.type("/look")
    app.step(frames: 4)
    window.press(.return)
    await settle(until: !self.panel.composerDocument.string.isEmpty)
    let composed = panel.composedMessage()
    XCTAssertEqual(composed.references, [AgentReference.turn(1)])
    XCTAssertEqual(composed.text, "Look at \(link) again")
  }

  // MARK: - Save as Prompt

  func testSaveAsPromptInTheFooterMenuSavesTheMessageAndTellsHowToUseIt() async throws {
    try await launchPanel(turns: [finished(2)])
    let y = try XCTUnwrap(window.find(text: "Undo Turn").first(where: \.isShown)?.frame).center.y
    let row = window.find(Button.self).filter { $0.isShown && abs(($0.frame?.center.y ?? -1000) - y) < 8 }
      .sorted { ($0.frame?.origin.x ?? 0) < ($1.frame?.origin.x ?? 0) }
    try XCTUnwrap(row.last).tap()
    app.step(frames: 4)
    try window.tap("Save as Prompt")
    await settle(until: self.controller.session.prompts.prompts.count == 1)
    XCTAssertEqual(controller.session.prompts.prompts, [AgentSavedPrompt(name: "Turn 2", text: "Turn 2")])
    await settle(until: self.window.shows("Saved as prompt “Turn 2”: type / to use it"))
  }
}
