import XCTest
import simd

@testable import MetalGraphicsMachines

/// A machine whose shaft is `apart`, against formulas and against the same machine in one piece.
final class MachinePartsTests: XCTestCase {
  private static let mounts = [SIMD3(-0.2, -0.1, 0.1), [0.2, -0.1, 0.1], [-0.2, -0.1, -0.1], [0.2, -0.1, -0.1]]

  /// A wheel with a weight on its rim, driven, in a housing on rubber. Behind a soft shaft turn a second wheel and, through
  /// a clutch, a third with a load on it. A weight on a spring slides in the same housing.
  private func shaker(apart: Bool, load: Double = 3) -> MachineModel {
    MachineModel(
      base: MachineBase(
        mass: 12, center: [0, 0.02, 0], inertia: simd_double3x3(diagonal: [0.2, 0.3, 0.25]),
        mounts: Self.mounts.map { MachineMount(at: $0, stiffness: [6e4, 9e4, 6e4], damping: [60, 90, 60]) }),
      bodies: [
        MachineBody("engine", mass: 1.2, center: [0.02, 0, 0], inertia: simd_double3x3(diagonal: [2e-3, 2e-3, 4e-3])),
        .rotor("wheel", at: [0.1, 0, 0.02], inertia: 6e-3), .rotor("output", at: [0.1, 0.05, 0], inertia: 9e-3),
        MachineBody("weight", slides: true, at: [0.1, 0.1, 0], axis: [0, 1, 0], mass: 0.4),
      ],
      couplings: [
        .motor(0, torque: 6, speed: 400, control: nil), .shaft(0, 1, stiffness: 400, damping: 0.4),
        .clutch(1, 2, torque: 50, control: nil), .friction(2, dry: load, drag: 0.002), .spring(3, rate: 9000, preload: 0, damping: 6),
      ], cuts: apart ? [1] : [])
  }

  func testTwoWheelsOnASoftShaftSwingByTheFormula() throws {
    let a = 0.01, b = 0.03, k = 500.0
    let g = try MachineGroup(MachineModel(
      bodies: [.rotor("a", inertia: a), .rotor("b", inertia: b)], couplings: [.shaft(0, 1, stiffness: k, damping: 0)], cuts: [0]))
    XCTAssertEqual(g.parts.count, 2)
    g.setSpeed(0, 10)
    var ups = [Double](), last = 0.0, most = 0.0
    while g.time < 2 {
      g.advance(1e-4)
      let r = g.read(), twist = r.positions[0] - r.positions[1]
      if last < 0, twist >= 0 { ups.append(g.time - 1e-4 * twist / (twist - last)) }
      if g.time > 1.8 { most = max(most, abs(twist)) }
      last = twist
    }
    let way = (k * (1 / a + 1 / b)).squareRoot()
    XCTAssertEqual(Double(ups.count - 1) / (ups.last! - ups[0]), way / (2 * .pi), accuracy: 0.001 * way / (2 * .pi))
    // It keeps its swing and its spin.
    XCTAssertEqual(most, 10 / way, accuracy: 0.01 * 10 / way)
    let r = g.read()
    XCTAssertEqual(a * r.speeds[0] + b * r.speeds[1], a * 10, accuracy: 1e-9)
  }

  /// What shakes the housing is in one part; how that moves, and what slides in it, is as in one piece.
  func testTheHousingAndWhatSlidesInItMoveAsInOnePiece() throws {
    func run(_ apart: Bool) throws -> (housing: [SIMD3<Double>], roll: [Double], weight: [Double], output: [Double]) {
      let g = try MachineGroup(shaker(apart: apart))
      XCTAssertEqual(g.parts.count, apart ? 3 : 1)
      var out = (housing: [SIMD3<Double>](), roll: [Double](), weight: [Double](), output: [Double]())
      for _ in 0..<1200 {
        g.advance(1.0 / 1200)
        let r = g.read(), base = try XCTUnwrap(r.base)
        out.housing.append(base.position)
        out.roll.append(2 * base.turn.imag.z)
        out.weight.append(r.positions[3])
        out.output.append(r.speeds[2])
      }
      return out
    }
    let whole = try run(false), apart = try run(true)
    func swing(_ v: some Collection<Double>) -> (middle: Double, size: Double) {
      let middle = v.reduce(0, +) / Double(v.count)
      return (middle, (v.reduce(0) { $0 + ($1 - middle) * ($1 - middle) } / Double(v.count)).squareRoot())
    }
    for part in [0..<400, 400..<800, 800..<1200] {
      for (name, a, b) in [
        ("up", apart.housing[part].map(\.y), whole.housing[part].map(\.y)), ("across", apart.housing[part].map(\.x), whole.housing[part].map(\.x)),
        ("roll", Array(apart.roll[part]), Array(whole.roll[part])), ("weight", Array(apart.weight[part]), Array(whole.weight[part])),
      ] {
        let (x, y) = (swing(a), swing(b))
        XCTAssertGreaterThan(y.size, 1e-5, name)
        XCTAssertEqual(x.size, y.size, accuracy: 0.02 * y.size, "\(name) \(part)")
        XCTAssertEqual(x.middle, y.middle, accuracy: 0.02 * y.size + 0.002 * abs(y.middle), "\(name) \(part)")
      }
      XCTAssertEqual(swing(apart.output[part]).middle, swing(whole.output[part]).middle, accuracy: 0.002 * swing(whole.output[part]).middle)
    }
  }

