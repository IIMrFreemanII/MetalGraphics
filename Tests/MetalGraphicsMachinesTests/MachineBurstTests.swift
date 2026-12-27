import XCTest
import simd

@testable import MetalGraphicsMachines

/// How something that goes off throws what lies around it.
final class MachineBurstTests: XCTestCase {
  private typealias Q = simd_quatd
  private static let still = Q(ix: 0, iy: 0, iz: 0, r: 1)
  private let burst = MachineBurst(time: 0.5, place: .zero, speed: 20, reach: 8)
  /// How fast a crate as wide as `size` gets, with its near side `gap` away.
  private func speed(_ mass: Double, gap: Double, size: Double = 0.5, of burst: MachineBurst? = nil) -> Double {
    (burst ?? self.burst).knock(mass: mass, at: [gap + size / 2, 0, 0], turn: Self.still, half: V3(repeating: size / 2)).map { simd_length($0.impulse) / mass } ?? 0
  }

  func testLightThingsBesideItGetItsSpeedAndHeavyOnesLess() {
    XCTAssertEqual(speed(0.001, gap: 0), 20, accuracy: 0.01)
    // As much behind each square metre as `load` says.
    XCTAssertEqual(speed(0.25 * MachineBurst.load, gap: 0), 10, accuracy: 1e-9)
    XCTAssertEqual(speed(0.25 * MachineBurst.load * 9, gap: 0), 2, accuracy: 1e-9)
    XCTAssertEqual(speed(10, gap: 1, of: .init(time: 0, place: .zero, speed: 40, reach: 8)), 2 * speed(10, gap: 1), accuracy: 1e-9)
  }

  func testItFadesToNothingAtItsReach() {
    let speeds = stride(from: 0.0, through: 7.9, by: 0.1).map { speed(10, gap: $0) }
    XCTAssertEqual(speeds, speeds.sorted(by: >))
    XCTAssertEqual(speed(10, gap: 4), speed(10, gap: 0) / 4, accuracy: 1e-9)
    XCTAssertLessThan(speed(10, gap: 7.99), 0.001)
    XCTAssertEqual(speed(10, gap: 8), 0)
    // Of something large, its near side counts.
    XCTAssertGreaterThan(speed(10, gap: 7, size: 6), 0)
    XCTAssertEqual(speed(10, gap: 1, of: .init(time: 0, place: .zero, speed: 0, reach: 8)), 0)
  }

  /// Away from it and up, the same to all sides, and hit on the side that it shows.
  func testItThrowsAwayAndUpAndMakesThingsTumble() throws {
    for angle in stride(from: 0.0, to: 6, by: 0.7) {
      let q = Q(angle: angle, axis: [0, 1, 0]), half = V3(0.2, 0.3, 0.4)
      let hit = try XCTUnwrap(burst.knock(mass: 10, at: q.act([3, 0.3, 0]), turn: q, half: half)), way = q.inverse.act(hit.impulse) / 10
      XCTAssertEqual(way.z, 0, accuracy: 1e-9)
      XCTAssertGreaterThan(way.x, 2)
      XCTAssertEqual(way.y / way.x, 0.35 + 0.1, accuracy: 0.05)
      XCTAssertEqual(simd_length(way), 6.7, accuracy: 0.05)
      let lever = q.inverse.act(hit.at) - [3, 0.3, 0], spin = simd_cross(lever, way)
      XCTAssertLessThan(lever.x, 0, "on its near side")
      XCTAssertLessThan(spin.z, 0, "its top leans away")
      XCTAssertEqual(simd_length(SIMD2(spin.x, spin.y)), 0, accuracy: 1e-9)
    }
    // Under it, and in the middle of it.
    XCTAssertGreaterThan(try XCTUnwrap(burst.knock(mass: 1, at: .zero, turn: Self.still, half: V3(repeating: 0.2))).impulse.y, 10)
    XCTAssertTrue(try XCTUnwrap(MachineBurst(time: 0, place: [0, 1, 0], speed: 20, reach: 8).knock(mass: 1, at: .zero, turn: Self.still, half: V3(repeating: 0.2))).impulse.y < 0)
  }

