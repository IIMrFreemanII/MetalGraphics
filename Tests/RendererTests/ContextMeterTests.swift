import AppKit
import MetalGraphicsAgent
@testable import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// The chat header's context meter and the turn footer's token counts, through a real `ChatPanel`.
@MainActor
final class ContextMeterTests: XCTestCase {
  private var directory: URL!
  private var app: HeadlessApp!
  private var window: HeadlessWindow!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ContextMeterTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    app?.close()
    try? FileManager.default.removeItem(at: directory)
  }

  private func launchPanel(usage: AgentTurnUsage?, id: String = "contextMeterTest") throws {
    let store = AgentChatStore(directory: directory)
    let chatID = store.newChat()
    store.update(chatID) { chat in
      chat.title = "Tune the light"
      var turn = AgentTurn(number: 1, message: AgentUserMessage(text: "Tune the light"), status: .completed, mode: .auto)
      turn.usage = usage
      chat.turns = [turn]
    }
    let cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    let document = SceneDocument(cameras: cameras)
    let controller = AgentChatController(store: store, document: document, cameras: cameras,
                                         environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport({ @Sendable agent in agent.finish() }) }
    let scene = RetainedScene("Chat", id: id, defaultSize: CGSize(width: 480, height: 700)) { _ in
      ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    app.step(frames: 6)
  }

  private func meter(_ label: String) throws -> Button {
    try XCTUnwrap(window.control(labelled: label).element as? Button)
  }

  func testTheMeterShowsAQuarterAndIsDisabled() throws {
    try launchPanel(usage: AgentTurnUsage(context: 50_000))
    XCTAssertTrue(window.shows("25%"))
    XCTAssertTrue(try meter("25%").isDisabled)
  }

  func testTheMeterWarnsFromEightyPercentAndIsEnabled() throws {
    try launchPanel(usage: AgentTurnUsage(context: 170_000))
    XCTAssertTrue(window.shows("85%"))
    XCTAssertFalse(try meter("85%").isDisabled)
  }

  func testNoUsageNoMeter() throws {
    try launchPanel(usage: nil)
    XCTAssertFalse(window.shownTexts.contains { $0.hasSuffix("%") })
  }

  func testTheFooterShowsTheTokenCounts() throws {
    try launchPanel(usage: AgentTurnUsage(input: 400, output: 1_100, cacheRead: 11_000, cacheCreation: 1_000, context: 12_400))
    XCTAssertTrue(window.shownTexts.contains { $0.contains("12.4k in (88% cached) · 1.1k out") }, "\(window.shownTexts)")
  }

  func testTheFooterLeavesOutTheCachedShareWhenNothingCameFromTheCache() throws {
    try launchPanel(usage: AgentTurnUsage(input: 12_400, output: 1_100, context: 12_400))
    XCTAssertTrue(window.shownTexts.contains { $0.contains("12.4k in · 1.1k out") }, "\(window.shownTexts)")
  }

  func testAClickOnTheWarningMeterSummarizes() throws {
    final class Calls: @unchecked Sendable { var count = 0 }
    let calls = Calls()
    let header = ChatHeader(modelPicker: Text("Model"), onToggleList: {}, onNewChat: {}, onSummarize: { calls.count += 1 })
    struct HeaderBox: @unchecked Sendable { var header: ChatHeader }
    let box = HeaderBox(header: header)
    let scene = RetainedScene("Header", id: "contextMeterHeader", defaultSize: CGSize(width: 480, height: 80)) { _ in box.header }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    app.step(frames: 3)
    XCTAssertFalse(window.shownTexts.contains { $0.hasSuffix("%") }, "hidden with no usage")
    let context = window.context
    header.setContext((used: 50_000, window: 200_000), context)
    app.step(frames: 2)
    try window.tap("25%")
    XCTAssertEqual(calls.count, 0, "below 80 % the button is disabled")
    header.setContext((used: 170_000, window: 200_000), context)
    app.step(frames: 2)
    try window.tap("85%")
    app.step(frames: 2)
    XCTAssertEqual(calls.count, 1)
    header.setContext(nil, context)
    app.step(frames: 2)
    XCTAssertFalse(window.shows("85%"))
  }

  func testTokensAreShortened() {
    XCTAssertEqual(ChatTurnView.tokens(950), "950")
    XCTAssertEqual(ChatTurnView.tokens(12_400), "12.4k")
    XCTAssertEqual(ChatTurnView.tokens(1_250_000), "1.2M")
  }
}
