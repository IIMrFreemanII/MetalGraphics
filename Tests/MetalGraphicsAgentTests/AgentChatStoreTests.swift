import Foundation
@testable import MetalGraphicsAgent
import XCTest

final class AgentChatStoreTests: XCTestCase {
  /// Under `swift test` (the `xctest` and `swiftpm-testing-helper` processes) the shared store
  /// takes a temporary folder, never the user's chats in Application Support: a test's chats
  /// must not show in the app, nor the user's in a test.
  func testATestProcessNeverUsesTheUsersChats() {
    XCTAssertNil(AgentChatStore.defaultDirectory(environment: [:]))
    XCTAssertFalse(AgentChatStore.shared.directory.path.contains("Application Support"), AgentChatStore.shared.directory.path)
  }

  func testAChatsEffortIsSavedAndAnOldChatHasNone() throws {
    var chat = AgentChat(model: "claude-opus-5-5")
    chat.effort = .high
    let saved = try JSONDecoder().decode(AgentChat.self, from: JSONEncoder().encode(chat))
    XCTAssertEqual(saved.effort, .high)
    XCTAssertEqual(saved.model, "claude-opus-5-5")
    // A chat saved before efforts existed.
    var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AgentChat())) as? [String: Any])
    old.removeValue(forKey: "effort")
    XCTAssertNil(try JSONDecoder().decode(AgentChat.self, from: JSONSerialization.data(withJSONObject: old)).effort)
  }

  func testAnExplicitFolderStillWins() {
    let folder = "/tmp/chats-\(UUID().uuidString)"
    XCTAssertEqual(AgentChatStore.defaultDirectory(environment: ["METALGRAPHICS_CHAT_DIRECTORY": folder])?.path, folder)
  }
}
