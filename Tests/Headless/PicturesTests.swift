import Foundation
import MetalGraphicsRendering
import XCTest

/// Pictures without the system's libraries for them.
final class PicturesTests: XCTestCase {
  func testADrawnPictureIsReadAsItWas() throws {
    var bytes = [UInt8]()
    for i in 0..<32 { bytes += [UInt8(i * 8), 0, UInt8(255 - i), 9] }
    let picture = try SceneImage(file: SceneImage.png(width: 8, height: 4, grey: false, bytes: bytes), as: .color)
    XCTAssertEqual([picture.width, picture.height], [8, 4])
    XCTAssertThrowsError(try SceneImage.png(width: 8, height: 4, grey: true, bytes: bytes))
  }

  func testLettersAreAsLongAsOnAMac() throws {
    // By HelveticaNeue-CondensedBold there: 376 and 318 pixels.
    let name = try SceneImage.lettering("CAFE RACER", rows: 128), again = try SceneImage.lettering("CAFE RACER", rows: 128)
    XCTAssertEqual(name.id, again.id)
    XCTAssertEqual(name.height, 128)
    XCTAssertGreaterThan(name.width, 3 * 128)
    XCTAssertThrowsError(try SceneImage.lettering("  "))
    XCTAssertThrowsError(try SceneImage.lettering("A", rows: 3))
  }
}
