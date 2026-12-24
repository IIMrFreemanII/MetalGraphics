import XCTest
import simd

@testable import MetalGraphicsMachines

/// A vehicle among things that lie about: what it does to them and they to it.
final class MachineWorldTests: XCTestCase {
  private static let tick = 1 / 120.0
  private func crate(_ name: String, _ at: V3, size: V3 = [0.4, 0.4, 0.4], mass: Double = 10, grip: Double = 0.6) -> MachineLoose {
    MachineLoose(name, .hull(LooseSolverTests.box(size)), at: at, mass: mass, grip: grip)
  }
  /// Crates in rows, a wall of them behind another.
  private func pile(_ count: Int, at x: Double, across: Int, high: Int, grip: Double = 0.6) -> [MachineLoose] {
    (0..<count).map { i in
      let row = Double(i / (across * high)), level = Double(i / across % high), side = Double(i % across) - Double(across - 1) / 2
      return crate("crate \(i)", V3(x + 0.401 * row, 0.2 + 0.4 * level, 0.41 * side), grip: grip)
    }
  }
  /// The car of the chassis tests, 1.2 m wide in front, with ends of its frame that touch things.
  private func car(_ world: MachineWorld, speed: Double = 0, slippery: Bool = false) -> MachineModel {
    var m = ChassisSolverTests().car(speed: speed)
    let ends: [V3] = [[0.45, 0.15, 0.4], [0.45, 0.5, 0.4], [-2.8, 0.15, 0.4], [-2.8, 0.7, 0.4]]
    m.chassis!.feelers = ends.flatMap { e in [1.0, -1].map { s in MachineFeeler(from: [e.x * 0.9, e.y + 0.05, e.z * 0.8 * s], to: [e.x, e.y, e.z * s]) } }
    m.chassis!.solids = [m.chassis!.feelers.map(\.outer)]
    if slippery { for i in 0..<4 { (m.chassis!.corners[i].tyre.rolling, m.chassis!.corners[i].tyre.grip, m.chassis!.corners[i].tyre.sliding) = (0, 1e-9, 1e-9) } }
    m.world = world
    return m
  }
  private func run(_ g: MachineGroup, _ seconds: Double, _ each: (Double) -> Void = { _ in }) {
    for t in 0..<Int((seconds / Self.tick).rounded()) {
      g.advance(Self.tick)
      each(Double(t + 1) * Self.tick)
    }
  }
  private func mass(_ m: MachineModel) -> Double { m.chassis!.mass + m.chassis!.corners.reduce(0) { $0 + $1.mass } + m.bodies.reduce(0) { $0 + $1.mass } }
  func testACarAndCratesKeepTheirMomentum() throws {
    // Four by four by three of them, 480 kg, and no friction with the ground, at 15 m/s.
    let g = try MachineGroup(car(.init(loose: pile(48, at: 4, across: 4, high: 4, grip: 0)), speed: 15, slippery: true))
    g.reset(running: true)
    let before = g.chassis!.momentum.x + g.chassis!.loose.momentum.x
    XCTAssertEqual(before, mass(g.model) * 15, accuracy: 1)
    run(g, 1) { _ in XCTAssertEqual(g.chassis!.momentum.x + g.chassis!.loose.momentum.x, before, accuracy: 0.001 * before) }
    let v = g.read().vehicle!.speed.x
    XCTAssertLessThan(v, 13)
    XCTAssertGreaterThan(v, 5)
    XCTAssertGreaterThan(g.chassis!.loose.momentum.x, 1000)
  }

  func testDrivesOverAPlankThatLiesAbout() throws {
    let plank = crate("plank", [2, 0.02, 0], size: [0.3, 0.04, 2.4], mass: 12)
    let g = try MachineGroup(car(.init(loose: [plank]), speed: 5))
    g.reset(running: true)
    var highest = 0.0
    run(g, 1.5) { _ in highest = max(highest, g.read().vehicle!.corners[0].lift) }
    let r = g.read()
    XCTAssertGreaterThan(highest, 0.01)
    XCTAssertGreaterThan(r.vehicle!.speed.x, 4)
    // The wheels take it a little way with them or throw it back, and it lies flat again.
    XCTAssertEqual(r.loose[0].position.y, 0.02, accuracy: 0.005)
    XCTAssertLessThan(abs(r.loose[0].position.x - 2), 1.5)
    XCTAssertLessThan(simd_length(r.base!.turn.imag), 0.05)
  }

