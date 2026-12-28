#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

final class VesselTests: XCTestCase {
  /// A box that is open at the top, 0.2 m wide and 0.24 m high outside, with walls and a floor of 0.02 m: it holds 0.16 · 0.16 · 0.22 m³.
  static func cup() -> (positions: [SIMD3<Float>], indices: [UInt32]) {
    var positions = [SIMD3<Float>](), indices = [UInt32]()
    func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
      let n = UInt32(positions.count)
      positions += [a, b, c, d]
      indices += [n, n + 1, n + 2, n, n + 2, n + 3]
    }
    let round: [SIMD2<Float>] = [[-1, -1], [-1, 1], [1, 1], [1, -1]]
    func corner(_ i: Int, _ w: Float, _ y: Float) -> SIMD3<Float> { [round[i % 4].x * w, y, round[i % 4].y * w] }
    for i in 0..<4 {
      quad(corner(i, 0.1, -0.12), corner(i + 1, 0.1, -0.12), corner(i + 1, 0.1, 0.12), corner(i, 0.1, 0.12))
      quad(corner(i, 0.08, 0.12), corner(i + 1, 0.08, 0.12), corner(i + 1, 0.08, -0.1), corner(i, 0.08, -0.1))
      quad(corner(i, 0.1, 0.12), corner(i + 1, 0.1, 0.12), corner(i + 1, 0.08, 0.12), corner(i, 0.08, 0.12))
    }
    quad(corner(3, 0.1, -0.12), corner(2, 0.1, -0.12), corner(1, 0.1, -0.12), corner(0, 0.1, -0.12))
    quad(corner(0, 0.08, -0.1), corner(1, 0.08, -0.1), corner(2, 0.08, -0.1), corner(3, 0.08, -0.1))
    return (positions, indices)
  }
  private func field(_ cell: Float) throws -> SolidField {
    let cup = Self.cup()
    return try SolidField(positions: cup.positions, indices: cup.indices, cell: cell)
  }

  func testACupHoldsWhatItHas() throws {
    let field = try field(0.004), whole: Float = 0.16 * 0.16 * 0.22
    for level: Float in [1, 0.5, 0.25] {
      let water = try XCTUnwrap(field.held(level: level))
      XCTAssertEqual(water.volume, level * whole, accuracy: 0.03 * whole, "level \(level)")
      let top = -0.1 + 0.22 * level
      XCTAssertLessThan(water.distance([0, top - 0.006, 0]), 0)
      XCTAssertGreaterThan(water.distance([0, top + 0.006, 0]), 0)
      // It reaches the walls, and not through them.
      XCTAssertLessThan(water.distance([0.078, -0.09, 0.03]), 0)
      XCTAssertGreaterThan(water.distance([0.102, -0.09, 0.03]), 0)
      XCTAssertGreaterThan(water.distance([0.03, -0.122, 0.03]), 0)
    }
  }
  /// The surface stays level, and at the brim the water is as deep as the lower side lets it be.
  func testOneThatLeansHoldsLess() throws {
    let field = try field(0.004), whole: Float = 0.16 * 0.16 * 0.22
    for degrees: Float in [15, 30] {
      let a = degrees * .pi / 180, water = try XCTUnwrap(field.held(up: [sin(a), cos(a), 0])), wanted = 0.16 * 0.16 * (0.22 - 0.08 * tan(a))
      XCTAssertEqual(water.volume, wanted, accuracy: 0.03 * whole, "\(degrees)°")
    }
  }
  func testWhatHoldsNothing() throws {
    let field = try field(0.006)
    XCTAssertNil(field.held(up: [0, -1, 0]), "upside down")
    XCTAssertNil(field.held(up: [1, 0, 0]), "on its side")
    XCTAssertNil(field.held(level: 0))
  }
  /// What was poured in stays there and comes to rest, though the walls go across the cells.
  func testItStaysInTheCup() throws {
    guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    let field = try field(0.005), water = try XCTUnwrap(field.held(level: 0.8)), at = SIMD3<Float>(0.01, 0.12, -0.02), turn = simd_quatf(angle: 0.2, axis: [0, 1, 0])
    let cup = AirObstacle(shape: .field(field), position: at, rotation: turn)
    let solver = try WaterSolver(WaterBox(size: [0.4, 0.4, 0.4], cell: 0.01), on: device)
    try solver.fill([WaterFill(shape: .field(water), position: at, rotation: turn)], obstacles: [cup])
    let start = try solver.state().particles
    XCTAssertEqual(Float(start) * solver.box.cell * solver.box.cell * solver.box.cell / 8, water.volume, accuracy: 0.05 * water.volume)
    for _ in 0..<180 { try solver.step(WaterSolver.tick, WaterInput(obstacles: [cup])) }
    let read = try solver.picture().read(), spots = read.map(\.position), back = turn.inverse
    let inside = spots.count { let p = back.act($0 - at); return abs(p.x) < 0.085 && abs(p.z) < 0.085 && p.y > -0.105 }
    let top = spots.map { ($0 - at).y }.sorted()[spots.count * 98 / 100]
    let speed = (read.reduce(0) { $0 + simd_length_squared($1.velocity) } / Float(read.count)).squareRoot()
    print("MEASURED \(inside) of \(start) particles are in the cup, which is full up to \(top) m, wanted \(-0.1 + 0.22 * 0.8), and go \(speed) m/s")
    XCTAssertGreaterThan(Float(inside), 0.995 * Float(start))
    XCTAssertEqual(top, -0.1 + 0.22 * 0.8, accuracy: 0.012)
    XCTAssertLessThan(speed, 0.01)
  }

  /// The form of a thing around another middle, and where it is a moment later.
  func testMovedForm() throws {
    let cup = try SolidField(positions: Self.cup().positions, indices: Self.cup().indices, cell: 0.004), way = SIMD3<Float>(0.01, -0.03, 0.02), moved = cup.moved(by: way)
    for p in [SIMD3<Float>(0.02, 0.01, 0), [0.05, 0.03, -0.01], .zero] { XCTAssertEqual(moved.distance(p + way), cup.distance(p), accuracy: 1e-5) }
    XCTAssertEqual(moved.volume, cup.volume)
    XCTAssertNotEqual(moved, cup)
    XCTAssertGreaterThanOrEqual(moved.reach + 1e-5, simd_length(way) - cup.reach)
    let ball = AirObstacle(shape: .sphere(radius: 0.1), position: [1, 0, 0], velocity: [0, 2, 0], spin: [0, .pi, 0]), next = ball.after(0.5)
    XCTAssertEqual(next.position, [1, 1, 0])
    XCTAssertLessThan(simd_length(next.rotation.act([1, 0, 0]) - [0, 0, -1]), 1e-5)
    XCTAssertEqual(ball.after(0), ball)
  }
}
