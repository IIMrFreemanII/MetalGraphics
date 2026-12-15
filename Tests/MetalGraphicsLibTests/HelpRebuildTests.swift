import Foundation
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

// A tooltipped control whose action replaces the row it sits in, as a node editor's "Disconnect"
// button does: the help element is freed while the window still tracks the pointer over its hit
// view, which later reports the pointer leaving.

/// A row whose button rebuilds the row when pressed.
private final class RebuildingRow: SingleChildElement {
  private(set) var rebuilds = 0
  private weak var rowContext: UIContext?

  override init() {
    super.init()
    self.child = self.makeButton()
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.rowContext = context
  }

  private func makeButton() -> UIElement {
    Button("Disconnect") { [weak self] in
      guard let self, let context = self.rowContext else { return }
      // After layout, as an editor rebuilds the row it was tapped in: the old button and its
      // help element are freed before the window next updates hover.
      context.afterLayout { [weak self] in
        guard let self, let context = self.rowContext else { return }
        self.rebuilds += 1
        self.setChild(self.makeButton(), context)
      }
      context.invalidate(.layout)
    }
    .help("Disconnect")
  }
}

@MainActor
final class HelpRebuildTests: XCTestCase {
  private func buttonCenter(_ h: UIHarness) -> float2 {
    let hit = h.first(HittableView.self)!
    return hit.hitPosition + hit.hitSize * 0.5
  }

  func testATooltippedButtonThatRebuildsItsRowOnPressSurvivesThePointerLeaving() {
    let row = RebuildingRow()
    let h = UIHarness(size: float2(240, 80)) { row }
    h.move(to: self.buttonCenter(h))
    h.click(at: self.buttonCenter(h))
    XCTAssertEqual(row.rebuilds, 1)
    // The pointer leaves what was under it, and the new button's tooltip still works.
    h.move(to: float2(2, 2))
    h.step(frames: 3)
    h.move(to: self.buttonCenter(h))
    h.advance(HelpElement.delay + 0.1)
    XCTAssertTrue(h.first(HelpElement.self)?.isShowingTooltip ?? false)
    h.click(at: self.buttonCenter(h))
    XCTAssertEqual(row.rebuilds, 2)
    h.move(to: float2(2, 2))
    h.step(frames: 3)
  }

  /// The window's hover pass still reports `.left` to a hit view that is gone from the tree
  /// (`HittableGrid2D.updateHover`), and the hit view can outlive the help element that owns it:
  /// that report must not reach the freed help element.
  func testALeaveReportedAfterTheHelpElementIsFreedIsIgnored() {
    var help: HelpElement? = HelpElement("Disconnect") { Text("Disconnect") }
    let hit = help!.child as! HittableView
    weak let freed = help
    help = nil
    XCTAssertNil(freed)
    hit.onHover?(false, Input())
    hit.onHover?(true, Input())
  }

  func testATooltipShownWhenItsButtonRebuildsTheRowGoesAway() {
    let row = RebuildingRow()
    let h = UIHarness(size: float2(240, 80)) { row }
    h.move(to: self.buttonCenter(h))
    h.advance(HelpElement.delay + 0.1)
    XCTAssertTrue(h.first(HelpElement.self)?.isShowingTooltip ?? false)
    h.click(at: self.buttonCenter(h))
    h.step(frames: 3)
    h.move(to: float2(2, 2))
    h.step(frames: 3)
    XCTAssertEqual(row.rebuilds, 1)
    XCTAssertFalse(h.all(HelpElement.self).contains { $0.isShowingTooltip })
  }
}
