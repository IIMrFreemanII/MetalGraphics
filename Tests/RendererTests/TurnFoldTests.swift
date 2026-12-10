import AppKit
import MetalGraphicsAgent
@testable import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// Folded turns, runs of tool cards and the turn index, through a real `ChatPanel` over a store;
/// and a 200-turn chat measured.
@MainActor
final class TurnFoldTests: XCTestCase {
  private var directory: URL!
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var store: AgentChatStore!
  private var chatID: UUID!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("TurnFoldTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    app?.close()
    try? FileManager.default.removeItem(at: directory)
  }

  private static let toolNames = ["scene_inspect", "graph_query", "build", "run_tests", "ui_audit", "perf"]

  private static func tool(_ name: String, _ status: AgentToolStatus = .succeeded, _ index: Int) -> AgentBlockEntry {
    AgentBlockEntry(block: .tool(AgentToolRecord(callID: "call-\(index)", name: name, arguments: .object([:]), summary: "\(name) summary",
                                                 status: status, started: Date())))
  }

  private static func text(_ text: String) -> AgentBlockEntry { AgentBlockEntry(block: .text(text)) }

  /// A finished turn: a message, six distinct tool calls and a reply.
  private static func toolTurn(_ number: Int, reply: String? = nil) -> AgentTurn {
    var blocks = toolNames.enumerated().map { tool($1, .succeeded, $0) }
    blocks.append(text(reply ?? "Reply of turn \(number)."))
    return AgentTurn(number: number, message: AgentUserMessage(text: "Message of turn \(number)\nsecond line"), blocks: blocks,
                     status: .completed, finished: Date(), mode: .auto)
  }

  private func launchPanel(turns: [AgentTurn], id: String = "turnFoldTest") throws {
    store = AgentChatStore(directory: directory)
    chatID = store.newChat()
    store.update(chatID) { chat in
      chat.title = "Fold"
      chat.turns = turns
    }
    let cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    let document = SceneDocument(cameras: cameras)
    let controller = AgentChatController(store: store, document: document, cameras: cameras,
                                         environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport({ @Sendable agent in agent.finish() }) }
    let store = self.store!
    let scene = RetainedScene("Chat", id: id, defaultSize: CGSize(width: 380, height: 700)) { _ in
      ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    app.step(frames: 6)
  }

  /// Lets work hopped to the main actor (the panel's store writes) run, then the frames that follow.
  private func pump() async {
    try? await Task.sleep(nanoseconds: 80_000_000)
    app.step(frames: 6)
  }

  private var mountedToolCards: Int { window.all(ToolCallCard.self).filter(\.mounted).count }

  /// The transcript: the scroll view with the most to scroll.
  private func transcript() throws -> ScrollView {
    try XCTUnwrap(window.all(ScrollView.self).max { $0.scrollableSize.y < $1.scrollableSize.y })
  }

  // MARK: - Folding

  func testAFoldedTurnShowsItsFinalReplyAndAShowStepsButton() throws {
    try launchPanel(turns: [Self.toolTurn(1, reply: "The cube is red now."), Self.toolTurn(2)])
    XCTAssertTrue(window.shownTexts.contains { $0.contains("The cube is red now.") }, "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Show 6 steps"))
    XCTAssertFalse(window.shows("scene_inspect"), "a folded turn hides its tool cards")
    XCTAssertFalse(window.shows("Hide steps") && !window.shows("Show 6 steps"))
    // The newest finished turn is open: its steps (a run of six) and a Hide steps button.
    XCTAssertTrue(window.shows("Hide steps"))
    XCTAssertTrue(window.shownTexts.contains { $0.hasPrefix("6 tool calls: scene_inspect, graph_query") })
  }

  func testAFoldedTurnWithNoReplyTextStillOffersItsSteps() throws {
    var turn = Self.toolTurn(1)
    turn.blocks.removeLast()
    try launchPanel(turns: [turn, Self.toolTurn(2)])
    XCTAssertTrue(window.shows("Show 6 steps"))
    XCTAssertFalse(window.shownTexts.contains { $0.contains("Reply of turn 1.") })
  }

  func testClickingShowStepsUnfoldsThroughTheStoreAndHideStepsFoldsAgain() async throws {
    try launchPanel(turns: [Self.toolTurn(1), Self.toolTurn(2)])
    XCTAssertEqual(store.selectedChat.turns[0].folded, nil)
    try window.tap("Show 6 steps")
    await pump()
    XCTAssertEqual(store.selectedChat.turns[0].folded, false, "the click wrote the turn in the store")
    XCTAssertFalse(window.shows("Show 6 steps"))
    XCTAssertEqual(window.shownTexts.filter { $0 == "Hide steps" }.count, 2, "both turns are open now")
    try window.tap(try XCTUnwrap(window.find(text: "Hide steps").first(where: \.isShown)).text ?? "")
    await pump()
    XCTAssertEqual(store.selectedChat.turns[0].folded, true)
    XCTAssertTrue(window.shows("Show 6 steps"))
  }

