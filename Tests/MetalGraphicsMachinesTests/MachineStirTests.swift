import XCTest
import simd

@testable import MetalGraphicsMachines

/// What a machine does to the air around it: where a car's frame and wheels are and how they go, in its own ground's space and in a scene's.
final class MachineStirTests: XCTestCase {
  /// The car of `WetRoadTests`, which drives along x, with a box for its frame.
  private func rolling(_ speed: Double) throws -> MachineRun {
    var model = WetRoadTests.car(speed: [speed, 0, 0]), corners = [SIMD3<Double>]()
    for x in [-2.6, 0.3] { for y in [0.2, 0.9] { for z in [-0.5, 0.5] { corners.append(SIMD3<Double>(x, y, z)) } } }
    model.chassis!.solids = [corners]
    return try MachineRun(model)
  }

  func testTheFrameAndTheWheelsGoWithTheCar() throws {
    let run = try rolling(10), reading = run.reading(at: 60).reading, begins = try XCTUnwrap(run.stir(at: 0))
    let stir = try XCTUnwrap(run.stir(at: 60)), car = SIMD3<Float>(reading.vehicle!.speed)
    XCTAssertEqual(stir.bodies.count, 5)
    XCTAssertEqual(simd_distance(stir.speed, car), 0, accuracy: 0.01)
    guard case .box(let half) = stir.bodies[0].form else { return XCTFail("the frame is no box") }
    XCTAssertEqual(simd_distance(half, [1.45, 0.35, 0.5]), 0, accuracy: 1e-5)
    let went = stir.bodies[0].place - begins.bodies[0].place
    XCTAssertEqual(went.x, 5, accuracy: 0.1)
    for (wheel, before) in zip(stir.bodies[1...], begins.bodies[1...]) {
      guard case .wheel(let radius, let half) = wheel.form else { return XCTFail("a wheel is no wheel") }
      XCTAssertEqual(radius, 0.289, accuracy: 1e-5)
      XCTAssertGreaterThan(half, 0.03)
      XCTAssertEqual(wheel.place.x - before.place.x, 5, accuracy: 0.1)
      XCTAssertEqual(wheel.place.y, radius, accuracy: 0.03)
      XCTAssertEqual(abs(wheel.turn.act([0, 1, 0]).z), 1, accuracy: 0.01, "it turns around its axle")
      // It rolls: where it meets the road it stands still.
      let below = wheel.speed + simd_cross(wheel.spin, [0, -radius, 0])
      XCTAssertEqual(simd_length(below), 0, accuracy: 0.3, "\(wheel)")
    }
  }

  func testItTellsHowWetItsRoadIs() throws {
    let wet = try MachineRun(WetRoadTests.car(speed: [10, 0, 0], depth: 3)), dry = try rolling(10)
    for run in [wet, dry] { _ = run.reading(at: 4) }
    XCTAssertEqual(wet.stir(at: 4, bodies: false)?.water, .init(depth: 3, width: 0.165))
    XCTAssertNil(try XCTUnwrap(dry.stir(at: 4)).water)
  }

  func testItKnowsNothingOfTicksToComeAndAskingChangesNothing() throws {
    let asked = try rolling(10), left = try rolling(10)
    XCTAssertNil(asked.stir(at: 1))
    XCTAssertNil(asked.stir(at: -1))
    for tick in 1...90 {
      _ = asked.reading(at: tick)
      XCTAssertNotNil(asked.stir(at: tick / 2))
      XCTAssertEqual(asked.stir(at: tick, bodies: false)?.bodies, [])
    }
    XCTAssertEqual(asked.reading(at: 90).reading, left.reading(at: 90).reading)
    XCTAssertEqual(asked.stir(at: 40), left.stir(at: 40), "the same however one gets there")
  }

  func testInASceneItIsWhereItsGroundIs() {
    let quarter = simd_quatf(angle: .pi / 2, axis: [0, 1, 0])
    var m = simd_float4x4(quarter) * 2
    m.columns.3 = [10, 1, 0, 1]
    var stir = MachineStir()
    stir.bodies = [.init(form: .box(half: [1, 2, 3]), place: [1, 0, 0], speed: [3, 0, 0], turn: simd_quatf(angle: 0.3, axis: [0, 1, 0]), spin: [0, 0, 5]),
                   .init(form: .wheel(radius: 0.3, half: 0.1), place: .zero, speed: .zero, turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), spin: .zero)]
    stir.scuffs = [Scuff(at: [0, 0, 1], burns: 700, ahead: [1, 0], slides: [0, 4]), .air]
    stir.speed = [3, 0, 0]
    stir.jet = .init(place: [0, 0.5, 0], speed: [3, 0, 0], way: [1, 0, 0], radius: 0.02, grams: 0.4)
    stir.water = .init(depth: 3, width: 0.165)
    let there = stir.placed(by: m)
    func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ what: String) { XCTAssertEqual(simd_distance(a, b), 0, accuracy: 1e-5, "\(what): \(a)") }
    near(there.speed, [0, 0, -6], "speed")
    XCTAssertEqual(there.water, .init(depth: 3, width: 0.33))
    XCTAssertEqual(there.bodies.map(\.form), [.box(half: [2, 4, 6]), .wheel(radius: 0.6, half: 0.2)])
    near(there.bodies[0].place, [10, 1, -2], "place")
    near(there.bodies[0].spin, [5, 0, 0], "turning is as fast at any size")
    XCTAssertEqual(there.bodies[0].turn.angle, .pi / 2 + 0.3, accuracy: 1e-5)
    near(there.scuffs[0].at, [12, 1, 0], "scuff")
    XCTAssertEqual(there.scuffs[0].burns, 700)
    XCTAssertEqual(simd_distance(there.scuffs[0].slides, [8, 0]), 0, accuracy: 1e-5)
    XCTAssertEqual(simd_distance(there.scuffs[0].ahead, [0, -1]), 0, accuracy: 1e-5)
    XCTAssertFalse(there.scuffs[1].touches)
    near(there.jet!.place, [10, 2, 0], "jet")
    near(there.jet!.way, [0, 0, -1], "its way is of length 1")
    XCTAssertEqual(there.jet!.radius, 0.04, accuracy: 1e-6)
    XCTAssertEqual(there.jet!.grams, 0.4)
  }
}
