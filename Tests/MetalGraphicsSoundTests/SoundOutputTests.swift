import Foundation
import XCTest

@testable import MetalGraphicsSound

/// Silent output only: no device is touched.
final class SoundOutputTests: XCTestCase {
  private let piece = [[Float]](repeating: [Float](repeating: 0, count: 512), count: 2)
  private var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

  func testSamplesAreTakenInTime() throws {
    let out = SoundOutput(silent: true)
    var put = 0
    func fill() {
      while out.waiting <= (1 << 14) - 512 {
        out.put(piece)
        put += 512
      }
    }
    fill()
    let begun = now
    try out.start()
    while now - begun < 0.5 {
      Thread.sleep(forTimeInterval: 0.002)
      fill()
    }
    let taken = put - out.waiting, long = now - begun, gaps = out.gaps
    out.stop()
    measured("output: \(Double(taken) / long) samples a second over \(long) s, gaps while fed \(gaps)")
    XCTAssertEqual(Double(taken) / long, 48_000, accuracy: 2400)
    XCTAssertLessThan(gaps, 5)
  }

  func testGapsAreCountedWhenItRunsDry() throws {
    let out = SoundOutput(silent: true)
    XCTAssertEqual(out.gaps, 0)
    out.put(piece)
    XCTAssertEqual(out.waiting, 512)
    try out.start()
    XCTAssertTrue(out.runs)
    Thread.sleep(forTimeInterval: 0.2)
    out.stop()
    measured("output dry: \(out.gaps) gaps, \(out.waiting) waiting")
    XCTAssertGreaterThan(out.gaps, 0)
    XCTAssertEqual(out.waiting, 0)
  }

  func testStopLeavesTheRestWaiting() throws {
    let out = SoundOutput(silent: true)
    for _ in 0..<30 { out.put(piece) }
    Thread.sleep(forTimeInterval: 0.05)
    XCTAssertEqual(out.waiting, 15_360, "nothing is taken before it starts")
    try out.start()
    Thread.sleep(forTimeInterval: 0.05)
    out.stop()
    XCTAssertFalse(out.runs)
    Thread.sleep(forTimeInterval: 0.05)
    let left = out.waiting
    Thread.sleep(forTimeInterval: 0.2)
    measured("output stop: \(left) waiting, later \(out.waiting)")
    XCTAssertGreaterThan(left, 0)
    XCTAssertEqual(out.waiting, left)
  }
}
