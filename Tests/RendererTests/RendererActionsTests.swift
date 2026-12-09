import Foundation
import MetalGraphicsAutomation
@testable import Renderer
import XCTest

/// The Renderer's agent actions: which apply to which items, and the commands that reach them.
@MainActor
final class RendererActionsTests: XCTestCase {
  func testActionsFollowTheKindsOfTheItems() async throws {
    let object = AgentReference.object(UUID())
    XCTAssertEqual(RendererActions.titles(for: [object]), ["Explain this", "Improve the look", "Light this"])
    XCTAssertEqual(RendererActions.titles(for: [.shader("Scene.metal")]), ["Explain this", "Find what's wrong"])
    XCTAssertEqual(RendererActions.titles(for: [object, .shader("Scene.metal")]), ["Explain this"])
    XCTAssertTrue(RendererActions.titles(for: []).isEmpty)

    let listed = try await XCTUnwrap(RendererActions.commands["agent.actions"])(["uris": [.string(object.uri)]])
    XCTAssertEqual(listed["actions"].array?.compactMap { $0["title"].string }, ["Explain this", "Improve the look", "Light this"])
    XCTAssertNotNil(RendererApp.automationCommands["agent.act"])
  }
}
