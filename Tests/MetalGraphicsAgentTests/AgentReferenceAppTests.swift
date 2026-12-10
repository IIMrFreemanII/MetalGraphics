import Foundation
@testable import MetalGraphicsAgent
import XCTest

/// A reference's app: `?app=<name>` after the path and before the fragment; bare URIs mean the chat's own app.
final class AgentReferenceAppTests: XCTestCase {
  private func roundTrip(_ reference: AgentReference, file: StaticString = #filePath, line: UInt = #line) throws -> AgentReference {
    let parsed = try XCTUnwrap(AgentReference.parse(reference.uri), reference.uri, file: file, line: line)
    XCTAssertEqual(parsed, reference, file: file, line: line)
    XCTAssertEqual(parsed.uri, reference.uri, file: file, line: line)
    return parsed
  }

  func testAnObjectCarriesItsApp() throws {
    let id = UUID()
    let reference = AgentReference.object(id).withApp("Renderer")
    XCTAssertEqual(reference.uri, "mg://object/\(id.uuidString)?app=Renderer")
    XCTAssertEqual(try roundTrip(reference).app, "Renderer")
    XCTAssertNil(AgentReference.object(id).app)
    XCTAssertNotEqual(reference, AgentReference.object(id))
  }

  func testAStoryWithPathSegmentsCarriesItsApp() throws {
    let reference = AgentReference.story("Button", "Primary").withApp("Storybook")
    XCTAssertEqual(reference.uri, "mg://story/Button/Primary?app=Storybook")
    let parsed = try roundTrip(reference)
    XCTAssertEqual(parsed.segments, ["Button", "Primary"])
    XCTAssertEqual(parsed.app, "Storybook")
  }

  func testAShaderWithLinesPutsTheAppBeforeTheFragment() throws {
    let reference = AgentReference.shader("Scene.metal", lines: 40...80).withApp("Renderer")
    XCTAssertEqual(reference.uri, "mg://shader/Scene.metal?app=Renderer#L40-L80")
    let parsed = try roundTrip(reference)
    XCTAssertEqual(parsed.lines, 40...80)
    XCTAssertEqual(parsed.app, "Renderer")
    let error = try roundTrip(AgentReference.shaderError("Scene.metal", index: 2).withApp("Renderer"))
    XCTAssertEqual(error.index, 2)
  }

  func testAnAppNameIsEscaped() throws {
    let reference = AgentReference.component("Button").withApp("My App&Co")
    XCTAssertFalse(reference.uri.contains(" "))
    XCTAssertEqual(try roundTrip(reference).app, "My App&Co")
  }

  func testABareURIHasNoApp() throws {
    XCTAssertNil(try XCTUnwrap(AgentReference.parse("mg://component/Button")).app)
    XCTAssertNil(try XCTUnwrap(AgentReference.parse("mg://component/Button?app=")).app, "an empty app is none")
    XCTAssertEqual(AgentReference.component("Button").withApp("X").withApp(nil), AgentReference.component("Button"))
  }

  func testAnUnknownQueryItemIsIgnored() throws {
    let parsed = try XCTUnwrap(AgentReference.parse("mg://story/Button/Primary?x=1"))
    XCTAssertNil(parsed.app)
    XCTAssertEqual(parsed, AgentReference.story("Button", "Primary"))
    let both = try XCTUnwrap(AgentReference.parse("mg://story/Button/Primary?x=1&app=Storybook"))
    XCTAssertEqual(both, AgentReference.story("Button", "Primary").withApp("Storybook"))
  }

  func testCodableKeepsTheApp() throws {
    let reference = AgentReference.view(turn: 2, index: 1).withApp("Renderer")
    let data = try JSONEncoder().encode([reference])
    XCTAssertEqual(try JSONDecoder().decode([AgentReference].self, from: data), [reference])
    XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"mg:\\/\\/view\\/2\\/1?app=Renderer\"]")
  }

  func testLinksInMarkdownKeepTheApp() {
    let links = AgentReference.links(in: "See [the cube](mg://object/\(UUID().uuidString)?app=Renderer) and [Button](mg://component/Button).")
    XCTAssertEqual(links.map(\.reference.app), ["Renderer", nil])
  }

  func testAChatDecodesWithoutAttachedApps() throws {
    var chat = AgentChat()
    XCTAssertEqual(chat.attached, [])
    chat.attachedApps = ["Tool2"]
    XCTAssertEqual(try JSONDecoder().decode(AgentChat.self, from: JSONEncoder().encode(chat)).attached, ["Tool2"])
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AgentChat())) as? [String: Any])
    object.removeValue(forKey: "attachedApps")
    let old = try JSONDecoder().decode(AgentChat.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(old.attachedApps)
  }
}
