@testable import AgentApp
import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import XCTest

/// One chat using several apps: the attached apps' tools namespaced into the turn, their references carrying the app,
/// and the panel's hooks routed to the right app. The two fake apps are "Tiny" and "Tool2".
@MainActor
final class MultiAppTests: XCTestCase {
  private var tiny: TinyHost!
  private var tiny2: TinyHost!
  private var target: AgentSession!
  private var target2: AgentSession!
  private var model: AgentAppModel!
  private var pids: [Int32] = [100]
  private var pids2: [Int32] = [101]
  private var terminated: [Int32] = []
  private var fakePanel: FakePanel!
  private final class Built: @unchecked Sendable { var product = "" }

  /// A panel that answers every chip with its app's name, to see where a hook went.
  private final class FakePanel: AgentPanelHost, @unchecked Sendable {
    @MainActor let session: AgentSession
    let store: AgentChatStore
    let name: String
    nonisolated(unsafe) var opened: [AgentReference] = []
    @MainActor init(session: AgentSession, name: String) {
      self.session = session
      self.store = session.store
      self.name = name
    }
    func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay {
      AgentChipDisplay(letter: "X", hue: .gray, label: "\(name):\(reference.id)")
    }
    func open(_ reference: AgentReference, chat: AgentChat?) { opened.append(reference) }
    func referenceCandidates(query: String, chat: AgentChat) -> [AgentReferenceCandidate] {
      [AgentReferenceCandidate(item: MentionItem(id: "c", group: "Things", letter: "T", hue: .gray, label: "thing"),
                               reference: .component("Thing"))]
    }
    func actionTitles(for references: [AgentReference]) -> [String] { ["Fix in \(name)"] }
  }

  override func setUp() async throws {
    tiny = TinyHost()
    target = AgentSession(store: AgentChatStore(directory: nil), host: tiny)
    tiny2 = TinyHost(name: "Tool2")
    target2 = AgentSession(store: AgentChatStore(directory: nil), host: tiny2)
    fakePanel = FakePanel(session: target2, name: "Tool2")
    AgentPanelLink.serve(fakePanel, on: target2.link)
    let server = target.link
    let server2 = target2.link
    model = AgentAppModel()
    var environment = AgentAppModel.Environment()
    environment.discover = { [unowned self] in
      self.pids.map { AgentAppModel.LinkedApp(app: "Tiny", pid: $0, socket: "tiny-\($0)") }
        + self.pids2.map { AgentAppModel.LinkedApp(app: "Tool2", pid: $0, socket: "tool2-\($0)") }
    }
    environment.makeLink = { InProcessAgentLink($0.app == "Tool2" ? server2 : server) }
    environment.reconnect = { _, _ in }
    environment.store = { _ in AgentChatStore(directory: nil) }
    environment.sessionEnvironment = ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"]
    environment.pollInterval = 0
    environment.relaunchTimeout = 2
    environment.launchable = ["Tiny"]
    environment.sourceRoot = URL(fileURLWithPath: "/tmp/tiny-root")
    environment.remember = { _ in }
    environment.rememberedApp = { nil }
    let built = Built()
    environment.run = AgentProcessRunner { arguments, _, _ in
      built.product = arguments.last ?? ""
      return .init(output: "Build complete!", status: 0, seconds: 0.1)
    }
    environment.launch = { [unowned self] _, _ in
      if built.product == "Tool2" {
        self.pids2 = [201]
        return 201
      }
      self.pids = [200]
      return 200
    }
    environment.terminate = { [unowned self] pid in self.terminated.append(pid) }
    model.environment = environment
  }

  override func tearDown() async throws {
    while !model.connections.isEmpty { model.disconnect() }
    target.link.stop()
    target2.link.stop()
  }

  /// A and B connected, A selected, B attached to A's selected chat.
  private func connectAttached() throws -> (a: AgentAppModel.Connection, b: AgentAppModel.Connection) {
    try model.connect(app: "Tool2")
    try model.connect(app: "Tiny")
    let a = try XCTUnwrap(model.connections.first { $0.app.app == "Tiny" })
    let b = try XCTUnwrap(model.connections.first { $0.app.app == "Tool2" })
    a.session.store.update(a.session.store.selectedChatID) { $0.attachedApps = ["Tool2"] }
    return (a, b)
  }

