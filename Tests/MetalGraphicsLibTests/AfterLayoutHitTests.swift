import MetalGraphicsCore
import MetalGraphicsTesting
import XCTest

@testable import MetalGraphicsLib

/// Content put in place by `afterLayout` work is laid out on the next frame. The pointer's grid
/// must wait for that layout: built before it, it held every new control at the origin, and nothing
/// asked for another.
final class AfterLayoutHitTests: XCTestCase {
  @MainActor
  func testAControlReplacedAfterLayoutTakesTheNextClick() {
    let slot = SingleChildElement()
    var taps = [String]()
    func button(_ name: String, _ action: @escaping () -> Void) -> UIElement {
      VStack(alignment: .leading, spacing: 0) {
        Rectangle(.clear).frame(width: 100, height: 100)
        Button(name) { taps.append(name); action() }
      }.frame(width: 200, height: 220, alignment: .topLeading)
    }
    slot.child = button("first") {}
    let harness = UIHarness(size: float2(200, 220)) { slot }
    let context = harness.context
    let point = float2(16, 110)
    harness.move(to: point)
    XCTAssertNotNil(harness.settle())
    context.afterLayout { slot.setChild(button("second") {}, context) }
    context.invalidate(.layout)
    XCTAssertNotNil(harness.settle())
    harness.click(at: point)
    XCTAssertEqual(taps, ["second"])
  }
}