  /// A housing that nothing holds and wheels that push each other: what one gains in spin the others lose.
  func testSpinIsNeitherLostNorMade() throws {
    var model = shaker(apart: true, load: 1)
    model.bodies[0].center = .zero
    model.bodies.removeLast()
    model.couplings.removeLast()
    model.base!.mounts = [MachineMount(at: .zero, stiffness: .init(repeating: 1e-6), damping: .zero)]
    model.gravity = .zero
    let g = try MachineGroup(model), base = g.parts[g.owner].solver
    // The housing about its own middle, with what is bolted to it off its axis: the weight of all wheels, but not their spin.
    var most = 0.0, off = 0.0
    for _ in 0..<600 {
      g.advance(1.0 / 1200)
      let r = g.read(), w = base.state + base.oU + base.n + 3
      let spin = 4e-3 * (r.speeds[0] + w[2]) + 6e-3 * (r.speeds[1] + w[2]) + 9e-3 * (r.speeds[2] + w[2])
      let housing = base.baseInertia.columns.2.z - 4e-3
      most = max(most, abs(spin))
      off = max(off, abs(spin + housing * w[2]))
    }
    XCTAssertGreaterThan(most, 1)
    // As much as is on its way between two meetings.
    XCTAssertLessThan(off, 2e-3 * most)
  }

  func testItGoesOnFromWhereItWasSaved() throws {
    let a = try MachineGroup(shaker(apart: true)), b = try MachineGroup(shaker(apart: true))
    for _ in 0..<40 { a.advance(1.0 / 120) }
    b.snapshot = a.snapshot
    for g in [a, b] { for _ in 0..<40 { g.advance(1.0 / 120) } }
    XCTAssertEqual(a.snapshot, b.snapshot)
    XCTAssertEqual(a.snapshot.count, a.stateSize)
    // A part of a tick lies on the way to its end.
    let start = a.read().positions[0]
    a.advance(1.0 / 120, part: 0.4)
    b.advance(1.0 / 120)
    XCTAssertEqual((a.read().positions[0] - start) / (b.read().positions[0] - start), 0.4, accuracy: 0.02)
  }

  func testOnlyAShaftBetweenTwoHalvesCanBeApart() {
    func refused(_ model: MachineModel, _ part: String, line: UInt = #line) {
      XCTAssertThrowsError(try MachineGroup(model), line: line) { XCTAssertTrue("\($0)".contains(part), "\($0)", line: line) }
    }
    var model = shaker(apart: true)
    model.cuts = [2]
    refused(model, "Only a shaft")
    model.cuts = [1]
    model.couplings.append(.clutch(0, 2, torque: 1, control: nil))
    refused(model, "joined another way")
    model = shaker(apart: true)
    model.bodies.append(.rotor("rider", on: 1, inertia: 1e-3))
    model.couplings[1] = .shaft(0, 4, stiffness: 400, damping: 0.4)
    refused(model, "in the housing")
  }

  // MARK: The edges of dogs

  /// A gear turns past its shaft, and a slide stands half a millimetre deep in a gap as the next dog comes.
  private func edge(step: Double, damping: Double) throws -> MachineSolver {
    let turn = Double.pi / 180
    var model = MachineModel(
      bodies: [.rotor("gear", inertia: 2e-3), .rotor("shaft", inertia: 4e-3), MachineBody("slide", slides: true, mass: 0.5)],
      couplings: [.dogs(MachineDogs(0, on: 1, slide: 2, count: 5, play: 20 * turn, radius: 0.02, from: 0.002, edge: 0.001, friction: 0, damping: damping))])
    model.gravity = .zero
    model.longestStep = step
    let s = try MachineSolver(model)
    s.setPosition(2, 0.0025)
    s.setSpeed(0, 60)
    return s
  }

  /// What an edge gives the slide it takes from the gear and the shaft.
  func testAnEdgeThrowsTheSlideOutAndPaysForIt() throws {
    let s = try edge(step: 5e-6, damping: 0), before = s.motionEnergy
    while s.read().speeds[2] > -0.1 { s.advance(1e-5) }
    while s.read().forces[0] != 0 || s.read().positions[2] > 0.002 { s.advance(1e-5) }
    let r = s.read()
    XCTAssertLessThan(r.speeds[2], -1)
    XCTAssertEqual(s.motionEnergy, before, accuracy: 0.02 * before)
    XCTAssertEqual(2e-3 * r.speeds[0] + 4e-3 * r.speeds[1], 2e-3 * 60, accuracy: 1e-9)
    XCTAssertLessThan(r.speeds[0] - r.speeds[1], 59)
  }

  func testAThrowDoesNotHangOnTheStep() throws {
    func thrown(_ step: Double) throws -> Double {
      let s = try edge(step: step, damping: 0.2)
      while s.read().positions[2] > 0.0015, s.time < 0.1 { s.advance(1e-4) }
      return s.read().speeds[2]
    }
    let fine = try thrown(1e-6)
    XCTAssertLessThan(fine, -0.8)
    for step in [5e-5, 1e-5, 4e-6] { XCTAssertEqual(try thrown(step), fine, accuracy: 0.05 * abs(fine), "\(step)") }
  }
}
