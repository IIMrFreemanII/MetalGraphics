import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The form controls: what a click, a drag and the keys do to the value they are bound to, what
/// automation sees of them, and that a disabled one ignores input.
@MainActor
final class ImmediateControlsTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var on = false
    var chip = false
    var volume: Float = 0.5
    var count = 3
    var mode = 0
    var open = false
    var changes = 0
    var contentRecorded = 0
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  private func column(_ body: @escaping @Sendable (ImmediateContext) -> Void) -> ImmediateHarness {
    ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.padding(16).spacing(8).frame(width: 320, alignment: .topLeading)) { body(ui) }
    }
  }

  private func press(_ h: ImmediateHarness, _ key: KeyEquivalent) {
    h.input.keyPresses = [KeyPress(key: key, characters: key == .space ? " " : "", modifiers: [], phase: .down)]
    h.step()
    h.input.keyPresses = []
    h.step()
  }

  private func focus(_ h: ImmediateHarness, _ label: String) {
    h.context.focus(h.context.automationNodes().first { $0.label == label }!.id)
    h.step()
  }

  private func node(_ h: ImmediateHarness, _ label: String) -> ImmediateNode? {
    h.context.automationNodes().last { $0.label == label }
  }

  /// A press at `from`, the pointer moved to `to` with the button held, then released.
  private func drag(_ h: ImmediateHarness, from: float2, to: float2) {
    h.input.mousePosition = from
    h.input.prevMousePosition = from
    h.input.isPointerInView = true
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.step()
    h.input.leftMouseDown = false
    h.input.mouseDelta = to - from
    h.input.mousePosition = to
    h.input.drag = true
    h.step()
    h.input.leftMousePressed = false
    h.input.drag = false
    h.input.leftMouseUp = true
    h.step()
  }

  // MARK: Toggle

  func testToggleClickFlipsOnceAndAutomationSeesIt() {
    let m = Model()
    let h = column { ui in
      if ui.toggle("Wi-Fi", isOn: &m.on) { m.changes += 1 }
    }
    let n = node(h, "Wi-Fi")
    XCTAssertEqual(n?.role, .toggle)
    XCTAssertEqual(n?.value, 0)
    h.tap("Wi-Fi")
    XCTAssertTrue(m.on)
    XCTAssertEqual(m.changes, 1)
    h.step(frames: 3)
    XCTAssertEqual(node(h, "Wi-Fi")?.value, 1)
    XCTAssertEqual(m.changes, 1)
    h.tap("Wi-Fi")
    XCTAssertFalse(m.on)
    XCTAssertEqual(m.changes, 2)
  }

  func testToggleSpaceFlipsWhenFocused() {
    let m = Model()
    let h = column { ui in
      if ui.toggle("Wi-Fi", isOn: &m.on) { m.changes += 1 }
      ui.toggle("Box", isOn: &m.chip, style: .checkbox)
    }
    press(h, .space)
    XCTAssertFalse(m.on, "nothing is focused yet")
    focus(h, "Wi-Fi")
    press(h, .space)
    XCTAssertTrue(m.on)
    XCTAssertEqual(m.changes, 1)
    focus(h, "Box")
    press(h, .space)
    XCTAssertTrue(m.chip)
    XCTAssertEqual(node(h, "Box")?.role, .toggle)
    XCTAssertEqual(node(h, "Box")?.value, 1)
  }

  func testDisabledToggleIgnoresInput() {
    let m = Model()
    let h = column { ui in
      if ui.toggle("Wi-Fi", isOn: &m.on, .disabled()) { m.changes += 1 }
    }
    XCTAssertEqual(node(h, "Wi-Fi")?.enabled, false)
    h.tap("Wi-Fi")
    focus(h, "Wi-Fi")
    press(h, .space)
    XCTAssertFalse(m.on)
    XCTAssertEqual(m.changes, 0)
  }

  // MARK: Toggle chip

  func testToggleChipClickAndKey() {
    let m = Model()
    let h = column { ui in
      if ui.toggleChip("Aa", isOn: &m.chip) { m.changes += 1 }
    }
    XCTAssertEqual(node(h, "Aa")?.role, .toggle)
    XCTAssertEqual(node(h, "Aa")?.value, 0)
    h.tap("Aa")
    XCTAssertTrue(m.chip)
    XCTAssertEqual(m.changes, 1)
    h.step()
    XCTAssertEqual(node(h, "Aa")?.value, 1)
    focus(h, "Aa")
    press(h, .space)
    XCTAssertFalse(m.chip)
    XCTAssertEqual(m.changes, 2)
  }

  func testDisabledToggleChipIgnoresInput() {
    let m = Model()
    let h = column { ui in
      if ui.toggleChip("Aa", isOn: &m.chip, .disabled()) { m.changes += 1 }
    }
    h.tap("Aa")
    XCTAssertFalse(m.chip)
    XCTAssertEqual(m.changes, 0)
  }

  // MARK: Slider

  private func sliderHarness(_ m: Model, step: Float? = nil, _ style: Style = .none) -> ImmediateHarness {
    column { ui in
      if ui.slider("", value: &m.volume, in: 0...1, step: step, style.help("Volume").frame(width: 200)) { m.changes += 1 }
    }
  }

  func testSliderPressJumpsAndDragFollows() {
    let m = Model()
    let h = sliderHarness(m)
    let n = node(h, "Volume")!
    XCTAssertEqual(n.role, .slider)
    XCTAssertEqual(n.value, 0.5)
    let r = n.rect
    // The knob's centre travels from knob/2 to width - knob/2.
    h.click(at: float2(r.x + r.z - 9, r.y + r.w * 0.5))
    XCTAssertEqual(m.volume, 1, accuracy: 0.001)
    XCTAssertEqual(m.changes, 1)
    h.click(at: float2(r.x + 9, r.y + r.w * 0.5))
    XCTAssertEqual(m.volume, 0, accuracy: 0.001)
    XCTAssertEqual(m.changes, 2)
    m.changes = 0
    drag(h, from: float2(r.x + 9, r.y + 10), to: float2(r.x + r.z * 0.5, r.y + 10))
    XCTAssertEqual(m.volume, 0.5, accuracy: 0.02)
    XCTAssertGreaterThanOrEqual(m.changes, 1)
    // Past the end, with the pointer outside the track, it holds at the end.
    drag(h, from: float2(r.x + 40, r.y + 10), to: float2(r.x + r.z + 300, r.y + 200))
    XCTAssertEqual(m.volume, 1, accuracy: 0.001)
    XCTAssertEqual(node(h, "Volume")?.value ?? 0, 1, accuracy: 0.001)
  }

  func testSliderArrowsStepAndSnap() {
    let m = Model()
    let h = sliderHarness(m)
    focus(h, "Volume")
    press(h, .rightArrow)
    XCTAssertEqual(m.volume, 0.51, accuracy: 0.0001)
    press(h, .leftArrow)
    press(h, .leftArrow)
    XCTAssertEqual(m.volume, 0.49, accuracy: 0.0001)
    XCTAssertEqual(m.changes, 3)

    let s = Model()
    let hs = sliderHarness(s, step: 0.25)
    let r = node(hs, "Volume")!.rect
    hs.click(at: float2(r.x + 9 + (r.z - 18) * 0.6, r.y + 10))
    XCTAssertEqual(s.volume, 0.5, accuracy: 0.0001, "0.6 snaps to the nearest quarter")
    focus(hs, "Volume")
    press(hs, .rightArrow)
    XCTAssertEqual(s.volume, 0.75, accuracy: 0.0001)
  }

  func testDisabledSliderIgnoresInput() {
    let m = Model()
    let h = sliderHarness(m, .disabled())
    let r = node(h, "Volume")!.rect
    h.click(at: float2(r.x + r.z - 9, r.y + 10))
    focus(h, "Volume")
    press(h, .rightArrow)
    XCTAssertEqual(m.volume, 0.5)
    XCTAssertEqual(m.changes, 0)
  }

  func testSliderFillsWidthOffered() {
    let m = Model()
    let h = column { ui in ui.slider("Volume", value: &m.volume, in: 0...1) }
    let row = node(h, "Volume")!.rect
    XCTAssertEqual(row.z, 320 - 32, accuracy: 0.5)
  }

  // MARK: Stepper

  func testStepperButtonsClampAndReportOnce() {
    let m = Model()
    let h = column { ui in
      if ui.stepper("Lives", value: &m.count, in: 1...4) { m.changes += 1 }
    }
    XCTAssertEqual(node(h, "Lives")?.value, 3)
    XCTAssertEqual(node(h, "Increment")?.role, .button)
    XCTAssertEqual(node(h, "Decrement")?.role, .button)
    h.tap("Increment")
    XCTAssertEqual(m.count, 4)
    XCTAssertEqual(m.changes, 1)
    h.tap("Increment")
    XCTAssertEqual(m.count, 4)
    XCTAssertEqual(m.changes, 1, "at the end of the range nothing changes")
    h.tap("Decrement")
    h.tap("Decrement")
    h.tap("Decrement")
    h.tap("Decrement")
    XCTAssertEqual(m.count, 1)
    XCTAssertEqual(m.changes, 4)
    h.step()
    XCTAssertEqual(node(h, "Lives")?.value, 1)
  }

  func testStepperWithoutItsValueDrawsNoValueText() {
    let m = Model()
    let h = column { ui in
      ui.stepper("Lives", value: &m.count, in: 1...4)
      ui.stepper("Lives: \(m.count)", value: &m.count, in: 1...4, showsValue: false)
    }
    let ctx = h.context
    var values = 0
    for i in 0..<ctx.nodes.count where ctx.nodes.kind[i] == .text {
      if ctx.string(ctx.nodes.texts[Int(ctx.nodes.payload[i])].text) == "\(m.count)" { values += 1 }
    }
    XCTAssertEqual(values, 1, "only the first shows its value")
    XCTAssertNotNil(node(h, "Lives: \(m.count)"), "the label carries it")
  }

  func testStepperArrowsWhenFocusedAndStep() {
    let m = Model()
    let h = column { ui in
      if ui.stepper("Lives", value: &m.count, in: 0...10, step: 2) { m.changes += 1 }
    }
    press(h, .upArrow)
    XCTAssertEqual(m.count, 3, "not focused: the key goes nowhere")
    focus(h, "Lives")
    press(h, .upArrow)
    XCTAssertEqual(m.count, 5)
    press(h, .downArrow)
    press(h, .downArrow)
    XCTAssertEqual(m.count, 1)
    XCTAssertEqual(m.changes, 3)
  }

  func testDisabledStepperIgnoresInput() {
    let m = Model()
    let h = column { ui in
      if ui.stepper("Lives", value: &m.count, in: 1...4, .disabled()) { m.changes += 1 }
    }
    h.tap("Increment")
    h.tap("Decrement")
    focus(h, "Lives")
    press(h, .upArrow)
    XCTAssertEqual(m.count, 3)
    XCTAssertEqual(m.changes, 0)
  }

  // MARK: Segmented

  private func segmentedHarness(_ m: Model, _ style: Style = .none) -> ImmediateHarness {
    column { ui in
      if ui.segmented("Range", selection: &m.mode, count: 3, style, title: { i in i == 0 ? "Day" : i == 1 ? "Week" : "Month" }) {
        m.changes += 1
      }
    }
  }

  func testSegmentedClickSelectsAndAutomationSeesTabs() {
    let m = Model()
    let h = segmentedHarness(m)
    XCTAssertEqual(node(h, "Day")?.role, .tab)
    XCTAssertEqual(node(h, "Day")?.selected, true)
    XCTAssertEqual(node(h, "Week")?.selected, false)
    h.tap("Month")
    XCTAssertEqual(m.mode, 2)
    XCTAssertEqual(m.changes, 1)
    h.step()
    XCTAssertEqual(node(h, "Month")?.selected, true)
    XCTAssertEqual(node(h, "Day")?.selected, false)
    XCTAssertEqual(node(h, "Range")?.value, 2)
    h.tap("Month")
    XCTAssertEqual(m.changes, 1, "choosing the chosen segment is no change")
  }

  func testSegmentedArrowsWhenFocused() {
    let m = Model()
    let h = segmentedHarness(m)
    press(h, .rightArrow)
    XCTAssertEqual(m.mode, 0)
    focus(h, "Range")
    press(h, .rightArrow)
    XCTAssertEqual(m.mode, 1)
    press(h, .rightArrow)
    press(h, .rightArrow)
    XCTAssertEqual(m.mode, 2, "stops at the last segment")
    press(h, .leftArrow)
    XCTAssertEqual(m.mode, 1)
    XCTAssertEqual(m.changes, 3)
  }

  func testDisabledSegmentedIgnoresInput() {
    let m = Model()
    let h = segmentedHarness(m, .disabled())
    h.tap("Week")
    focus(h, "Range")
    press(h, .rightArrow)
    XCTAssertEqual(m.mode, 0)
    XCTAssertEqual(m.changes, 0)
  }

  // MARK: Progress

  func testProgressDeterminateAndIndeterminate() {
    let h = column { ui in
      ui.progress(0.25, .help("Download"))
      ui.progress(nil, .help("Working"))
    }
    h.step(frames: 2)
    let download = node(h, "Download")!
    XCTAssertEqual(download.role, .other)
    XCTAssertEqual(download.value, 0.25)
    XCTAssertEqual(download.rect.w, 6, accuracy: 0.01)
    XCTAssertNil(node(h, "Working")?.value)
    XCTAssertFalse(h.isIdle, "an indeterminate bar keeps the window drawing")
    let before = h.context.frameHash
    h.step(frames: 10)
    XCTAssertNotEqual(h.context.frameHash, before)
  }

  func testDeterminateProgressIsIdle() {
    let h = column { ui in ui.progress(0.5) }
    h.step(frames: 3)
    XCTAssertTrue(h.isIdle)
    XCTAssertEqual(node(h, "Progress")?.value, 0.5)
  }

  // MARK: Disclosure

  func testDisclosureTogglesAndRecordsContentOnlyWhenExpanded() {
    let m = Model()
    let h = column { ui in
      m.open = ui.disclosure("Advanced") {
        m.contentRecorded += 1
        ui.text("Hidden detail")
      }
    }
    XCTAssertEqual(node(h, "Advanced")?.role, .button)
    XCTAssertEqual(node(h, "Advanced")?.value, 0)
    XCTAssertFalse(m.open)
    XCTAssertEqual(m.contentRecorded, 0)
    XCTAssertNil(node(h, "Hidden detail"))
    h.tap("Advanced")
    h.step()
    XCTAssertTrue(m.open)
    XCTAssertGreaterThan(m.contentRecorded, 0)
    XCTAssertNotNil(node(h, "Hidden detail"))
    XCTAssertEqual(node(h, "Advanced")?.value, 1)
    focus(h, "Advanced")
    press(h, .space)
    XCTAssertFalse(m.open)
    XCTAssertNil(node(h, "Hidden detail"))
  }

  func testDisabledDisclosureIgnoresInput() {
    let m = Model()
    let h = column { ui in
      m.open = ui.disclosure("Advanced", .disabled()) { ui.text("Hidden detail") }
    }
    h.tap("Advanced")
    h.step()
    XCTAssertFalse(m.open)
  }

  // MARK: Labeled content and form

  func testLabeledPutsLabelLeadingAndContentTrailing() {
    let h = column { ui in
      ui.labeled("Version") { ui.text("1.0", color: .secondaryLabel) }
    }
    let label = node(h, "Version")!.rect
    let value = node(h, "1.0")!.rect
    XCTAssertLessThan(label.x, value.x)
    XCTAssertEqual(value.x + value.z, 320 - 16, accuracy: 0.5, "content sits at the trailing edge")
    XCTAssertEqual(label.x, 16, accuracy: 0.5)
  }

  func testFormSectionsAndRows() {
    let m = Model()
    let h = ImmediateHarness(size: float2(360, 400)) { ui in
      ui.form {
        ui.section("Account", footer: "Shown to others.") {
          ui.formRow("Version") { ui.text("1.0", color: .secondaryLabel) }
          ui.formRow { ui.toggle("Wi-Fi", isOn: &m.on) }
        }
        ui.section {
          ui.formRow { ui.stepper("Lives", value: &m.count, in: 1...9) }
        }
      }
    }
    for label in ["Account", "Shown to others.", "Version", "1.0", "Wi-Fi", "Lives"] {
      XCTAssertNotNil(node(h, label), label)
    }
    // Rows are stacked in the card, the toggle row filling its width, inside the form's inset.
    let wifi = node(h, "Wi-Fi")!.rect
    XCTAssertEqual(wifi.x, 20 + 14, accuracy: 0.5)
    XCTAssertEqual(wifi.x + wifi.z, 360 - 20 - 14, accuracy: 0.5)
    XCTAssertLessThan(node(h, "Version")!.rect.y, wifi.y)
    XCTAssertLessThan(wifi.y, node(h, "Lives")!.rect.y)
    // Header above the card, footer under it.
    XCTAssertLessThan(node(h, "Account")!.rect.y, node(h, "Version")!.rect.y)
    XCTAssertGreaterThan(node(h, "Shown to others.")!.rect.y, wifi.y)
    h.tap("Wi-Fi")
    XCTAssertTrue(m.on)
    XCTAssertTrue(h.context.duplicates.isEmpty)
  }

  func testNoDuplicateIDsAcrossControls() {
    let m = Model()
    let h = column { ui in
      ui.toggle("A", isOn: &m.on)
      ui.toggleChip("B", isOn: &m.chip)
      ui.slider("C", value: &m.volume, in: 0...1)
      ui.stepper("D", value: &m.count, in: 0...9)
      ui.segmented("E", selection: &m.mode, count: 2, title: { $0 == 0 ? "x" : "y" })
      ui.progress(0.3)
      ui.progress(0.6)
    }
    h.step(frames: 2)
    XCTAssertTrue(h.context.duplicates.isEmpty)
  }
}
