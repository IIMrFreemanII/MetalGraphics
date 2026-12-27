#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsHair

final class HairStrandsTests: XCTestCase {
  func testHairsKeepTheirPointsAndGetOneMoreAtEachEnd() throws {
    let a: [SIMD4<Float>] = [[0, 0, 0, 4e-5], [0, 1, 0, 3e-5], [0, 3, 0, 2e-5]], b = a.map { $0 + [1, 0, 0, 0] }
    let hairs = try HairStrands(a + b, perHair: 3)
    XCTAssertEqual(hairs.count, 2)
    XCTAssertEqual(hairs.hair(0), a)
    XCTAssertEqual(hairs.hair(1), b)
    XCTAssertEqual(hairs.low, [0, 0, 0])
    XCTAssertEqual(hairs.high, [1, 3, 0])
    hairs.read {
      XCTAssertEqual($0.count, 10)
      XCTAssertEqual($0[0], [0, -1, 0, 4e-5])
      XCTAssertEqual($0[4], [0, 5, 0, 2e-5])
    }
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("There is no GPU.") }
    let before = hairs.read { Array($0) }
    XCTAssertEqual(try hairs.buffer(on: device).length, 160)
    XCTAssertEqual(hairs.read { Array($0) }, before)
  }

  func testOnlyWholeHairsOfSoundPointsAreTaken() {
    let one: [SIMD4<Float>] = [[0, 0, 0, 4e-5], [0, 1, 0, 4e-5]]
    XCTAssertThrowsError(try HairStrands([], perHair: 2))
    XCTAssertThrowsError(try HairStrands(one, perHair: 1))
    XCTAssertThrowsError(try HairStrands(one, perHair: 3))
    XCTAssertThrowsError(try HairStrands([one[0], [.nan, 0, 0, 4e-5]], perHair: 2))
    XCTAssertThrowsError(try HairStrands([one[0], [0, 1, 0, 0]], perHair: 2))
    XCTAssertThrowsError(try HairStrands([one[0], [0, 1, 0, 0.1]], perHair: 2))
  }

  func testMemoryComesBackOnceNobodyShowsTheHair() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("There is no GPU.") }
    let buffer = try XCTUnwrap(device.makeBuffer(length: 64, options: .storageModeShared))
    let back = expectation(description: "released")
    var hairs: HairStrands? = HairStrands(buffer: buffer, count: 1, points: 2, low: .zero, high: .one) { _ in back.fulfill() }
    XCTAssertEqual(hairs?.count, 1)
    hairs = nil
    wait(for: [back], timeout: 1)
  }

  func testLooksAreChecked() throws {
    try HairLook.brown.validate()
    try HairLook.blond.validate()
    XCTAssertThrowsError(try HairLook(melanin: 2).validate())
    XCTAssertThrowsError(try HairLook(roughness: 0).validate())
    XCTAssertThrowsError(try HairLook(dye: [1, 2, 0]).validate())
    // White hair takes nothing, and more melanin takes more of every colour, most of blue.
    XCTAssertEqual(HairLook(melanin: 0).melaninAbsorption, .zero)
    let brown = HairLook.brown.melaninAbsorption, blond = HairLook.blond.melaninAbsorption
    XCTAssertTrue(all(brown .> blond))
    XCTAssertGreaterThan(brown.z, brown.x)
    XCTAssertEqual(HairLook(dye: [1, 1, 1]).dyeAbsorption, .zero)
  }
}
