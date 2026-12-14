import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

final class TendonTests: XCTestCase {
  func track(
    _ load: Float, _ a: Float, _ b: Float, _ r: Float = 0.037, _ passive: Float = 0.55,
    _ impulse: Float = 0
  ) throws -> ElbowTrack {
    let p = try TendonPair(
      upper: 0.305, lower: 0.335, handLoad: load, radius: r, force: 620, passive: passive)
    return try ElbowTrack(p, start: 0.94, excitation: [a, b], impulse: impulse, tick: 300)
  }
  func testExcitationAndLoad() throws {
    for (load, a, b) in [
      (0.2, 0.56, 0.18), (0.9, 0.56, 0.18), (2.5, 0.56, 0.18), (3.5, 0.56, 0.18), (0.9, 0.18, 0.56),
      (0.9, 0.45, 0.28),
    ] as [(Float, Float, Float)] {
      var live = try track(load, a, b)
      var metal = live
      try metal.prepareMetal()
      var delta: Float = 0
      for i in 0...720 {
        let s = live.sample(i)
        let g = metal.sample(i)
        delta = max(delta, abs(s.angle - g.angle), abs(s.speed - g.speed))
      }
      let e = live.sample(720)
      print("Tendon", load, a, b, e.angle, live.pair.torque(e), live.pair.bulge(e), delta)
      XCTAssertLessThan(delta, 0.0001)
    }
    var slack = try track(1, 0, 0, 0.037, 0)
    for t in 0...720 { XCTAssertEqual(slack.pair.torque(slack.sample(t)), 0) }
    var light = try track(0.2, 0.56, 0.18)
    var heavy = try track(3.5, 0.56, 0.18)
    var reverse = try track(0.2, 0.18, 0.56)
    XCTAssertGreaterThan(light.sample(720).angle, heavy.sample(720).angle + 0.2)
    XCTAssertLessThan(reverse.sample(720).angle, 0.1)
    var rerouted = try track(0.2, 0.56, 0.18, 0.02)
    XCTAssertNotEqual(light.sample(32).angle, rerouted.sample(32).angle)
  }
  func testResistance() throws {
    func excursion(_ activation: Float) throws -> Float {
      var base = try track(0.2, activation + 0.11, activation)
      var pushed = try track(0.2, activation + 0.11, activation, 0.037, 0.55, 0.22)
      var peak: Float = 0
      for t in 300...390 { peak = max(peak, abs(pushed.sample(t).angle - base.sample(t).angle)) }
      return peak
    }
    let low = try excursion(0.09)
    let high = try excursion(0.76)
    print("Resistance", low, high)
    XCTAssertLessThan(high, low)
  }
}
