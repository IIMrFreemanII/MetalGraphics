import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

@MainActor
final class AnimationCurveTests: XCTestCase {
  final class Box: @unchecked Sendable {
    var target: Float = 0
    var trigger = 0
    var value: Float = -1
    var time: Double = 0
    var play = ImmediateContext.Play(progress: 0, elapsed: 0, isPlaying: false)
  }

  /// `animated(_:to:animation:)` against `UIAnimation.sample` at the same elapsed times.
  private func check(_ animation: UIAnimation, file: StaticString = #filePath, line: UInt = #line) {
    let box = Box()
    let h = ImmediateHarness { ui in
      box.value = ui.animated("x", to: box.target, animation: animation)
      box.time = ui.time
    }
    h.step(frames: 3)
    XCTAssertTrue(h.isIdle, "rests at its first target", file: file, line: line)
    box.target = 10
    h.context.requestFrame()
    h.step()
    let start = box.time
    XCTAssertEqual(box.value, 0, file: file, line: line)
    for _ in 0..<240 {
      h.step()
      let expected = animation.sample(from: .zero, to: SIMD4(10, 0, 0, 0), velocity: .zero, elapsed: Float(box.time - start))
      XCTAssertEqual(box.value, expected.value.x, accuracy: 1e-4, file: file, line: line)
    }
    h.step(frames: 2)
    XCTAssertEqual(box.value, 10, accuracy: 1e-4, file: file, line: line)
    XCTAssertTrue(h.isIdle, "ends idle", file: file, line: line)
  }

  func testSpringMatchesSampler() { self.check(.spring()) }
  func testKeyframeCurveMatchesSampler() {
    self.check(.keyframes([.easeOut(0.8, duration: 0.2), .linear(0.2, duration: 0.1), .easeInOut(1, duration: 0.2)]))
  }
  func testDelayMatchesSampler() { self.check(.easeInOut(0.2).delay(0.3)) }
  func testRepeatCountMatchesSampler() { self.check(.linear(0.2).repeatCount(3)) }

  func testRepeatForeverNeverIdles() {
    let h = ImmediateHarness { ui in _ = ui.animated("x", to: ui.time < 0.1 ? 0 : 1, animation: .linear(0.1).repeatForever()) }
    h.step(frames: 30)
    XCTAssertFalse(h.isIdle)
    h.step(frames: 600)
    XCTAssertFalse(h.isIdle)
  }

  func testPlayRestsPlaysAndReplays() {
    let box = Box()
    let h = ImmediateHarness { ui in
      box.play = ui.play("p", trigger: box.trigger, animation: .linear(0.2))
    }
    h.step(frames: 3)
    XCTAssertEqual(box.play, .init(progress: 0, elapsed: 0, isPlaying: false))
    XCTAssertTrue(h.isIdle)
    for round in 1...2 {
      box.trigger = round
      h.context.requestFrame()
      h.step()
      XCTAssertTrue(box.play.isPlaying)
      XCTAssertEqual(box.play.progress, 0, accuracy: 1e-5)
      h.step(frames: 6)
      XCTAssertTrue(box.play.isPlaying)
      XCTAssertGreaterThan(box.play.progress, 0.2)
      XCTAssertLessThan(box.play.progress, 0.9)
      h.step(frames: 20)
      XCTAssertEqual(box.play.progress, 1)
      XCTAssertFalse(box.play.isPlaying)
      XCTAssertGreaterThanOrEqual(box.play.elapsed, 0.2)
      h.step(frames: 2)
      XCTAssertTrue(h.isIdle)
    }
  }

  func testPlayWithSpringOvershootsThenRestsAtOne() {
    let box = Box()
    var peak: Float = 0
    let h = ImmediateHarness { ui in box.play = ui.play("p", trigger: box.trigger, animation: .spring(response: 0.3, dampingFraction: 0.4)) }
    box.trigger = 1
    h.context.requestFrame()
    for _ in 0..<300 {
      h.step()
      peak = max(peak, box.play.progress)
    }
    XCTAssertGreaterThan(peak, 1)
    XCTAssertEqual(box.play.progress, 1)
    XCTAssertFalse(box.play.isPlaying)
  }
}