  func testStartsOnWhatLiesUnderIt() throws {
    let slab = crate("slab", [-1.15, 0.1, 0], size: [4, 0.2, 2], mass: 400)
    let g = try MachineGroup(car(.init(loose: [slab])))
    g.reset()
    run(g, 2)
    let r = g.read()
    // As high above it as above the ground.
    let level = try MachineGroup(car(.init()))
    level.reset()
    run(level, 2)
    XCTAssertEqual(r.base!.position.y, 0.2 + level.read().base!.position.y, accuracy: 0.002)
    XCTAssertEqual(r.loose[0].position.y, 0.1, accuracy: 0.003)
    XCTAssertEqual(r.vehicle!.corners.reduce(0) { $0 + $1.load }, mass(g.model) * 9.81, accuracy: 60)
  }

  /// 3 m of plate in front of the wheels, and nothing after it.
  func testFallsOverTheEdgeOfItsGround() throws {
    func plate(from x: Double) -> MachineGround { MachineGround("plate", corners: [[x, 0, -3], [3, 0, -3], [3, 0, 3], [x, 0, 3]], indices: [0, 2, 1, 0, 3, 2]) }
    var hidden = plate(from: -5)
    (hidden.name, hidden.control, hidden.gain, hidden.axis, hidden.slides) = ("hidden", 2, 0.1, [0, 1, 0], true)
    hidden.corners = hidden.corners.map { [$0.x + 8, -0.003, $0.z] }
    let ball = MachineLoose("ball", .ball(center: .zero, radius: 0.1), at: [2.5, 0.1, 2], mass: 1, speed: [3, 0, 0])
    func height(_ world: MachineWorld, _ seconds: Double = 1.5) throws -> (car: Double, ball: Double) {
      var m = car(world, speed: 8)
      m.chassis!.ground = [hidden]
      let g = try MachineGroup(m)
      g.reset(running: true)
      run(g, seconds)
      let r = g.read()
      return (r.base!.position.y, r.loose[0].position.y)
    }
    let world = MachineWorld(ground: [plate(from: -5)], loose: [ball], level: 0, ends: true), fallen = try height(world)
    XCTAssertLessThan(fallen.car, -2)
    XCTAssertLessThan(fallen.ball, -1)
    // The floor, 20 m further down.
    let landed = try height(world, 6)
    XCTAssertGreaterThan(landed.car, -21)
    XCTAssertLessThan(landed.car, -17)
    XCTAssertEqual(landed.ball, -19.9, accuracy: 0.05)
    // A wheel that begins beside the plate stands on level ground, and that has no end.
    let beside = MachineWorld(ground: [plate(from: -1)], loose: [ball], level: 0, ends: true)
    XCTAssertEqual(try height(beside).car, 0, accuracy: 0.05)
    XCTAssertEqual(try height(MachineWorld(ground: [plate(from: -5)], loose: [ball], level: 0)).ball, 0.1, accuracy: 0.01)
  }

  func testAWheelsSideIsHard() throws {
    var flung = crate("crate", [0, 0.25, 2], mass: 20)
    flung.speed = [0, 0, -4]
    let g = try MachineGroup(car(.init(loose: [flung])))
    g.reset()
    var fastest = 0.0, moved = 0.0
    run(g, 1.5) { _ in
      fastest = max(fastest, simd_length(g.chassis!.loose.momentum) / 20)
      moved = min(moved, g.read().base!.position.z)
    }
    let r = g.read()
    XCTAssertGreaterThan(r.loose[0].position.z, 0.85)
    XCTAssertLessThan(fastest, 5)
    XCTAssertLessThan(moved, -0.0003)
  }

  func testWaitsForTheFirstTick() throws {
    var m = car(.init(loose: [crate("high", [6, 3, 0])]))
    m.settle = 1.5
    let run = try MachineRun(m)
    XCTAssertEqual(run.reading(at: 0).reading.loose[0].position.y, 3, accuracy: 1e-9)
    XCTAssertEqual(run.reading(at: 60).reading.loose[0].position.y, 3 - 0.5 * 9.81 * 0.25, accuracy: 0.03)
  }

  func testReplaysTheSame() throws {
    let wall = pile(12, at: 3, across: 3, high: 2)
    let m = car(.init(loose: wall), speed: 12)
    let one = try MachineRun(m), two = try MachineRun(m)
    let end = one.reading(at: 200).reading
    for tick in stride(from: 0, through: 200, by: 7) { _ = two.reading(at: tick, part: 0.4) }
    _ = two.reading(at: 31)
    XCTAssertEqual(two.reading(at: 200).reading, end)
  }
}
