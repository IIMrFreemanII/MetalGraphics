import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The menu picker, the colour well and panel, the date picker, calendar and time panel: picking
/// by click and by keys, range limits, opacity off, automation values, and no allocation with a
/// calendar open.
@MainActor
final class ImmediatePickerTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var level = 1
    var color = float4(0.2, 0.4, 0.8, 1)
    var date = ImmediatePickerTests.date(2026, 3, 15, 10, 30)
    var range: ClosedRange<Date>?
    var changes = 0
  }

  nonisolated static let names: [ImText] = ["Easy", "Normal", "Hard"]
  nonisolated static let today = date(2026, 3, 20, 9, 0)

  nonisolated static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
  }

  private func text(_ h: ImmediateHarness, _ label: String) -> String? {
    h.context.node(labelled: label)?.text
  }

  // MARK: Menu picker

  private func pickerHarness(_ m: Model, style: ImmediateContext.PickerStyle = .menu) -> ImmediateHarness {
    ImmediateHarness(size: float2(400, 300)) { ui in
      ui.form {
        ui.section {
          ui.formRow { if ui.picker("Level", selection: &m.level, count: 3, style: style, title: { Self.names[$0] }) { m.changes += 1 } }
        }
      }
    }
  }

  func testMenuPickerShowsTheSelectionAndOpensAMenuWithACheck() {
    let m = Model()
    let h = pickerHarness(m)
    h.step()
    XCTAssertEqual(text(h, "Level"), "Normal", "the selected title is its value")
    XCTAssertNil(h.context.node(labelled: "Easy"), "the options are in no tree until it opens")
    h.tap("Level")
    h.step()
    for title in ["Easy", "Normal", "Hard"] { XCTAssertEqual(h.context.node(labelled: title)?.role, .menuItem) }
    XCTAssertEqual(h.context.node(labelled: "Normal")?.value, 1, "checked")
    XCTAssertEqual(h.context.node(labelled: "Easy")?.value, 0)
  }

  func testClickingAnOptionPicksItAndClosesTheMenu() {
    let m = Model()
    let h = pickerHarness(m)
    h.tap("Level")
    h.step()
    h.tap("Hard")
    h.step()
    XCTAssertEqual(m.level, 2)
    XCTAssertEqual(m.changes, 1)
    XCTAssertEqual(text(h, "Level"), "Hard")
    XCTAssertNil(h.context.node(labelled: "Easy"), "choosing closed the menu")
  }

  func testArrowsMoveReturnPicksEscapeCloses() {
    let m = Model()
    let h = pickerHarness(m)
    h.tap("Level")
    h.step()
    h.press(.downArrow)
    h.press(.downArrow)  // Normal → Hard → wraps to Easy
    h.press(.return)
    h.step()
    XCTAssertEqual(m.level, 0)
    // Escape closes without picking.
    h.tap("Level")
    h.step()
    h.press(.downArrow)
    h.press(.escape)
    h.step()
    XCTAssertEqual(m.level, 0)
    XCTAssertNil(h.context.node(labelled: "Normal"))
  }

  func testAPressOutsideClosesTheMenu() {
    let m = Model()
    let h = pickerHarness(m)
    h.tap("Level")
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Hard"))
    h.click(at: float2(390, 290))
    h.step()
    XCTAssertNil(h.context.node(labelled: "Hard"))
    XCTAssertEqual(m.level, 1)
  }

  func testFocusedPickerOpensOnReturn() {
    let m = Model()
    let h = pickerHarness(m)
    h.tap("Level")  // opens
    h.step()
    h.press(.escape)
    h.step()
    XCTAssertNil(h.context.node(labelled: "Hard"))
    h.press(.return)
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Hard"), "Return opens it while it has focus")
  }

  func testSegmentedAndInlineStyles() {
    let m = Model()
    let seg = pickerHarness(m, style: .segmented)
    seg.tap("Hard")
    seg.step()
    XCTAssertEqual(m.level, 2)
    let inline = pickerHarness(m, style: .inline)
    inline.tap("Easy")
    inline.step()
    XCTAssertEqual(m.level, 0)
    XCTAssertEqual(inline.context.node(labelled: "Easy")?.role, .row)
    XCTAssertTrue(inline.context.node(labelled: "Easy")?.selected == true)
  }

  // MARK: Colour

  private func colorHarness(_ m: Model, opacity: Bool = true) -> ImmediateHarness {
    ImmediateHarness(size: float2(400, 360)) { ui in
      ui.vstack(.padding(16).alignment(.topLeading).fill()) {
        if ui.colorPicker("Tint", color: &m.color, supportsOpacity: opacity) { m.changes += 1 }
      }
    }
  }

  func testAColourWellReportsItsColourAsHex() {
    let m = Model()
    m.color = float4(1, 0, 0.5, 0.5)
    let h = colorHarness(m)
    h.step()
    XCTAssertEqual(text(h, "Tint"), "#ff008080")
    XCTAssertEqual(h.context.node(labelled: "Tint")?.role, .button)
  }

  func testTheWellOpensAPanelAndASwatchPicks() {
    let m = Model()
    let h = colorHarness(m)
    h.tap("Tint")
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Swatch 0"))
    h.tap("Swatch 19")
    h.step()
    XCTAssertEqual(m.color, ColorSwatches.standard[1][7], "row 1, column 7")
    XCTAssertEqual(m.changes, 1)
    XCTAssertEqual(m.color.w, 1)
    // A press outside closes the popover.
    h.click(at: float2(390, 350))
    h.step()
    XCTAssertNil(h.context.node(labelled: "Swatch 0"))
  }

  func testSlidersChangeTheColourAndAGreyKeepsItsHue() {
    let m = Model()
    m.color = HSBColor(hue: 0.6, saturation: 0.8, brightness: 0.9).rgb(alpha: 1)
    let h = colorHarness(m)
    h.tap("Tint")
    h.step()
    let saturation = h.context.node(labelled: "Saturation")!
    // Drag the saturation to its start: a grey.
    h.click(at: float2(saturation.rect.x + 1, saturation.rect.y + saturation.rect.w * 0.5))
    h.step(frames: 2)
    let grey = HSBColor(rgb: m.color)
    XCTAssertEqual(grey.saturation, 0, accuracy: 0.001)
    // Bring it back: the hue came back with it, not red.
    let again = h.context.node(labelled: "Saturation")!
    h.click(at: float2(again.rect.x + again.rect.z - 1, again.rect.y + again.rect.w * 0.5))
    h.step(frames: 2)
    XCTAssertEqual(HSBColor(rgb: m.color).hue, 0.6, accuracy: 0.01)
    XCTAssertGreaterThan(HSBColor(rgb: m.color).saturation, 0.9)
  }

  func testOpacityOffHidesTheSliderAndKeepsTheColourOpaque() {
    let m = Model()
    m.color = float4(0.5, 0.5, 0.5, 0.4)
    let h = colorHarness(m, opacity: false)
    h.tap("Tint")
    h.step()
    XCTAssertNil(h.context.node(labelled: "Opacity"))
    XCTAssertNotNil(h.context.node(labelled: "Brightness"))
    h.tap("Swatch 0")
    h.step()
    XCTAssertEqual(m.color.w, 1, "a pick without opacity is opaque")
    let withOpacity = Model()
    withOpacity.color = float4(0.5, 0.5, 0.5, 0.4)
    let h2 = colorHarness(withOpacity)
    h2.tap("Tint")
    h2.step()
    XCTAssertNotNil(h2.context.node(labelled: "Opacity"))
    h2.tap("Swatch 0")
    h2.step()
    XCTAssertEqual(withOpacity.color.w, 0.4, accuracy: 0.001, "a swatch keeps the opacity")
  }

  func testTheBindingIsWrittenOnlyWhenTheColourChanges() {
    let m = Model()
    let h = colorHarness(m)
    h.tap("Tint")
    h.step(frames: 5)
    XCTAssertEqual(m.changes, 0, "opening the panel changes nothing")
  }

  // MARK: Calendar and date picker

  private func dateHarness(_ m: Model, style: ImmediateContext.DatePickerStyle = .compact, components: ImmediateContext.DatePickerComponents = [.date, .hourAndMinute]) -> ImmediateHarness {
    ImmediateHarness(size: float2(420, 520)) { ui in
      ui.vstack(.padding(16).alignment(.topLeading).fill()) {
        if ui.datePicker("Due", date: &m.date, in: m.range, components: components, style: style) { m.changes += 1 }
      }
    }
  }

  func testADatePickerReportsISOAndItsPillsOpenPopovers() {
    let m = Model()
    let h = dateHarness(m)
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-15T10:30")
    h.tap("Due date")
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Next Month"), "the calendar is open")
    h.tap("17")
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-17T10:30", "the day moved, the time stayed")
    XCTAssertEqual(m.changes, 1)
    XCTAssertNil(h.context.node(labelled: "Next Month"), "picking a day closed the compact popover")
  }

  func testTheTimePanelChangesTheTimeAndKeepsTheDay() {
    let m = Model()
    let h = dateHarness(m)
    h.tap("Due time")
    h.step()
    // The hour stepper's + key.
    let plus = h.context.automationNodes().filter { $0.label == "Increment" }
    XCTAssertEqual(plus.count, 2)
    h.click(at: plus[0].center)
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-15T11:30")
    h.click(at: plus[1].center)
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-15T11:31")
    XCTAssertNotNil(h.context.node(labelled: "Hour"), "the panel stays open")
  }

  func testRangeLimitsWhatCanBePicked() {
    let m = Model()
    m.range = Self.date(2026, 3, 10)...Self.date(2026, 3, 20, 23, 59)
    let h = dateHarness(m, style: .graphical, components: [.date])
    h.step()
    h.tap("25")  // after the range: not pickable
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-15T10:30")
    XCTAssertFalse(h.context.node(labelled: "25")!.enabled)
    h.tap("5")
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-15T10:30", "before the range")
    h.tap("10")
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-10T10:30", "the first day of the range")
    h.tap("20")
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-03-20T10:30", "the last day of the range")
  }

  func testMonthButtonsBrowseAndAnotherMonthsDayMovesTheSelection() {
    let m = Model()
    let h = dateHarness(m, style: .graphical, components: [.date])
    h.step()
    h.tap("Next Month")
    h.step()
    h.tap("3")
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-04-03T10:30")
    // The grid of April 2026 starts on March 29 (Sunday first) or 30 (Monday first).
    h.tap("Previous Month")
    h.step()
    h.tap("Previous Month")
    h.step()
    XCTAssertEqual(text(h, "Due"), "2026-04-03T10:30", "browsing does not pick")
    XCTAssertNotNil(h.context.node(labelled: "14"))
  }

  func testAGraphicalPickerShowsTheCalendarInlineAndATimePill() {
    let m = Model()
    let h = dateHarness(m, style: .graphical)
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "15"))
    XCTAssertNotNil(h.context.node(labelled: "Due time"))
    XCTAssertNil(h.context.node(labelled: "Due date"))
    XCTAssertTrue(h.context.node(labelled: "15")?.selected == true)
  }

  /// The colour a day's number is drawn in, from the text under its cell.
  private func dayInk(_ h: ImmediateHarness, _ day: String) -> float4? {
    guard let cell = h.context.node(labelled: day) else { return nil }
    let end = Int(h.context.nodes.end[cell.index])
    for i in (cell.index + 1)..<end where h.context.nodes.kind[i] == .text {
      return h.context.nodes.texts[Int(h.context.nodes.payload[i])].color
    }
    return nil
  }

  func testAGraphicalPickerMarksTheTodayItIsGiven() {
    final class Box: @unchecked Sendable { var today = ImmediatePickerTests.date(2026, 3, 20, 9, 0) }
    let m = Model()
    let box = Box()
    let h = ImmediateHarness(size: float2(400, 400)) { ui in
      ui.datePicker("Due", date: &m.date, style: .graphical, today: box.today)
    }
    h.step(frames: 2)
    XCTAssertEqual(dayInk(h, "20"), float4.accent, "the given day is in the accent")
    XCTAssertEqual(dayInk(h, "21"), float4.label)
    box.today = Self.date(2026, 3, 22, 9, 0)
    h.step(frames: 2)
    XCTAssertEqual(dayInk(h, "22"), float4.accent, "and moves with it")
    XCTAssertEqual(dayInk(h, "20"), float4.label)
  }

  func testACompactPickersCalendarMarksTheTodayItIsGiven() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 400)) { ui in
      ui.datePicker("Due", date: &m.date, today: Self.today)
    }
    h.step(frames: 2)
    h.tap("Due date")
    h.step(frames: 2)
    XCTAssertEqual(dayInk(h, "20"), float4.accent)
  }

  func testAColourWellDrawsItsLabelOnlyWhenAsked() {
    let m = Model()
    final class Flag: @unchecked Sendable { var shows = false }
    let flag = Flag()
    let h = ImmediateHarness(size: float2(300, 100)) { ui in
      ui.vstack(.padding(16).alignment(.topLeading).fill()) {
        ui.colorWell("Tint", color: &m.color, showsLabel: flag.shows)
      }
    }
    h.step(frames: 2)
    func labels() -> Int { h.context.automationNodes().filter { $0.label == "Tint" && $0.role == .text }.count }
    XCTAssertEqual(labels(), 0)
    flag.shows = true
    h.content.invalidateRender()
    h.step(frames: 2)
    XCTAssertEqual(labels(), 1, "the label is text beside the swatch")
    let text = h.context.automationNodes().first { $0.label == "Tint" && $0.role == .text }!
    let well = h.context.node(labelled: "Tint")!
    XCTAssertLessThan(text.rect.x, well.rect.x)
    XCTAssertEqual(well.text, "#3366ccff", "the swatch is still found by its label")
  }

  func testAnExternalChangeBringsItsMonthIntoView() {
    let m = Model()
    let h = dateHarness(m, style: .graphical, components: [.date])
    h.step()
    m.date = Self.date(2026, 7, 4, 10, 30)
    h.step(frames: 2)
    XCTAssertTrue(h.context.automationNodes().contains { $0.label.hasPrefix("Previous month") || $0.label == "4" })
    XCTAssertTrue(h.context.node(labelled: "4")?.selected == true)
  }

  func testCalendarTodayFixedByParameter() {
    let m = Model()
    let h = ImmediateHarness(size: float2(300, 300)) { ui in
      ui.calendar("start", date: &m.date, today: Self.today)
    }
    h.step()
    XCTAssertEqual(h.context.node(labelled: "start")?.role, .group)
    XCTAssertNotNil(h.context.node(labelled: "20"))
  }

  // MARK: Allocation

  /// Release only, as `ImmediateBudgetTests`: a steady frame with a calendar and a colour panel
  /// open allocates nothing.
  func testAnOpenCalendarAndColourPanelAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let m = Model()
    let h = ImmediateHarness(size: float2(560, 520), mode: .continuous) { ui in
      ui.hstack(.padding(12).spacing(16).alignment(.topLeading).fill()) {
        ui.vstack(.alignment(.topLeading).spacing(8)) {
          ui.calendar("calendar", date: &m.date, in: m.range, today: Self.today)
          ui.timePanel("time", date: &m.date)
          ui.picker("Level", selection: &m.level, count: 3, style: .inline, title: { Self.names[$0] })
        }
        ui.vstack(.alignment(.topLeading).spacing(8)) {
          ui.colorPickerPanel("panel", color: &m.color)
          ui.colorWell("Tint", color: &m.color)
          ui.datePicker("Due", date: &m.date, style: .graphical)
        }
      }
    }
    h.step(frames: 10)
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: h.input, graphics: h.graphics) }
    }) else { throw XCTSkip("no malloc hook") }
    let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
    XCTAssertEqual(count, 0, "a steady frame allocates nothing")
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
