import XCTest
import simd
@testable import MetalGraphicsEffects

final class WheelSprayTests: XCTestCase {
  private let speed: Float = 80 / 3.6

  private func wheel(at x: Float = 0, depth: Float = 3) -> WheelSpray.Wheel {
    .init(at: [x, 0, 0], ahead: [1, 0], speed: [speed, 0, 0], tread: speed, radius: 0.32, width: 0.2, depth: depth)
  }
  private func drops(at tick: Int, depth: Float = 3, wheels: Int = 1) -> [RainFall.Drop] {
    WheelSpray.drops(at: tick, wind: .zero, ground: { _ in 0 }) { t in
      (0..<wheels).map { i in
        var wheel = self.wheel(at: self.speed * Float(t) / 120, depth: depth)
        wheel.at.z = Float(i)
        return wheel
      }
    }
  }

  func testLitres() {
    XCTAssertEqual(WheelSpray.litres(wheel()), 13.33, accuracy: 0.01)
    print("MEASURED 20 cm of tyre in 3 mm at 80 km/h: \(WheelSpray.litres(wheel())) l/s")
  }

  func testNoneOnADryRoad() {
    XCTAssertEqual(drops(at: 300, depth: 0), [])
    XCTAssertEqual(drops(at: 0), [])
  }

  func testDropsFlyBehindTheWheel() {
    let all = drops(at: 300)
    XCTAssertEqual(all, drops(at: 300))
    XCTAssertGreaterThan(all.count, 500)
    let car = speed * 300 / 120
    for drop in all {
      XCTAssertGreaterThanOrEqual(drop.position.y, -1e-4)
      XCTAssertLessThan(drop.velocity.x, speed)
      XCTAssertLessThan(drop.position.x, car + 1e-3)
      XCTAssert(drop.diameter >= 0.6 && drop.diameter <= 3 && drop.shown == 1)
    }
    print("MEASURED drops in the air behind one wheel: \(all.count), as far back as \(car - all.map(\.position.x).min()!) m, up to \(all.map(\.position.y).max()!) m high")
    var asked = [Int]()
    _ = WheelSpray.drops(at: 300, wind: .zero, ground: { _ in 0 }) { asked.append($0); return [] }
    XCTAssertEqual(asked, Array(156...300))
    asked = []
    _ = WheelSpray.drops(at: 10, wind: .zero, ground: { _ in 0 }) { asked.append($0); return [] }
    XCTAssertEqual(asked, Array(1...10))
  }

  func testTheTimeForFourWheels() {
    var best = Double.infinity, count = 0
    for _ in 0..<10 {
      let start = Date()
      count = drops(at: 300, wheels: 4).count
      best = min(best, Date().timeIntervalSince(start))
    }
    print("MEASURED spray of 4 wheels at 80 km/h: \(best * 1000) ms for \(count) drops")
    XCTAssertLessThan(best, 0.003)
  }
}
