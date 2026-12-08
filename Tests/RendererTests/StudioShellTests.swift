import Foundation
import Metal
import simd
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import Renderer
import XCTest

/// The studio's window: the title row, the default dock layout, the rail, Hide/Show Chat.
@MainActor final class StudioShellTests: XCTestCase {
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private let document = SceneDocument.shared

  override func setUpWithError() throws {
    let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(gpu.supportsFamily(.metal4) && gpu.supportsRaytracingFromRender, "Needs the Metal 4 scene renderer")
    document.replace(with: .starter)
    RendererTools.shared.setTool(.move)
    RendererDock.space.reset()
    app = HeadlessApp(scenes: [RendererApp.scene], screenSize: SIMD2(1600, 1000))
    app.launch()
    window = try XCTUnwrap(app.window(RendererApp.scene.id))
    XCTAssertNotNil(app.settle())
  }

  override func tearDown() {
    app?.close()
    RendererDock.space.reset()
    RendererTools.shared.setTool(.move)
  }

  private func panelID(of kind: String) -> String? {
    RendererDock.space.layout.panels.first { $0.value.kind == kind }?.key
  }

  private func group(holding panel: String) throws -> DockTabsView {
    try XCTUnwrap(window.all(DockTabsView.self).first { $0.panels.contains(panel) && $0.mounted })
  }

  private func railItem(_ panel: String) throws -> DockRailItem {
    try XCTUnwrap(window.all(DockRailItem.self).first { $0.panel == panel && $0.mounted })
  }

  private func clickViewport() throws {
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    window.click(at: view.hitPosition + view.getSize() * SIMD2(0.5, 0.5))
  }

  // MARK: Layout

  func testDefaultLayoutHasTheRailTheViewportAndChat() throws {
    let width = window.frame.size.x
    let objects = try XCTUnwrap(panelID(of: "objects"))
    let rail = try group(holding: objects)
    XCTAssertEqual(rail.panels.count, 5)
    XCTAssertEqual(rail.size.x, width * 0.235, accuracy: 6, "the rail group: 40 + the side panel")
    let chat = try group(holding: try XCTUnwrap(panelID(of: "agent")))
    XCTAssertEqual(chat.size.x, width * 0.28, accuracy: 6)
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    XCTAssertGreaterThan(view.getSize().x, width * 0.4)
    // The title row is 52 tall above the dock area.
    XCTAssertEqual(rail.rect.min.y, RendererTitleBar.height, accuracy: 1)
    XCTAssertTrue(window.shows("Untitled Scene"))
    for name in ["Select", "Move", "Rotate", "Scale", "Add"] { XCTAssertTrue(window.shows(name), name) }
    // The viewport's old bar is gone.
    XCTAssertFalse(window.shows("Frame Selection"))
    XCTAssertFalse(window.shows("Open Chat"))
  }

  func testClickingTheSelectedRailTileFoldsTheGroupAndAgainUnfoldsIt() throws {
    let objects = try XCTUnwrap(panelID(of: "objects"))
    let width = try group(holding: objects).size.x
    let tile = try railItem(objects)
    window.click(at: tile.position + tile.getSize() * 0.5)
    XCTAssertNotNil(app.settle())
    let groupID = try XCTUnwrap(RendererDock.space.group(containing: objects))
    XCTAssertTrue(RendererDock.space.isCollapsed(group: groupID))
    XCTAssertEqual(try group(holding: objects).size.x, 40, accuracy: 0.5)
    let again = try railItem(objects)
    window.click(at: again.position + again.getSize() * 0.5)
    XCTAssertNotNil(app.settle())
    XCTAssertFalse(RendererDock.space.isCollapsed(group: groupID))
    XCTAssertEqual(try group(holding: objects).size.x, width, accuracy: 1)
  }

  func testShowingAFoldedPanelUnfoldsItsGroup() throws {
    let objects = try XCTUnwrap(panelID(of: "objects"))
    let groupID = try XCTUnwrap(RendererDock.space.group(containing: objects))
    RendererDock.space.setCollapsed(true, group: groupID)
    RendererDock.show(kind: "lights", title: "Lights")
    XCTAssertFalse(RendererDock.space.isCollapsed(group: groupID))
    XCTAssertEqual(RendererDock.space.layout.tabs(holding: objects)?.selected, panelID(of: "lights"))
  }

