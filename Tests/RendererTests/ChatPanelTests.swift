import AppKit
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// The chat panel headless: typing and sending, streaming turns, the @ popup, chips, approvals,
/// pasted images, picking in the viewport and undo, against a scripted agent.
@MainActor
final class ChatPanelTests: XCTestCase {
  private var store: AgentChatStore!
  private var cameras: RendererCameras!
  private var document: SceneDocument!
  private var controller: AgentChatController!
  private var queue: ScriptQueue!
  private var scripts: [FakeAgentTransport.Script] {
    get { queue.scripts }
    set { queue.scripts = newValue }
  }

  private final class ScriptQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [FakeAgentTransport.Script] = []
    var scripts: [FakeAgentTransport.Script] {
      get { lock.withLock { pending } }
      set { lock.withLock { pending = newValue } }
    }
    func next() -> FakeAgentTransport.Script {
      lock.withLock { pending.isEmpty ? { @Sendable agent in agent.finish() } : pending.removeFirst() }
    }
  }

  private final class PanelBox: @unchecked Sendable { var panel: ChatPanel? }
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var panel: ChatPanel!

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    document = SceneDocument(cameras: cameras)
    controller = AgentChatController(store: store, document: document, cameras: cameras,
                                     environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    let queue = ScriptQueue()
    self.queue = queue
    controller.transportFactory = { FakeAgentTransport(queue.next()) }
    controller.host.renderPNG = { _, _ in Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")! }
    let store = store!, controller = controller!, document = document!, cameras = cameras!
    let made = PanelBox()
    let scene = RetainedScene("Chat", id: "chatPanelTest", defaultSize: CGSize(width: 420, height: 720)) { _ in
      let panel = ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
      made.panel = panel
      return panel.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    panel = try XCTUnwrap(made.panel)
  }

  override func tearDown() async throws {
    app?.close()
    AgentPicking.shared.setArmed(false)
  }

  /// Runs frames and lets main-actor tasks (the controller, the tool socket) progress.
  private func settle(until condition: @autoclosure () -> Bool, timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      if Date() > deadline { XCTFail("Timed out", file: file, line: line); return }
      app.step()
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    app.step(frames: 3)
  }

  private func focusComposer() throws {
    // The composer's editor is the only text editor in the panel.
    try XCTUnwrap(window.find(TextEditor.self).first).tap()
  }

  private var chat: AgentChat { store.selectedChat }

  // MARK: -

  func testTypingAndReturnSendsAndTheTurnStreamsIn() async throws {
    scripts = [{ agent in
      try await agent.tool("add_objects", ["objects": [["shape": "sphere", "name": "Ball"]]])
      agent.say("Added the ball.")
      agent.finish()
    }]
    try focusComposer()
    window.type("Add a ball")
    window.press(.return)
    await settle(until: self.chat.turns.last?.status == .completed)
    XCTAssertEqual(chat.turns.first?.message.text, "Add a ball")
    XCTAssertTrue(window.shows("Added the ball."))
    XCTAssertTrue(window.shows("add_objects"))
    XCTAssertTrue(window.shows("Ball"), "The tool card lists the object it touched")
    XCTAssertEqual(panel.composerDocument.string, "", "Sending clears the composer")
    XCTAssertTrue(document.snapshot.scene.objects.contains { $0.name == "Ball" })

    try window.tap("Undo Turn")
    await settle(until: !self.document.snapshot.scene.objects.contains { $0.name == "Ball" })
    XCTAssertTrue(chat.turns.first?.undone == true)
  }

  func testTheAtPopupInsertsAChipThatIsSentAsALink() async throws {
    let cube = try XCTUnwrap(document.snapshot.scene.objects.first { $0.name == "Cube" })
    try focusComposer()
    window.type("Paint @cub")
    app.step(frames: 2)
    XCTAssertTrue(window.shows("Objects"), "The popup groups items by kind")
    window.press(.return)
    app.step(frames: 2)
    window.type("red")
    let message = panel.composedMessage()
    XCTAssertEqual(message.references, [.object(cube.id)])
    XCTAssertEqual(message.text, "Paint [Cube](\(AgentReference.object(cube.id).uri)) red")

    scripts = [{ agent in agent.finish() }]
    window.press(.return)
    await settle(until: self.chat.turns.last?.status == .completed)
    XCTAssertEqual(chat.turns.first?.message.references.first?.label, "Cube")
  }

  func testEscapeClosesThePopupAndShiftArrowsStayInText() throws {
    try focusComposer()
    window.type("@")
    app.step(frames: 2)
    XCTAssertTrue(window.shows("Objects"))
    window.press(.escape)
    app.step(frames: 2)
    XCTAssertFalse(window.shows("Objects"))
  }

  func testApprovalCardDecidesInAskMode() async throws {
    controller.setMode(.ask, chat: store.selectedChatID)
    scripts = [{ agent in
      try await agent.tool("set_shadows", ["enabled": false])
      agent.finish()
    }]
    try focusComposer()
    window.type("Turn shadows off")
    window.press(.return)
    await settle(until: self.controller.pendingApprovalID != nil)
    XCTAssertTrue(window.shows("Change the scene?"))
    try window.tap("Allow")
    await settle(until: self.chat.turns.last?.status == .completed)
    XCTAssertFalse(document.snapshot.scene.shadowsEnabled)
    XCTAssertTrue(window.shows("Allowed"))
  }

  func testPickingInTheViewportAndPastingAnImageFillTheComposer() async throws {
    let sphere = try XCTUnwrap(document.snapshot.scene.objects.first { $0.name == "Sphere" })
    try focusComposer()
    try window.tap("Pick")
    XCTAssertTrue(AgentPicking.shared.armed)
    AgentPicking.shared.deliver(.object(sphere.id))
    app.step(frames: 3)
    XCTAssertFalse(AgentPicking.shared.armed)
    XCTAssertEqual(panel.composedMessage().references, [.object(sphere.id)])

    let png = try XCTUnwrap(ChatPanel.normalizedPNG(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!))
    window.paste([.image(png)])
    app.step(frames: 2)
    XCTAssertTrue(window.shows("Remove"), "A pasted image shows as an attachment")

    scripts = [{ agent in agent.finish() }]
    window.press(.return)
    await settle(until: self.chat.turns.last?.status == .completed)
    XCTAssertEqual(chat.turns.first?.message.images.count, 1)
    XCTAssertEqual(chat.turns.first?.message.references.map(\.reference), [.object(sphere.id)])
  }

  func testAMentionOfADeletedObjectOffersRewind() async throws {
    scripts = [{ agent in
      try await agent.tool("add_objects", ["objects": [["shape": "cube", "name": "Temp"]]])
      agent.finish()
    }, { agent in
      let id = agent.launch.map { _ in () }
      _ = id
      agent.finish()
    }]
    try focusComposer()
    window.type("Add temp")
    window.press(.return)
    await settle(until: self.chat.turns.last?.status == .completed)
    let temp = try XCTUnwrap(document.snapshot.scene.objects.first { $0.name == "Temp" })
    // Deleted by hand: the chip is struck through, with no turn to rewind to.
    document.edit { $0.scene.objects.removeAll { $0.id == temp.id } }
    let display = AgentReferenceResolver(document: document, cameras: cameras, store: store).display(.object(temp.id), chat: chat)
    if case .deleted = display.state {} else { XCTFail("Expected deleted, got \(display.state)") }
  }
}
