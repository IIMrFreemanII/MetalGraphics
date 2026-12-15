@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// `Slider.onEditingChanged`, and `ColorWell` as a control.
@MainActor
final class SliderEditingAndColorWellTests: XCTestCase {
  // MARK: - Slider

  private enum Event: Equatable {
    case begin
    case value(Double)
    case end
  }

  private func sliderHarness(disabled: Bool = false, _ events: Box<[Event]>) -> (UIHarness, SliderTrack) {
    let slider = Slider("", value: 0.5, in: 0 ... 1) { events.value.append(.value($0)) }
    slider.onEditingChanged = { events.value.append($0 ? .begin : .end) }
    _ = slider.disabled(disabled)
    let h = UIHarness(size: float2(300, 60)) {
      slider.frame(width: 200).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    return (h, h.all(SliderTrack.self)[0])
  }

  func testADragReportsBeginValuesEnd() {
    let events = Box<[Event]>([])
    let (h, track) = self.sliderHarness(events)
    let y = track.position.y + track.size.y * 0.5
    h.drag(from: float2(track.position.x + 40, y), to: float2(track.position.x + 160, y), steps: 3)
    XCTAssertEqual(events.value.first, .begin)
    XCTAssertEqual(events.value.last, .end)
    XCTAssertEqual(events.value.filter { $0 == .begin }.count, 1)
    XCTAssertEqual(events.value.filter { $0 == .end }.count, 1)
    let values = events.value.compactMap { event -> Double? in
      if case .value(let v) = event { return v }
      return nil
    }
    XCTAssertGreaterThanOrEqual(values.count, 2, "the press and the moves report values between")
    XCTAssertEqual(values, values.sorted(), "following the pointer to the right")
  }

  func testAClickBeginsAndEndsOnce() {
    let events = Box<[Event]>([])
    let (h, track) = self.sliderHarness(events)
    // On the knob, where the value does not change.
    let knob = track.position.x + 9 + (track.size.x - 18) * 0.5
    h.click(at: float2(knob, track.position.y + track.size.y * 0.5))
    XCTAssertEqual(events.value.first, .begin)
    XCTAssertEqual(events.value.last, .end)
    XCTAssertEqual(events.value.filter { $0 == .begin }.count, 1)
  }

  func testADisabledSliderReportsNothing() {
    let events = Box<[Event]>([])
    let (h, track) = self.sliderHarness(disabled: true, events)
    h.click(at: track.position + track.size * 0.5)
    h.drag(from: track.position + float2(30, 10), to: track.position + float2(120, 10))
    XCTAssertEqual(events.value, [])
  }

  // MARK: - ColorWell

  private final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
  }

  private func wellHarness(
    label: String = "Base colour", colors: Box<[float4]>, editing: Box<[Bool]>, interactive: Bool = true
  ) -> UIHarness {
    let well = ColorWell(float4(0.2, 0.4, 0.8, 1), label: label, onColorChange: interactive ? { colors.value.append($0) } : nil)
    well.onEditingChanged = { editing.value.append($0) }
    let h = UIHarness(size: float2(400, 400)) {
      well.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    return h
  }

  func testClickOpensThePanelAPickReportsAndDismissingEndsTheEdit() {
    let colors = Box<[float4]>([])
    let editing = Box<[Bool]>([])
    let h = self.wellHarness(colors: colors, editing: editing)
    let well = h.first(ColorWell.self)!
    XCTAssertTrue(h.overlayAll(ColorSwatch.self).isEmpty)
    h.click(at: float2(30, 30))
    h.settle()
    XCTAssertTrue(well.isOpen)
    XCTAssertEqual(editing.value, [true])
    let swatches = h.overlayAll(ColorSwatch.self)
    XCTAssertFalse(swatches.isEmpty, "the panel is open")
    let swatch = swatches[5]
    h.click(at: swatch.position + swatch.size * 0.5)
    h.settle()
    XCTAssertEqual(colors.value.count, 1)
    XCTAssertEqual(well.color.xyz, swatch.color.xyz)
    XCTAssertEqual(editing.value, [true], "still one session")
    h.click(at: float2(380, 380))
    h.settle()
    XCTAssertFalse(well.isOpen)
    XCTAssertEqual(editing.value, [true, false])
  }

  func testSpaceAndReturnOpenItOnceFocused() {
    let colors = Box<[float4]>([])
    let editing = Box<[Bool]>([])
    let h = self.wellHarness(colors: colors, editing: editing)
    let well = h.first(ColorWell.self)!
    let focusable = h.first(FocusableElement.self)!
    h.context.focus(focusable)
    h.settle()
    XCTAssertTrue(h.all(ColorWellFace.self)[0].isFocused, "ringed while focused")
    h.press(.space)
    h.settle()
    XCTAssertTrue(well.isOpen)
    XCTAssertEqual(editing.value, [true])
    h.press(.escape)
    h.settle()
    XCTAssertFalse(well.isOpen)
    XCTAssertEqual(editing.value, [true, false])
    h.context.focus(focusable)
    h.press(.return)
    h.settle()
    XCTAssertTrue(well.isOpen)
  }

  func testWithoutOnColorChangeItIsDisplayOnly() {
    let colors = Box<[float4]>([])
    let editing = Box<[Bool]>([])
    let h = self.wellHarness(label: "", colors: colors, editing: editing, interactive: false)
    let well = h.first(ColorWell.self)!
    XCTAssertFalse(well.isInteractive)
    h.click(at: float2(30, 30))
    h.settle()
    XCTAssertFalse(well.isOpen)
    XCTAssertEqual(editing.value, [])
  }

  func testItIsFoundByItsLabel() {
    let well = ColorWell(float4(1, 0, 0, 1), label: "Base colour") { _ in }
    XCTAssertEqual(well.automationLabel, "Base colour")
  }

  func testHoverAndPressOnlyInvalidateRender() {
    let colors = Box<[float4]>([])
    let editing = Box<[Bool]>([])
    let h = self.wellHarness(colors: colors, editing: editing)
    h.move(to: float2(30, 30))
    h.settle()
    let face = h.all(ColorWellFace.self)[0]
    XCTAssertTrue(face.isHovered)
    h.mouseDown(at: float2(30, 30))
    XCTAssertTrue(face.isPressed)
    h.mouseUp(at: float2(30, 30))
    h.settle()
    XCTAssertFalse(face.isPressed)
  }
}
