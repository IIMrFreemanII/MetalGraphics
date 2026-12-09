import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

@MainActor
final class KeyframeTests: XCTestCase {
  nonisolated static let shake = UIKeyframes(offset: [
    .linear(float2(-8, 0), duration: 0.1),
    .linear(float2(8, 0), duration: 0.1),
    .linear(.zero, duration: 0.1),
  ])

  final class Box: @unchecked Sendable {
    var trigger = 0
    var values = ImmediateContext.KeyframeValues.rest
    var time: Double = 0
  }

  func testShakeHitsItsKeyframesAndRests() {
    let box = Box()
    let h = ImmediateHarness { ui in
      box.values = ui.keyframes("shake", trigger: box.trigger, Self.shake)
      box.time = ui.time
    }
    h.step(frames: 3)
    XCTAssertEqual(box.values, .rest)
    XCTAssertTrue(h.isIdle)
    box.trigger = 1
    h.context.requestFrame()
    h.step()
    let start = box.time
    XCTAssertFalse(h.isIdle)
    var sawFirst = false, sawSecond = false
    for _ in 0..<40 {
      h.step()
      let t = Float(box.time - start)
      let sample = UIAnimation.sample(Self.shake.offset, start: .zero, t: t).value
      XCTAssertEqual(box.values.offset.x, sample.x, accuracy: 1e-4)
      XCTAssertEqual(box.values.opacity, 1)
      XCTAssertEqual(box.values.scale, 1)
      if abs(t - 0.1) < 0.009 { XCTAssertEqual(box.values.offset.x, -8, accuracy: 0.6); sawFirst = true }
      if abs(t - 0.2) < 0.009 { XCTAssertEqual(box.values.offset.x, 8, accuracy: 0.6); sawSecond = true }
    }
    XCTAssertTrue(sawFirst && sawSecond)
    XCTAssertEqual(box.values.offset, .zero)
    XCTAssertTrue(h.isIdle)
  }

  func testHoldsLastValueAndReplays() {
    let box = Box()
    let keys = UIKeyframes(opacity: [.linear(0.3, duration: 0.1)], scale: [.linear(2, duration: 0.2)])
    let h = ImmediateHarness { ui in box.values = ui.keyframes("k", trigger: box.trigger, keys) }
    box.trigger = 1
    h.context.requestFrame()
    h.step(frames: 40)
    XCTAssertEqual(box.values, .init(opacity: 0.3, offset: .zero, scale: 2))
    XCTAssertTrue(h.isIdle)
    box.trigger = 2
    h.context.requestFrame()
    h.step()
    XCTAssertEqual(box.values.opacity, 1, accuracy: 1e-4, "replays from rest")
    XCTAssertEqual(box.values.scale, 1, accuracy: 1e-4)
  }
}