  func testHideAndShowChat() throws {
    XCTAssertNotNil(window.first(ChatPanel.self))
    RendererDock.hideAgent()
    XCTAssertNotNil(app.settle())
    XCTAssertNil(window.first(ChatPanel.self))
    XCTAssertNil(panelID(of: "agent"))
    RendererDock.showAgent()
    XCTAssertNotNil(app.settle())
    XCTAssertNotNil(window.first(ChatPanel.self))
    let chat = try group(holding: try XCTUnwrap(panelID(of: "agent")))
    XCTAssertEqual(chat.size.x, window.frame.size.x * 0.28, accuracy: 8)
    XCTAssertEqual(chat.rect.max.x, window.frame.size.x, accuracy: 1, "docked at the right edge")
    // Toggling twice is the same.
    RendererDock.toggleAgent()
    XCTAssertFalse(RendererDock.isAgentShown)
    RendererDock.toggleAgent()
    XCTAssertTrue(RendererDock.isAgentShown)
  }

  // MARK: Title row

  func testTheEditedMarkFollowsTheDocument() throws {
    func shownEdited() -> Bool { window.all(Text.self).contains { $0.mounted && $0.text == "Edited" } }
    XCTAssertFalse(shownEdited())
    document.add(.cube)
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(shownEdited())
    document.replace(with: .starter)
    XCTAssertNotNil(app.settle())
    XCTAssertFalse(shownEdited())
  }

