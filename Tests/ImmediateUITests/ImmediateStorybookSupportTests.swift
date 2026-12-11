import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// What the immediate Storybook needs of the library: a theme scope, captured subtrees (a scoped
/// outline, a node snapshot, a node's centre by label), hit testing turned off, and a read-only
/// editor.
@MainActor
final class ImmediateStorybookSupportTests: XCTestCase {
  /// A frame closure's way to hand something back (frames are `@Sendable`; tests are one thread).
  final class Box: @unchecked Sendable {
    var count = 0
    var other = 0
    var dark = false
    var snapshot = NodeSnapshot()
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  // MARK: Theme scope

  /// A swatch in the label role, a text, an icon and a glass box: what shows a scope's theme.
  private nonisolated static func specimen(_ ui: ImmediateContext) {
    ui.vstack(.padding(12).spacing(8).alignment(.leading)) {
      ui.rect(.label, .frame(width: 40, height: 16).cornerRadius(4))
      ui.text("Scoped")
      ui.icon(.folder, size: 20)
      ui.box(.glass(.popover).cornerRadius(8).padding(8)) { ui.text("Glass", role: .footnote) }
    }
  }

  private static let schemes: @Sendable (ImmediateContext) -> Void = { ui in
    ui.zstack(.fill().background(.windowBackground)) {
      ui.hstack(.fill().spacing(0)) {
        ui.colorScheme(.light, .fill().background(.windowBackground)) { specimen(ui) }
        ui.colorScheme(.dark, .fill().background(.windowBackground)) { specimen(ui) }
      }
    }
  }

  private func luminance(_ p: SIMD4<UInt8>) -> Int { Int(p.x) + Int(p.y) + Int(p.z) }

  func testACapturedRectIsItsContentNotTheStretchedGroup() {
    final class Rects: @unchecked Sendable { var rect: float4?; var missing: float4? = float4(1, 1, 1, 1) }
    let rects = Rects()
    let h = ImmediateHarness(size: float2(300, 120), theme: .light) { [rects] ui in
      ui.vstack(.fill().alignment(.center)) {
        // The group fills the width it is offered; its content is 60 x 20.
        ui.capture("Specimen", .frame(maxWidth: .infinity)) {
          ui.rect(.label, .frame(width: 60, height: 20))
        }
      }
      rects.rect = ui.capturedRect("Specimen")
      rects.missing = ui.capturedRect("Nothing")
    }
    h.step(frames: 2)
    let r = try! XCTUnwrap(rects.rect)
    XCTAssertEqual(r.z, 60, accuracy: 0.5)
    XCTAssertEqual(r.w, 20, accuracy: 0.5)
    XCTAssertEqual(r.x, 120, accuracy: 0.5, "centred in the 300-wide window")
    XCTAssertNil(rects.missing)
  }

  func testLightAndDarkSideBySideInALightWindow() {
    let h = ImmediateHarness(size: float2(300, 190), theme: .light, Self.schemes)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "schemes-side-by-side", testCase: self)
    // The swatch is the label role: dark in the light scope, light in the dark one, and the
    // scopes' backgrounds follow.
    let light = h.pixel(at: float2(72, 54))
    let dark = h.pixel(at: float2(222, 54))
    XCTAssertLessThan(luminance(light), 300, "the light scope's label is dark")
    XCTAssertGreaterThan(luminance(dark), 450, "the dark scope's label is light")
    XCTAssertGreaterThan(luminance(h.pixel(at: float2(140, 180))), 600, "the light scope's background is light")
    XCTAssertLessThan(luminance(h.pixel(at: float2(160, 180))), 200, "the dark scope's background is dark")
  }

