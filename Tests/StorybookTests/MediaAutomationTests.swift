import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest

/// The `image.*`, `mask.*` and `media.*` commands over the Storybook's Media stories: each goes
/// through the element's own paths, so its change reaches the story's bindings and actions.
final class MediaAutomationTests: StorybookTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookAutomation.commands[name], name)
    let result = try await command(arguments)
    XCTAssertNotNil(self.app.settle())
    return result
  }

  private func expect(_ code: String, _ name: String, _ arguments: AutomationValue) async {
    do {
      _ = try await run(name, arguments)
      XCTFail("expected \(code) from \(name)")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, code, name)
    } catch {
      XCTFail("\(error)")
    }
  }

  func testImageCommandsZoomPanAndMoveTheDivider() async throws {
    _ = try await run("storybook.select", ["story": "ImageViewer/Split"])
    let list = try await run("image.list")
    XCTAssertTrue((list["viewers"].array ?? []).contains("Photo"))
    var r = try await run("image.inspect", ["viewer": "Photo"])
    XCTAssertEqual(r["mode"], "split")
    XCTAssertEqual(r["fitted"], true)
    XCTAssertNotEqual(r["compare"], .null)

    r = try await run("image.zoom", ["to": 2])
    XCTAssertEqual(r["zoom"], 2)
    XCTAssertEqual(self.model.args["zoom"], .number(2), "written back through the binding")
    r = try await run("image.pan", ["by": [30, 10]])
    XCTAssertEqual(r["offset"], [30, 10])
    r = try await run("image.zoom", ["to": "actual"])
    XCTAssertEqual(r["percent"], 100)
    r = try await run("image.zoom", ["to": "fit"])
    XCTAssertEqual(r["fitted"], true)

    r = try await run("image.split", ["to": 0.3])
    XCTAssertEqual(r["split"].number ?? 0, 0.3, accuracy: 0.001)
    XCTAssertEqual(self.model.args["split"], .number(0.3))

    _ = try await run("storybook.select", ["story": "ImageViewer/Image"])
    await expect("invalid_argument", "image.split", ["to": 0.5])
    await expect("invalid_argument", "image.zoom", .null)
    await expect("viewer_not_found", "image.inspect", ["viewer": "Nope"])
  }

  func testMaskCommandsPaintAndTheStorysButtonsUndoAndClear() async throws {
    _ = try await run("storybook.select", ["story": "MaskPainter/Painted"])
    var r = try await run("mask.inspect", ["mask": "Mask"])
    XCTAssertEqual(r["strokes"], 2)
    let painted = r["coverage"].number ?? 0
    XCTAssertGreaterThan(painted, 0)

    r = try await run("mask.stroke", ["points": [[0.1, 0.1], [0.3, 0.2]], "width": 0.1])
    XCTAssertEqual(r["strokes"], 3, "the story added it to its strokes")
    XCTAssertGreaterThan(r["coverage"].number ?? 0, painted)
    XCTAssertTrue(self.model.actions.contains { $0.name == "stroke" })

    let undo = try XCTUnwrap(self.window.all(Button.self).first { $0.mounted && $0.title?.text == "Undo Stroke" })
    undo.action?()
    r = try await run("mask.inspect")
    XCTAssertEqual(r["strokes"], 2)
    let clear = try XCTUnwrap(self.window.all(Button.self).first { $0.mounted && $0.title?.text == "Clear" })
    clear.action?()
    r = try await run("mask.inspect")
    XCTAssertEqual(r["strokes"], 0)
    XCTAssertEqual(r["coverage"], 0)

    await expect("invalid_argument", "mask.stroke", .null)
    await expect("mask_not_found", "mask.inspect", ["mask": "Nope"])
  }

  func testMediaCommandsPlayPauseAndSeek() async throws {
    _ = try await run("storybook.select", ["story": "MediaPlayer/Audio"])
    _ = try await run("storybook.setArg", ["name": "muted", "value": true])
    var r = try await run("media.inspect", ["player": "Tone"])
    XCTAssertEqual(r["kind"], "audio")
    XCTAssertEqual(r["muted"], true)
    XCTAssertEqual(r["duration"].number ?? 0, 3, accuracy: 0.05)
    XCTAssertEqual(r["peaks"], 240)

    r = try await run("media.seek", ["fraction": 0.5])
    XCTAssertEqual(r["position"].number ?? 0, 1.5, accuracy: 0.05)
    r = try await run("media.play")
    XCTAssertEqual(r["playing"], true)
    r = try await run("media.pause")
    XCTAssertEqual(r["playing"], false)
    XCTAssertTrue(self.model.actions.contains { $0.name == "state" && $0.value == "playing" })
    r = try await run("media.seek", ["to": 0.25])
    XCTAssertEqual(r["position"].number ?? 0, 0.25, accuracy: 0.05)

    await expect("invalid_argument", "media.seek", .null)
    await expect("player_not_found", "media.play", ["player": "Nope"])
  }
}
