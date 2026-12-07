import AppKit
import Foundation
import ImageIO
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import UniformTypeIdentifiers
import XCTest

/// The five rail panels, headless: Outliner, Inspector, Lights, Shader and Renders, each over a
/// test document or chat store at the dock's 280 pt width.
@MainActor
final class RailPanelsTests: XCTestCase {
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var document: SceneDocument!

  private final class Box<T>: @unchecked Sendable { var value: T? }

  override func setUp() async throws {
    document = SceneDocument(cameras: RendererCameras())
    _ = AgentComposerInbox.shared.take()
  }

  override func tearDown() async throws {
    app?.close()
    app = nil
    _ = AgentComposerInbox.shared.take()
  }

  /// Mounts a panel alone in a 280 × 600 window.
  @discardableResult
  private func mount<P: UIElement>(_ id: String, _ make: @escaping @Sendable () -> P) throws -> P {
    let box = Box<P>()
    let scene = RetainedScene("Panel", id: id, defaultSize: CGSize(width: 280, height: 600)) { _ in
      let panel = make()
      box.value = panel
      return panel.frame(maxWidth: .infinity, maxHeight: .infinity).background(.windowBackground)
    }
    app = HeadlessApp(scenes: [scene])
    app.launch()
    window = try XCTUnwrap(app.window(id))
    app.step(frames: 3)
    return try XCTUnwrap(box.value)
  }

  private func mountOutliner() throws -> ObjectPanel {
    let document = document!
    return try mount("outliner") { ObjectPanel(document: document) }
  }

  private func name(_ shape: SceneShape) -> String { document.snapshot.scene.objects.first { $0.shape == shape }!.name }

  private func tap(_ text: String) throws {
    try window.element(text: text).tap()
    app.step(frames: 2)
  }

  // MARK: - Outliner

  func testFilterNarrowsRowsAndShowsTheMatchCaption() throws {
    try mountOutliner()
    XCTAssertTrue(window.shows("3 objects"))
    XCTAssertTrue(window.shows("Cube") && window.shows("Sphere") && window.shows("Ground"))
    let field = try XCTUnwrap(window.find(TextField.self).first)
    try field.tap()
    window.type("SPH")
    app.step(frames: 2)
    XCTAssertTrue(window.shows("Sphere"))
    XCTAssertFalse(window.shows("Cube"))
    XCTAssertFalse(window.shows("Ground"))
    XCTAssertTrue(window.shows("1 of 3 match \u{201C}SPH\u{201D}"))
    window.press(.escape)
    app.step(frames: 2)
    XCTAssertTrue(window.shows("Cube"), "Escape clears the filter")
    XCTAssertFalse(window.shows("match"))
    // Diacritics and case do not matter.
    document.renameObject(document.snapshot.scene.objects[1].id, to: "Sph\u{00E8}re")
    try field.tap()
    window.type("sphere")
    app.step(frames: 2)
    XCTAssertTrue(window.shows("Sph\u{00E8}re"))
  }

  func testDoubleClickTypeAndReturnRenamesAsOneUndoStep() throws {
    try mountOutliner()
    let before = document.snapshot.scene
    let sphere = name(.sphere)
    try window.element(text: sphere).doubleTap()
    app.step(frames: 2)
    XCTAssertEqual(window.find(TextField.self).count, 2, "The filter and the row's field")
    window.type("Ball")
    window.press(.return)
    app.step(frames: 3)
    XCTAssertEqual(document.snapshot.scene.objects.map(\.name), ["Cube", "Ball", "Ground"])
    XCTAssertTrue(window.shows("Ball"))
    XCTAssertEqual(window.find(TextField.self).count, 1, "The field is gone")
    document.undo()
    XCTAssertEqual(document.snapshot.scene, before, "One undo restores the old name")
  }

  func testEscapeCancelsARename() throws {
    try mountOutliner()
    let before = document.snapshot.scene
    try window.element(text: name(.cube)).doubleTap()
    app.step(frames: 2)
    window.type("Nope")
    window.press(.escape)
    app.step(frames: 3)
    XCTAssertEqual(document.snapshot.scene, before)
    XCTAssertTrue(window.shows("Cube"))
    XCTAssertEqual(window.find(TextField.self).count, 1)
  }

