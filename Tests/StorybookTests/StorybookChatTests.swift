import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest
import simd

/// A stand-in for Claude Code that finishes every turn at once (see `FakeClaude` in MetalGraphicsAgentTests).
private final class QuickClaude: AgentTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var sentMessages: [AutomationValue] = []
  private var exitHandler: (@Sendable (Int32, String) -> Void)?
  var sentTexts: [String] { lock.withLock { sentMessages }.compactMap { $0["message"]["content"].array?.first?["text"].string } }

  func start(_ launch: ClaudeLaunch, events: @escaping @Sendable ([ClaudeEvent]) -> Void,
             exit: @escaping @Sendable (Int32, String) -> Void) throws {
    lock.withLock { exitHandler = exit }
    Task.detached {
      events([.initialized(sessionID: "fake", tools: [], toolsConnected: true)])
      events([.result(.init(subtype: "success", isError: false, text: "done", costUSD: 0.01, sessionID: "fake", errors: []))])
      exit(0, "")
    }
  }

  func send(_ message: AutomationValue) { lock.withLock { sentMessages.append(message) } }
  func interrupt() {}
  func closeInput() {}
  func terminate() {}
}

/// The Storybook's chat: the panel in the dock, the canvas outline and pick, the inline actions and
/// the commands that reach them, headless.
final class StorybookChatTests: StorybookTestCase {
  private var agent: StorybookAgent { .shared }
  private var savedFactory: AgentTransportFactory!
  private var savedEnvironment: [String: String] = [:]

  override func setUp() {
    super.setUp()
    StorybookCanvas.headlessApp = self.app
    self.savedFactory = self.agent.session.transportFactory
    self.savedEnvironment = self.agent.session.environment
    let box = TransportBox()
    self.box = box
    self.agent.session.transportFactory = {
      let transport = QuickClaude()
      box.add(transport)
      return transport
    }
    self.agent.session.environment = ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"]
    StorybookCanvasHighlight.shared.set(nil)
    AgentPicking.shared.setArmed(false)
    _ = AgentPicking.shared.take()
  }

  override func tearDown() {
    self.agent.session.transportFactory = self.savedFactory
    self.agent.session.environment = self.savedEnvironment
    StorybookCanvasHighlight.shared.set(nil)
    AgentPicking.shared.setArmed(false)
    _ = AgentPicking.shared.take()
    StorybookCanvas.headlessApp = nil
    super.tearDown()
  }

