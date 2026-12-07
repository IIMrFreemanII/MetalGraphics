import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// Against the real Claude Code CLI and the real tool bridge, with the user's own sign-in.
/// Opt in: `RENDERER_AGENT_LIVE=1 swift test --filter AgentLiveTests` after building the
/// Renderer product (the bridge). Uses Haiku unless RENDERER_AGENT_MODEL says otherwise.
@MainActor
final class AgentLiveTests: XCTestCase {
  private var controller: AgentChatController!
  private var document: SceneDocument!

  override func setUp() async throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(environment["RENDERER_AGENT_LIVE"] == "1", "Set RENDERER_AGENT_LIVE=1 to run against the real CLI.")
    let cameras = RendererCameras()
    cameras.register(id: "live-view", token: UUID(), camera: OrbitCamera()) { _, _ in .null }
    document = SceneDocument(cameras: cameras)
    var agentEnvironment = environment
    if agentEnvironment["METALGRAPHICS_AGENT_BRIDGE"] == nil {
      // Tests/RendererTests/… → .build/debug/Renderer
      let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      agentEnvironment["METALGRAPHICS_AGENT_BRIDGE"] = root.appendingPathComponent(".build/debug/Renderer").path
    }
    controller = AgentChatController(store: AgentChatStore(directory: nil), document: document, cameras: cameras,
                                     environment: agentEnvironment)
    controller.setModel(environment["RENDERER_AGENT_MODEL"] ?? "haiku", chat: controller.store.selectedChatID)
  }

  private func run(_ text: String, references: [AgentReference] = [], timeout: Double = 180) async throws -> AgentTurn {
    let chatID = controller.store.selectedChatID
    try await controller.send(.init(text: text, references: references), chat: chatID)
    let deadline = Date().addingTimeInterval(timeout)
    while controller.isRunning {
      if Date() > deadline { controller.stop(); XCTFail("The turn did not finish in \(Int(timeout)) s"); break }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    let turn = try XCTUnwrap(controller.store.chat(chatID)?.turns.last)
    print("— Turn \(turn.number) [\(turn.status)] tools: \(turn.tools.map { "\($0.name)(\($0.status))" }.joined(separator: ", "))")
    print("— Reply: \(turn.replyText)")
    for case .notice(let text, _) in turn.blocks.map(\.block) { print("— Notice: \(text)") }
    return turn
  }

  func testTheAgentEditsTheSceneWithToolsAndLinksWhatItNames() async throws {
    let cube = try XCTUnwrap(document.snapshot.scene.objects.first { $0.shape == .cube })
    let turn = try await run("Add a red sphere named Ruby to the left of [Cube](\(AgentReference.object(cube.id).uri)), then render the view and tell me in one sentence what you see.",
                             references: [.object(cube.id)])
    XCTAssertEqual(turn.status, .completed)
    let ruby = try XCTUnwrap(document.snapshot.scene.objects.first { $0.name == "Ruby" })
    XCTAssertEqual(ruby.shape, .sphere)
    XCTAssertGreaterThan(ruby.material.baseColor.x, 0.5)
    XCTAssertLessThan(ruby.transform.position.x, cube.transform.position.x)
    XCTAssertTrue(turn.tools.contains { $0.name == "add_objects" && $0.status == .succeeded })
    XCTAssertTrue(turn.tools.contains { $0.name == "render_view" && $0.status == .succeeded })
    XCTAssertFalse(turn.renders.isEmpty)
    XCTAssertTrue(turn.replyText.contains("mg://"), "The reply links what it names: \(turn.replyText)")
    XCTAssertTrue(controller.canUndo(turn))

    // A follow-up in the same session remembers the first turn.
    let follow = try await run("What did you name the sphere you added? Answer with just the name, no tools.")
    XCTAssertTrue(follow.replyText.contains("Ruby"), follow.replyText)
  }

  func testPlanModeOnlyProposes() async throws {
    controller.setMode(.plan, chat: controller.store.selectedChatID)
    let before = document.snapshot.scene
    let turn = try await run("Plan how to make the floor glossy and add a warm point light above the sphere. Use propose_plan.")
    XCTAssertEqual(turn.status, .completed)
    XCTAssertEqual(document.snapshot.scene, before)
    XCTAssertTrue(turn.blocks.contains { if case .proposal = $0.block { true } else { false } })
  }

  func testAnInspectOnlyQuestionChangesNothing() async throws {
    let before = document.snapshot.scene
    let turn = try await run("How many objects are in the scene and what are their names? Don't change anything.")
    XCTAssertEqual(turn.status, .completed)
    XCTAssertEqual(document.snapshot.scene, before)
    XCTAssertTrue(turn.replyText.contains("Sphere") || turn.replyText.contains("sphere"), turn.replyText)
  }
}
