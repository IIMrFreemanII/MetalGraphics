import MetalGraphicsPhysics
import XCTest
import simd

final class PedestrianTests: XCTestCase {
  func testOpposingWalkersDeflectAndRecover() throws {
    let a = Pedestrian(start: [-2, 0], velocity: [0.8, 0], radius: 0.3, mass: 80)
    let b = Pedestrian(start: [2, 0], velocity: [-0.8, 0], radius: 0.3, mass: 60)
    let w = try PedestrianWorld([a, b])
    let left = try XCTUnwrap(w.tracks[0])
    let right = try XCTUnwrap(w.tracks[1])
    XCTAssertEqual(w.encounters.count, 1)
    let t = try XCTUnwrap(w.pairs.firstIndex(of: 1))
    XCTAssertEqual(left[t].contacts, 1)
    XCTAssertLessThan(left[t].impulse.x, -40)
    XCTAssertEqual(left[t].impulse, -right[t].impulse)
    XCTAssertLessThan(w.penetration.max()!, 0.0001)
    XCTAssertGreaterThan(abs(left[300].delta.y - right[300].delta.y), 0.13)
    XCTAssertLessThan(length(left[720].delta), 0.015)
    XCTAssertLessThan(length(right[720].delta), 0.015)
  }
  func testTransferAcrossNeighborsAndSeparateFloors() throws {
    func walker(_ x: Float, _ y: Float = 0) -> Pedestrian {
      Pedestrian(start: [x, 0], velocity: .zero, level: y, radius: 0.3, mass: 70)
    }
    let clip = (0...720).map { SIMD2<Float>(min(0.15, Float($0) / 120 - 1), 0) }
    let a = Pedestrian(start: clip[0], velocity: .zero, radius: 0.30, mass: 70, path: clip)
    let w = try PedestrianWorld([a, walker(0.45), walker(1.09), walker(0.45, 4), walker(-15)])
    XCTAssertEqual(w.encounters.count, 2)
    XCTAssertNil(w.tracks[3])
    XCTAssertNil(w.tracks[4])
    let last = try XCTUnwrap(w.tracks[2])
    // Test the actual transfer. By tick 150 the first walker can
    // already have stepped around the pair and released the compression.
    let hit = try XCTUnwrap(last.firstIndex { $0.contacts > 0 })
    XCTAssertGreaterThan(last[hit].impulse.x, 0)
    XCTAssertGreaterThan(last[hit].velocity.x, 0)
    XCTAssertGreaterThan(last[hit+1].delta.x, 0)
    let momentum = w.tracks.values.reduce(SIMD2<Float>.zero) { $0 + $1[hit].impulse }
    XCTAssertLessThan(length(momentum), 0.0001)
    XCTAssertLessThan(w.penetration.max()!, 0.0001)
    XCTAssertThrowsError(
      try PedestrianWorld([
        Pedestrian(start: .zero, velocity: .zero, radius: 0.3, mass: 70, path: [.zero])
      ]))
  }
  func testCoincidentStartsAreRepeatable() throws {
    let p = Pedestrian(start: .zero, velocity: .zero, radius: 0.30, mass: 70)
    let w = try PedestrianWorld([p, p])
    let second = try PedestrianWorld([p, p])
    XCTAssertEqual(w.tracks[0]?[0].delta, second.tracks[0]?[0].delta)
    XCTAssertEqual(length(try XCTUnwrap(w.tracks[0]?[0].delta)), 0.30, accuracy: 1e-5)
  }
}
