import AppGraph
import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import XCTest

/// The generic host an app adopts to serve an agent link: the shared tools plus its automation
/// commands as `app_commands` and `app_command`.
@MainActor
final class AgentCommandHostTests: XCTestCase {
  private struct Boom: Error {}

  private func makeHost(projectRoot: URL? = nil) -> AgentCommandHost {
    let table: [String: AutomationHost.Command] = [
      "fake.zebra": { _ in "z" },
      "fake.add": { a in ["sum": .number((a["a"].number ?? 0) + (a["b"].number ?? 0))] },
      "fake.fail": { _ in throw AutomationError("nope", "It failed on purpose.") },
      "fake.boom": { _ in throw Boom() },
    ]
    return AgentCommandHost(appName: "Fake", toolServer: "fake", commands: { table }, about: "a fake app.", projectRoot: projectRoot)
  }

  private func turn() -> AgentTurnInfo {
    AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
  }

  func testTheCatalogHasTheSharedToolsAndTheTwoCommandTools() {
    let names = makeHost().catalog.names
    for name in ["app_commands", "app_command", "ui_inspect", "app_logs", "graph_query"] {
      XCTAssertTrue(names.contains(name), name)
    }
    XCTAssertFalse(names.contains("build"), "dev tools need a project root")
    XCTAssertTrue(makeHost(projectRoot: URL(fileURLWithPath: "/tmp")).catalog.names.contains("build"))
    XCTAssertEqual(makeHost().catalog.definition("app_commands")?.effect, .readOnly)
    XCTAssertEqual(makeHost().catalog.definition("app_command")?.effect, .document)
    XCTAssertTrue(makeHost().systemPrompt.contains("You work inside Fake: a fake app."))
  }

  func testAppCommandsListsTheNamesSorted() async {
    let outcome = await makeHost().call("app_commands", arguments: .null, turn: turn())
    XCTAssertFalse(outcome.isError)
    XCTAssertEqual(outcome.recordText, "fake.add\nfake.boom\nfake.fail\nfake.zebra")
  }

  func testAppCommandRunsACommandAndReturnsItsJSON() async throws {
    let outcome = await makeHost().call("app_command", arguments: ["name": "fake.add", "arguments": ["a": 2, "b": 3]], turn: turn())
    XCTAssertFalse(outcome.isError)
    let value = try JSONDecoder().decode(AutomationValue.self, from: Data(outcome.recordText.utf8))
    XCTAssertEqual(value["sum"].number, 5)
    // No arguments: an empty object.
    let none = await makeHost().call("app_command", arguments: ["name": "fake.zebra"], turn: turn())
    XCTAssertFalse(none.isError)
  }

  func testAnUnknownOrThrowingCommandIsAnError() async {
    let host = makeHost()
    let unknown = await host.call("app_command", arguments: ["name": "fake.missing"], turn: turn())
    XCTAssertTrue(unknown.isError)
    XCTAssertTrue(unknown.recordText.contains("fake.missing"))
    let failed = await host.call("app_command", arguments: ["name": "fake.fail"], turn: turn())
    XCTAssertTrue(failed.isError)
    XCTAssertEqual(failed.recordText, "It failed on purpose.")
    let boom = await host.call("app_command", arguments: ["name": "fake.boom"], turn: turn())
    XCTAssertTrue(boom.isError)
    let unnamed = await host.call("app_command", arguments: [:], turn: turn())
    XCTAssertTrue(unnamed.isError)
  }

  func testASnapshotNamesTheReference() async throws {
    let reference = try XCTUnwrap(AgentReference.parse("mg://component/Button"))
    let (snapshot, image) = await makeHost().snapshot(reference, chat: AgentChat())
    XCTAssertEqual(snapshot.label, reference.id)
    XCTAssertEqual(snapshot.snapshot["uri"].string, reference.uri)
    XCTAssertNil(image)
    XCTAssertThrowsError(try makeHost().rewind(chat: AgentChat(), to: AgentCheckpoint(sceneFile: "x"), fromTurn: 1))
  }

  func testARemoteHostSeesTheSameToolsOverTheLink() async throws {
    let host = makeHost()
    let session = AgentSession(store: AgentChatStore(directory: nil), host: host)
    host.session = session
    let panel = AgentCommandPanelHost(session: session)
    AgentPanelLink.serve(panel, on: session.link)
    let remote = try RemoteAppHost(link: InProcessAgentLink(session.link))
    XCTAssertEqual(remote.appName, "Fake")
    XCTAssertEqual(Set(remote.catalog.names), Set(host.catalog.names))
    XCTAssertEqual(remote.catalog.definition("app_command")?.effect, .document)
    XCTAssertEqual(remote.launchProfile.toolServer, "fake")
    let display = RemoteAgentPanelHost(session: AgentSession(store: AgentChatStore(directory: nil), host: remote),
                                       link: InProcessAgentLink(session.link))
      .display(try XCTUnwrap(AgentReference.parse("mg://component/Button")), chat: nil, sentLabel: nil)
    XCTAssertEqual(display.label, "Button")
    session.link.stop()
  }

  /// An app's documents as a graph provider, for `installGraph`.
  private final class Documents: AppGraphProvider {
    let key = "documents"
    var titles = ["Zebra crossing"]
    func stamp() async -> AppGraphStamp? { AppGraphStamp(titles) }
    func contribute(into builder: inout AppGraphBuilder) async {
      builder.node("mg://documents", kind: "documents", label: "Documents", group: "documents")
      for (i, title) in titles.enumerated() {
        builder.node("mg://document/\(i)", kind: "document", label: title, group: "documents")
        builder.edge("mg://documents", "mg://document/\(i)", "contains")
      }
      builder.summary("\(titles.count) documents")
    }
  }

  func testWithoutProvidersThereIsNoGraphAndWithThemTheGraphToolsReadIt() async throws {
    let bare = makeHost()
    XCTAssertNil(bare.graph)
    XCTAssertTrue(bare.systemPrompt.contains("This app has no app graph."))
    let none = try await bare.graphTool("graph_query", ["query": "Zebra"], chatID: UUID())
    XCTAssertTrue(none.isError)

    let host = makeHost()
    let session = AgentSession(store: AgentChatStore(directory: nil), host: host)
    host.session = session
    let documents = Documents()
    let graph = host.installGraph([documents], session: session)
    XCTAssertTrue(host.graph === graph)
    XCTAssertFalse(host.systemPrompt.contains("no app graph"))
    XCTAssertTrue(host.systemPrompt.contains("graph_query"))
    let found = try await host.graphTool("graph_query", ["query": "Zebra"], chatID: UUID())
    XCTAssertFalse(found.isError)
    XCTAssertTrue(found.recordText.contains("mg://document/0"), found.recordText)
    // The session's chats and the windows come with the app's providers.
    XCTAssertEqual(graph.providers.map(\.key).first, "documents")
    XCTAssertGreaterThanOrEqual(graph.providers.count, 3)
    // Over the link, as the Agent app asks.
    let remote = try RemoteAppHost(link: InProcessAgentLink(session.link))
    let summary = await remote.graphSummary(since: nil, label: "your last turn")
    XCTAssertTrue(summary?.contains("1 documents") == true, summary ?? "nil")
    documents.titles.append("Horse")
    let explained = try await remote.graphTool("graph_explain", ["id": "mg://documents"], chatID: UUID())
    XCTAssertTrue(explained.recordText.contains("Horse"), explained.recordText)
    session.link.stop()
  }
}
