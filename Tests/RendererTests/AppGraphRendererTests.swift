import AppGraph
import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// The Renderer's app graph: the scene and chat providers on a fresh document, store and
/// cameras, and the `graph.*` commands.
@MainActor
final class AppGraphRendererTests: XCTestCase {
  private var store: AgentChatStore!
  private var cameras: RendererCameras!
  private var document: SceneDocument!
  private var session: AppGraphSession!

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    document = SceneDocument(cameras: cameras)
    session = AppGraphSession(providers: [SceneGraphProvider(document: document, cameras: cameras), ChatGraphProvider(store: store)])
  }

  override func tearDown() async throws {
    AgentShaderErrors.shared.set("Scene.metal", nil)
  }

  func testTheStarterSceneIsObjectsMaterialsLightsAndAViewport() async throws {
    let graph = await session.current()
    let scene = document.snapshot.scene
    XCTAssertEqual(graph.kindCounts().first { $0.kind == "object" }?.count, scene.objects.count)
    XCTAssertEqual(graph.kindCounts().first { $0.kind == "material" }?.count, scene.objects.count)
    XCTAssertEqual(graph.kindCounts().first { $0.kind == "light" }?.count, scene.lights.count)
    let cube = try XCTUnwrap(scene.objects.first)
    let object = try XCTUnwrap(graph.node(AgentReference.object(cube.id).uri))
    XCTAssertEqual(object.label, cube.name)
    XCTAssertEqual(object.attribute("shape"), cube.shape.rawValue)
    XCTAssertEqual(object.attribute("selected"), "true")
    let explained = graph.explain(object.id, search: AppGraphSearch(graph)).text
    XCTAssertTrue(explained.contains("--has_material--> mg://material/" + cube.id.uuidString), explained)
    XCTAssertTrue(explained.contains("<--contains-- mg://scene"), explained)
    XCTAssertTrue(explained.contains("<--selects-- mg://selection"), explained)
    let viewport = try XCTUnwrap(graph.node("mg://viewport/view-1"))
    XCTAssertEqual(viewport.attribute("shading"), "lit")
    let path = graph.path(from: "mg://viewport/view-1", to: object.id, search: AppGraphSearch(graph))
    XCTAssertEqual(path.nodes.count, 3, path.text)
    XCTAssertTrue(graph.summaryLines[0].hasPrefix("scene \"Untitled\" rev 0 · \(scene.objects.count) objects"), graph.summaryLines[0])
  }

  func testAnEditMakesANewVersionAndTheDiffNamesIt() async throws {
    let first = await session.current()
    let again = await session.current()
    XCTAssertEqual(again.version, first.version, "Nothing changed: the same graph")
    XCTAssertEqual(session.contributions["scene"], 1)
    await session.record("before")
    document.add(.cube) { $0.name = "Crate" }
    let maybeDiff = await session.diff(since: "before")
    let diff = try XCTUnwrap(maybeDiff)
    XCTAssertEqual(session.graph.version, first.version + 1)
    XCTAssertTrue(diff.added.contains { $0.label == "Crate" && $0.kind == "object" }, diff.describe())
    XCTAssertTrue(diff.describe().contains("+Crate (object)"), diff.describe())
    // The selection moved to the new cube: the old one changed only in that.
    XCTAssertTrue(diff.changed.contains { $0.kind == "object" && $0.keys == ["selected"] }, diff.describe())
    let query = await session.query("crate")
    XCTAssertTrue(query.text.contains("\"Crate\" object"), query.text)
  }

  func testShaderErrorsAreNodesOfTheirFile() async throws {
    AgentShaderErrors.shared.set("Scene.metal", ["Scene.metal:12: error: use of undeclared identifier 'foo'"])
    let graph = await session.current()
    let error = try XCTUnwrap(graph.node("mg://shader/Scene.metal/error/1"))
    XCTAssertEqual(error.kind, "shader_error")
    let explained = graph.explain("mg://shader/Scene.metal", search: AppGraphSearch(graph)).text
    XCTAssertTrue(explained.contains("<--error_in-- mg://shader/Scene.metal/error/1"), explained)
    XCTAssertTrue(explained.contains("<--uses-- mg://viewport/view-1"), explained)
    XCTAssertTrue(graph.summaryLines.contains("shader errors: Scene.metal (1 error)"), "\(graph.summaryLines)")
  }

  func testChatTurnsLinkToWhatTheirToolsCreatedAndDeleted() async throws {
    let chatID = store.selectedChatID
    let gone = UUID(), made = try XCTUnwrap(document.snapshot.scene.objects.first?.id)
    store.update(chatID) { chat in
      var turn = AgentTurn(number: 1, message: AgentUserMessage(text: "Swap the ball for a cube"), mode: .auto)
      turn.status = .completed
      var delete = AgentToolRecord(callID: "c1", name: "delete_objects", arguments: [:], summary: "Ball", status: .succeeded, started: Date())
      delete.touched = [.object(gone)]
      var add = AgentToolRecord(callID: "c2", name: "add_objects", arguments: [:], summary: "Cube", status: .succeeded, started: Date())
      add.touched = [.object(made)]
      turn.blocks = [AgentBlockEntry(block: .tool(delete)), AgentBlockEntry(block: .tool(add)),
                     AgentBlockEntry(block: .render(AgentRenderRecord(index: 1, title: "After", image: "r.png", camera: ["distance": 5], callID: nil)))]
      chat.turns.append(turn)
    }
    let graph = await session.current()
    let turn = graph.explain("mg://turn/1", search: AppGraphSearch(graph)).text
    XCTAssertTrue(turn.contains("--called--> mg://tool/1/c1 \"delete_objects: Ball\" tool"), turn)
    XCTAssertTrue(turn.contains("--rendered--> mg://render/1/1"), turn)
    let deleted = try XCTUnwrap(graph.node(AgentReference.object(gone).uri))
    XCTAssertTrue(deleted.isTombstone)
    let tool = graph.explain("mg://tool/1/c1", search: AppGraphSearch(graph)).text
    XCTAssertTrue(tool.contains("--deleted--> " + AgentReference.object(gone).uri), tool)
    // A live object is not replaced by the chat's record of it.
    XCTAssertFalse(try XCTUnwrap(graph.node(AgentReference.object(made).uri)).isTombstone)
    let created = graph.explain("mg://tool/1/c2", search: AppGraphSearch(graph)).text
    XCTAssertTrue(created.contains("--created--> " + AgentReference.object(made).uri), created)
    XCTAssertEqual(ChatGraphProvider.relation("render_view"), "read")
    XCTAssertEqual(ChatGraphProvider.relation("update_objects"), "changed")
  }

  func testGraphCommandsAreRegisteredAndAnswer() async throws {
    for name in ["graph.query", "graph.explain", "graph.path", "graph.report", "graph.inspect"] {
      XCTAssertNotNil(RendererApp.automationCommands[name], name)
    }
    SceneDocument.shared.replace(with: .starter)
    let cube = try XCTUnwrap(SceneDocument.shared.snapshot.scene.objects.first)
    let query = try await XCTUnwrap(RendererApp.automationCommands["graph.query"])(["query": .string(cube.name), "depth": 1])
    XCTAssertEqual(query["nodes"].array?.first?["id"], .string(AgentReference.object(cube.id).uri))
    let inspect = try await XCTUnwrap(RendererApp.automationCommands["graph.inspect"])(.null)
    XCTAssertEqual(inspect["providers"], ["scene", "chat", "windows", "dock"])
    do {
      _ = try await XCTUnwrap(RendererApp.automationCommands["graph.query"])([:])
      XCTFail("A query needs words")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_arguments") }
  }
}