  private final class TransportBox: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [QuickClaude] = []
    func add(_ transport: QuickClaude) { lock.withLock { all.append(transport) } }
    var transports: [QuickClaude] { lock.withLock { all } }
  }
  private var box: TransportBox!

  private func command(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookApp.automationCommands[name], name)
    return try await command(arguments)
  }

  /// A canvas node of the shown story with a laid-out frame: its reference and its window rect.
  private func canvasNode() async throws -> (reference: AgentReference, center: float2) {
    self.show(StoryID(component: "Button", story: "Styles"))
    let nodes = await StorybookCanvas.tree()
    let node = try XCTUnwrap(nodes.last { $0.label != nil && ($0.frame?.width ?? 0) > 4 }, "a labelled node")
    let root = try XCTUnwrap(StoryFrame.shown)
    let origin = try XCTUnwrap(ElementGeometry.ownRect(of: root)).origin
    let frame = try XCTUnwrap(node.frame)
    let center = origin + float2(Float(frame.midX), Float(frame.midY))
    return (CanvasOverlayLayer.reference(for: node, story: self.model.selection), center)
  }

  // MARK: - The panel

  func testChatPanelMountsAndItsComposerIsFoundByLabel() async throws {
    XCTAssertFalse(StorybookDock.isChatShown, "not in the default layout")
    XCTAssertTrue(self.window.all(ChatPanel.self).isEmpty)
    let result = try await self.command("storybook.showChat")
    XCTAssertEqual(result["panels"].array?.contains("chat"), true)
    XCTAssertNotNil(self.app.settle())
    XCTAssertTrue(StorybookDock.isChatShown)
    XCTAssertFalse(self.window.find(TextEditor.self, where: { $0.label == "Message" }).isEmpty, "the composer, labelled Message")
    // Showing it again only selects it.
    _ = try await self.command("storybook.showChat")
    XCTAssertEqual(StorybookDock.space.layout.panels.values.filter { $0.kind == "chat" }.count, 1)
    // The panel menu names the same panel.
    let shown = try await self.command("storybook.showPanel", ["panel": "chat"])
    XCTAssertEqual(shown["panels"].array?.contains("chat"), true)
  }

  func testShowChatHookOfTheActionsBringsThePanelForward() async throws {
    XCTAssertFalse(StorybookDock.isChatShown)
    self.agent.actions.showChat?()
    XCTAssertNotNil(self.app.settle())
    XCTAssertTrue(StorybookDock.isChatShown)
  }

  func testPanelHostShowsADeletedStoryAsDeleted() {
    let host = StorybookPanelHost.shared
    let gone = host.display(.story("NoSuchComponent", "Nothing"), chat: nil)
    guard case .deleted = gone.state else { return XCTFail("deleted, not \(gone.state)") }
    let there = host.display(.story("Button", "Styles"), chat: nil)
    XCTAssertEqual(there.state, .normal)
    XCTAssertEqual(there.label, "Button/Styles")
    XCTAssertEqual(there.letter, AgentReferenceKind.story.letter)
    guard case .deleted = host.display(.arg("Button", "Styles", "noSuchArg"), chat: nil).state else { return XCTFail("arg deleted") }
    guard case .deleted = host.display(.component("Nope"), chat: nil).state else { return XCTFail("component deleted") }
    XCTAssertEqual(host.display(.golden("Button", "Styles", dark: true), chat: nil).label, "Golden dark")
    XCTAssertEqual(host.display(.source("Sources/Storybook/A.swift", lines: 40...80), chat: nil).label, "A.swift:40-80")
    XCTAssertEqual(host.display(.board(canvas: "Components", board: "Buttons"), chat: nil).label, "Buttons")
    XCTAssertEqual(host.pickHelp, "Pick an element on the canvas")
  }

  func testChipsOpenTheirItems() {
    let host = StorybookPanelHost.shared
    host.open(.story("Button", "Styles"), chat: nil)
    host.open(.component("Toggle"), chat: nil)
    XCTAssertEqual(self.model.selection.component, "Toggle")
    host.open(.arg("Button", "Styles", "label"), chat: nil)
    XCTAssertEqual(self.model.selection.rawValue, "Button/Styles")
    XCTAssertTrue(StorybookDock.openKinds().contains("controls"))
    host.open(.source("Sources/Storybook/A.swift"), chat: nil)
    XCTAssertTrue(StorybookDock.openKinds().contains("source"))
  }

  func testMentionCandidatesNameComponentsStoriesAndTheShownArgs() {
    self.show(StoryID(component: "Button", story: "Styles"))
    let items = StorybookPanelHost.shared.referenceCandidates(query: "button", chat: self.agent.store.selectedChat)
    XCTAssertTrue(items.contains { $0.reference == .component("Button") })
    XCTAssertTrue(items.contains { $0.reference == .story("Button", "Styles") })
    let args = StorybookPanelHost.shared.referenceCandidates(query: "", chat: self.agent.store.selectedChat).filter { $0.reference.kind == .arg }
    XCTAssertFalse(args.isEmpty)
  }

  // MARK: - The outline

  func testHighlightOutlinesTheNodeAndClears() async throws {
    let (reference, _) = try await self.canvasNode()
    let layer = try XCTUnwrap(self.window.all(CanvasOverlayLayer.self).first { $0.mounted })
    XCTAssertNil(layer.outline, "nothing drawn while idle")

    var result = try await self.command("storybook.highlight", ["uri": .string(reference.uri)])
    XCTAssertEqual(result["highlight"], .string(reference.uri))
    XCTAssertNotNil(self.app.settle())
    XCTAssertEqual(StorybookCanvasHighlight.shared.reference, reference)
    let outline = try XCTUnwrap(layer.outline, "the outline is set")
    XCTAssertGreaterThan(outline.width, 0)
    XCTAssertGreaterThan(outline.height, 0)

    result = try await self.command("storybook.highlight", ["uri": ""])
    XCTAssertEqual(result["highlight"], .null)
    XCTAssertNotNil(self.app.settle())
    XCTAssertNil(StorybookCanvasHighlight.shared.reference)
    XCTAssertNil(layer.outline)

    do {
      _ = try await self.command("storybook.highlight", ["uri": "mg://story/Button/Styles"])
      XCTFail("a story is not a canvas node")
    } catch {}
  }

  func testHoveringAChipOutlinesTheNode() async throws {
    let (reference, _) = try await self.canvasNode()
    StorybookPanelHost.shared.highlight(reference)
    XCTAssertNotNil(self.app.settle())
    XCTAssertNotNil(try XCTUnwrap(self.window.all(CanvasOverlayLayer.self).first { $0.mounted }).outline)
    StorybookPanelHost.shared.highlight(nil)
    XCTAssertNotNil(self.app.settle())
    XCTAssertNil(try XCTUnwrap(self.window.all(CanvasOverlayLayer.self).first { $0.mounted }).outline)
  }

  // MARK: - Picking

  func testPickingTurnsACanvasClickIntoAReference() async throws {
    let (reference, center) = try await self.canvasNode()
    AgentPicking.shared.setArmed(true)
    XCTAssertNotNil(self.app.settle())
    let layer = try XCTUnwrap(self.window.all(CanvasOverlayLayer.self).first { $0.mounted })
    XCTAssertTrue(layer.isPicking)
    self.window.click(at: center)
    XCTAssertNotNil(self.app.settle())
    let picked = AgentPicking.shared.take()
    XCTAssertEqual(picked.count, 1)
    XCTAssertEqual(picked.first?.kind, .canvas)
    XCTAssertEqual(picked.first.flatMap(StorybookPanelHost.storyID), self.model.selection)
    XCTAssertEqual(picked.first, reference, "the deepest node under the pointer")
    XCTAssertFalse(AgentPicking.shared.armed, "a pick disarms")
    XCTAssertFalse(layer.isPicking)
  }

  // MARK: - Actions

  func testActionsForACanvasNodeAreTheFiveCanvasActions() async throws {
    let (reference, _) = try await self.canvasNode()
    let result = try await self.command("agent.actions", ["uris": [.string(reference.uri)]])
    let titles = (result["actions"].array ?? []).compactMap { $0["title"].string }
    XCTAssertEqual(titles, ["Why is this misaligned?", "Match the design board", "Compare with Immediate",
                            "Explain how this is drawn", "Edit in place"])
    let modes = Dictionary(uniqueKeysWithValues: (result["actions"].array ?? []).map { ($0["title"].string ?? "", $0["mode"]) })
    XCTAssertEqual(modes["Why is this misaligned?"], "ask")
    XCTAssertEqual(modes["Match the design board"], "auto")
    XCTAssertEqual((result["actions"].array ?? []).last?["inline"], true)

    let arg = try await self.command("agent.actions", ["uris": ["mg://arg/Button/Styles/label"]])
    XCTAssertEqual((arg["actions"].array ?? []).compactMap { $0["title"].string }, ["Find values that break this", "Make a story of this state"])
    let source = try await self.command("agent.actions", ["uris": ["mg://source/Sources/Storybook/A.swift"]])
    XCTAssertEqual((source["actions"].array ?? []).compactMap { $0["title"].string }, ["Edit in place", "Explain"])
    let check = try await self.command("agent.actions", ["uris": ["mg://check/1/1"]])
    XCTAssertEqual((check["actions"].array ?? []).compactMap { $0["title"].string }, ["Fix with Claude"])
  }

  func testWhyIsThisMisalignedStartsAnAskTurnWithTheChipAttached() async throws {
    let (reference, _) = try await self.canvasNode()
    let result = try await self.command("agent.act", ["title": "Why is this misaligned?", "uris": [.string(reference.uri)]])
    XCTAssertNotNil(self.app.settle())
    let store = self.agent.store
    var chat = store.selectedChat
    for _ in 0..<200 where chat.turns.isEmpty || chat.turns.last?.status == .running {
      try await Task.sleep(nanoseconds: 20_000_000)
      chat = store.selectedChat
    }
    XCTAssertEqual(chat.mode, .ask)
    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertTrue(turn.message.text.contains(reference.uri), "the prompt links the node: \(turn.message.text)")
    XCTAssertEqual(turn.message.references.map(\.reference), [reference])
    XCTAssertEqual(result["mode"], "ask")
    XCTAssertTrue(StorybookDock.isChatShown, "the chat comes forward")
    do {
      _ = try await self.command("agent.act", ["title": "Fix with Claude", "uris": [.string(reference.uri)]])
      XCTFail("a check action does not apply to a canvas node")
    } catch {}
  }

  func testInlineActionOpensTheInlinePromptOnTheItem() async throws {
    let (reference, _) = try await self.canvasNode()
    _ = try await self.command("agent.act", ["title": "Edit in place", "uris": [.string(reference.uri)]])
    XCTAssertNotNil(self.app.settle())
    XCTAssertEqual(StorybookInlineEdit.shared.reference, reference)
    XCTAssertFalse(StorybookDock.isChatShown, "an edit in place does not need the chat panel")
    StorybookInlineEdit.shared.open(nil)
  }

  func testRightClickOnTheCanvasOffersTheNodeActionsByLabel() async throws {
    let (_, center) = try await self.canvasNode()
    self.window.rightClick(at: center)
    XCTAssertNotNil(self.app.settle())
    for title in ["Why is this misaligned?", "Match the design board", "Compare with Immediate", "Explain how this is drawn", "Edit in place"] {
      XCTAssertTrue(self.window.shows(title), "\(title) in the node's menu; shown: \(self.window.shownTexts.suffix(12))")
    }
  }

  func testTheStoryMenuHasAClaudeSubmenu() {
    let titles = StorybookActions.applicable(to: [StorybookActions.storyRoot()]).map(\.title)
    XCTAssertEqual(titles.count, 5)
    XCTAssertTrue(titles.contains("Compare with Immediate"))
  }

  func testCompareWithImmediateAsksForParityCompare() throws {
    let reference = AgentReference.canvas("Button", "Styles", path: ["root"])
    let action = try XCTUnwrap(StorybookActions.all.first { $0.title == "Compare with Immediate" })
    XCTAssertTrue(action.prompt([reference]).contains("parity_compare"))
  }
}