  func testTheNewestFinishedTurnFoldsWhenAnotherOneFinishesAfterIt() async throws {
    try launchPanel(turns: [Self.toolTurn(1)])
    XCTAssertFalse(window.shows("Show 6 steps"))
    store.update(chatID) { $0.turns.append(Self.toolTurn(2)) }
    await pump()
    XCTAssertTrue(window.shows("Show 6 steps"), "turn 1 folded when turn 2 became the newest finished one")
  }

  // MARK: - Runs of tool cards

  func testARunOfFourSucceededToolsCollapsesAndExpandsOnClick() throws {
    let blocks = [Self.tool("scene_inspect", .succeeded, 0), Self.tool("scene_inspect", .succeeded, 1), Self.tool("graph_query", .succeeded, 2),
                  Self.tool("build", .succeeded, 3), Self.text("Done.")]
    try launchPanel(turns: [AgentTurn(number: 1, message: AgentUserMessage(text: "go"), blocks: blocks, status: .completed, mode: .auto)])
    let label = "4 tool calls: scene_inspect ×2, graph_query, build"
    XCTAssertTrue(window.shows(label), "\(window.shownTexts)")
    XCTAssertEqual(mountedToolCards, 0)
    try window.tap(label)
    app.step(frames: 4)
    XCTAssertEqual(mountedToolCards, 4)
    XCTAssertTrue(window.shows("Hide tool calls"))
    XCTAssertFalse(window.shows(label))
    try window.tap("Hide tool calls")
    app.step(frames: 4)
    XCTAssertEqual(mountedToolCards, 0)
    XCTAssertTrue(window.shows(label))
  }

  func testARunWithAFailedToolDoesNotCollapse() throws {
    let blocks = [Self.tool("a", .succeeded, 0), Self.tool("b", .succeeded, 1), Self.tool("c", .failed, 2), Self.tool("d", .succeeded, 3)]
    try launchPanel(turns: [AgentTurn(number: 1, message: AgentUserMessage(text: "go"), blocks: blocks, status: .completed, mode: .auto)])
    XCTAssertFalse(window.shownTexts.contains { $0.contains("tool calls:") }, "\(window.shownTexts)")
    XCTAssertEqual(mountedToolCards, 4)
  }

  func testTwoSucceededToolsDoNotCollapse() throws {
    let blocks = [Self.tool("a", .succeeded, 0), Self.tool("b", .succeeded, 1), Self.text("ok")]
    try launchPanel(turns: [AgentTurn(number: 1, message: AgentUserMessage(text: "go"), blocks: blocks, status: .completed, mode: .auto)])
    XCTAssertEqual(mountedToolCards, 2)
  }

  // MARK: - The turn index and keys

