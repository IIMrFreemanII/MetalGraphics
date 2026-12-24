@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// Who a click is for when views lie over each other or sit in each other. `onTap` and a button act as the mouse
/// goes down, `onTapGesture` and drags take the press: both go to the topmost view that takes either, and to the
/// views it sits in, never to what lies under it.
@MainActor
final class ClickTargetTests: XCTestCase {
  private enum Kind: String, CaseIterable { case button, tap, tapGesture, doubleTap, press, drag }

  private final class Log {
    var ran: [String] = []
  }

  private func view(_ kind: Kind, _ name: String, _ log: Log, @UIElementBuilder _ content: () -> [UIElement]) -> UIElement {
    let content = content()
    let stack = VStack(spacing: 0) { content }
    let run = { log.ran.append(name) }
    switch kind {
    case .button: return Button(action: run) { stack }.buttonStyle(.plain)
    case .tap: return stack.onTap { _ in run() }
    case .tapGesture: return stack.onTapGesture { run() }
    case .doubleTap: return stack.onTapGesture(count: 2) { run() }
    case .press: return stack.onPress { down, _ in if down { run() } }
    case .drag: return stack.gesture(DragGesture(minimumDistance: 0).onChanged { _ in run() })
    }
  }

  private func harness(_ content: @escaping () -> UIElement) -> UIHarness {
    let h = UIHarness(size: float2(200, 200)) { content() }
    h.settle()
    return h
  }

  private func square() -> UIElement { Rectangle(.accent).frame(width: 100, height: 100) }

  /// What one click at `point` runs with `over` lying over the left half of `under`.
  private func lying(_ over: Kind, _ under: Kind, at point: float2) -> [String] {
    let log = Log()
    let h = self.harness {
      ZStack(alignment: .leading) {
        self.view(under, "under", log) { self.square() }
        self.view(over, "over", log) { Rectangle(.fill).frame(width: 50, height: 100) }
      }
    }
    h.click(at: point)
    h.settle()
    return log.ran
  }

  func testAClickNeverReachesWhatLiesUnderTheViewItLandsOn() {
    for over in Kind.allCases {
      for under in Kind.allCases {
        // One click on a view that waits for two runs nothing.
        XCTAssertEqual(self.lying(over, under, at: float2(70, 100)), over == .doubleTap ? [] : ["over"], "\(over) over \(under)")
        XCTAssertEqual(self.lying(over, under, at: float2(130, 100)), under == .doubleTap ? [] : ["under"], "beside \(over), on \(under)")
      }
    }
  }

  func testAClickReachesTheViewsItsTargetSitsIn() {
    // An inner view and the one around it: who acts on the button going down, and on the press.
    let expected: [(inner: Kind, outer: Kind, ran: [String])] = [
      // The row in a list that can be dragged: the row is tapped, the list gets the press.
      (.tap, .press, ["outer", "inner"]), (.tap, .drag, ["outer", "inner"]),
      (.tapGesture, .tap, ["outer", "inner"]), (.press, .tap, ["inner", "outer"]), (.drag, .button, ["inner", "outer"]),
      // One click on what waits for two is for what is around it.
      (.doubleTap, .tap, ["outer"]), (.doubleTap, .tapGesture, ["outer"]),
      // The inner view has it for itself when it takes the same.
      (.button, .button, ["inner"]), (.tap, .tap, ["inner"]), (.button, .tap, ["inner"]), (.tapGesture, .tapGesture, ["inner"]),
      (.press, .drag, ["inner"]), (.button, .drag, ["inner"]),
    ]
    for (inner, outer, ran) in expected {
      let log = Log()
      let h = self.harness { self.view(outer, "outer", log) { self.view(inner, "inner", log) { self.square() } } }
      h.click(at: float2(100, 100))
      h.settle()
      XCTAssertEqual(log.ran, ran, "\(inner) in \(outer)")
    }
  }

  /// A row's own drag still starts on a button-like part of it, which lies over a button of another view.
  func testThePressGoesAroundTheTargetNotUnderIt() {
    let log = Log()
    let h = self.harness {
      ZStack {
        self.view(.press, "under", log) { self.square() }
        self.view(.drag, "card", log) { self.view(.tap, "chip", log) { self.square() } }
      }
    }
    h.click(at: float2(100, 100))
    XCTAssertEqual(log.ran, ["card", "chip"])
  }

  func testARightClickDoesNotTapWhatIsCovered() {
    let log = Log()
    let h = self.harness {
      ZStack(alignment: .leading) {
        self.view(.tap, "under", log) { self.square() }
        self.view(.tapGesture, "over", log) { Rectangle(.fill).frame(width: 50, height: 100) }
      }
    }
    h.rightClick(at: float2(70, 100))
    XCTAssertEqual(log.ran, [])
    h.rightClick(at: float2(130, 100))
    XCTAssertEqual(log.ran, ["under"])
  }

  /// A view that goes away as it is pressed does not leave the rest of the click to what it covered.
  func testAViewRemovedByItsPressKeepsTheClick() {
    let log = Log()
    let stack = ZStack {}
    let h = self.harness { stack }
    let under = self.view(.button, "under", log) { self.square() }
    let over = self.square().onPress { down, _ in
      guard down else { return }
      log.ran.append("over")
      stack.replaceChildren([under], h.context)
    }
    stack.replaceChildren([under, over], h.context)
    h.settle()
    h.click(at: float2(100, 100))
    h.settle()
    XCTAssertEqual(log.ran, ["over"])
    h.click(at: float2(100, 100))
    XCTAssertEqual(log.ran, ["over", "under"])
  }

  /// Views that neither tap nor press let the click through, as before.
  func testViewsThatOnlyHoverLetClicksThrough() {
    let log = Log()
    let h = self.harness {
      ZStack {
        self.view(.button, "under", log) { self.square() }
        self.square().onHover { _, _ in }.pointerStyle(.link)
      }
    }
    h.click(at: float2(100, 100))
    XCTAssertEqual(log.ran, ["under"])
  }

  /// A control's popover closes with a click beside it. A press there still reaches what lies under it: a click into
  /// a field closes the popover and puts the cursor there. A button under it, which acts on the click, does not act.
  func testAPressBesideAControlsPopoverReachesWhatIsThere() throws {
    let log = Log()
    let anchor = HittableView(onTap: { _ in }) { Rectangle(.green).frame(width: 20, height: 20) }
    let h = self.harness {
      HStack(spacing: 0) {
        anchor
        self.view(.press, "press", log) { Rectangle(.accent).frame(width: 80, height: 40) }
        self.view(.button, "button", log) { Rectangle(.accent).frame(width: 80, height: 40) }
      }
      .frame(width: 200, height: 200, alignment: .topLeading)
    }
    for (x, ran) in [(Float(60), ["press"]), (140, [])] {
      log.ran = []
      let popover = h.context.presentPopover(Rectangle(.accent).frame(width: 60, height: 40), anchor: anchor)
      h.settle()
      XCTAssertTrue(popover.isPresented)
      h.click(at: float2(x, 20))
      h.settle()
      XCTAssertEqual(log.ran, ran)
      XCTAssertFalse(popover.isPresented)
    }
  }
}
