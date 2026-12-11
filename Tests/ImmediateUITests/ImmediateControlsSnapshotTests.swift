import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Golden images of every form control in a grouped form, light and dark: switch on and off, a
/// checkbox, chips, a slider, a stepper, a segmented bar, determinate and indeterminate
/// progress, a disclosure open and one shut, labelled content, a disabled control.
@MainActor
final class ImmediateControlsSnapshotTests: XCTestCase {
  final class State: @unchecked Sendable {
    var wifi = true
    var bluetooth = false
    var agree = true
    var caseSensitive = true
    var word = false
    var volume: Float = 0.4
    var lives = 3
    var range = 1
    var verbose = false
    var locked = true
  }

  static func screen(_ state: State) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.form {
        ui.section("Connectivity", footer: "Switches, checkboxes and chips.") {
          ui.formRow { ui.toggle("Wi-Fi", isOn: &state.wifi) }
          ui.formRow { ui.toggle("Bluetooth", isOn: &state.bluetooth) }
          ui.formRow { ui.toggle("I agree", isOn: &state.agree, style: .checkbox) }
          ui.formRow { ui.toggle("Locked", isOn: &state.locked, .disabled()) }
          ui.formRow("Find") {
            ui.toggleChip("Aa", isOn: &state.caseSensitive)
            ui.toggleChip("Word", isOn: &state.word)
          }
        }
        ui.section("Values") {
          ui.formRow { ui.slider("Volume", value: &state.volume, in: 0...1) }
          ui.formRow { ui.stepper("Lives", value: &state.lives, in: 1...9) }
          ui.formRow { ui.segmented("Range", selection: &state.range, count: 3, title: { $0 == 0 ? "Day" : $0 == 1 ? "Week" : "Month" }) }
          ui.formRow { ui.progress(0.6) }
          ui.formRow { ui.progress(nil) }
          ui.formRow("Version") { ui.text("1.0", color: .secondaryLabel) }
        }
        ui.section {
          ui.formRow { ui.disclosure("Advanced") { ui.toggle("Verbose", isOn: &state.verbose) } }
          ui.formRow { ui.disclosure("Collapsed") { ui.text("Hidden") } }
        }
      }
    }
  }

  private func harness(_ theme: Theme) -> ImmediateHarness {
    ImmediateHarness(size: float2(380, 720), theme: theme, Self.screen(State()))
  }

  func testLight() {
    let h = harness(.light)
    h.tap("Advanced")
    h.step(frames: 40)
    assertSnapshot(h.snapshot(), named: "controls-light", testCase: self)
  }

  func testDark() {
    let h = harness(.dark)
    h.tap("Advanced")
    h.step(frames: 40)
    assertSnapshot(h.snapshot(), named: "controls-dark", testCase: self)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
