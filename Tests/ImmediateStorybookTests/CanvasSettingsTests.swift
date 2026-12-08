@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest

/// The canvas settings: goldens of the canvas in each appearance, background, width and zoom, and
/// how Both, zoom and the outline behave. Set through the same state the toolbar and commands set.
final class CanvasSettingsTests: StorybookTestCase {
  /// The canvas, without the sidebar, the bar and the panel.
  private func canvasImage() -> CGImage {
    let size = self.window.size
    return self.window.snapshot(of: HeadlessRect(origin: float2(241, 40), size: float2(size.x - 241, size.y - 240 - 41)))
  }

  private func show(_ story: String, _ edit: (inout StorybookState) -> Void = { _ in }) throws {
    try StorybookAutomation.select(story)
    Store.edit { edit(&$0) }
    self.settle()
  }

  private func pixels(_ image: CGImage) -> Data {
    (image.dataProvider?.data as Data?) ?? Data()
  }

  // MARK: Goldens

  func testButtonBorderedInBoth() throws {
    try self.show("Button/Bordered") { $0.setAppearance(3) }
    assertSnapshot(self.canvasImage(), named: "ButtonBorderedBoth", testCase: self)
  }

  func testToggleOnZoomedTwice() throws {
    try self.show("Toggle/On") { $0.setZoom(2) }
    assertSnapshot(self.canvasImage(), named: "ToggleOnZoom2", testCase: self)
  }

  func testButtonBorderedOutlined() throws {
    try self.show("Button/Bordered") { $0.setOutline(true) }
    assertSnapshot(self.canvasImage(), named: "ButtonBorderedOutline", testCase: self)
  }

  func testTextFieldSearchOnWallpaper() throws {
    try self.show("TextField/Search") { $0.setBackground(4) }
    assertSnapshot(self.canvasImage(), named: "TextFieldSearchWallpaper", testCase: self)
  }

  func testTextFieldSearchOnWallpaperInBoth() throws {
    try self.show("TextField/Search") {
      $0.setBackground(4)
      $0.setAppearance(3)
    }
    assertSnapshot(self.canvasImage(), named: "TextFieldSearchWallpaperBoth", testCase: self)
  }

  func testToggleOnAtWidth320InDark() throws {
    try self.show("Toggle/On") {
      $0.setWidth(1)
      $0.setAppearance(2)
    }
    assertSnapshot(self.canvasImage(), named: "ToggleOnWidth320Dark", testCase: self)
  }

  // MARK: Behaviour

  private func toggles() async -> [AutomationValue] {
    await self.items("Show line numbers").filter { $0["type"].string == "Toggle" }
  }

  private func center(_ item: AutomationValue) throws -> float2 {
    let b = item["bounds"]
    return float2(Float(try XCTUnwrap(b["x"].number) + XCTUnwrap(b["width"].number) / 2),
                  Float(try XCTUnwrap(b["y"].number) + XCTUnwrap(b["height"].number) / 2))
  }

  func testBothDrawsTwoCopiesOverOneArgs() async throws {
    try self.show("Toggle/Off") { $0.setAppearance(3) }
    var found = await self.toggles()
    XCTAssertEqual(found.count, 2, "one toggle per half")
    XCTAssertEqual(found.map { $0["value"] }, [false, false])
    let left = try self.center(found.min { ($0["bounds"]["x"].number ?? 0) < ($1["bounds"]["x"].number ?? 0) }!)
    self.window.click(at: left)
    self.settle()
    self.settle()
    found = await self.toggles()
    XCTAssertEqual(found.map { $0["value"] }, [true, true], "the dark half shows what the light half wrote")
    let inspected = try await self.call("storybook.inspect")
    XCTAssertEqual(inspected["args"]["isOn"], true)
    XCTAssertEqual(Store.read { $0.actions.count }, 1, "one write, one log line")
  }

  func testZoomedStoryTakesNoInput() async throws {
    try self.show("Toggle/Off")
    let first = await self.toggles().first
    let at = try self.center(XCTUnwrap(first))
    Store.edit { $0.setZoom(0.5) }
    self.settle()
    let zoomed = await self.toggles().first
    let zoomedAt = try self.center(XCTUnwrap(zoomed))
    self.window.click(at: zoomedAt)
    self.settle()
    XCTAssertEqual(Store.read { $0.actions.count }, 0, "a click on the zoomed story logs nothing")
    Store.edit { $0.setZoom(1) }
    self.settle()
    self.window.click(at: at)
    self.settle()
    XCTAssertEqual(Store.read { $0.actions.count }, 1, "at 100% the story takes the click")
  }

