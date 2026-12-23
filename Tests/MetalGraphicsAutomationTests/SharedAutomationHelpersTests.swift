import CoreGraphics
import Foundation
import ImageIO
import MetalGraphicsAutomation
import XCTest

/// The image comparison and the agent-tool publishing the MCP server shares through the
/// protocol target, and the launcher's argument checks, none needing a running app.
final class SharedAutomationHelpersTests: XCTestCase {
  // MARK: ImageComparison

  /// A grey canvas with a black square at (`x`, `y`) of `side` points.
  private func png(width: Int, height: Int, square x: Int, _ y: Int, side: Int) -> Data {
    var bytes = [UInt8](repeating: 200, count: width * height * 4)
    for row in y ..< min(height, y + side) {
      for column in x ..< min(width, x + side) {
        let i = (row * width + column) * 4
        bytes[i] = 0; bytes[i + 1] = 0; bytes[i + 2] = 0; bytes[i + 3] = 255
      }
    }
    for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
    let image = bytes.withUnsafeMutableBytes {
      CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }

  func testIdenticalImagesDifferByNothing() throws {
    let a = png(width: 100, height: 80, square: 20, 20, side: 30)
    for mode in [ImageComparison.Mode.exact, .content(sizeSlack: 0.25)] {
      let result = try ImageComparison.compare(actual: a, reference: a, options: .init(mode: mode, wantRegions: true, wantDiffImage: true))
      XCTAssertEqual(result.share, 0)
      XCTAssertEqual(result.differentPixels, 0)
      XCTAssertTrue(result.passed)
      XCTAssertTrue(result.regions.isEmpty)
      XCTAssertFalse(result.sizeDiffers)
    }
  }

  func testShiftedSquareDiffersWithARegion() throws {
    let a = png(width: 100, height: 80, square: 20, 20, side: 30)
    let b = png(width: 100, height: 80, square: 30, 20, side: 30)
    let result = try ImageComparison.compare(actual: a, reference: b, options: .init(tolerance: 32, mode: .exact, wantRegions: true, wantDiffImage: true))
    // Two 10x30 strips differ.
    XCTAssertEqual(result.differentPixels, 600)
    XCTAssertEqual(try XCTUnwrap(result.share), 600.0 / 8000 * 100, accuracy: 1e-9)
    XCTAssertEqual(result.maxChannelDifference, 200)
    XCTAssertFalse(result.passed)
    XCTAssertFalse(result.regions.isEmpty)
    let region = try XCTUnwrap(result.regions.first)
    XCTAssertTrue(region.x >= 20 && region.x + region.width <= 60 && region.y >= 20 && region.y + region.height <= 50, "\(region)")
    XCTAssertNotNil(result.diffPNG)
    XCTAssertNotNil(CGImageSourceCreateWithData(try XCTUnwrap(result.diffPNG) as CFData, nil))
    // A tolerance above the delta forgives it.
    let forgiving = try ImageComparison.compare(actual: a, reference: b, options: .init(tolerance: 200, mode: .exact))
    XCTAssertEqual(forgiving.differentPixels, 0)
  }

  func testDoubleSizeDiffers() throws {
    let a = png(width: 100, height: 80, square: 20, 20, side: 30)
    let b = png(width: 200, height: 160, square: 40, 40, side: 60)
    let exact = try ImageComparison.compare(actual: a, reference: b)
    XCTAssertTrue(exact.sizeDiffers)
    XCTAssertNil(exact.share)
    // Content boxes: 30x30 against 60x60, further apart than 25 %.
    let content = try ImageComparison.compare(actual: a, reference: b, options: .report)
    XCTAssertTrue(content.sizeDiffers)
    XCTAssertNil(content.share)
    XCTAssertEqual(content.note, "size differs (30x30 vs 60x60)")
  }

  func testNearbySizesAreScaledAndInvalidInputsThrow() throws {
    let a = png(width: 100, height: 80, square: 20, 20, side: 30)
    let b = png(width: 110, height: 88, square: 22, 22, side: 33)
    let result = try ImageComparison.compare(actual: a, reference: b, options: .report)
    XCTAssertFalse(result.sizeDiffers)
    XCTAssertEqual(try XCTUnwrap(result.share), 0, accuracy: 1)
    XCTAssertThrowsError(try ImageComparison.compare(actual: a, reference: a, options: .init(tolerance: 300)))
    XCTAssertThrowsError(try ImageComparison.compare(actual: Data([1, 2, 3]), reference: a))
  }

  // MARK: AgentToolPublishing

  private func tools(_ names: String...) -> AutomationValue {
    ["tools": .array(names.map { (name: String) -> AutomationValue in
      ["name": .string(name), "description": .string("Does \(name)"), "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]]], "effect": "read"]
    })]
  }

  func testToolsAreNamespacedByApp() throws {
    var publishing = AgentToolPublishing()
    XCTAssertTrue(publishing.register(session: "aaaaaaaa-1", app: "Renderer", reply: tools("scene_inspect", "scene_add")))
    let listing = publishing.listing()
    XCTAssertEqual(listing.map { $0["name"].string }, ["renderer_scene_inspect", "renderer_scene_add"])
    XCTAssertEqual(listing[0]["description"].string, "Does scene_inspect [effect: read]")
    XCTAssertNotEqual(listing[0]["inputSchema"]["properties"]["session"], .null)
    XCTAssertNotEqual(listing[0]["inputSchema"]["properties"]["id"], .null)
    // Registering the same reply again changes nothing.
    XCTAssertFalse(publishing.register(session: "aaaaaaaa-1", app: "Renderer", reply: tools("scene_inspect", "scene_add")))
  }

  func testAppWithoutAgentToolsPublishesNothing() {
    var publishing = AgentToolPublishing()
    let failure: AutomationValue = ["error": AutomationError("unknown_command", "No such command").value]
    XCTAssertFalse(publishing.register(session: "s1", app: "Demo", reply: failure))
    XCTAssertFalse(publishing.register(session: "s1", app: "Demo", reply: ["tools": []]))
    XCTAssertTrue(publishing.listing().isEmpty)
    XCTAssertNil(AgentToolPublishing.parseTools(reply: ["commands": []]))
  }

  func testRoutingAndSecondSession() throws {
    var publishing = AgentToolPublishing()
    publishing.register(session: "11111111-aaaa", app: "Storybook", reply: tools("story_select"))
    publishing.register(session: "22222222-bbbb", app: "Storybook", reply: tools("story_select"))
    XCTAssertEqual(publishing.listing().map { $0["name"].string }, ["storybook_story_select", "storybook_22222222_story_select"])
    let first = try XCTUnwrap(publishing.route(name: "storybook_story_select", arguments: ["id": "x"]))
    XCTAssertEqual(first, .init(session: "11111111-aaaa", tool: "story_select", arguments: ["id": "x"]))
    let second = try XCTUnwrap(publishing.route(name: "storybook_22222222_story_select", arguments: [:]))
    XCTAssertEqual(second.session, "22222222-bbbb")
    // `session` picks the session whatever the name, and is not passed on.
    let chosen = try XCTUnwrap(publishing.route(name: "storybook_story_select", arguments: ["session": "22222222-bbbb", "id": "y"]))
    XCTAssertEqual(chosen, .init(session: "22222222-bbbb", tool: "story_select", arguments: ["id": "y"]))
    XCTAssertNil(publishing.route(name: "storybook_story_select", arguments: ["session": "nope"]))
    XCTAssertNil(publishing.route(name: "storybook_missing", arguments: [:]))
    // Names of the server's own tools are never taken.
    XCTAssertNil(publishing.route(name: "storybook_story_select", arguments: [:], reserved: ["storybook_story_select"]))
    XCTAssertEqual(AgentToolPublishing.callRequest(first)["name"].string, "agent.call")
    XCTAssertEqual(AgentToolPublishing.callRequest(first)["arguments"]["tool"].string, "story_select")
  }

  func testClosingASessionRemovesItsToolsAndRenamesTheNext() {
    var publishing = AgentToolPublishing()
    publishing.register(session: "11111111", app: "Renderer", reply: tools("a"))
    publishing.register(session: "22222222", app: "Renderer", reply: tools("a"))
    XCTAssertTrue(publishing.remove(session: "11111111"))
    XCTAssertFalse(publishing.remove(session: "11111111"))
    XCTAssertEqual(publishing.listing().map { $0["name"].string }, ["renderer_a"])
    XCTAssertEqual(publishing.retain(sessions: []), ["22222222"])
    XCTAssertTrue(publishing.listing().isEmpty)
  }

  func testCallReplyBecomesAnMCPResult() {
    let ok = AgentToolPublishing.toolResult(reply: ["content": [["type": "text", "text": "{}"]], "isError": false, "touched": ["mg://node/1"]])
    XCTAssertEqual(ok["isError"].bool, false)
    XCTAssertEqual(ok["content"].array?.first?["text"].string, "{}")
    XCTAssertEqual(ok["structuredContent"]["touched"].array, ["mg://node/1"])
    let failed = AgentToolPublishing.toolResult(reply: ["content": [["type": "text", "text": "no"]], "isError": true])
    XCTAssertEqual(failed["isError"].bool, true)
    let broken = AgentToolPublishing.toolResult(reply: ["error": AutomationError("x", "Command failed").value])
    XCTAssertEqual(broken["isError"].bool, true)
    XCTAssertEqual(broken["content"].array?.first?["text"].string, "Command failed")
    XCTAssertEqual(AgentToolPublishing.listChangedNotification["method"].string, "notifications/tools/list_changed")
  }

  // MARK: AutomationLauncher

  /// `launch` with `hotReload` and `build` runs a script of this checkout: it must be there, and say
  /// what it is without a product.
  func testTheHotReloadBuildIsAScriptOfThisCheckout() throws {
    let command = AutomationLauncher.hotReloadBuild("App")
    XCTAssertEqual(command.last, "App")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = Array(command.dropLast())
    let pipe = Pipe()
    process.standardError = pipe
    try process.run()
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 1)
    XCTAssertTrue(text.contains("hot-reload-build.py <product>"), text)
  }

  func testLauncherRejectsBadArguments() {
    let launcher = AutomationLauncher()
    XCTAssertThrowsError(try launcher.launch(app: "relative/path")) { XCTAssertEqual(($0 as? AutomationError)?.code, "executable") }
    XCTAssertThrowsError(try launcher.launch(app: "/usr/bin/true", mode: "sideways")) { XCTAssertEqual(($0 as? AutomationError)?.code, "mode") }
    XCTAssertThrowsError(try launcher.launch(["executable": "/usr/bin/true", "state": "/nonexistent"])) { XCTAssertEqual(($0 as? AutomationError)?.code, "state") }
    XCTAssertThrowsError(try launcher.relaunch("none", app: [:], [:])) { XCTAssertEqual(($0 as? AutomationError)?.code, "ownership") }
  }
}