  func testAScopeInAScope() {
    let h = ImmediateHarness(size: float2(260, 120), theme: .light) { ui in
      ui.colorScheme(.dark, .fill().background(.windowBackground).padding(10)) {
        ui.rect(.label, .frame(width: 30, height: 12))
        ui.colorScheme(.light, .background(.windowBackground).padding(10)) {
          ui.rect(.label, .frame(width: 30, height: 12))
        }
        ui.rect(.label, .frame(width: 30, height: 12))
      }
    }
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "scheme-nested", testCase: self)
    // The scope restored after the inner one: the last swatch is the dark scope's again.
    XCTAssertGreaterThan(luminance(h.pixel(at: float2(130, 38))), 450, "the dark scope's label is light")
    XCTAssertLessThan(luminance(h.pixel(at: float2(130, 58))), 300, "the inner light scope's label is dark")
    XCTAssertGreaterThan(luminance(h.pixel(at: float2(130, 82))), 450, "back in the dark scope after the inner one")
    let nodes = h.context.nodes
    var slots = Set<Int8>()
    for i in 0..<nodes.count { slots.insert(nodes.themeIndex[i]) }
    // The inner light scope is the window's own theme (same object): it shares slot 0.
    XCTAssertEqual(slots, [0, 1], "the window's theme and the dark scope's")
  }

  func testSwitchingAScopeRedraws() {
    let box = Box()
    let h = ImmediateHarness(size: float2(120, 80), theme: .light) { [box] ui in
      ui.colorScheme(box.dark ? .dark : .light, .fill().background(.windowBackground)) { ui.text("Hi") }
    }
    h.step(frames: 2)
    let renders = h.renders
    h.step(frames: 2)
    XCTAssertEqual(h.renders, renders, "a settled frame draws nothing")
    box.dark = true
    h.step()
    XCTAssertEqual(h.renders, renders + 1, "the scope's theme is part of the frame's hash")
    XCTAssertLessThan(luminance(h.pixel(at: float2(100, 70))), 200)
  }

  /// A theme made in the frame often lands at the address of the last frame's, freed as the
  /// frame began. The frame's hash keys a scope's theme by its serial, not its address, so a
  /// theme that looks different always redraws.
  func testANewThemeWhereAFreedOneWasRedraws() {
    final class Shade: @unchecked Sendable {
      var dark = false
      var addresses: [ObjectIdentifier] = []
    }
    let shade = Shade()
    let h = ImmediateHarness(size: float2(120, 80), theme: .light) { [shade] ui in
      let look = shade.dark ? Theme.dark : Theme.light
      let theme = Theme.light.with { $0.colors[.windowBackground] = look.colors[.windowBackground] }
      shade.addresses.append(ObjectIdentifier(theme))
      ui.theme(theme, .fill().background(.windowBackground)) { ui.text("Hi") }
    }
    for _ in 0 ..< 12 {
      shade.dark.toggle()
      h.step()
      let shown = luminance(h.pixel(at: float2(100, 70)))
      if shade.dark {
        XCTAssertLessThan(shown, 100, "the dark background is drawn")
      } else {
        XCTAssertGreaterThan(shown, 200, "the light background is drawn")
      }
    }
    print("testANewThemeWhereAFreedOneWasRedraws: \(Set(shade.addresses).count) addresses for \(shade.addresses.count) themes")
  }

  func testAScopeFollowsTheStoresThemes() {
    let box = Box()
    let h = ImmediateHarness(size: float2(120, 80), theme: .light) { ui in
      ui.colorScheme(.dark, .fill().background(.windowBackground)) { ui.text("Hi") }
      _ = box
    }
    h.step(frames: 2)
    let renders = h.renders
    let original = ThemeStore.shared.theme(for: .dark)
    defer { ThemeStore.shared.setThemes(light: ThemeStore.shared.theme(for: .light), dark: original) }
    // The same look in a new object: what `setThemes` hands out.
    ThemeStore.shared.setThemes(light: ThemeStore.shared.theme(for: .light), dark: original.with { _ in })
    h.step()
    XCTAssertGreaterThan(h.renders, renders, "a scope looks its theme up again each frame")
  }

  // MARK: Captured subtrees

  private nonisolated static func captures(_ ui: ImmediateContext, _ box: Box? = nil) {
    ui.vstack(.padding(8).spacing(8).alignment(.leading)) {
      ui.capture("A", .padding(4).background(.controlBackground)) {
        ui.text("Alpha \(7)")
        ui.hstack {
          _ = ui.button("Go")
          ui.text("tail")
        }
      }
      ui.capture("B", .padding(4)) {
        ui.text("Beta")
      }
      if let box { ui.snapshot(captured: "A", into: &box.snapshot) }
    }
  }

  func testSnapshotOfACaptureHoldsOnlyItsNodes() {
    let h = ImmediateHarness(size: float2(240, 160)) { ui in Self.captures(ui) }
    h.step(frames: 2)
    var snapshot = NodeSnapshot()
    h.context.snapshot(captured: "A", into: &snapshot)
    // Alpha, the hstack, the button, its text, "tail".
    XCTAssertEqual(snapshot.count, 5)
    XCTAssertEqual(snapshot.kind, [.text, .hstack, .hstack, .text, .text])
    XCTAssertEqual(snapshot.depth, [0, 0, 1, 2, 1])
    XCTAssertEqual((0..<snapshot.count).map(snapshot.label), ["Alpha 7", "", "Go", "Go", "tail"])
    XCTAssertEqual(snapshot.role[2], .button)
    XCTAssertEqual(snapshot.role[0], .text)
    XCTAssertEqual(snapshot.role[1], .group)
    let go = h.context.node(labelled: "Go")!
    XCTAssertEqual(snapshot.rect[2], go.rect)
    h.context.snapshot(captured: "B", into: &snapshot)
    XCTAssertEqual(snapshot.count, 1, "the snapshot is cleared first")
    XCTAssertEqual(snapshot.label(0), "Beta")
    h.context.snapshot(captured: "nope", into: &snapshot)
    XCTAssertEqual(snapshot.count, 0)
  }

  func testSnapshotWhileRecordingReadsLastFramesLabels() {
    let box = Box()
    let h = ImmediateHarness(size: float2(240, 160)) { [box] ui in Self.captures(ui, box) }
    XCTAssertEqual(box.snapshot.count, 0, "nothing was recorded before the first frame")
    h.step(frames: 2)
    // The interpolated text's bytes were in last frame's arena: still readable.
    XCTAssertEqual(box.snapshot.count, 5)
    XCTAssertEqual(box.snapshot.label(0), "Alpha 7")
    XCTAssertEqual(box.snapshot.label(2), "Go")
  }

  func testNodeCenterFindsAButtonInsideAndNotOneOutside() {
    let h = ImmediateHarness(size: float2(240, 160)) { ui in Self.captures(ui) }
    h.step(frames: 2)
    let go = h.context.node(labelled: "Go")!
    let center = h.context.nodeCenter(captured: "A", label: "Go")
    XCTAssertEqual(center, go.center)
    XCTAssertNil(h.context.nodeCenter(captured: "A", label: "Beta"), "Beta is in the other capture")
    XCTAssertNotNil(h.context.nodeCenter(captured: "B", label: "Beta"))
    XCTAssertNil(h.context.nodeCenter(captured: "A", label: "Nothing"))
    XCTAssertNil(h.context.nodeCenter(captured: "missing", label: "Go"))
    h.click(at: center!)
  }

  func testOutlineOfACaptureStrokesOnlyThatCapture() {
    let h = ImmediateHarness(size: float2(200, 130)) { ui in
      ui.zstack(.fill().background(.windowBackground)) {
        Self.captures(ui)
        ui.outline(captured: "A")
      }
    }
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "outline-of-capture", testCase: self)
  }

  func testAskingForAnOutlineRedraws() {
    let box = Box()
    let h = ImmediateHarness(size: float2(200, 130)) { [box] ui in
      Self.captures(ui)
      if box.dark { ui.outline(captured: "A") }
    }
    h.step(frames: 2)
    let renders = h.renders
    box.dark = true
    h.step()
    XCTAssertEqual(h.renders, renders + 1)
  }

  // MARK: Hit testing

  func testNothingIsHitInsideHitTestingOff() {
    let box = Box()
    let h = ImmediateHarness(size: float2(240, 160)) { [box] ui in
      ui.vstack(.padding(8).spacing(8)) {
        ui.vstack(.hitTesting(false)) {
          if ui.button("Off") { box.count += 1 }
        }
        if ui.button("On") { box.other += 1 }
      }
    }
    h.step(frames: 2)
    h.tap("Off")
    XCTAssertEqual(box.count, 0, "a button in a no-hit subtree takes no click")
    XCTAssertEqual(h.context.hoverID, 0, "nor is it hovered")
    h.tap("On")
    XCTAssertEqual(box.other, 1, "the same button outside takes it")
    XCTAssertNotNil(h.context.node(labelled: "Off"), "it is still there, and drawn")
  }

  func testAFocusableInsideNoHitIsNeverFocused() {
    final class Cell: @unchecked Sendable { var focused = false }
    let cell = Cell()
    let h = ImmediateHarness(size: float2(200, 100)) { [cell] ui in
      ui.vstack(.hitTesting(false)) {
        cell.focused = ui.focusable(ui.id("x" as ImText), take: true)
      }
    }
    h.step(frames: 3)
    XCTAssertFalse(cell.focused)
  }

  // MARK: Read-only editor

  private func editorHarness(_ editor: ImmediateTextEditor) -> ImmediateHarness {
    ImmediateHarness(size: float2(400, 200)) { ui in ui.textEditor("Source", editor: editor, .fill()) }
  }

  private func type(_ h: ImmediateHarness, _ text: String) {
    for character in text { h.press(KeyEquivalent(character), characters: String(character)) }
  }

  func testAReadOnlyEditorKeepsItsText() {
    let editor = ImmediateTextEditor(text: "let a = 1\nlet b = 2")
    editor.isEditable = false
    let h = editorHarness(editor)
    h.tap("Source")
    type(h, "xyz")
    h.press(.return, characters: "\r")
    h.press(.tab, characters: "\t")
    h.press(.delete, characters: "\u{7F}")
    h.press(.deleteForward, characters: "")
    h.press(KeyEquivalent("a"), characters: "a", modifiers: .command)
    type(h, "q")
    h.press(KeyEquivalent("x"), characters: "x", modifiers: .command)
    h.press(KeyEquivalent("z"), characters: "z", modifiers: .command)
    h.press(KeyEquivalent("]"), characters: "]", modifiers: .command)
    h.press(KeyEquivalent("/"), characters: "/", modifiers: .command)
    h.input.keyPresses = [KeyPress(key: KeyEquivalent("v"), characters: "v", modifiers: .command, phase: .down, keyCode: nil, pasteboard: "pasted")]
    h.step()
    h.input.keyPresses = []
    h.input.textInputs = [.insert("input", replacement: nil), .setMarked("m", selected: NSRange(location: 0, length: 1), replacement: nil), .command("deleteBackward:")]
    h.step()
    XCTAssertEqual(editor.document.string, "let a = 1\nlet b = 2")
    XCTAssertEqual(editor.revision, 0, "no edit reached the document")
    // Typing works in an editable one (the test would pass for a dead editor otherwise).
    editor.isEditable = true
    type(h, "!")
    XCTAssertTrue(editor.document.string.contains("!"))
  }

  func testAReadOnlyEditorSelectsCopiesAndMoves() {
    let editor = ImmediateTextEditor(text: "alpha\nbeta")
    editor.isEditable = false
    let copied = Mutex()
    let saved = Pasteboard.write
    Pasteboard.write = { text in copied.set(text) }
    defer { Pasteboard.write = saved }
    let h = editorHarness(editor)
    h.tap("Source")
    h.press(KeyEquivalent("a"), characters: "a", modifiers: .command)
    h.press(KeyEquivalent("c"), characters: "c", modifiers: .command)
    XCTAssertEqual(copied.value, "alpha\nbeta")
    XCTAssertEqual(editor.state.selection.primary.lowerBound, 0)
    XCTAssertEqual(editor.state.selection.primary.upperBound, 10)
    // Arrows move the caret.
    h.press(.leftArrow)
    XCTAssertEqual(editor.state.selection.primary.head, 0)
    h.press(.rightArrow)
    h.press(.rightArrow)
    XCTAssertEqual(editor.state.selection.primary.head, 2)
    h.press(.downArrow)
    XCTAssertEqual(editor.document.line(containing: editor.state.selection.primary.head), 1)
    h.press(.end)
    XCTAssertEqual(editor.state.selection.primary.head, 10)
    XCTAssertEqual(editor.document.string, "alpha\nbeta")
  }

  func testAReadOnlyEditorDoesNotBlinkACaret() {
    let editor = ImmediateTextEditor(text: "alpha")
    let h = editorHarness(editor)
    h.tap("Source")
    h.step()
    XCTAssertNotNil(h.context.nextWake, "an editable editor wakes for its caret")
    editor.isEditable = false
    h.step()
    XCTAssertNil(h.context.nextWake, "a read-only one does not")
  }

  final class Mutex: @unchecked Sendable {
    var value: String?
    func set(_ v: String) { self.value = v }
  }
}
