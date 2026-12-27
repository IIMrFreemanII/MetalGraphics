import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering
import XCTest

/// The commands of an app without windows, as `SessionServer` asks for them.
@MainActor final class AutomationHostTests: XCTestCase {
  private var count = 0.0, folder: URL!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    AutomationHost.commands = [
      "count.add": { [unowned self] words in
        guard let by = words["by"].number else { throw AutomationError("invalid_argument", "by must be a number.") }
        count += by
        return ["count": .number(count), "of": ["whole": true]]
      },
      "count.inspect": { [unowned self] _ in ["count": .number(count)] },
      "state.save": { [unowned self] _ in ["count": .number(count)] },
      "state.restore": { [unowned self] saved in count = saved["count"].number ?? -1; return [:] },
    ]
    AutomationHost.isIdle = { true }
    AutomationHost.capture = nil
  }
  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  func testCommandsAreListedRunAndRefused() async {
    let listed = await AutomationHost.respond(["op": "command"])
    XCTAssertEqual(listed["commands"], ["count.add", "count.inspect", "state.restore", "state.save"])
    let added = await AutomationHost.respond(["op": "command", "name": "count.add", "arguments": ["by": 2]])
    XCTAssertEqual(added["count"], 2)
    let wrong = await AutomationHost.respond(["op": "command", "name": "count.add"]), unknown = await AutomationHost.respond(["op": "command", "name": "count.take"])
    XCTAssertEqual(wrong["error"]["code"], "invalid_argument")
    XCTAssertEqual(unknown["error"]["code"], "unknown_command")
    let window = await AutomationHost.respond(["op": "inspect"]), picture = await AutomationHost.respond(["op": "capture"])
    XCTAssertEqual([window["error"]["code"], picture["error"]["code"]], ["unsupported", "unsupported"])
  }

  func testABatchStopsAtTheFirstThatFails() async {
    let add: AutomationValue = ["op": "command", "name": "count.add", "arguments": ["by": 1]]
    let all = await AutomationHost.respond(["op": "batch", "actions": [add, add]])
    XCTAssertEqual(all["completed"], true)
    let some = await AutomationHost.respond(["op": "batch", "actions": [add, ["op": "command", "name": "count.take"], add]])
    XCTAssertEqual([some["completed"], some["failedIndex"]], [false, 1])
    XCTAssertEqual(count, 3)
  }

  func testWaitingEndsWhenItHoldsAndSaysWhenItDoesNot() async {
    Task { try? await Task.sleep(nanoseconds: 30_000_000); count = 5 }
    let there = await AutomationHost.respond(["op": "wait", "command": "count.inspect", "expected": ["count": 5], "timeout": 20])
    XCTAssertEqual(there["satisfied"], true)
    let never = await AutomationHost.respond(["op": "wait", "command": "count.inspect", "expected": ["count": 6], "timeout": 0.02])
    XCTAssertEqual(never["error"]["code"], "wait_timeout")
    AutomationHost.isIdle = { [unowned self] in count > 5 }
    let busy = await AutomationHost.respond(["op": "wait", "idle": true, "timeout": 0.02])
    XCTAssertEqual(busy["error"]["code"], "wait_timeout")
  }

  func testAnotherProcessGoesOnFromTheState() async {
    count = 7
    let saved = await AutomationHost.respond(["op": "state", "action": "save", "path": .string(folder.path)])
    XCTAssertEqual(saved["app"], true)
    count = 0
    let restored = await AutomationHost.respond(["op": "state", "action": "restore", "path": .string(folder.path)])
    XCTAssertEqual(restored["restored"], ["preferences", "app"])
    XCTAssertEqual(count, 7)
    let wrong = await AutomationHost.respond(["op": "state", "action": "restore", "path": "/nowhere"])
    XCTAssertEqual(wrong["error"]["code"], "invalid_argument")
  }
}
