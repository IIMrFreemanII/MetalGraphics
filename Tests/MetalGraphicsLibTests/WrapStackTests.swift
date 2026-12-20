@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import ReactiveUI
import simd
import XCTest
import MetalGraphicsTesting

/// A body that holds a `WrapStack`: the macro knows it and its setters.
@Component
final class WrapStackChips : SingleChildElement {
  @State var spacing: Float = 4

  @UIElementBuilder var body: [UIElement] {
    WrapStack(spacing: self.spacing, lineSpacing: 4) {
      Rectangle(.accent).frame(width: 50, height: 10)
      Rectangle(.accent).frame(width: 50, height: 10)
      Rectangle(.accent).frame(width: 50, height: 10)
    }
    .frame(width: 120, alignment: .topLeading)
  }
}

@MainActor
final class WrapStackTests: XCTestCase {
  func testChildrenWrapWhenTheWidthRunsOut() {
    let rects = (0..<5).map { _ in Rectangle(.accent) }
    let stack = WrapStack(spacing: 10, lineSpacing: 5) {
      return rects.map { $0.frame(width: 40, height: 20) }
    }
    _ = UIHarness(size: float2(400, 300)) { stack.frame(width: 140, alignment: .topLeading) }
    // 40 + 10 + 40 + 10 + 40 = 140: three on the first line, two on the second.
    XCTAssertEqual(stack.lineCount, 2)
    XCTAssertEqual(stack.size, float2(140, 45))
    XCTAssertEqual(rects[2].position.y, rects[0].position.y)
    XCTAssertEqual(rects[3].position.x, rects[0].position.x)
    XCTAssertEqual(rects[3].position.y - rects[0].position.y, 25)
    XCTAssertEqual(rects[4].position.x - rects[3].position.x, 50)
  }

  func testOfferedNoWidthItLaysOneLine() {
    let stack = WrapStack(spacing: 4) {
      Rectangle(.accent).frame(width: 30, height: 10)
      Rectangle(.accent).frame(width: 30, height: 14)
    }
    XCTAssertEqual(stack.sizeThatFits(.unspecified), float2(64, 14))
    XCTAssertEqual(stack.sizeThatFits(ProposedSize(width: 40, height: nil)), float2(30, 10 + 8 + 14))
  }

  func testLinesAlignAcrossAndChildrenWithinTheirLine() {
    let a = Rectangle(.accent), b = Rectangle(.accent), c = Rectangle(.accent)
    let stack = WrapStack(alignment: .bottomTrailing, spacing: 0, lineSpacing: 0) {
      a.frame(width: 60, height: 10)
      b.frame(width: 40, height: 20)
      c.frame(width: 30, height: 10)
    }
    _ = UIHarness(size: float2(400, 300)) { stack.frame(width: 100, alignment: .topLeading) }
    XCTAssertEqual(stack.size, float2(100, 30))
    let origin = a.position
    // The first line is the widest; `a` sits at its bottom, beside the taller `b`.
    XCTAssertEqual(b.position - origin, float2(60, -10))
    // The second line, 30 wide, at the trailing edge of 100.
    XCTAssertEqual(c.position - origin, float2(70, 10))
  }

  func testATextWiderThanALineWrapsInsideIt() {
    let text = Text("A suggestion long enough to need more than one line here")
    let stack = WrapStack {
      Text("Short")
      text
    }
    _ = UIHarness(size: float2(400, 300)) { stack.frame(width: 160, alignment: .topLeading) }
    XCTAssertLessThanOrEqual(text.size.x, 160)
    XCTAssertGreaterThan(text.size.y, Text("A").sizeThatFits(.unspecified).y * 1.5, "it wrapped")
    XCTAssertEqual(stack.lineCount, 2)
  }

  func testAnEditIsOneIncrementalPassAndTheTreeIdles() {
    let bar = Rectangle(.accent).frame(width: 30, height: 10)
    let others = (0..<50).map { _ in Rectangle(.accent).frame(width: 30, height: 10) }
    let stack = WrapStack(spacing: 4, lineSpacing: 4) { return [bar] + others }
    let h = UIHarness(size: float2(400, 400)) { stack.frame(width: 200, alignment: .topLeading) }
    XCTAssertNotNil(h.settle())
    let lines = stack.lineCount
    let was = UIContext.verifiesLayout
    let failures = UIContext.layoutVerifyFailures
    UIContext.verifiesLayout = true
    defer { UIContext.verifiesLayout = was }
    bar.setWidth(190, h.context)
    h.step()
    XCTAssertEqual(stack.lineCount, lines + 1, "the wide bar takes a line of its own")
    stack.setSpacing(0, h.context)
    stack.setLineSpacing(10, h.context)
    h.step()
    XCTAssertEqual(UIContext.layoutVerifyFailures, failures, "an incremental pass agrees with a full one")
    XCTAssertNotNil(h.settle())
    let renders = h.renders
    h.step(frames: 30)
    XCTAssertEqual(h.renders, renders, "at rest it draws nothing")
  }

  func testAComponentSetsItsSpacing() {
    let chips = WrapStackChips()
    let h = UIHarness(size: float2(300, 200)) { chips }
    let stack = h.first(WrapStack.self)!
    XCTAssertEqual(stack.lineCount, 2, "50 + 4 + 50 fits 120, a third does not")
    chips.spacing = 30
    h.step()
    XCTAssertEqual(stack.spacing, 30)
    XCTAssertEqual(stack.lineCount, 3)
  }

  func testGolden() {
    let h = UIHarness(size: float2(320, 140)) {
      WrapStack(spacing: 6, lineSpacing: 6) {
        return ["Swift", "Metal", "Shaders", "A longer suggestion", "UI", "Layout", "Wrap"].map { ToggleChip($0, isOn: $0 == "Metal") }
      }
      .frame(width: 260, alignment: .topLeading)
    }
    assertSnapshot(h.snapshot(), named: "wrap-chips-light", testCase: self)
    h.context.setTheme(.dark)
    defer { h.context.setTheme(.light) }
    h.step()
    assertSnapshot(h.snapshot(), named: "wrap-chips-dark", testCase: self)
  }
}
