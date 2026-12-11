import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Golden images of the W1 widgets, light and dark: stacks, text in the theme's type, a button,
/// swatches, a divider, a scroll view with a background, glass.
@MainActor
final class ImmediateSnapshotTests: XCTestCase {
  static let screen: @Sendable (ImmediateContext) -> Void = { ui in
    let theme = ui.theme
    ui.zstack(.fill().background(.windowBackground)) {
      ui.vstack(.padding(theme.spacing.lg).spacing(theme.spacing.md).fill().alignment(.topLeading)) {
        ui.text("Immediate", role: .title2)
        ui.text("Secondary text that wraps when the window is narrower than the line.", color: .secondaryLabel)
        ui.hstack(.spacing(theme.spacing.sm)) {
          _ = ui.button("Button")
          _ = ui.button("Disabled", .disabled())
          ui.circle(.accent, .frame(width: 10, height: 10))
          ui.rect(.green, .frame(width: 24, height: 10).cornerRadius(3))
        }
        ui.divider()
        ui.scroll("rows", .background(.controlBackground).cornerRadius(theme.radii.md).frame(height: 90)) {
          ui.vstack(.alignment(.leading).padding(theme.spacing.sm)) {
            for i in 0..<5 {
              ui.id(index: i) {
                ui.hstack(.frame(height: 22).spacing(theme.spacing.sm)) {
                  ui.rect(.accent, .frame(width: 12, height: 12).cornerRadius(theme.radii.xs))
                  ui.text("Row \(i)", .frame(width: 80, alignment: .leading))
                  ui.text("detail \(i * 7)", color: .secondaryLabel)
                }
              }
            }
          }
        }
        ui.box(.glass(.popover).cornerRadius(theme.radii.lg).padding(theme.spacing.md)) {
          ui.text("Glass", role: .headline)
        }
      }
    }
  }

  func testLight() {
    let h = ImmediateHarness(size: float2(360, 360), theme: .light, Self.screen)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "w1-light", testCase: self)
  }

  func testDark() {
    let h = ImmediateHarness(size: float2(360, 360), theme: .dark, Self.screen)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "w1-dark", testCase: self)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
