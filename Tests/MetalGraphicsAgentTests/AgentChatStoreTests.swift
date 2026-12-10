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

  func testAnExplicitFolderStillWins() {
    let folder = "/tmp/chats-\(UUID().uuidString)"
    XCTAssertEqual(AgentChatStore.defaultDirectory(environment: ["METALGRAPHICS_CHAT_DIRECTORY": folder])?.path, folder)
  }
}