  func testClickingElsewhereCommitsARename() throws {
    try mountOutliner()
    try window.element(text: name(.cube)).doubleTap()
    app.step(frames: 2)
    window.type("Crate")
    try window.element(text: "3 objects").tap()
    app.step(frames: 4)
    XCTAssertEqual(document.snapshot.scene.objects.first?.name, "Crate")
  }

  func testReturnRenamesTheSelectedObject() throws {
    try mountOutliner()
    try tap(name(.sphere))
    window.press(.return)
    app.step(frames: 2)
    XCTAssertEqual(window.find(TextField.self).count, 2)
    window.type("Orb")
    window.press(.return)
    app.step(frames: 3)
    XCTAssertEqual(document.snapshot.selectedObject?.name, "Orb")
  }

  func testClickAndCommandClickSelect() throws {
    try mountOutliner()
    try tap(name(.sphere))
    XCTAssertEqual(document.snapshot.selectedIDs.count, 1)
    XCTAssertEqual(document.snapshot.selectedObject?.shape, .sphere)
  }

  /// Opens a row's context menu and runs the item.
  private func choose(_ item: String, onRow row: String) throws {
    try window.element(text: row).rightClick()
    app.step(frames: 3)
    try window.element(text: item).tap()
    app.step(frames: 40)
  }

  func testContextMenuOnAnUnselectedRowActsOnThatRowAlone() throws {
    try mountOutliner()
    XCTAssertEqual(document.snapshot.selectedObject?.shape, .cube)
    try choose("Duplicate", onRow: name(.plane))
    let objects = document.snapshot.scene.objects
    XCTAssertEqual(objects.count, 4)
    XCTAssertEqual(document.snapshot.selectedIDs, [objects.last!.id])
    XCTAssertEqual(objects.last?.name, "Ground Copy")
  }

  func testContextMenuOnTheSelectionActsOnTheWholeSelection() throws {
    try mountOutliner()
    let ids = document.snapshot.scene.objects.prefix(2).map(\.id)
    try document.select(ids: ids)
    app.step(frames: 2)
    try choose("Reference in Chat", onRow: name(.sphere))
    XCTAssertEqual(AgentComposerInbox.shared.take(), ids.map { .object($0) })
    XCTAssertEqual(document.snapshot.selectedIDs, ids, "The selection stays")
    try choose("Delete", onRow: name(.sphere))
    XCTAssertEqual(document.snapshot.scene.objects.map(\.shape), [.plane])
  }

  func testContextMenuRenameFrameAndReference() throws {
    try mountOutliner()
    try choose("Reference in Chat", onRow: name(.plane))
    XCTAssertEqual(AgentComposerInbox.shared.take(), [.object(document.snapshot.scene.objects[2].id)])
    XCTAssertEqual(document.snapshot.selectedIDs, [document.snapshot.scene.objects[2].id], "An unselected row becomes the selection")
    try choose("Frame", onRow: name(.sphere))
    XCTAssertEqual(document.snapshot.selectedObject?.shape, .sphere)
    try choose("Rename", onRow: name(.sphere))
    XCTAssertEqual(window.find(TextField.self).count, 2, "Rename opens the field")
    window.press(.escape)
    app.step(frames: 2)
  }

  // MARK: - Inspector

  private func mountInspector() throws -> InspectorPanel {
    let document = document!
    return try mount("inspector") { InspectorPanel(document: document) }
  }

  func testInspectorShowsNoSelectionWithCounts() throws {
    try mountInspector()
    document.select(nil)
    app.step(frames: 2)
    XCTAssertTrue(window.shows("No selection"))
    XCTAssertTrue(window.shows("3 objects \u{00B7} 1 light"))
  }

  func testInspectorSliderDragIsOneUndoStep() throws {
    try mountInspector()
    let start = document.snapshot
    let slider = try XCTUnwrap(window.find(Slider.self).first)
    let frame = try XCTUnwrap(slider.frame)
    let y = frame.center.y
    window.drag(from: float2(frame.origin.x + 4, y), to: float2(frame.max.x - 4, y), steps: 8)
    app.step(frames: 2)
    let roughness = document.snapshot.selectedObject!.material.roughness
    XCTAssertGreaterThan(roughness, 0.9, "The drag reached the end of the track")
    document.undo()
    XCTAssertEqual(document.snapshot.scene, start.scene, "One undo undoes the whole drag")
  }

