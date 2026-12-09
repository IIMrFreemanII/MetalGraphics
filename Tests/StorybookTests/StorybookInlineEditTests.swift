import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest

/// Stands in for Claude Code in an inline edit: proposes one change through the turn's real tool
/// socket (as the tool bridge would), then finishes.
private final class ProposingClaude: AgentTransport, @unchecked Sendable {
  let proposal: AutomationValue
  init(_ proposal: AutomationValue) { self.proposal = proposal }

  func start(_ launch: ClaudeLaunch, events: @escaping @Sendable ([ClaudeEvent]) -> Void,
             exit: @escaping @Sendable (Int32, String) -> Void) throws {
    let proposal = proposal
    Task.detached {
      events([.initialized(sessionID: "fake", tools: [], toolsConnected: true)])
      let name = "mcp__storybook__propose_change"
      events([.blockStarted(index: 0, kind: .toolUse(id: "t1", name: name)),
              .assistant(blocks: [.toolUse(id: "t1", name: name, input: proposal)])])
      var request: [String: AutomationValue] = ["op": "call", "name": "propose_change", "arguments": proposal]
      request["token"] = .string(launch.toolToken)
      let reply = (try? AutomationConnection(path: launch.toolSocket, timeout: 0).call(.object(request))) ?? .null
      events([.toolResult(toolUseID: "t1", isError: reply["isError"].bool ?? true, text: reply["content"].array?.first?["text"].string ?? "")])
      events([.result(.init(subtype: "success", isError: false, text: "done", costUSD: 0.01, sessionID: "fake", errors: []))])
      exit(0, "")
    }
  }

  func send(_ message: AutomationValue) {}
  func interrupt() {}
  func closeInput() {}
  func terminate() {}
}

/// The inline edit in place: the popover over the canvas, its hidden chat, the proposal, Accept.
final class StorybookInlineEditTests: StorybookTestCase {
  private var agent: StorybookAgent { .shared }
  private var savedFactory: AgentTransportFactory!
  private var savedEnvironment: [String: String] = [:]

  override func setUp() {
    super.setUp()
    StorybookCanvas.headlessApp = self.app
    savedFactory = agent.session.transportFactory
    savedEnvironment = agent.session.environment
    agent.session.environment = ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"]
  }

  override func tearDown() {
    StorybookInlineEdit.shared.open(nil)
    agent.session.transportFactory = savedFactory
    agent.session.environment = savedEnvironment
    StorybookCanvas.headlessApp = nil
    super.tearDown()
  }

  private func command(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookApp.automationCommands[name], name)
    return try await command(arguments)
  }

  /// A story with a boolean arg, shown.
  private func storyWithBoolArg() throws -> (StoryID, String, Bool) {
    for id in StoryRegistry.catalog().allStories {
      show(id)
      if let (name, value) = model.args.sorted(by: { $0.key < $1.key }).first(where: { if case .bool = $0.value { true } else { false } }),
         case .bool(let current) = value {
        return (id, name, current)
      }
    }
    throw XCTSkip("No story has a boolean arg")
  }

  func testAnInlineEditProposesArgsAndAcceptApplies() async throws {
    let (id, arg, current) = try storyWithBoolArg()
    let proposal: AutomationValue = ["kind": "args", "summary": .string("Flip \(arg)"),
                                     "arguments": ["story": .string(id.rawValue), "values": .object([arg: .bool(!current)])]]
    agent.session.transportFactory = { ProposingClaude(proposal) }
    let target = AgentReference.canvas(id.component, id.story, path: ["0"])
    let selectedBefore = agent.store.selectedChatID

    var result = try await command("storybook.inlineEdit", ["action": "open", "uri": .string(target.uri)])
    XCTAssertEqual(result["inline"]["state"], "idle")
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(window.all(InlinePrompt.self).filter(\.mounted).count, 1, "the prompt is over the canvas")

    result = try await command("storybook.inlineEdit", ["action": "send", "text": .string("Turn \(arg) the other way")])
    let deadline = Date().addingTimeInterval(5)
    while StorybookInlineEdit.shared.inspectValue["state"] != "proposal", Date() < deadline {
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertEqual(StorybookInlineEdit.shared.inspectValue["state"], "proposal")
    XCTAssertEqual(agent.store.selectedChatID, selectedBefore, "the edit runs in a hidden chat")
    guard case .proposal(.values(_, let rows)) = StorybookInlineEdit.shared.state else { return XCTFail("a values proposal") }
    XCTAssertEqual(rows.map(\.name), [arg])
    XCTAssertEqual(model.args[arg], .bool(current), "nothing changes before Accept")
    XCTAssertNotNil(app.settle())
    guard case .proposal = window.all(InlinePrompt.self).first(where: \.mounted)?.state else {
      return XCTFail("the prompt shows the proposal with Accept and Reject")
    }

    result = try await command("storybook.inlineEdit", ["action": "accept"])
    XCTAssertEqual(result["inline"]["state"], "accepted")
    XCTAssertEqual(model.args[arg], .bool(!current))

    result = try await command("storybook.inlineEdit", ["action": "close"])
    XCTAssertEqual(result["inline"], .null)
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.all(InlinePrompt.self).filter(\.mounted).isEmpty)
  }

  func testInlineActionsOpenThePopover() async throws {
    show(StoryID(component: "Button", story: "Styles"))
    let node = AgentReference.canvas("Button", "Styles", path: ["0"])
    _ = try await command("agent.act", ["title": "Edit in place", "uris": [.string(node.uri)]])
    XCTAssertEqual(StorybookInlineEdit.shared.reference, node)
    XCTAssertEqual(StorybookCanvasHighlight.shared.reference, node, "the node is outlined while it is edited")
  }
}

/// Goldens compare where they were recorded, and args set from outside reach the Controls panel.
final class StorybookGoldenGeometryTests: StorybookTestCase {
  func testTheTestWindowIsTheGoldenGeometryAndOthersUseTheReference() {
    StorybookCanvas.headlessApp = self.app
    defer { StorybookCanvas.headlessApp = nil }
    XCTAssertTrue(StorybookGoldenReference.isAtGoldenGeometry, "the tests' window compares in place")
    StorybookCanvas.headlessApp = nil
    XCTAssertFalse(StorybookGoldenReference.isAtGoldenGeometry, "a live window compares in a reference session")
    XCTAssertEqual(StorybookGoldenReference.windowSize, CGSize(width: 1280, height: 820))
    XCTAssertNil(StorybookGoldenReference.executable(environment: ["METALGRAPHICS_STORYBOOK": "/nonexistent/Storybook"]))
  }

  func testArgsSetByAutomationShowInTheControls() async throws {
    show(StoryID(component: "Button", story: "Styles"))
    let command = try XCTUnwrap(StorybookApp.automationCommands["storybook.setArg"])
    _ = try await command(["name": "disabled", "value": true])
    XCTAssertNotNil(app.settle())
    let story = try XCTUnwrap(window.all(IDElement.self).first { $0.mounted && $0.id == AnyHashable(StoryFrame.storyID) })
    let controls = window.all(Toggle.self).filter { $0.mounted && !$0.isInside(story) }
    XCTAssertTrue(controls.contains { $0.isOn }, "the Controls panel's disabled toggle follows the arg")
  }
}
