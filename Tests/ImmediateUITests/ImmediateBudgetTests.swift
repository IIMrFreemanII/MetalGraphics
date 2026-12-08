import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The data-oriented budget: after warm-up, a frame allocates nothing, no column grows, and the
/// text cache answers every label.
@MainActor
final class ImmediateBudgetTests: XCTestCase {
  /// A screen like the benchmarks': rows of a swatch and two texts in a scroll view, a counter.
  static let screen: @Sendable (ImmediateContext) -> Void = { ui in
    ui.vstack(.padding(16).spacing(8).fill()) {
      ui.text("Frame \(ui.frame % 1)", role: .headline)
      ui.scroll("rows") {
        ui.vstack(.alignment(.leading)) {
          for i in 0..<200 {
            ui.id(index: i) {
              ui.hstack(.frame(height: 22).spacing(8)) {
                ui.rect(.accent, .frame(width: 12, height: 12).cornerRadius(3))
                ui.text("Row \(i)", .frame(width: 120, alignment: .leading))
                ui.text("detail \(i * 7)", color: .secondaryLabel)
              }
            }
          }
        }
      }
    }
  }

  /// Release only (`swift test -c release -Xswiftc -enable-testing --filter ImmediateBudgetTests`):
  /// a debug build boxes what closures capture, which an optimised one keeps on the stack.
  func testSteadyFramesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous, Self.screen)
    h.step(frames: 10)
    let growths = ColumnStats.growths
    // Update and layout only: drawing is Graphics2D's, measured by its own tests.
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 {
        h.content.update(size: h.size, input: input, graphics: graphics)
      }
    }) else {
      throw XCTSkip("the malloc zone can't be wrapped here")
    }
    // The counter works: an allocation is seen.
    let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
    XCTAssertEqual(count, 0, "a steady frame's update and layout allocate nothing")
    XCTAssertEqual(ColumnStats.growths, growths, "no column grows in a steady frame")
  }

  func testTextCacheAnswersEveryLabelOnceWarm() {
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous, Self.screen)
    h.step(frames: 5)
    h.context.resetStats()
    h.step(frames: 10)
    let stats = h.context.stats
    XCTAssertEqual(stats.textMisses, 0)
    XCTAssertGreaterThan(stats.textHits, 0)
  }
}
