import Compression
import Foundation
@testable import MetalGraphicsRendering
import XCTest

final class PackedDataTests: XCTestCase {
  func testWhatIsPackedComesBackAndTheSystemReadsIt() throws {
    let long = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 / 7 ^ $0 >> 9) }), noise = Data((0..<100_000).map { _ in UInt8.random(in: 0...255) })
    for data in [long, noise, Data([1])] {
      XCTAssertEqual(try data.packed().unpacked(), data)
      // What a file already has was packed by the system, and other programs read it so.
      XCTAssertEqual(try ((data as NSData).compressed(using: .lzfse) as Data).unpacked(), data)
      XCTAssertEqual(try (data.packed() as NSData).decompressed(using: .lzfse) as Data, data)
      XCTAssertEqual(try ((data as NSData).compressed(using: .lzma) as Data).unpacked(COMPRESSION_LZMA), data)
    }
    XCTAssertLessThan(try long.packed().count, long.count / 4)
  }

  func testDamagedDataIsRefused() throws {
    for algorithm in [COMPRESSION_LZFSE, COMPRESSION_LZMA] {
      XCTAssertThrowsError(try Data([9, 9, 9, 9, 9, 9]).unpacked(algorithm))
      XCTAssertThrowsError(try Data().unpacked(algorithm))
    }
  }
}