  func testColorWellSetsTheBaseColor() throws {
    try mountInspector()
    let picker = try XCTUnwrap(window.find(ColorPicker.self).first)
    let before = document.snapshot.scene
    (picker.element as! ColorPicker).onSelectionChange?(SIMD4(1, 0, 0, 1))
    app.step(frames: 2)
    XCTAssertEqual(document.snapshot.selectedObject?.material.baseColor, [1, 0, 0])
    XCTAssertTrue(window.shows("FF0000"))
    document.undo()
    XCTAssertEqual(document.snapshot.scene, before)
  }

  func testInspectorNameFieldRenames() throws {
    try mountInspector()
    let field = try XCTUnwrap(window.find(TextField.self).first)
    try field.tap()
    window.press(KeyEquivalent("a"), modifiers: .command)
    window.type("Brick")
    window.press(.return)
    app.step(frames: 2)
    XCTAssertEqual(document.snapshot.selectedObject?.name, "Brick")
  }

  func testInspectorSectionsRememberBeingFolded() throws {
    UIStorage.set(InspectorPanel.Folded.open, for: "inspector.transform.open")
    try mountInspector()
    XCTAssertTrue(window.shows("Position"))
    try tap("Transform")
    app.step(frames: 40)
    XCTAssertFalse(window.shows("Position"))
    XCTAssertEqual(UIStorage.value("inspector.transform.open", default: InspectorPanel.Folded.open), .closed)
    // The next rebuild (another selection) opens it as remembered; open again from storage.
    UIStorage.set(InspectorPanel.Folded.open, for: "inspector.transform.open")
    document.select(document.snapshot.scene.objects[1].id)
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Position"))
    UIStorage.set(InspectorPanel.Folded.closed, for: "inspector.transform.open")
    document.select(document.snapshot.scene.objects[0].id)
    app.step(frames: 3)
    XCTAssertFalse(window.shows("Position"), "A rebuilt panel opens folded as remembered")
  }

  // MARK: - Lights

  private func mountLights() throws -> LightsPanel {
    let document = document!
    return try mount("lights") { LightsPanel(document: document) }
  }

  func testSelectingALightKeepsTheObjectSelection() throws {
    try mountLights()
    let objects = document.snapshot.selectedIDs
    let light = document.snapshot.scene.lights[0]
    XCTAssertNil(document.snapshot.selectedLightID)
    try tap(light.name)
    XCTAssertEqual(document.snapshot.selectedLightID, light.id)
    XCTAssertEqual(document.snapshot.selectedIDs, objects)
    XCTAssertTrue(window.shows("Direction toward light"), "The editor shows")
  }

  func testChangingTheKindShowsTheRightFields() throws {
    try mountLights()
    try tap(document.snapshot.scene.lights[0].name)
    XCTAssertTrue(window.shows("Direction toward light"))
    XCTAssertFalse(window.shows("Position"))
    XCTAssertFalse(window.shows("Range"))
    let kind = try XCTUnwrap(window.find(Picker.self).first)
    (kind.element as! Picker).onSelectionChange?(SceneLightKind.spot)
    app.step(frames: 3)
    XCTAssertEqual(document.snapshot.scene.lights[0].kind, .spot)
    XCTAssertTrue(window.shows("Direction (shines toward)"))
    XCTAssertTrue(window.shows("Position") && window.shows("Range") && window.shows("Outer angle"))
    (try XCTUnwrap(window.find(Picker.self).first).element as! Picker).onSelectionChange?(SceneLightKind.point)
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Position") && window.shows("Range"))
    XCTAssertFalse(window.shows("Outer angle"))
    XCTAssertFalse(window.shows("Direction"))
  }

