import XCTest

@testable import MetalGraphicsSound

final class AirTests: XCTestCase {
  /// At 340 m/s a sound needs 2.9 ms for a metre.
  func testSpeed() { XCTAssertEqual(1 / Air.speed, 0.00294, accuracy: 1e-5) }
}
