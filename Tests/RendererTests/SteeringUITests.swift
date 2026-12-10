import AppKit
import MetalGraphicsAgent
@testable import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// Queued follow-ups, edit and resend, and branching, through a real `ChatPanel` over a store.
/// ⌥↩ itself arrives as an insert-newline command told apart by `NSEvent.modifierFlags`, which a
/// headless key press cannot set; `submit(optionHeld:)`, what that command calls, is tested directly.
@MainActor
final class SteeringUITests: XCTestCase {
  private var directory: URL!
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var store: AgentChatStore!
  private var controller: AgentChatController!
  private var panel: ChatPanel!
  private var chatID: UUID!

  private final class PanelBox: @unchecked Sendable { var panel: ChatPanel? }
  private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    func open() { lock.withLock { isOpen = true } }
    var opened: Bool { lock.withLock { isOpen } }
  }

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("SteeringUITests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    app?.close()
    try? FileManager.default.removeItem(at: directory)
  }

  private func turn(_ number: Int, _ text: String) -> AgentTurn {
    AgentTurn(number: number, message: AgentUserMessage(text: text), blocks: [AgentBlockEntry(block: .text("Reply \(number)."))],
              status: .completed, finished: Date(), mode: .auto)
  }

  private func launchPanel(turns: [AgentTurn] = [], queued: [AgentQueuedMessage] = [], script: FakeAgentTransport.Script? = nil) throws {
    store = AgentChatStore(directory: directory)
    chatID = store.newChat()
    store.update(chatID) { chat in
      chat.title = "Steering"
      chat.turns = turns
      chat.queued = queued
    }
    let cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    let document = SceneDocument(cameras: cameras)
    let controller = AgentChatController(store: store, document: document, cameras: cameras,
                                         environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport(script ?? { @Sendable agent in agent.finish() }) }
    self.controller = controller
    let store = self.store!
    let made = PanelBox()
    let scene = RetainedScene("Chat", id: "steeringTest", defaultSize: CGSize(width: 380, height: 700)) { _ in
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
  private var queuedRows: [ElementRef] { window.find(text: "Queued").filter(\.isShown) }

  // MARK: - Queue row

  func testAChatWithTwoQueuedMessagesShowsTwoRowsAndTheCrossRemovesOne() async throws {
    try launchPanel(queued: [AgentQueuedMessage(text: "First follow-up"), AgentQueuedMessage(text: "Second follow-up\nsecond line")])
    XCTAssertEqual(queuedRows.count, 2)
    XCTAssertTrue(window.shows("First follow-up"))
    XCTAssertTrue(window.shows("Second follow-up"), "the first line only")
    let row = try XCTUnwrap(queuedRows.first)
    let y = try XCTUnwrap(row.frame).center.y
    // The row's buttons, left to right: Edit, then the cross.
    let buttons = window.find(Button.self).filter { $0.isShown && abs(($0.frame?.center.y ?? -1000) - y) < 4 }
      .sorted { ($0.frame?.origin.x ?? 0) < ($1.frame?.origin.x ?? 0) }
    XCTAssertEqual(buttons.count, 2, "Edit and the cross")
    try XCTUnwrap(buttons.last).tap()
    await settle(until: self.chat.queued.count == 1)
    XCTAssertEqual(chat.queued.map(\.text), ["Second follow-up\nsecond line"])
    XCTAssertEqual(queuedRows.count, 1)
    XCTAssertFalse(window.shows("First follow-up"))
  }

  func testEditOnAQueuedRowPutsItsTextAndChipsInTheComposer() async throws {
    let reference = AgentReference.turn(1)
    let text = "Look at [Turn 1](\(reference.uri)) again"
    try launchPanel(turns: [turn(1, "Hello")], queued: [AgentQueuedMessage(text: text, references: [reference])])
    XCTAssertEqual(queuedRows.count, 1)
    let row = try XCTUnwrap(queuedRows.first)
    let y = try XCTUnwrap(row.frame).center.y
    let edit = try XCTUnwrap(window.find(text: "Edit").filter { $0.isShown && abs(($0.frame?.center.y ?? -1000) - y) < 4 }.first)
    try edit.tap()
    await settle(until: self.chat.queued.isEmpty)
    await settle(until: !self.panel.composerDocument.string.isEmpty)
    let composed = panel.composedMessage()
    XCTAssertEqual(composed.text, text, "the chip round-trips as the same link")
    XCTAssertEqual(composed.references, [reference])
    XCTAssertTrue(queuedRows.isEmpty)
  }

  // MARK: - Queue or send

  func testSubmitWithOptionQueuesWhileATurnRunsAndSendsOtherwise() async throws {
    let gate = Gate()
    try launchPanel(script: { @Sendable agent in
      while !gate.opened { try await Task.sleep(nanoseconds: 5_000_000) }
      agent.finish()
    })
    // Idle: ⌥↩ sends like ↩.
    panel.fill(text: "First", references: [])
    panel.submit(optionHeld: true)
    await settle(until: self.chat.runningTurn != nil)
    XCTAssertEqual(chat.turns.first?.message.text, "First")
    XCTAssertTrue(chat.queued.isEmpty)
    // Running: ⌥↩ queues and clears the composer; the row shows it.
    panel.fill(text: "After this", references: [])
    panel.submit(optionHeld: true)
    await settle(until: self.chat.queued.count == 1)
    XCTAssertEqual(chat.queued.map(\.text), ["After this"])
    XCTAssertEqual(chat.turns.count, 1)
    XCTAssertEqual(panel.composerDocument.string, "")
    XCTAssertEqual(queuedRows.count, 1)
    // Plain ↩ while running still reaches the running turn.
    panel.fill(text: "Now", references: [])
    panel.submit(optionHeld: false)
    await settle(until: self.panel.composerDocument.string.isEmpty)
    XCTAssertEqual(chat.queued.count, 1)
    gate.open()
    await settle(until: self.chat.turns.count == 2 && self.chat.turns.last?.status == .completed)
    XCTAssertEqual(chat.turns[1].message.text, "After this")
    XCTAssertTrue(queuedRows.isEmpty, "the row goes with the queue")
  }

  // MARK: - Turn footer

  /// Opens the footer's "⋯" menu: the last button on the row of "Undo Turn".
  private func openMore() throws {
    let y = try XCTUnwrap(window.find(text: "Undo Turn").first(where: \.isShown)?.frame).center.y
    let row = window.find(Button.self).filter { $0.isShown && abs(($0.frame?.center.y ?? -1000) - y) < 8 }
      .sorted { ($0.frame?.origin.x ?? 0) < ($1.frame?.origin.x ?? 0) }
    try XCTUnwrap(row.last).tap()
    app.step(frames: 4)
  }

  func testTheFooterKeepsUndoAndOffersEditAndBranchInTheMoreMenuWithoutClipping() throws {
    var long = turn(1, "One")
    for index in 0..<3 {
      long.blocks.append(AgentBlockEntry(block: .tool(AgentToolRecord(callID: "c\(index)", name: "build", arguments: .object([:]), summary: "s",
                                                                    status: .succeeded, started: Date()))))
    }
    long.costUSD = 0.123
    long.finished = long.started.addingTimeInterval(125)
    try launchPanel(turns: [long])
    XCTAssertTrue(window.shows("Undo Turn"))
    XCTAssertFalse(window.shows("Edit") || window.shows("Branch"), "they are in the menu")
    // The status line stays on one line and everything fits the 380 pt panel.
    let status = try XCTUnwrap(window.find(Text.self) { $0.text.hasPrefix("Done") }.first?.frame)
    XCTAssertLessThan(status.size.y, 20, "the status wrapped: \(status)")
    let y = try XCTUnwrap(window.find(text: "Undo Turn").first(where: \.isShown)?.frame).center.y
    for button in window.find(Button.self).filter({ $0.isShown && abs(($0.frame?.center.y ?? -1000) - y) < 8 }) {
      XCTAssertLessThanOrEqual(try XCTUnwrap(button.frame).max.x, 380, "clipped at the panel's edge")
    }
    try openMore()
    XCTAssertTrue(window.shows("Rewind to Here"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Edit"))
    XCTAssertTrue(window.shows("Branch"))
  }

  func testBranchStartsANewChatWithTheTurnsUpToThisOne() async throws {
    try launchPanel(turns: [turn(1, "One"), turn(2, "Two")])
    try openMore()
    try window.tap("Branch")
    await settle(until: self.store.selectedChatID != self.chatID)
    XCTAssertEqual(store.selectedChat.parent?.chatID, chatID)
    XCTAssertEqual(store.selectedChat.parent?.turn, 1)
    XCTAssertEqual(store.selectedChat.turns.map(\.number), [1])
    XCTAssertEqual(store.chat(chatID)?.turns.count, 2, "the original stays as it was")
    await settle(until: self.window.shows("Branched from “Steering” · turn 1"))
  }

  func testEditRewindsAndPutsTheMessageBackInTheComposer() async throws {
    try launchPanel()
    panel.fill(text: "Add a ball", references: [])
    panel.submit(optionHeld: false)
    await settle(until: self.chat.turns.last?.status == .completed)
    try openMore()
    try window.tap("Edit")
    await settle(until: self.chat.turns.first?.rewound == true)
    await settle(until: self.panel.composerDocument.string == "Add a ball")
    XCTAssertEqual(chat.turns.count, 1, "nothing was sent")
  }

  // MARK: - Branched caption

  func testBranchedFromShowsForABranchAndClickingItSelectsTheParent() async throws {
    try launchPanel(turns: [turn(1, "One")])
    let child = store.newChat()
    store.update(child) { chat in
      chat.turns = [turn(1, "One")]
      chat.parent = AgentChatParent(chatID: chatID, title: "Fix the toolbar", turn: 4)
    }
    store.select(child)
    app.step(frames: 6)
    XCTAssertTrue(window.shows("Branched from “Fix the toolbar” · turn 4"), "\(window.shownTexts)")
    try window.tap("Branched from “Fix the toolbar” · turn 4")
    await settle(until: self.store.selectedChatID == self.chatID)
    XCTAssertFalse(window.shows("Branched from “Fix the toolbar” · turn 4"))
  }
}
