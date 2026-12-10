import XCTest
@testable import ProfilerModel

final class ProfilerModelPlaceholderTests: XCTestCase {
  func testVersion() { XCTAssertEqual(ProfilerModelVersion.version, 1) }
}
