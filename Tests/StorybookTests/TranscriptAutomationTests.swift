import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest

/// The `transcript.*` commands over the Storybook's ChatTranscript stories: found by label, they
/// scroll through the paths the wheel and Jump to latest take, and answer `transcript.inspect`.
final class TranscriptAutomationTests: StorybookTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookAutomation.commands[name], name)
    let result = try await command(arguments)
    XCTAssertNotNil(self.app.settle())
    return result
  }

  func testInspectScrollAndJumpBack() async throws {
    _ = try await run("storybook.select", ["story": "ChatTranscript/Scrolled up"])
    let list = try await run("transcript.list")
    XCTAssertTrue((list["transcripts"].array ?? []).contains("Story transcript"))
    var r = try await run("transcript.inspect", ["transcript": "Story transcript"])
    XCTAssertEqual(r["rows"], 40)
    XCTAssertEqual(r["pinned"], false)
    XCTAssertEqual(r["firstVisible"], "0")
    XCTAssertEqual(r["jumpShown"], true)
    XCTAssertTrue(self.window.shows("Jump to latest"), "shown from the start")
    r = try await run("transcript.scroll", ["to": "bottom"])
    XCTAssertEqual(r["pinned"], true)
    XCTAssertEqual(r["atBottom"], true)
    XCTAssertEqual(r["jumpShown"], false)

    r = try await run("transcript.scroll", ["by": -300])
    XCTAssertEqual(r["pinned"], false)
    XCTAssertEqual(r["jumpShown"], true)
    XCTAssertTrue(self.window.shows("Jump to latest"))

    r = try await run("transcript.scroll", ["id": "3"])
    XCTAssertEqual(r["firstVisible"], "3")
    r = try await run("transcript.scroll", ["index": 0])
    XCTAssertEqual(r["firstVisible"], "0")

    try self.window.tap("Jump to latest")
    r = try await run("transcript.inspect")
    XCTAssertEqual(r["pinned"], true)
    XCTAssertEqual(r["atBottom"], true)
    XCTAssertFalse(self.model.actions.isEmpty)

    do {
      _ = try await run("transcript.scroll", ["id": "nope"])
      XCTFail("expected invalid_argument")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_argument")
    }
    do {
      _ = try await run("transcript.inspect", ["transcript": "Missing"])
      XCTFail("expected transcript_not_found")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "transcript_not_found")
    }
  }
}