  /// A splinter spins, but not so that it blurs.
  func testNothingSpinsTooFast() throws {
    let half = V3(0.004, 0.15, 0.01), mass = 0.007, turn = Q(angle: 0.7, axis: simd_normalize([1, 2, 3])), at = V3(1, 0.1, 0.2)
    let hit = try XCTUnwrap(burst.knock(mass: mass, at: at, turn: turn, half: half)), s = half * half
    let inertia = mass / 3 * V3(s.y + s.z, s.x + s.z, s.x + s.y)
    let spin = simd_length(turn.inverse.act(simd_cross(hit.at - at, hit.impulse)) / inertia)
    XCTAssertGreaterThan(spin, 0.5)
    XCTAssertLessThanOrEqual(spin, MachineBurst.spin + 1e-9)
  }

  /// A ball fills its box less, and is thrown a little less for it.
  func testABallShowsItsDisc() throws {
    let half = V3(repeating: 0.25)
    let ball = try XCTUnwrap(burst.knock(mass: 10, at: [2, 0, 0], turn: Self.still, half: half, isRound: true)), box = try XCTUnwrap(burst.knock(mass: 10, at: [2, 0, 0], turn: Self.still, half: half))
    let a = 0.25 * MachineBurst.load, b = a * .pi / 4
    XCTAssertEqual(simd_length(ball.impulse) / simd_length(box.impulse), b / (b + 10) * (a + 10) / a, accuracy: 1e-9)
  }

  /// What stands on the ground flies from where it is at that moment, comes down again and rests; what is out of reach sleeps on.
  func testLooseThingsFlyApart() throws {
    let crate = LooseSolverTests.box([0.5, 0.5, 0.5])
    func run(_ time: Double) throws -> [V3] {
      let ground = try GroundPlan(MachineChassis(mass: 1, center: .zero, inertia: M3(1), corners: []), up: [0, 1, 0], controls: 0)
      let things = [
        MachineLoose("right", .hull(crate), at: [2, 0.25, 0], mass: 19), MachineLoose("left", .hull(crate), at: [-2, 0.25, 0], mass: 19),
        MachineLoose("heavy", .hull(crate), at: [0, 0.25, 2], mass: 300), MachineLoose("ball", .ball(center: .zero, radius: 0.25), at: [0, 0.25, -2], mass: 5),
        MachineLoose("far", .hull(crate), at: [12, 0.25, 0], mass: 19), MachineLoose("falling", .hull(crate), at: [4, 5, 4], mass: 19),
      ]
      let loose = try LooseSolver(things, bursts: [.init(time: time, place: .zero, speed: 20, reach: 8)], solids: [], ground: ground, gravity: [0, -9.81, 0])
      loose.weigh(1e9, .zero, M3(diagonal: V3(repeating: 1e9)))
      for _ in 0..<720 {
        loose.begin(1 / 120.0)
        for _ in 0..<16 {
          loose.act(1 / 1920.0) { _ in .init() }
          loose.advance(1 / 1920.0)
        }
      }
      XCTAssertTrue(loose.sleeps(4))
      return loose.read().map(\.position)
    }
    let end = try run(1), late = try run(0.2)
    XCTAssertGreaterThan(end[0].x, 3)
    XCTAssertEqual(end[0].x, -end[1].x, accuracy: 0.3)
    XCTAssertLessThan(simd_distance(end[2], [0, 0.25, 2]), 0.6 * (end[0].x - 2))
    XCTAssertGreaterThan(simd_distance(end[3], [0, 0.25, -2]), 2)
    XCTAssertLessThan(simd_distance(end[4], [12, 0.25, 0]), 0.01)
    XCTAssertTrue(end.allSatisfy { $0.y > 0.2 && $0.y < 0.6 }, "\(end)")
    // One that is in the air at one time and has landed at the other flies elsewhere.
    XCTAssertGreaterThan(simd_distance(end[5], late[5]), 0.1)
  }
}
