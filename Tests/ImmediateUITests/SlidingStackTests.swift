import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

@MainActor
final class SlidingStackTests: XCTestCase {
  final class Box: @unchecked Sendable { var keys = ["a", "b"] }

  /// The stack's children: layout rect and drawn offset, in order.
  private func children(_ h: ImmediateHarness) -> [(rect: float4, offset: float2)] {
    let n = h.context.nodes
    var out: [(float4, float2)] = []
    var stack = n.firstChild[0]
    while stack >= 0, n.kind[stack] != .vstack { stack = n.nextSibling[stack] }
    var c = n.firstChild[stack]
    while c >= 0 {
      out.append((n.rect[c], n.effect[c] >= 0 ? n.effects[n.effect[c]].offset : .zero))
      c = n.nextSibling[c]
    }
    return out
  }

  private func harness(_ box: Box) -> ImmediateHarness {
    ImmediateHarness(size: float2(200, 200)) { ui in
      ui.slidingStack("list", animation: .easeOut(0.2), .frame(width: 100, alignment: .topLeading)) {
        for key in box.keys {
          ui.id(key) { ui.vstack(.frame(width: 100, height: 30)) { ui.text(ImText(key)) } }
        }
      }
    }
  }

  func testInsertSlidesTheLowerChildAndSettles() {
    let box = Box()
    let h = harness(box)
    h.step(frames: 3)
    XCTAssertTrue(h.isIdle)
    XCTAssertEqual(children(h).map(\.offset), [.zero, .zero])
    let before = children(h)[0].rect.y

    box.keys = ["new", "a", "b"]
    h.context.requestFrame()
    h.step()
    var kids = children(h)
    XCTAssertEqual(kids.count, 3)
    XCTAssertEqual(kids[0].offset, .zero, "a new child does not slide")
    XCTAssertEqual(kids[1].offset.y, -30, accuracy: 0.01, "drawn where it was")
    XCTAssertEqual(kids[1].rect.y, before + 30, accuracy: 0.01, "laid out in the new place")
    XCTAssertFalse(h.isIdle)

    h.step(frames: 6)
    kids = children(h)
    XCTAssertLessThan(kids[1].offset.y, -0.01)
    XCTAssertGreaterThan(kids[1].offset.y, -29.9)

    h.step(frames: 30)
    kids = children(h)
    XCTAssertEqual(kids.map(\.offset), [.zero, .zero, .zero])
    h.step()
    XCTAssertTrue(h.isIdle)
  }

  func testHitRectIsTheNewOne() {
    let box = Box()
    let h = harness(box)
    h.step(frames: 3)
    box.keys = ["new", "a", "b"]
    h.context.requestFrame()
    h.step()
    let rect = children(h)[1].rect
    // Layout (and so hit testing) keeps the new place while it is drawn offset.
    XCTAssertEqual(rect.y, children(h)[0].rect.y + 30, accuracy: 0.01)
    XCTAssertNotEqual(children(h)[1].offset, .zero)
  }

  func testRetargetMidFlightStartsFromTheDrawnPlace() {
    let box = Box()
    let h = harness(box)
    h.step(frames: 3)
    box.keys = ["new", "a", "b"]
    h.context.requestFrame()
    h.step(frames: 6)
    let drawnY = children(h)[1].rect.y + children(h)[1].offset.y
    box.keys = ["a", "new", "b"]
    h.context.requestFrame()
    h.step()
    let kids = children(h)
    // "a" moved up 30 in layout; it begins from where it was drawn.
    XCTAssertEqual(kids[0].rect.y + kids[0].offset.y, drawnY, accuracy: 0.6)
  }
}
