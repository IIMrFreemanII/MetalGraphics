import MetalGraphicsAutomation
@testable import Demo
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import XCTest

/// The Demo's automation commands, called as the MCP host calls them.
@MainActor
final class DemoAutomationTests: AppTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(DemoAutomation.commands[name], name)
    let result = try await command(arguments)
    self.app.settle()
    return result
  }

  func testInspectListsPagesScenesAndWindows() async throws {
    let state = try await run("demo.inspect")
    XCTAssertEqual(state["pages"].array?.count, DemoPage.allCases.count)
    XCTAssertEqual(state["scenes"].array?.compactMap { $0["id"].string }, AppScenes.all.map(\.id))
    XCTAssertEqual(state["windows"].array?.count, 1)
    XCTAssertEqual(state["selectedPage"].string, "text")
  }

  func testSelectPageDrivesTheSidebarsSelection() async throws {
    let state = try await run("demo.selectPage", ["page": "Code Editor"])
    XCTAssertEqual(state["selectedPage"].string, "codeEditor")
    XCTAssertNotNil(self.main.first(CodeEditorDemo.self), "the page is built")
    let again = try await run("demo.selectPage", ["page": "form"])
    XCTAssertEqual(again["windows"].array?.first?["selectedPage"].string, "form")
  }

  func testSelectPageRejectsUnknownPagesAndWindows() async throws {
    do {
      _ = try await run("demo.selectPage", ["page": "nope"])
      XCTFail("expected an error")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "page_not_found")
      XCTAssertEqual(error.details["pages"].array?.count, DemoPage.allCases.count)
    }
    do {
      _ = try await run("demo.selectPage", ["page": "form", "window": "not-a-uuid"])
      XCTFail("expected an error")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_argument") }
    do {
      _ = try await run("demo.selectPage")
      XCTFail("expected an error")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_argument") }
  }

  func testOpenWindowOpensTheScenesWindow() async throws {
    XCTAssertNil(self.app.window(SharedStateWindow.id))
    _ = try await run("demo.openWindow", ["scene": .string(SharedStateWindow.id)])
    XCTAssertNotNil(self.app.window(SharedStateWindow.id))
    _ = try await run("demo.openWindow", ["scene": .string(Workspace.windowID)])
    XCTAssertNotNil(self.app.window(Workspace.windowID))
    let before = self.app.windows.count
    _ = try await run("demo.openWindow", ["scene": "main"])
    XCTAssertEqual(self.app.windows.count, before + 1, "File > New Window opens another Demos window")
    do {
      _ = try await run("demo.openWindow", ["scene": "nope"])
      XCTFail("expected an error")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "scene_not_found")
      XCTAssertEqual(error.details["scenes"].array?.count, AppScenes.all.count)
    }
  }

  func testSaveRestoreRoundTripKeepsThePage() async throws {
    _ = try await run("demo.selectPage", ["page": "glass"])
    let saved = try await run("state.save", ["directory": "/tmp"])
    XCTAssertEqual(saved["selectedPage"].string, "glass")
    // A JSON round trip, as the host writes and reads it.
    let data = try JSONEncoder().encode(saved)
    let decoded = try JSONDecoder().decode(AutomationValue.self, from: data)

    _ = try await run("demo.selectPage", ["page": "list"])
    let restored = try await run("state.restore", decoded)
    XCTAssertEqual(restored["selectedPage"].string, "glass")
    XCTAssertEqual(restored["windows"].array?.first?["selectedPage"].string, "glass")
  }
}