  func testTheIndexListsTheTurnsAndAClickScrollsToOne() async throws {
    try launchPanel(turns: (1...6).map { Self.toolTurn($0) })
    let button = try XCTUnwrap(window.find(HelpElement.self, where: { $0.text == "Jump to a turn" }).first)
    try button.tap()
    app.step(frames: 4)
    XCTAssertTrue(window.shows("Turn 1 · Message of turn 1"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Turn 6 · Message of turn 6"))
    let scroll = try transcript()
    XCTAssertGreaterThan(scroll.offset.y, 0, "the transcript starts at the newest turn")
    try window.tap("Turn 1 · Message of turn 1")
    await pump()
    XCTAssertLessThan(scroll.offset.y, 20, "turn 1's top is at the top of the view")
    XCTAssertEqual(store.selectedChat.turns[0].folded, false, "a folded turn opens when jumped to")
  }

  func testNoTurnsNoIndex() throws {
    try launchPanel(turns: [])
    XCTAssertTrue(window.find(HelpElement.self, where: { $0.text == "Jump to a turn" }).isEmpty)
  }

  func testOptionCommandArrowsStepBetweenTurns() throws {
    let long = (1...6).map { Self.text("Paragraph \($0) of a long reply that wraps over a few lines in this narrow chat column, so it is tall.") }
    let turns = (1...6).map { number -> AgentTurn in
      var turn = AgentTurn(number: number, message: AgentUserMessage(text: "Message \(number)"), blocks: long, status: .completed, mode: .auto)
      turn.folded = false
      return turn
    }
    try launchPanel(turns: turns)
    let scroll = try transcript()
    window.perform { scroll.scrollTo(offset: .zero, window.context) }
    app.step(frames: 4)
    XCTAssertEqual(scroll.offset.y, 0, accuracy: 0.5)
    window.press(.downArrow, modifiers: [.command, .option])
    app.settle()
    let first = scroll.offset.y
    XCTAssertGreaterThan(first, 0, "⌥⌘↓ scrolled to the next turn")
    window.press(.downArrow, modifiers: [.command, .option])
    app.settle()
    XCTAssertGreaterThan(scroll.offset.y, first)
    window.press(.upArrow, modifiers: [.command, .option])
    app.settle()
    XCTAssertEqual(scroll.offset.y, first, accuracy: 1, "⌥⌘↑ went back")
    window.press(.downArrow, modifiers: [.command])
    app.settle()
    XCTAssertEqual(scroll.offset.y, first, accuracy: 1, "⌘↓ alone is not a turn step")
  }

  // MARK: - A long chat

  private func ms(_ since: Date) -> Double { Date().timeIntervalSince(since) * 1000 }

  func testALongChatFoldsAndStaysCheap() throws {
    let turns = (1...200).map { Self.toolTurn($0) }
    store = AgentChatStore(directory: directory)
    chatID = store.newChat()
    store.update(chatID) { $0.turns = turns }
    let cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    let document = SceneDocument(cameras: cameras)
    let controller = AgentChatController(store: store, document: document, cameras: cameras,
                                         environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport({ @Sendable agent in agent.finish() }) }
    let store = self.store!
    let scene = RetainedScene("Chat", id: "turnFoldLong", defaultSize: CGSize(width: 380, height: 700)) { _ in
      ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    var started = Date()
    app.launch()
    let launch = ms(started)
    window = try XCTUnwrap(app.window(scene.id))
    started = Date()
    let firstFrames = app.settle()
    let firstLayout = ms(started)
    started = Date()
    app.step(frames: 10)
    let idleFrame = ms(started) / 10

    // (a) Every turn but the last is folded; only the last one's tool cards are in the tree.
    let chat = store.selectedChat
    XCTAssertEqual(chat.turns.filter(chat.isFolded).count, 199)
    XCTAssertFalse(chat.isFolded(chat.turns[199]))
    let views = window.all(ChatTurnView.self)
    XCTAssertEqual(views.count, 200, "every turn has a view")
    XCTAssertEqual(mountedToolCards, 0, "the folded turns show no tool card, and the last turn's six succeeded tools are one collapsed run")
    try window.tap("6 tool calls: scene_inspect, graph_query, build, run_tests, ui_audit, perf")
    app.settle()
    XCTAssertEqual(mountedToolCards, 6, "after opening the last turn's run: its six cards, and no other turn's")
    let lastCards = window.all(ToolCallCard.self).filter(\.mounted)
    XCTAssertEqual(lastCards.count, 6)

    // (b) A scroll of 2000 pt, and one fold toggled.
    let scroll = try transcript()
    let before = scroll.offset.y
    let identities = Set(window.all(ChatTurnView.self).map(ObjectIdentifier.init))
    started = Date()
    window.scroll(by: float2(0, 2000), at: float2(190, 300))
    var scrollFrames = app.settle()
    var scrolled = ms(started)
    if scroll.offset.y == before {
      started = Date()
      window.scroll(by: float2(0, -2000), at: float2(190, 300))
      scrollFrames = app.settle()
      scrolled = ms(started)
    }
    XCTAssertNotEqual(scroll.offset.y, before, "the transcript scrolled")
    // (c) No turn view was rebuilt by the scroll.
    XCTAssertEqual(Set(window.all(ChatTurnView.self).map(ObjectIdentifier.init)), identities)

    let target = chat.turns[100]
    started = Date()
    store.updateTurn(chatID, turn: target.id) { $0.folded = false }
    let toggleFrames = app.settle()
    let toggled = ms(started)
    XCTAssertTrue(window.all(ChatTurnView.self).contains { $0.turn.id == target.id && $0.turn.folded == false })
    print("TurnFoldTests elements in the tree: \(window.all(UIElement.self).count)")
    started = Date()
    store.update(chatID) { _ in }
    app.settle()
    print(String(format: "TurnFoldTests no-op revision: %.0f ms", ms(started)))
    // The same fold again and another turn's, once the first (which builds the views) is behind.
    var repeats: [Double] = []
    for index in [100, 100, 50, 50] {
      let turn = store.selectedChat.turns[index]
      let folded = !(store.selectedChat.turns[index].folded ?? true)
      started = Date()
      store.updateTurn(chatID, turn: turn.id) { $0.folded = folded }
      app.settle()
      repeats.append(ms(started))
    }

    print(String(format: "TurnFoldTests 200 turns: launch %.0f ms, first layout (settle, %d frames) %.0f ms, idle frame %.1f ms, scroll 2000 pt (%d frames) %.0f ms, toggle one fold (%d frames) %.0f ms, then %@ ms",
                 launch, firstFrames ?? -1, firstLayout, idleFrame, scrollFrames ?? -1, scrolled, toggleFrames ?? -1, toggled, repeats.map { String(format: "%.0f", $0) }.joined(separator: "/")))
  }
}
