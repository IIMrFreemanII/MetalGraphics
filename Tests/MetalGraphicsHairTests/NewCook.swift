import Metal
import XCTest
@testable import MetalGraphicsHair

extension GroomCook {
  static func new() throws -> GroomCook { try GroomCook(on: XCTUnwrap(MTLCreateSystemDefaultDevice())) }
}
