import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Golden images of the pickers, light and dark: a form with a menu picker, a translucent colour
/// well and compact and graphical date pickers, then each open state (the menu, the colour panel,
/// the compact date's calendar, its time panel).
@MainActor
final class ImmediatePickerSnapshotTests: XCTestCase {
  final class State: @unchecked Sendable {
    var level = 1
    var color = float4(0.2, 0.45, 0.9, 0.6)
    var date = ImmediatePickerTests.date(2026, 3, 15, 10, 30)
  }

  nonisolated static let names: [ImText] = ["Easy", "Normal", "Hard"]
  nonisolated static let today = ImmediatePickerTests.date(2026, 3, 20, 9, 0)
  nonisolated static let range = ImmediatePickerTests.date(2026, 3, 4)...ImmediatePickerTests.date(2026, 3, 27, 23, 59)

  static func screen(_ state: State) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.form {
        ui.section("Pickers") {
          ui.formRow { ui.picker("Level", selection: &state.level, count: 3, title: { Self.names[$0] }) }
          ui.formRow { ui.colorPicker("Tint", color: &state.color) }
          ui.formRow { ui.datePicker("Due", date: &state.date, in: Self.range) }
        }
      }
    }
  }

  /// The graphical date picker on its own: today in the accent, the selection on a circle, days
  /// out of range and of other months faded.
  static func graphical(_ state: State) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.form {
        ui.section("Calendar") {
          ui.formRow { ui.calendar("Due calendar", date: &state.date, in: Self.range, today: Self.today) }
          ui.formRow { ui.datePicker("Starts", date: &state.date, components: [.hourAndMinute], style: .graphical) }
        }
        ui.section("Inline") {
          ui.formRow { ui.picker("Level", selection: &state.level, count: 3, style: .inline, title: { Self.names[$0] }) }
          ui.formRow { ui.picker("Level", selection: &state.level, count: 3, style: .segmented, title: { Self.names[$0] }) }
        }
      }
    }
  }

  private func harness(_ theme: Theme, size: float2 = float2(380, 300), _ screen: @escaping @Sendable (ImmediateContext) -> Void) -> ImmediateHarness {
    ImmediateHarness(size: size, theme: theme, screen)
  }

  private func closed(_ theme: Theme, _ name: String) {
    let h = harness(theme, Self.screen(State()))
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: name, testCase: self)
  }

  func testClosedLight() { closed(.light, "pickers-light") }
  func testClosedDark() { closed(.dark, "pickers-dark") }

  private func menuOpen(_ theme: Theme, _ name: String) {
    let h = harness(theme, Self.screen(State()))
    h.tap("Level")
    h.press(.downArrow)
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: name, testCase: self)
  }

  func testMenuOpenLight() { menuOpen(.light, "menu-open-light") }
  func testMenuOpenDark() { menuOpen(.dark, "menu-open-dark") }

  private func colorOpen(_ theme: Theme, _ name: String) {
    let h = harness(theme, size: float2(380, 420), Self.screen(State()))
    h.tap("Tint")
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: name, testCase: self)
  }

  func testColorPanelOpenLight() { colorOpen(.light, "color-open-light") }
  func testColorPanelOpenDark() { colorOpen(.dark, "color-open-dark") }

  private func calendarOpen(_ theme: Theme, _ name: String) {
    let h = harness(theme, size: float2(380, 420), Self.screen(State()))
    h.tap("Due date")
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: name, testCase: self)
  }

  func testCalendarPopoverLight() { calendarOpen(.light, "calendar-open-light") }
  func testCalendarPopoverDark() { calendarOpen(.dark, "calendar-open-dark") }

  private func timeOpen(_ theme: Theme, _ name: String) {
    let h = harness(theme, size: float2(380, 260), Self.screen(State()))
    h.tap("Due time")
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: name, testCase: self)
  }

  func testTimePanelOpenLight() { timeOpen(.light, "time-open-light") }
  func testTimePanelOpenDark() { timeOpen(.dark, "time-open-dark") }

  private func graphical(_ theme: Theme, _ name: String) {
    let h = harness(theme, size: float2(380, 560), Self.graphical(State()))
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: name, testCase: self)
  }

  func testGraphicalLight() { graphical(.light, "graphical-light") }
  func testGraphicalDark() { graphical(.dark, "graphical-dark") }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