  func testTheSceneNameIsTheFileNameAndOpensTheFileMenu() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("Still Life.json")
    try document.save(to: url)
    document.replace(with: RenderScene.starter, url: url)
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.shows("Still Life"))
    try window.tap("Still Life")
    XCTAssertNotNil(app.settle())
    for item in ["Rename…", "Open…", "Open Recent", "Save", "Save As…", "Revert to Saved"] {
      XCTAssertTrue(window.shows(item), item)
    }
    let revert = try XCTUnwrap(window.all(MenuItem.self).first { $0.mounted && !$0.isEnabled })
    XCTAssertNotNil(revert, "Revert is disabled while the scene is unedited")
  }

  func testToolPickerAndKeysChangeTheTool() throws {
    try window.tap("Rotate")
    XCTAssertEqual(RendererTools.shared.tool, .rotate)
    try window.tap("Select")
    XCTAssertEqual(RendererTools.shared.tool, .select)
    try clickViewport()
    window.press("w")
    XCTAssertEqual(RendererTools.shared.tool, .move)
    window.press("e")
    XCTAssertEqual(RendererTools.shared.tool, .rotate)
    window.press("r")
    XCTAssertEqual(RendererTools.shared.tool, .scale)
    window.press("q")
    XCTAssertEqual(RendererTools.shared.tool, .select)
    // The picker follows a key.
    XCTAssertNotNil(app.settle())
    let picker = try XCTUnwrap(window.first(Picker.self))
    XCTAssertEqual(picker.selection, AnyHashable(EditorTool.select))
  }

  func testStudioKeysWorkWithTheFocusOutsideTheViewport() async throws {
    // A click on an Outliner row leaves the focus in the Outliner, not the viewport.
    try window.tap("Sphere")
    XCTAssertNotNil(app.settle())
    window.press("e")
    XCTAssertEqual(RendererTools.shared.tool, .rotate)
    window.press("4", modifiers: .option)
    var shading: String?
    for _ in 0..<50 where shading != "wireframe" {
      await Task.yield()
      XCTAssertNotNil(app.settle())
      shading = RendererCameras.shared.optionsSnapshot.object?.values.first?["shading"].string
    }
    XCTAssertEqual(shading, "wireframe")
    XCTAssertTrue(window.shows("Wireframe"))
    // A letter typed into a field is text, not a tool.
    let filter = try XCTUnwrap(window.find(TextField.self, where: { $0.prompt == "Filter" }).first { $0.isShown })
    try filter.tap()
    window.type("w")
    XCTAssertEqual((filter.element as? TextField)?.text, "w")
    XCTAssertEqual(RendererTools.shared.tool, .rotate)
  }

  func testTheToolsStayCentredWhenTheSceneIsEdited() throws {
    func toolsCentre() throws -> Float {
      let probe = try XCTUnwrap(window.all(TitleBarProbe.self).first { $0.mounted && $0.extent.x > 200 })
      return probe.origin.x + probe.extent.x / 2
    }
    let centre = try toolsCentre()
    XCTAssertEqual(centre, window.frame.size.x / 2, accuracy: 1)
    document.add(.cube)
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.shows("Edited"))
    XCTAssertEqual(try toolsCentre(), centre, accuracy: 0.5)
  }

  func testAddPointLightShowsTheLightsPanelWithTheLightSelected() throws {
    let lights = document.snapshot.scene.lights.count
    try window.tap("Add")
    XCTAssertNotNil(app.settle())
    try window.tap("Point Light")
    XCTAssertNotNil(app.settle())
    let state = document.snapshot
    XCTAssertEqual(state.scene.lights.count, lights + 1)
    let light = try XCTUnwrap(state.selectedLight)
    XCTAssertEqual(light.kind, .point)
    XCTAssertGreaterThan(light.position.y, 2, "above the camera's target")
    let lightsPanel = try XCTUnwrap(panelID(of: "lights"))
    XCTAssertEqual(RendererDock.space.layout.tabs(holding: lightsPanel)?.selected, lightsPanel)
  }

  func testAddPlaneLandsOnTheCameraTarget() throws {
    let objects = document.snapshot.scene.objects.count
    try window.tap("Add")
    XCTAssertNotNil(app.settle())
    try window.tap("Plane")
    let state = document.snapshot
    XCTAssertEqual(state.scene.objects.count, objects + 1)
    let cube = try XCTUnwrap(state.selectedObject)
    XCTAssertEqual(cube.shape, .plane)
    let target = try XCTUnwrap(RendererCameras.shared.activeCamera).target
    XCTAssertEqual(cube.transform.position.x, target.x, accuracy: 1e-4)
    XCTAssertEqual(cube.transform.position.z, target.z, accuracy: 1e-4)
  }

  func testRenamingTheSceneFileMovesItInItsFolder() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("Old.json")
    try document.save(to: url)
    let taken = folder.appendingPathComponent("Taken.json")
    try Data("{}".utf8).write(to: taken)
    document.replace(with: RenderScene.starter, url: url)
    XCTAssertThrowsError(try RendererFiles.renameFile(to: "Taken"), "a taken name")
    XCTAssertThrowsError(try RendererFiles.renameFile(to: "  "), "an empty name")
    XCTAssertEqual(document.url, url)
    let renamed = try RendererFiles.renameFile(to: "New")
    XCTAssertEqual(renamed.lastPathComponent, "New.json")
    XCTAssertEqual(document.url?.lastPathComponent, "New.json")
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("New.json").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.shows("New"))
    document.replace(with: .starter)
  }

  func testRecentScenesKeepTenAndDropMissingFiles() throws {
    let suite = UserDefaults(suiteName: "studio-recent-\(UUID().uuidString)")!
    let previous = RecentScenes.defaults
    RecentScenes.defaults = suite
    defer { RecentScenes.defaults = previous }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recent-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var urls: [URL] = []
    for index in 0..<12 {
      let url = folder.appendingPathComponent("s\(index).json")
      try Data("{}".utf8).write(to: url)
      RecentScenes.push(url)
      urls.append(url)
    }
    XCTAssertEqual(RecentScenes.urls().map(\.lastPathComponent), (2..<12).reversed().map { "s\($0).json" })
    try FileManager.default.removeItem(at: urls[11])
    XCTAssertEqual(RecentScenes.urls().first?.lastPathComponent, "s10.json")
    RecentScenes.push(urls[3])
    XCTAssertEqual(RecentScenes.urls().first?.lastPathComponent, "s3.json")
  }

  func testTitleRowKeepsClearOfTheTrafficLightsAndDragsFromItsEmptyParts() throws {
    window.setTitleBar(.standard)
    XCTAssertNotNil(app.settle())
    let name = try XCTUnwrap(window.find(text: "Untitled Scene").first?.frame)
    XCTAssertGreaterThanOrEqual(name.origin.x, TitleBarInsets.standard.leading - 1)
    XCTAssertTrue(window.isTitleBarDragRegion(SIMD2(window.frame.size.x - 6, 20)), "empty trailing part")
    let add = try XCTUnwrap(window.find(text: "Add").first?.frame)
    XCTAssertFalse(window.isTitleBarDragRegion(add.center), "a control is not a drag region")
  }

  func testTheWindowSettlesToIdle() throws {
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.isIdle)
    app.step(frames: 5)
    XCTAssertTrue(window.isIdle, "nothing redraws while nothing changes")
  }
}