  func testOutlineOffLeavesTheFrameAlone() throws {
    try self.show("Button/Bordered")
    let plain = self.pixels(self.canvasImage())
    Store.edit { $0.setOutline(true) }
    self.settle()
    XCTAssertNotEqual(self.pixels(self.canvasImage()), plain, "the outline draws")
    Store.edit { $0.setOutline(false) }
    self.settle()
    XCTAssertEqual(self.pixels(self.canvasImage()), plain, "and off, the frame is as it was")
    XCTAssertNotNil(self.app.settle(), "the window is idle")
  }

  // MARK: Toolbar and commands

  func testCommandsSetAppearanceBackgroundWidth() async throws {
    var r = try await self.call("storybook.setAppearance", ["appearance": "both"])
    XCTAssertEqual(r["appearance"], "both")
    r = try await self.call("storybook.setBackground", ["background": "wallpaper"])
    XCTAssertEqual(r["background"], "wallpaper")
    r = try await self.call("storybook.setWidth", ["width": "600"])
    XCTAssertEqual(r["width"], "600")
    r = try await self.call("storybook.setWidth", ["width": 320])
    XCTAssertEqual(r["width"], "320")
    r = try await self.call("storybook.zoom", ["to": "in"])
    XCTAssertEqual(r["zoom"], 1.25)
    r = try await self.call("storybook.zoom", ["to": "out"])
    r = try await self.call("storybook.zoom", ["to": "out"])
    XCTAssertEqual(r["zoom"], 0.75)
    r = try await self.call("storybook.zoom", ["to": "actual"])
    XCTAssertEqual(r["zoom"], 1)
    r = try await self.call("storybook.toggleOutline")
    XCTAssertEqual(r["outline"], true)
    let bad = StorybookAutomation.commands["storybook.setBackground"]
    do {
      _ = try await bad?(["background": "nope"])
      XCTFail("an unknown background is refused")
    } catch {}
  }

  func testToolbarControlsByLabel() async throws {
    try await self.tap("Appearance")
    try await self.tap("Both")
    XCTAssertEqual(Store.read { $0.appearance }, 3)
    try await self.tap("Background")
    try await self.tap("Wallpaper")
    XCTAssertEqual(Store.read { $0.background }, 4)
    try await self.tap("Width")
    try await self.tap("480")
    XCTAssertEqual(Store.read { $0.width }, 2)
    try await self.tap("Zoom In")
    XCTAssertEqual(Store.read { $0.zoom }, 1.25)
    await self.expectShows("125%")
    try await self.tap("Zoom Out")
    try await self.tap("Zoom Out")
    XCTAssertEqual(Store.read { $0.zoom }, 0.75)
    try await self.tap("Outline")
    XCTAssertTrue(Store.read { $0.outline })
    try await self.tap("Reset")  // Reset is for the args; the canvas settings stay.
    XCTAssertEqual(Store.read { $0.appearance }, 3)
  }

  func testCanvasSettingsSurviveARelaunch() async throws {
    try await self.tap("Background")
    try await self.tap("Card")
    try await self.tap("Width")
    try await self.tap("800")
    try await self.tap("Appearance")
    try await self.tap("Dark")
    self.relaunch()
    XCTAssertEqual(Store.read { $0.background }, 3)
    XCTAssertEqual(Store.read { $0.width }, 4)
    XCTAssertEqual(Store.read { $0.appearance }, 2)
    let r = try await self.call("storybook.inspect")
    XCTAssertEqual(r["background"], "card")
    XCTAssertEqual(r["width"], "800")
  }

  func testTheBarFitsAt1280() async throws {
    let width = Double(self.window.size.x)
    for label in ["Mode", "Appearance", "Background", "Width", "Zoom Out", "Zoom In", "Outline", "Reset"] {
      let found = await self.items(label).first
      let b = try XCTUnwrap(found, label)["bounds"]
      XCTAssertLessThanOrEqual((b["x"].number ?? 0) + (b["width"].number ?? 0), width, "\(label) is inside the window")
    }
  }
}
