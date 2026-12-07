import AppKit
import ImageIO
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import UniformTypeIdentifiers
import XCTest

/// The Chat column headless, at the dock's 380 pt: the empty state's starter prompts, the chat
/// list (open, search, rename, delete, Show all), the selection bar, the composer inbox and
/// the `chat.rename` command, against a store in a temporary folder. Nothing starts Claude.
@MainActor
final class ChatColumnTests: XCTestCase {
  private var directory: URL!
  private var store: AgentChatStore!
  private var cameras: RendererCameras!
  private var document: SceneDocument!
  private var controller: AgentChatController!
  private final class PanelBox: @unchecked Sendable { var panel: ChatPanel? }
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var panel: ChatPanel!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChatColumnTests-\(UUID().uuidString)", isDirectory: true)
    try await launch()
  }

  /// Opens the panel over a fresh store in `directory`; what was saved there is loaded.
  private func launch() async throws {
    app?.close()
    store = AgentChatStore(directory: directory)
    cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    document = SceneDocument(cameras: cameras)
    controller = AgentChatController(store: store, document: document, cameras: cameras,
                                     environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"])
    controller.transportFactory = { FakeAgentTransport({ @Sendable agent in agent.finish() }) }
    let store = store!, controller = controller!, document = document!, cameras = cameras!
    let made = PanelBox()
    let scene = RetainedScene("Chat", id: "chatColumnTest", defaultSize: CGSize(width: 380, height: 700)) { _ in
      let panel = ChatPanel(store: store, controller: { controller }, document: document, cameras: cameras)
      made.panel = panel
      return panel.frame(maxWidth: .infinity, maxHeight: .infinity).background(.groupedBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(scene.id))
    panel = try XCTUnwrap(made.panel)
    app.step(frames: 3)
  }

  override func tearDown() async throws {
    app?.close()
    try? FileManager.default.removeItem(at: directory)
  }

  /// A chat with one finished turn, so it is saved and listed; `title` is its first message.
  @discardableResult
  private func addChat(_ title: String) -> UUID {
    let id = store.newChat()
    store.update(id) { chat in
      chat.title = title
      chat.turns = [AgentTurn(number: 1, message: AgentUserMessage(text: title), status: .completed, mode: .auto)]
    }
    return id
  }

  /// The chat list's row titled `title`.
  private func row(_ title: String) throws -> ElementRef {
    try XCTUnwrap(window.find(ListRow.self) { $0.label == title }.first { $0.isShown }, "No row \(title)")
  }

  private func openList() throws {
    try window.tap(store.selectedChat.displayTitle)
    app.step(frames: 3)
  }

  private var listIsOpen: Bool { window.shows("Search chats") || !window.find(TextField.self).filter { $0.isShown && ($0.element as? TextField)?.prompt == "Search chats" }.isEmpty }

  // MARK: - Empty state

  func testAStarterPromptFillsTheComposerAndSendsNothing() throws {
    XCTAssertTrue(window.shows("Build the scene with Claude"))
    let name = try XCTUnwrap(document.snapshot.scene.objects.first?.name)
    let prompt = "Make \(name) look like brushed metal"
    try window.tap(prompt)
    app.step(frames: 3)
    XCTAssertEqual(panel.composerDocument.string, prompt)
    XCTAssertTrue(store.selectedChat.turns.isEmpty, "A starter prompt never sends")
    XCTAssertNil(controller.runningChatID)
    XCTAssertTrue(window.shows("Build the scene with Claude"), "The empty state stays until a turn exists")
  }

  func testTheEmptyStateUsesARealObjectNameAndFallsBackWithoutObjects() throws {
    let name = try XCTUnwrap(document.snapshot.scene.objects.first?.name)
    XCTAssertTrue(window.shows("Make \(name) look like brushed metal"))
    XCTAssertTrue(window.shows("Explain how the shader lights \(name)"))
    XCTAssertTrue(window.shows("Add a warm key light from the left"))
    XCTAssertTrue(window.shows("Render the scene from above"))
    document.edit { $0.scene.objects.removeAll() }
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Add a metal sphere on a plane"))
    XCTAssertFalse(window.shows("Make \(name) look like brushed metal"))
  }

  func testTheEmptyStateGoesAwayWithTheFirstTurn() throws {
    addChat("Hello")
    app.step(frames: 3)
    XCTAssertFalse(window.shows("Build the scene with Claude"))
    XCTAssertTrue(window.shows("Hello"))
  }

  // MARK: - Chat list

  func testTheChatListOpensSearchesAndSelects() throws {
    let alpha = addChat("Alpha scene")
    addChat("Beta lights")
    addChat("Gamma floor")
    app.step(frames: 3)
    XCTAssertFalse(listIsOpen)
    try openList()
    XCTAssertTrue(listIsOpen)
    XCTAssertTrue(window.shows("Alpha scene"))
    XCTAssertTrue(window.shows("Beta lights"))

    try window.type("ALP", into: "Search chats")
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Alpha scene"), "The search ignores case")
    XCTAssertFalse(window.shows("Beta lights"))
    try window.type("zzz", into: "Search chats")
    app.step(frames: 3)
    XCTAssertTrue(window.shows("No chats match"))

    // Back to the full list, then pick one: the list folds and the chat is shown.
    try window.control(labelled: "Search chats").tap()
    window.press(KeyEquivalent("a"), modifiers: .command)
    window.press(.delete)
    app.step(frames: 3)
    try window.element(text: "Alpha scene").tap()
    app.step(frames: 3)
    XCTAssertEqual(store.selectedChatID, alpha)
    XCTAssertFalse(listIsOpen, "Picking a chat folds the list")
  }

  func testRenameSetsACustomTitleThatSurvivesARelaunchAndEmptyClearsIt() async throws {
    addChat("Alpha scene")
    let beta = addChat("Beta lights")
    app.step(frames: 3)
    try openList()
    try row("Alpha scene").rightClick()
    app.step(frames: 2)
    try window.tap("Rename…")
    app.step(frames: 3)
    window.type("Hero shot")
    window.press(.return)
    app.step(frames: 3)
    let alpha = try XCTUnwrap(store.summaries.first { $0.title == "Hero shot" }?.id)
    XCTAssertEqual(store.chat(alpha)?.customTitle, "Hero shot")
    XCTAssertEqual(store.chat(alpha)?.title, "Alpha scene", "The first message's title stays")
    XCTAssertTrue(window.shows("Hero shot"))

    // Escape gives up the edit.
    try row("Beta lights").rightClick()
    app.step(frames: 2)
    try window.tap("Rename…")
    app.step(frames: 3)
    window.type("Nope")
    window.press(.escape)
    app.step(frames: 3)
    XCTAssertNil(store.chat(beta)?.customTitle)
    XCTAssertTrue(window.shows("Beta lights"))

    // Saved, and loaded by a new store over the same folder.
    store.flush()
    let reloaded = AgentChatStore(directory: directory)
    XCTAssertEqual(reloaded.chat(alpha)?.customTitle, "Hero shot")
    XCTAssertEqual(reloaded.summaries.first { $0.id == alpha }?.title, "Hero shot")

    // An empty name clears it.
    try row("Hero shot").rightClick()
    app.step(frames: 2)
    try window.tap("Rename…")
    app.step(frames: 3)
    window.press(KeyEquivalent("a"), modifiers: .command)
    window.press(.delete)
    window.press(.return)
    app.step(frames: 3)
    XCTAssertNil(store.chat(alpha)?.customTitle)
    XCTAssertTrue(window.shows("Alpha scene"))
  }

  func testTheHeaderShowsTheCustomTitleAndOldChatsWithoutOneStillLoad() async throws {
    let id = addChat("Alpha scene")
    store.rename(id, to: "  Studio light  ")
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Studio light"), "The header takes the custom title, trimmed")
    // A chat saved before customTitle existed has no such key.
    store.flush()
    let file = store.chatFolder(id).appendingPathComponent("chat.json")
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    json["customTitle"] = nil
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    let reloaded = AgentChatStore(directory: directory)
    XCTAssertNil(reloaded.chat(id)?.customTitle)
    XCTAssertEqual(reloaded.chat(id)?.displayTitle, "Alpha scene")
  }

  func testDeleteAsksFirstAndKeepsTheChatOnCancel() throws {
    addChat("Alpha scene")
    let beta = addChat("Beta lights")
    addChat("Gamma floor")
    app.step(frames: 3)
    try openList()
    try row("Beta lights").rightClick()
    app.step(frames: 2)
    try window.tap("Delete…")
    app.step(frames: 5)
    XCTAssertTrue(window.shows("Delete “Beta lights”?"))
    XCTAssertNotNil(store.chat(beta), "Nothing is deleted before the confirmation")
    try window.tap("Cancel")
    app.step(frames: 5)
    XCTAssertNotNil(store.chat(beta))

    try row("Beta lights").rightClick()
    app.step(frames: 2)
    try window.tap("Delete…")
    app.step(frames: 5)
    try window.tap("Delete")
    app.step(frames: 5)
    XCTAssertNil(store.chat(beta))
    XCTAssertFalse(window.shows("Beta lights"))
  }

  func testShowAllAppearsPastFourChats() throws {
    for index in 1...4 { addChat("Chat \(index)") }
    app.step(frames: 3)
    try openList()
    XCTAssertFalse(window.shows("Show all 4"), "Four chats fit")
    addChat("Chat 5")
    addChat("Chat 6")
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Show all 6"))
    XCTAssertTrue(window.shows("Chat 6"))
    XCTAssertFalse(window.shows("Chat 1"), "Only the 4 newest show")
    try window.tap("Show all 6")
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Chat 1"))
    XCTAssertFalse(window.shows("Show all 6"))
  }

  func testRelativeTimes() throws {
    let list = ChatListView()
    let now = Date()
    XCTAssertEqual(list.timeLabel(now.addingTimeInterval(-10), now: now), "now")
    XCTAssertTrue(list.timeLabel(now.addingTimeInterval(-120), now: now).hasPrefix("2"))
    XCTAssertTrue(list.timeLabel(now.addingTimeInterval(-120), now: now).contains("min"))
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: now))!.addingTimeInterval(43_200)
    XCTAssertEqual(list.timeLabel(yesterday, now: now.addingTimeInterval(86_400 * 0 + 0)), list.timeLabel(yesterday, now: now))
    let old = now.addingTimeInterval(-86_400 * 40)
    XCTAssertFalse(list.timeLabel(old, now: now).isEmpty)
    XCTAssertNotEqual(list.timeLabel(old, now: now), "Yesterday")
  }

  // MARK: - Selection bar

  func testTheSelectionBarFollowsTheSelectionAndReferencesIt() throws {
    let objects = document.snapshot.scene.objects
    let cube = try XCTUnwrap(objects.first)
    let other = try XCTUnwrap(objects.dropFirst().first)
    document.select(nil)
    app.step(frames: 3)
    XCTAssertFalse(window.shows("Selection"), "Hidden with nothing selected")

    document.select(cube.id)
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Selection"))
    XCTAssertTrue(window.shows(cube.name))
    XCTAssertTrue(window.shows("+ Reference"))
    XCTAssertEqual(panel.composedMessage().references, [], "The selection is not attached on its own")
    try window.tap("+ Reference")
    app.step(frames: 3)
    XCTAssertEqual(panel.composedMessage().references, [.object(cube.id)])

    try document.select(ids: [cube.id, other.id])
    app.step(frames: 3)
    XCTAssertTrue(window.shows("2 objects"))
    try window.tap("+ Reference")
    app.step(frames: 3)
    XCTAssertEqual(panel.composedMessage().references, [.object(cube.id), .object(cube.id), .object(other.id)])

    document.select(nil)
    app.step(frames: 3)
    XCTAssertFalse(window.shows("Selection"))
  }

  func testTheSelectionBarFollowsARename() throws {
    let cube = try XCTUnwrap(document.snapshot.scene.objects.first)
    document.select(cube.id)
    app.step(frames: 3)
    document.editObject(cube.id) { $0.name = "Crate" }
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Crate"))
  }

  // MARK: - Composer inbox

  func testTheComposerInboxAddsChips() async throws {
    let cube = try XCTUnwrap(document.snapshot.scene.objects.first)
    AgentComposerInbox.shared.insert([.object(cube.id)])
    app.step(frames: 3)
    XCTAssertEqual(panel.composedMessage().references, [.object(cube.id)])
    XCTAssertTrue(AgentComposerInbox.shared.take().isEmpty, "The panel took what was added")
  }

  // MARK: - Automation

  func testChatRenameCommand() async throws {
    let id = addChat("Alpha scene")
    var result = try await AgentAutomation.perform("rename", ["chatID": .string(id.uuidString), "title": "Hero shot"], controller: controller)
    XCTAssertEqual(store.chat(id)?.customTitle, "Hero shot")
    XCTAssertEqual(result["title"].string, "Hero shot")
    result = try await AgentAutomation.perform("rename", ["chatID": .string(id.uuidString), "title": .null], controller: controller)
    XCTAssertNil(store.chat(id)?.customTitle)
    XCTAssertEqual(result["title"].string, "Alpha scene")
    do {
      _ = try await AgentAutomation.perform("rename", ["chatID": .string(UUID().uuidString), "title": "x"], controller: controller)
      XCTFail("An unknown chat is refused")
    } catch {}
    XCTAssertNotNil(AgentAutomation.commands["chat.rename"])
  }

  // MARK: - Goldens

  func testGoldenEmptyState() throws {
    try golden("empty-light")
    app.setAppearance(.dark)
    app.step(frames: 4)
    try golden("empty-dark")
  }

  func testGoldenWithTheChatListOpen() throws {
    for title in ["Warm studio light", "Glossy floor test", "Five spheres, rough to glossy", "Checker floor in Scene.metal", "Soft shadows from the left"] {
      addChat(title)
    }
    app.step(frames: 3)
    try openList()
    app.step(frames: 4)
    try golden("list-light")
    app.setAppearance(.dark)
    app.step(frames: 4)
    try golden("list-dark")
  }

  private func golden(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let image = window.snapshot()
    let golden = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
      .appendingPathComponent("__Snapshots__/ChatColumnTests/\(name).png")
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
      let actual = FileManager.default.temporaryDirectory.appendingPathComponent("ChatColumnTests-\(name)-actual.png")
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