  private func turn(_ chat: UUID = UUID()) -> AgentTurnInfo {
    AgentTurnInfo(chatID: chat, turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
  }

  func testTheCatalogHasTheOwnToolsBareAndTheAttachedOnesNamespaced() throws {
    let (a, b) = try connectAttached()
    let names = a.host.catalog.names
    XCTAssertTrue(names.contains("count"))
    XCTAssertTrue(names.contains("app_relaunch"))
    XCTAssertTrue(names.contains("tool2_count"))
    XCTAssertTrue(names.contains("tool2_app_relaunch"))
    for core in AgentCoreTools.all.map(\.name) {
      XCTAssertLessThanOrEqual(names.filter { $0 == core }.count, 1, "\(core) at most once")
      XCTAssertFalse(names.contains("tool2_" + core), "the session owns \(core)")
    }
    let namespaced = try XCTUnwrap(a.host.catalog.definition("tool2_count"))
    XCTAssertTrue(namespaced.description.hasPrefix("[Tool2] "), namespaced.description)
    XCTAssertEqual(namespaced.effect, b.remote.catalog.definition("count")?.effect)
    XCTAssertTrue(a.host.systemPrompt.contains("## Also attached: Tool2"))
    XCTAssertTrue(a.host.systemPrompt.contains("tool2_<tool>"))
    XCTAssertFalse(b.host.catalog.names.contains("tool2_count"), "B attaches nothing")
  }

  func testDetachingRemovesTheTools() throws {
    let (a, _) = try connectAttached()
    XCTAssertTrue(a.host.catalog.names.contains("tool2_count"))
    a.session.store.update(a.session.store.selectedChatID) { $0.attachedApps = nil }
    XCTAssertFalse(a.host.catalog.names.contains("tool2_count"))
    XCTAssertFalse(a.host.systemPrompt.contains("Also attached"))
  }

  func testAnAppThatIsNotConnectedAnymoreIsSkipped() throws {
    let (a, _) = try connectAttached()
    model.disconnect(app: "Tool2")
    XCTAssertFalse(a.host.catalog.names.contains("tool2_count"))
    XCTAssertEqual(a.session.store.selectedChat.attached, ["Tool2"], "the chat keeps the name for when it comes back")
  }

  func testACallThroughANamespacedNameRunsOnTheOtherAppAndTagsWhatItTouched() async throws {
    let (a, _) = try connectAttached()
    tiny2.touched = [.component("Button"), .story("Button", "Primary")]
    let outcome = await a.host.call("tool2_count", arguments: [:], turn: turn())
    XCTAssertFalse(outcome.isError, outcome.recordText)
    XCTAssertEqual(tiny2.calls, ["count"])
    XCTAssertEqual(tiny.calls, [])
    XCTAssertEqual(outcome.touched.map(\.app), ["Tool2", "Tool2"])
    XCTAssertEqual(outcome.touched.map(\.kind), [.component, .story])

    let own = await a.host.call("count", arguments: [:], turn: turn())
    XCTAssertFalse(own.isError)
    XCTAssertEqual(tiny.calls, ["count"])
    XCTAssertEqual(tiny2.calls, ["count"])
  }

  func testBareURIsInTheResultTextBecomeTagged() async throws {
    let (a, _) = try connectAttached()
    let text = AgentMultiAppHost.tagText("{\"made\":\"mg://component/Button\",\"at\":\"mg://shader/A.metal#L1-L2\",\"x\":\"mg://component/B?app=Z\"}", app: "Tool2")
    XCTAssertEqual(text, "{\"made\":\"mg://component/Button?app=Tool2\",\"at\":\"mg://shader/A.metal?app=Tool2#L1-L2\",\"x\":\"mg://component/B?app=Z\"}")
    _ = a
  }

  func testASnapshotOfATaggedReferenceAsksThatApp() async throws {
    let (a, _) = try connectAttached()
    let reference = AgentReference.story("Button", "Primary").withApp("Tool2")
    let (snapshot, _) = await a.host.snapshot(reference, chat: a.session.store.selectedChat)
    XCTAssertEqual(snapshot.reference.app, "Tool2")
    XCTAssertEqual(tiny2.snapshots, [AgentReference.story("Button", "Primary")], "the other app sees a bare reference")
    XCTAssertEqual(tiny.snapshots, [])

    _ = await a.host.snapshot(.component("Button"), chat: a.session.store.selectedChat)
    XCTAssertEqual(tiny.snapshots, [.component("Button")])
  }

  func testTheOtherAppsNamespacedRelaunchRelaunchesOnlyThatApp() async throws {
    let (a, b) = try connectAttached()
    let outcome = await a.host.call("tool2_app_relaunch", arguments: ["reason": "x"], turn: turn())
    XCTAssertFalse(outcome.isError, outcome.recordText)
    XCTAssertEqual(b.app.pid, 201)
    XCTAssertEqual(terminated, [101])
    XCTAssertEqual(a.app.pid, 100, "the chat's own app is untouched")
    XCTAssertEqual(a.phase, .connected)
    XCTAssertEqual(b.phase, .connected)
  }

  func testSummaryAndApprovalTitleNameTheApp() throws {
    let (a, _) = try connectAttached()
    XCTAssertEqual(a.host.approvalTitle("tool2_count", [:]), "Tool2: Allow count?")
    XCTAssertEqual(a.host.approvalTitle("count", [:]), "Allow count?")
  }

  func testThePanelRoutesByTheReferencesApp() throws {
    let (a, _) = try connectAttached()
    let chat = a.session.store.selectedChat
    XCTAssertEqual(a.panel.attachableApps, ["Tool2"])
    XCTAssertEqual(a.panel.display(.component("Button").withApp("Tool2"), chat: chat, sentLabel: nil).label, "Tool2:Button")
    XCTAssertNotEqual(a.panel.display(.component("Button"), chat: chat, sentLabel: nil).label, "Tool2:Button",
                      "an untagged reference is the chat's own app's")
    a.panel.open(.component("Button").withApp("Tool2"), chat: chat)
    XCTAssertEqual(fakePanel.opened, [.component("Button")])
    XCTAssertEqual(a.panel.actionTitles(for: [.component("Button").withApp("Tool2")]), ["Fix in Tool2"])
    XCTAssertEqual(a.panel.actionTitles(for: [.component("Button").withApp("Tool2"), .component("Card")]), [])
    let candidates = a.panel.referenceCandidates(query: "", chat: chat)
    let theirs = try XCTUnwrap(candidates.first { $0.reference.app == "Tool2" })
    XCTAssertEqual(theirs.item.group, "Tool2 · Things")
    XCTAssertEqual(theirs.reference, AgentReference.component("Thing").withApp("Tool2"))
    var detached = chat
    detached.attachedApps = nil
    XCTAssertTrue(a.panel.referenceCandidates(query: "", chat: detached).allSatisfy { $0.reference.app == nil })
    let b = try XCTUnwrap(model.connections.first { $0.app.app == "Tool2" })
    XCTAssertEqual(b.panel.attachableApps, ["Tiny"])
  }

  func testTheToggleWritesTheChatsAttachedApps() async throws {
    try model.connect(app: "Tool2")
    try model.connect(app: "Tiny")
    let a = try XCTUnwrap(model.connection)
    let id = a.session.store.selectedChatID
    a.panel.setAttached("Tool2", true, chat: id)
    await Task.yield()
    XCTAssertEqual(a.session.store.chat(id)?.attached, ["Tool2"])
    a.panel.setAttached("Tool2", false, chat: id)
    await Task.yield()
    XCTAssertNil(a.session.store.chat(id)?.attachedApps)
  }

  func testAttachAndDetachCommandsEditTheChatAndInspectShowsApps() async throws {
    let shared = AgentAppModel.shared
    let saved = shared.environment
    shared.environment = model.environment
    defer {
      while !shared.connections.isEmpty { shared.disconnect() }
      shared.environment = saved
    }
    try shared.connect(app: "Tool2")
    try shared.connect(app: "Tiny")
    let commands = AgentApp.automationCommands
    let inspected = try await XCTUnwrap(commands["chat.inspect"])(.null)
    XCTAssertEqual(inspected["apps"].array, [])
    let attached = try await XCTUnwrap(commands["chat.attach"])(["app": "Tool2"])
    XCTAssertEqual((attached["apps"].array ?? []).compactMap(\.string), ["Tool2"])
    let again = try await XCTUnwrap(commands["chat.attach"])(["app": "Tool2"])
    XCTAssertEqual((again["apps"].array ?? []).compactMap(\.string), ["Tool2"], "attaching twice keeps one")
    XCTAssertTrue(try XCTUnwrap(shared.connection).host.catalog.names.contains("tool2_count"))
    let detached = try await XCTUnwrap(commands["chat.detach"])(["app": "Tool2"])
    XCTAssertEqual(detached["apps"].array, [])

    for (name, app) in [("not connected", "Nope"), ("the chat's own app", "Tiny")] {
      do {
        _ = try await XCTUnwrap(commands["chat.attach"])(["app": .string(app)])
        XCTFail("attaching \(name) must fail")
      } catch let error as AutomationError {
        XCTAssertEqual(error.code, "invalid_arguments", name)
      }
    }
  }
}