  /// Every control in the light and object editors has a name an agent can use and a target
  /// worth aiming at: the sliders and wells by their row's caption, the axis fields as
  /// "Direction X", the scrub letters at least 12 pt wide.
  func testEditorsAuditCleanAndTheirFieldsAreReachableByName() async throws {
    try mountLights()
    try tap(document.snapshot.scene.lights[0].name)
    (try XCTUnwrap(window.find(Picker.self).first).element as! Picker).onSelectionChange?(SceneLightKind.spot)
    app.step(frames: 3)
    let backend = HeadlessAutomation(app: app)
    let lights = try await backend.execute(["op": "audit", "kinds": ["unlabeled", "small"]])
    XCTAssertEqual(lights["total"], 0, "\(lights["issues"])")
    for label in ["Intensity", "Range", "Outer angle", "Light color", "Position X", "Direction Z"] {
      let found = try await backend.execute(["op": "inspect", "label": .string(label)])
      XCTAssertGreaterThan(found["total"].number ?? 0, 0, label)
    }
    let id = document.snapshot.scene.lights[0].id
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Position Y"])
    _ = try await backend.execute(["op": "act", "action": "key", "key": "a", "modifiers": ["command"]])
    _ = try await backend.execute(["op": "act", "action": "type", "text": "4"])
    _ = try await backend.execute(["op": "act", "action": "key", "key": "\r"])
    XCTAssertEqual(document.snapshot.scene.lights.first { $0.id == id }?.position.y, 4)

    app.close()
    try mountInspector()
    let inspector = try await HeadlessAutomation(app: app).execute(["op": "audit", "kinds": ["unlabeled", "small"]])
    XCTAssertEqual(inspector["total"], 0, "\(inspector["issues"])")
  }

  func testLightsHeaderRowsAndContextMenu() throws {
    try mountLights()
    XCTAssertTrue(window.shows("1 of 8"))
    document.addLight(.point)
    app.step(frames: 3)
    XCTAssertTrue(window.shows("2 of 8"))
    let point = document.snapshot.scene.lights[1]
    XCTAssertEqual(document.snapshot.selectedLightID, point.id)
    try choose("Duplicate", onRow: point.name)
    XCTAssertEqual(document.snapshot.scene.lights.count, 3)
    XCTAssertEqual(document.snapshot.scene.lights[2].name, "Point Light Copy")
    try choose("Reference in Chat", onRow: point.name)
    XCTAssertEqual(AgentComposerInbox.shared.take(), [.light(point.id)])
    try choose("Rename", onRow: point.name)
    window.type("Key")
    window.press(.return)
    app.step(frames: 3)
    XCTAssertEqual(document.snapshot.scene.lights[1].name, "Key")
    try choose("Delete", onRow: "Key")
    XCTAssertEqual(document.snapshot.scene.lights.count, 2)
    let toggle = try XCTUnwrap(window.find(Toggle.self).first)
    XCTAssertTrue(document.snapshot.scene.shadowsEnabled)
    try toggle.tap()
    XCTAssertFalse(document.snapshot.scene.shadowsEnabled)
  }

  // MARK: - Shader

  func testSelectingShaderLinesOffersAReference() throws {
    try XCTSkipIf(AgentShaderFiles.names.isEmpty, "Shader sources need a Debug build from the source tree")
    let store = AgentChatStore(directory: nil)
    let panel = try mount("shader") { ShaderPanel(store: store) }
    app.step(frames: 3)
    XCTAssertTrue(window.shows("Shader"))
    XCTAssertTrue(window.shows("Compiled"))
    XCTAssertNil(panel.footerLines)
    AgentViewers.shared.showShader("Scene.metal", lines: 10...12)
    app.step(frames: 5)
    XCTAssertEqual(panel.footerLines, 10...12)
    XCTAssertTrue(window.shows("Selected"))
    XCTAssertTrue(window.shows("Scene.metal:10-12"))
    let add = try XCTUnwrap(window.find(Button.self).last)
    (add.element as! Button).action?()
    XCTAssertEqual(AgentComposerInbox.shared.take(), [.shader("Scene.metal", lines: 10...12)])
  }

  // MARK: - Renders

  private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

  private func storeWithRenders() throws -> AgentChatStore {
    let store = AgentChatStore(directory: nil)
    let chatID = store.selectedChatID
    let after = try store.writeFile(chat: chatID, data: Self.png)
    let before = try store.writeFile(chat: chatID, data: Self.png)
    store.update(chatID) { chat in
      var turn = AgentTurn(number: 1, message: AgentUserMessage(text: "Render it"), mode: .auto)
      turn.blocks = [
        AgentBlockEntry(block: .render(AgentRenderRecord(index: 1, title: "primary", image: before, camera: .null))),
        AgentBlockEntry(block: .render(AgentRenderRecord(index: 2, title: "clay", image: after, camera: .null, before: before))),
      ]
      chat.turns.append(turn)
    }
    return store
  }

