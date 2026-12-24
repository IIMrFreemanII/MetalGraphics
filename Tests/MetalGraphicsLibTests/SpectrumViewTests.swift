@testable import MetalGraphicsLib
import MetalGraphicsTesting
import XCTest
import simd

/// `SpectrumStore` keeps the last columns, and `SpectrumView` draws them with the newest at the right edge.
final class SpectrumViewTests: XCTestCase {
  private let rows = 40, columns = 50
  private func store() -> SpectrumStore { SpectrumStore(rows: rows, columns: columns, seconds: 5, hertz: 100...10_000, decibels: 0...100) }
  /// Loud in one row only.
  private func column(_ row: Int, _ level: Float = 100) -> [Float] { (0..<rows).map { $0 == row ? level : -50 } }

  func testAStoreKeepsTheLastColumns() {
    let s = store()
    XCTAssertEqual(s.count, 0)
    XCTAssertNil(s.loudest)
    for n in 0..<120 { s.append(column(n % rows, 50), marks: [.init("n", hertz: Double(n))]) }
    XCTAssertEqual(s.count, columns)
    XCTAssertEqual(s.last, [.init("n", hertz: 119)])
    XCTAssertEqual(s.loudest ?? 0, 100 * pow(100, 39.0 / 39), accuracy: 1)
    var seen = [Int]()
    XCTAssertEqual(s.read(from: 0) { n, levels, marks in
      seen.append(n)
      XCTAssertEqual(marks, [.init("n", hertz: Double(n))])
      XCTAssertEqual(levels[n % 40], 127)
      XCTAssertEqual(levels[(n + 1) % 40], 0)
    }, 70..<120)
    XCTAssertEqual(seen, Array(70..<120))
    seen = []
    _ = s.read(from: 118) { n, _, _ in seen.append(n) }
    XCTAssertEqual(seen, [118, 119], "only what is new")
    s.clear()
    XCTAssertEqual(s.count, 0)
    XCTAssertEqual(s.read(from: 100) { _, _, _ in XCTFail() }, 120..<120)
    s.append(column(3))
    XCTAssertEqual(s.count, 1)
  }

  /// How many points are drawn strongly in some columns of the last picture, and their middle from the top.
  private func ink(_ h: UIHarness, _ x: Range<Int>) -> (count: Int, y: Float) {
    let image = h.snapshot(), data = image.dataProvider!.data! as Data, scale = image.width / Int(h.size.x)
    func color(_ px: Int, _ py: Int) -> SIMD3<Float> {
      let at = (py * scale + scale / 2) * image.bytesPerRow + (px * scale + scale / 2) * image.bitsPerPixel / 8
      return SIMD3(Float(data[at]), Float(data[at + 1]), Float(data[at + 2])) / 255
    }
    let back = color(2, Int(h.size.y) - 2)
    var count = 0, sum = 0
    for px in x { for py in 0..<Int(h.size.y) where simd_distance(color(px, py), back) > 0.25 { (count, sum) = (count + 1, sum + py) } }
    return (count, count > 0 ? Float(sum) / Float(count) + 0.5 : -1)
  }

  func testTheNewestIsAtTheRightAndLowIsBelow() {
    let s = store(), view = SpectrumView("Sound", s)
    let h = UIHarness(size: SIMD2(200, 120)) { view.frame(width: 200, height: 120) }
    h.settle()
    // Low for a while, then high: over the end of the ring too.
    for _ in 0..<60 { s.append(column(5)) }
    for _ in 0..<10 { s.append(column(30)) }
    h.settle()
    let old = ink(h, 100..<150), new = ink(h, 170..<198)
    XCTAssertGreaterThan(old.count, 100)
    XCTAssertEqual(old.y, 120 * (1 - 5.5 / 40), accuracy: 3)
    XCTAssertGreaterThan(new.count, 50)
    XCTAssertEqual(new.y, 120 * (1 - 30.5 / 40), accuracy: 3)
    XCTAssertEqual(view.height(1000), 0.5, accuracy: 1e-6)
  }

  /// Its ground and the lines at 100 Hz, 1 and 10 kHz go from edge to edge.
  func testItsGroundAndItsLinesGoAllTheWay() {
    let s = store(), view = SpectrumView("Sound", s)
    let h = UIHarness(size: SIMD2(200, 120)) { view.frame(width: 200, height: 120).background(.destructive) }
    s.append([Float](repeating: 0, count: 40))
    h.settle()
    let image = h.snapshot(), data = image.dataProvider!.data! as Data, scale = image.width / 200
    func color(_ x: Int, _ y: Int) -> [UInt8] {
      let at = y * image.bytesPerRow + (x * scale + scale / 2) * image.bitsPerPixel / 8
      return [data[at], data[at + 1], data[at + 2]]
    }
    let ground = color(100, 20 * scale)
    for (x, y) in [(1, 1), (198, 1), (1, 118), (198, 118)] { XCTAssertEqual(color(x, y * scale), ground, "\(x), \(y)") }
    // Where the line at 1 kHz is, at both sides alike.
    let rows = (55 * scale..<65 * scale).filter { color(60, $0) != ground }
    XCTAssertFalse(rows.isEmpty)
    for y in rows { XCTAssertEqual(color(190, y), color(60, y)) }
  }

  func testItDrawsOnlyWhenAColumnComes() {
    let s = store()
    let h = UIHarness(size: SIMD2(200, 120)) { SpectrumView("Sound", s).frame(width: 200, height: 120) }
    s.append(column(5), marks: [.init("Firing", hertz: 400)])
    h.settle()
    let before = h.renders
    h.step(frames: 30)
    XCTAssertEqual(h.renders, before, "idle")
    s.append(column(6), marks: [.init("Firing", hertz: 420)])
    h.settle()
    XCTAssertGreaterThan(h.renders, before)
  }

  func testAColumnFromAnotherThreadArrives() {
    let s = store(), view = SpectrumView("Sound", s)
    let h = UIHarness(size: SIMD2(200, 120)) { view.frame(width: 200, height: 120) }
    h.settle()
    let before = h.renders, done = expectation(description: "added")
    DispatchQueue.global().async {
      s.append((0..<40).map { Float($0) })
      // After what the store has posted to the window's thread, which is this one.
      DispatchQueue.main.async { done.fulfill() }
    }
    wait(for: [done], timeout: 5)
    h.settle()
    XCTAssertGreaterThan(h.renders, before)
  }
}
