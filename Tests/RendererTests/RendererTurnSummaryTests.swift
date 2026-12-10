import Foundation
import MetalGraphicsAgent
@testable import Renderer
import XCTest

/// The Renderer's rule for the checks a turn's summary expects: look at the result.
@MainActor
final class RendererTurnSummaryTests: XCTestCase {
  func testAShaderWantsARender() {
    for file in ["Sources/MetalGraphicsCore/Shaders/Scene.metal", "Scene.metal", "Foo/Shaders/lib.h"] {
      let expected = RendererAgentHost.rules(changedFiles: [file], items: [])
      XCTAssertEqual(expected.map(\.tool), ["render_view"], file)
      XCTAssertEqual(expected.first?.arguments, [:])
    }
  }

  func testAnObjectOrALightWantsARender() {
    XCTAssertEqual(RendererAgentHost.rules(changedFiles: [], items: [.object(UUID())]).map(\.tool), ["render_view"])
    XCTAssertEqual(RendererAgentHost.rules(changedFiles: [], items: [.light(UUID())]).map(\.tool), ["render_view"])
  }

  func testNothingWantsNothing() {
    XCTAssertEqual(RendererAgentHost.rules(changedFiles: [], items: []), [])
    XCTAssertEqual(RendererAgentHost.rules(changedFiles: ["Sources/Renderer/App.swift"], items: [.viewport("main"), .view(turn: 1, index: 1)]), [])
  }

  func testTheObjectsLookSweepRunsOverEveryObject() {
    let cameras = RendererCameras()
    let document = SceneDocument(cameras: cameras)
    let store = AgentChatStore(directory: nil)
    let host = RendererAgentHost(document: document, cameras: cameras, store: store,
                                 tools: AgentToolHost(document: document, cameras: cameras, store: store))
    XCTAssertEqual(host.sweepTemplates.map(\.id), ["objects-look"])
    XCTAssertEqual(host.sweepTemplates.first?.batch, 5)
    let objects = document.capture.state.scene.objects
    XCTAssertFalse(objects.isEmpty)
    XCTAssertEqual(host.sweepItems(template: "objects-look"), objects.map { AgentReference.object($0.id) })
    XCTAssertEqual(host.sweepItems(template: "other"), [])
  }
}
