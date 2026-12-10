import AppKit
import ImageIO
import MetalGraphicsAgent
@testable import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import UniformTypeIdentifiers
import XCTest

/// The turn summary card at the end of a finished turn: through a real `ChatPanel` over a store
/// holding one completed turn with a summary, and `TurnSummaryView` on its own for the clicks.
@MainActor
final class TurnSummaryCardTests: XCTestCase {
  private var directory: URL!
  private var app: HeadlessApp!
  private var window: HeadlessWindow!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("TurnSummaryCardTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    app?.close()
    try? FileManager.default.removeItem(at: directory)
  }

  private struct ActionsBox: @unchecked Sendable { var actions: ChatTurnActions }

  private static func summary(verifying: Bool = false) -> AgentTurnSummary {
    AgentTurnSummary(
      files: [.init(path: "Scene.metal", added: 3, removed: 1, created: false), .init(path: "Notes.md", added: 12, removed: 0, created: true)],
      items: [],
      checks: [.init(tool: "build", title: "Build", passed: true, detail: "Build complete"),
               .init(tool: "run_tests", title: "Tests", passed: false, detail: "2 failed"),
               .init(tool: "render_view", title: "Render", passed: nil, detail: "1 image")],
      unchecked: [.init(tool: "ui_audit", title: "Layout audit", reason: "A shader changed")],
      verifying: verifying)
  }

  private func launchPanel(verifying: Bool = false) throws {
    let store = AgentChatStore(directory: directory)
    let id = store.newChat()
    store.update(id) { chat in
      chat.title = "Tune the light"
      var turn = AgentTurn(number: 1, message: AgentUserMessage(text: "Tune the light"), status: .completed, mode: .auto)
      turn.summary = Self.summary(verifying: verifying)
      chat.turns = [turn]
    }
    let cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    let document = SceneDocument(cameras: cameras)
    let controller = AgentChatController(store: store, document: document, cameras: cameras,
                                         environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport({ @Sendable agent in agent.finish() }) }
    let scene = RetainedScene("Chat", id: "turnSummaryTest", defaultSize: CGSize(width: 380, height: 700)) { _ in
      ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    app.step(frames: 6)
  }

  func testTheCardShowsWhatChangedWasCheckedAndNot() throws {
    try launchPanel()
    for text in ["Turn summary", "Changed", "Scene.metal", "Notes.md", "+3 \u{2212}1", "new · +12", "Checked", "Build", "Tests", "Render",
                 "Not checked", "Layout audit", "Verify"] {
      XCTAssertTrue(window.shows(text), "missing \(text)")
    }
    XCTAssertFalse(window.shows("Verifying…"))
  }

  func testAVerifyingCardShowsNoButton() throws {
    try launchPanel(verifying: true)
    XCTAssertTrue(window.shows("Verifying…"))
    XCTAssertFalse(window.shows("Verify"))
  }

  func testVerifyCallsTheAction() throws {
    final class Calls: @unchecked Sendable { var turns: [Int] = [] }
    let calls = Calls()
    let turn = AgentTurn(number: 4, message: AgentUserMessage(text: "x"), status: .completed, mode: .auto)
    var actions = ChatTurnActions(
      openReference: { _, _ in }, hoverReference: { _ in }, decide: { _, _ in }, undo: { _ in }, rewind: { _ in }, runPlan: { _, _ in },
      revert: { _, _ in }, resolveChange: { _, _ in },
      display: { _, _ in AgentChipDisplay(letter: "?", hue: .gray, label: "?", state: .normal) },
      fileURL: { URL(fileURLWithPath: $0) }, canUndo: { _ in false })
    actions.verify = { calls.turns.append($0.number) }
    let box = ActionsBox(actions: actions)
    let summary = Self.summary()
    let scene = RetainedScene("Card", id: "turnSummaryCard", defaultSize: CGSize(width: 380, height: 400)) { _ in
      TurnSummaryView.make(summary, turn: turn, actions: box.actions, canVerify: true).padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    app.step(frames: 4)
    try window.tap("Verify")
    app.step(frames: 2)
    XCTAssertEqual(calls.turns, [4])
  }

  func testNoVerifyButtonWhenItCannotRun() throws {
    let turn = AgentTurn(number: 1, message: AgentUserMessage(text: "x"), status: .completed, mode: .auto)
    let actions = ChatTurnActions(
      openReference: { _, _ in }, hoverReference: { _ in }, decide: { _, _ in }, undo: { _ in }, rewind: { _ in }, runPlan: { _, _ in },
      revert: { _, _ in }, resolveChange: { _, _ in },
      display: { _, _ in AgentChipDisplay(letter: "?", hue: .gray, label: "?", state: .normal) },
      fileURL: { URL(fileURLWithPath: $0) }, canUndo: { _ in false })
    let box = ActionsBox(actions: actions)
    let summary = Self.summary()
    let scene = RetainedScene("Card", id: "turnSummaryCard2", defaultSize: CGSize(width: 380, height: 400)) { _ in
      TurnSummaryView.make(summary, turn: turn, actions: box.actions, canVerify: false)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    app.step(frames: 4)
    XCTAssertTrue(window.shows("Turn summary"))
    XCTAssertFalse(window.shows("Verify"))
  }

  // MARK: - Goldens

  func testGolden() throws {
    try launchPanel()
    try golden("turn-summary-light")
    app.setAppearance(.dark)
    app.step(frames: 4)
    try golden("turn-summary-dark")
  }

  private func golden(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let image = window.snapshot()
    let golden = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
      .appendingPathComponent("__Snapshots__/TurnSummaryCardTests/\(name).png")
    guard let source = CGImageSourceCreateWithURL(golden as CFURL, nil), let expected = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      try FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
      let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(golden as CFURL, UTType.png.identifier as CFString, 1, nil))
      CGImageDestinationAddImage(destination, image, nil)
      CGImageDestinationFinalize(destination)
      XCTFail("Recorded \(golden.path). Look at it, then run again.", file: file, line: line)
      return
    }
    guard expected.width == image.width, expected.height == image.height else {
      return XCTFail("\(name): size \(image.width)x\(image.height), golden is \(expected.width)x\(expected.height)", file: file, line: line)
    }
    let a = Self.rgba(expected), b = Self.rgba(image)
    var differing = 0
    for i in stride(from: 0, to: a.count, by: 4) {
      var delta = 0
      for c in 0..<3 { delta = max(delta, abs(Int(a[i + c]) - Int(b[i + c]))) }
      if delta > 8 { differing += 1 }
    }
    let fraction = Double(differing) / Double(image.width * image.height)
    if fraction > 0.002 {
      let actual = FileManager.default.temporaryDirectory.appendingPathComponent("TurnSummaryCardTests-\(name)-actual.png")
      if let destination = CGImageDestinationCreateWithURL(actual as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
      XCTFail(String(format: "%@: %.2f%% of pixels differ. Golden: %@ Actual: %@", name, fraction * 100, golden.path, actual.path), file: file, line: line)
    }
  }

  private static func rgba(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
  }
}