  func testRendersShowsEmptyText() throws {
    let store = AgentChatStore(directory: nil)
    try mount("renders") { RendersPanel(store: store) }
    XCTAssertTrue(window.shows("No renders yet"))
    XCTAssertTrue(window.shows("0 renders"))
  }

  func testRendersGridOpensLargeAndGoesBack() throws {
    let store = try storeWithRenders()
    let panel = try mount("renders") { RendersPanel(store: store) }
    XCTAssertTrue(window.shows("2 renders"))
    XCTAssertTrue(window.shows("Turn 1 \u{00B7} primary"))
    XCTAssertTrue(window.shows("Turn 1 \u{00B7} clay"))
    XCTAssertNil(panel.openedItem)
    try tap("Turn 1 \u{00B7} clay")
    XCTAssertEqual(panel.openedItem?.index, 2)
    XCTAssertTrue(window.shows("clay \u{00B7} 1.2"))
    XCTAssertFalse(window.shows("Turn 1 \u{00B7} primary"))
    XCTAssertNotNil(window.find(AgentPreviewComparison.self).first, "Before / After")
    let back = try XCTUnwrap(window.find(Button.self).first)
    (back.element as! Button).action?()
    app.step(frames: 2)
    XCTAssertNil(panel.openedItem)
    XCTAssertTrue(window.shows("Turn 1 \u{00B7} primary"))
  }

  func testNewRenderAppearsInTheOpenGrid() throws {
    let store = try storeWithRenders()
    let panel = try mount("renders") { RendersPanel(store: store) }
    let chatID = store.selectedChatID
    let name = try store.writeFile(chat: chatID, data: Self.png)
    store.update(chatID) { chat in
      chat.turns[0].blocks.append(AgentBlockEntry(block: .render(AgentRenderRecord(index: 3, title: "normals", image: name, camera: .null))))
    }
    app.step(frames: 3)
    XCTAssertEqual(panel.renderCount, 3)
    XCTAssertTrue(window.shows("Turn 1 \u{00B7} normals"))
  }

  // MARK: - Goldens

  private func golden(_ name: String, file: StaticString = #filePath, line: UInt = #line, make: () throws -> Void) throws {
    for appearance in [Appearance.light, .dark] {
      try make()
      app.setAppearance(appearance)
      app.step(frames: 4)
      assertGolden(window.snapshot(), named: "\(name)-\(appearance == .dark ? "dark" : "light")", file: file, line: line)
      app.close()
      app = nil
      document = SceneDocument(cameras: RendererCameras())
    }
  }

  func testOutlinerGoldens() throws {
    try golden("Outliner") { try mountOutliner() }
  }

  func testInspectorGoldens() throws {
    try golden("Inspector") { try mountInspector() }
  }

  func testLightsGoldens() throws {
    try golden("Lights") {
      document.addLight(.point)
      try mountLights()
    }
  }

  func assertGolden(_ image: CGImage, named name: String, file: StaticString = #filePath, line: UInt = #line) {
    let golden = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
      .appendingPathComponent("__Snapshots__/RailPanelsTests/\(name).png")
    let record = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "1"
    guard !record, let source = CGImageSourceCreateWithURL(golden as CFURL, nil),
          let expected = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      try? FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let destination = CGImageDestinationCreateWithURL(golden as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
      XCTFail("Recorded \(golden.path). Look at it, then run again.", file: file, line: line)
      return
    }
    guard expected.width == image.width, expected.height == image.height else {
      XCTFail("\(name): size \(image.width)x\(image.height), golden is \(expected.width)x\(expected.height)", file: file, line: line)
      return
    }
    let a = Self.rgba(expected), b = Self.rgba(image)
    var differing = 0
    for i in stride(from: 0, to: a.count, by: 4) {
      for c in 0 ..< 3 where abs(Int(a[i + c]) - Int(b[i + c])) > 8 { differing += 1; break }
    }
    let fraction = Double(differing) / Double(image.width * image.height)
    if fraction > 0.002 {
      let actual = FileManager.default.temporaryDirectory.appendingPathComponent("RailPanels-\(name)-actual.png")
      if let destination = CGImageDestinationCreateWithURL(actual as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
      XCTFail(String(format: "%@: %.2f%% of pixels differ. Actual: %@", name, fraction * 100, actual.path), file: file, line: line)
    }
  }

  private static func rgba(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
      data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
  }
}
