import MetalGraphicsMachines
import XCTest
import simd

/// The cone ring and the gate, alone and in a gearbox without shapes.
final class SynchroSolverTests: XCTestCase {
  static let turn = Double.pi / 180
  /// A gear beside its shaft and a sleeve that is pushed towards it with a steady force.
  private func ring(
    speed: Double, force: Double = 400, cone: Double = 0.028, points: Double = 0.022, gear: Double = 0.02, shaft: Double = 50, drag: Double = 0, slide mass: Double = 0.8
  ) throws -> MachineSolver {
    var model = MachineModel(
      bodies: [.rotor("gear", inertia: gear), .rotor("shaft", inertia: shaft), MachineBody("sleeve", slides: true, axis: [0, 0, 1], mass: mass)],
      couplings: [
        .synchro(MachineSynchro(0, on: 1, slide: 2, from: 0.002, through: 0.001, cone: cone, points: points)),
        // Points that meet all around, at 45 degrees.
        .dogs(MachineDogs(0, on: 1, slide: 2, count: 36, play: 1 * Self.turn, radius: 0.03, from: 0.004, edge: 4.5 * Self.turn * 0.03, number: 1)),
        .stop(2, limit: 0.0085, above: true, stiffness: 1e7, damping: 3000),
      ] + (drag > 0 ? [.friction(0, dry: drag, drag: 0)] : []))
    model.gravity = [0, 0, force / mass]
    let s = try MachineSolver(model)
    s.setSpeed(0, speed)
    return s
  }

  func testTheRingBringsTheGearToSpeedInTheTimeTheFormulaGives() throws {
    for (speed, force) in [(100.0, 400.0), (-200, 400), (100, 800)] {
      let s = try ring(speed: speed, force: force)
      s.advance(0.008)
      let from = s.read().speeds[0] - s.read().speeds[1], began = s.time
      while abs(s.read().speeds[0] - s.read().speeds[1]) > 0.5, s.time < 3 {
        // It gives a little, and keeps the sleeve out.
        XCTAssertEqual(s.read().positions[2], 0.002 + force / 1e7, accuracy: 5e-5)
        s.advance(2e-4)
      }
      let both = 0.02 * 50 / 50.02, exact = both * (abs(from) - 0.5) / (force * 0.028)
      XCTAssertEqual(s.time - began, exact, accuracy: 0.02 * exact, "\(speed) \(force)")
      // Then the sleeve goes in at once.
      s.advance(0.05)
      XCTAssertEqual(s.read().gear, 1)
      XCTAssertEqual(s.read().positions[2], 0.0085 + force / 1e7, accuracy: 5e-5)
      XCTAssertEqual(0.02 * s.read().speeds[0] + 50 * s.read().speeds[1], 0.02 * speed, accuracy: 1e-3)
      XCTAssertEqual(s.unsettled, 0)
    }
  }

  func testAStandingGearLetsTheSleeveInAtOnce() throws {
    let s = try ring(speed: 0)
    // The ring goes aside with the gear, then the gear's teeth turn it until they meet the sleeve's.
    s.advance(0.06)
    XCTAssertEqual(s.read().gear, 1)
    XCTAssertEqual(s.unsettled, 0)
  }

  func testWhatKeepsTurningTheGearKeepsTheSleeveOut() throws {
    // The ring has 11.2 N·m, the points 8.8: what brakes the gear with more than the points can turn it against stays in between.
    for (drag, stays) in [(5.0, false), (10, true), (30, true)] {
      let s = try ring(speed: -60, shaft: 5000, drag: drag)
      s.advance(1.5)
      XCTAssertEqual(s.read().gear == 0, stays, "\(drag)")
      XCTAssertLessThan(abs(s.read().positions[2] - (stays ? 0.002 : 0.0085)), 1e-4, "\(drag)")
    }
  }

  func testAWornRingLetsTheSleeveThroughAndItGrinds() throws {
    let s = try ring(speed: 300, force: 120, cone: 0.012), good = try ring(speed: 300, force: 120)
    var most = 0.0, turned = 0.0
    for _ in 0..<200 {
      s.advance(1e-4)
      good.advance(1e-4)
      most = max(most, s.read().positions[2])
      if s.read().positions[2] > 0.0039 { turned = max(turned, abs(s.read().speeds[0])) }
      XCTAssertLessThan(good.read().positions[2], 0.0021)
    }
    // It meets the gear's teeth with the gear still turning, and they throw it back.
    XCTAssertGreaterThan(most, 0.0039)
    XCTAssertGreaterThan(turned, 150)
    XCTAssertEqual(s.read().gear, 0)
  }

  func testTheRingDoesTheSameAgainAndHardlyMindsTheStep() throws {
    let s = try ring(speed: 100)
    s.advance(0.09)
    let kept = s.snapshot
    s.advance(0.1)
    let end = s.snapshot
    s.snapshot = kept
    s.advance(0.1)
    XCTAssertEqual(s.snapshot, end)
    func time(_ step: Double) throws -> Double {
      let s = try ring(speed: 100)
      while s.read().gear == 0, s.time < 1 { s.advance(step) }
      return s.time
    }
    XCTAssertEqual(try time(1e-4), try time(2e-5), accuracy: 2e-3 * 0.2 + 1e-4)
  }

  // MARK: The whole box

  /// An engine held at a speed, a clutch, five gears with rings and a reverse without, and a flywheel as the car.
  /// Bodies: 0 engine, 1 input, 2 layshaft, 3 output, 4 to 7 the gears 1, 2, 3 and 5, 8 idler, 9 reverse, 10 to 12 rails, 13 stick, 14 across.
  /// Controls: speed, clutch, gear, brake.
  static let ratios = [1: 3.14, 2: 1.89, 3: 1.33, 4: 1.0, 5: 0.81, -1: -3.76]
  private func box(engine: Double = 90, car: Double = 0.4) throws -> MachineSolver {
    var bodies = [
      MachineBody.rotor("engine", inertia: 0.12), .rotor("input", inertia: 0.004), .rotor("layshaft", at: [0, -0.07, 0], inertia: 0.0035),
      .rotor("output", inertia: car),
    ]
    for (i, r) in [1: 0.0016, 2: 0.001, 3: 0.0007, 5: 0.0005].sorted(by: { $0.key < $1.key }) { bodies.append(.rotor("gear \(i)", inertia: r)) }
    bodies += [.rotor("idler", at: [0.05, -0.05, 0], inertia: 0.0003), .rotor("reverse", inertia: 0.0014)]
    for i in 1...3 { bodies.append(MachineBody("rail \(i)", slides: true, axis: [0, 0, 1], mass: 0.9)) }
    bodies += [MachineBody("stick", axis: [1, 0, 0], mass: 0.3, center: [0, 0.2, 0], inertia: simd_double3x3(diagonal: [0.004, 0.001, 0.004])),
      MachineBody("across", axis: [0, 0, 1], mass: 0.1, center: [0, 0.1, 0], inertia: simd_double3x3(diagonal: [0.004, 0.001, 0.004]))]
    let first = 0.7, half = 0.07
    func mesh(_ a: Int, _ b: Int, _ ratio: Double, _ apart: Double) -> MachineCoupling {
      let r = apart / (1 + ratio)
      return .gears(GearMesh(a, b, radii: [r, r * ratio], backlash: 5e-5, stiffness: 2e8, pitch: 0.006, contactRatio: 1.6, overlap: 1, approach: 0.004, span: 0.02))
    }
    var all: [MachineCoupling] = [
      .governor(0, torque: 150, gain: 1, control: 0), .pulledClutch(0, 1, torque: 200, drag: 0.05, control: 1), mesh(1, 2, 1 / first, half),
      .friction(2, dry: 0.4, drag: 0.002), .friction(3, dry: 0.5, drag: 0), .brake(3, torque: 300, control: 3, grounded: false),
    ]
    for (body, gear) in [(4, 1), (5, 2), (6, 3), (7, 5)] { all.append(mesh(2, body, Self.ratios[gear]! * first, half)) }
    all += [mesh(2, 8, 0.9, 0.05), mesh(8, 9, 3.76 * first / 0.9, 0.05)]
    for (gear, body, rail, way) in [(1, 4, 10, 1.0), (2, 5, 10, -1), (3, 6, 11, 1), (4, 1, 11, -1), (5, 7, 12, 1), (-1, 9, 12, -1)] {
      all.append(.dogs(MachineDogs(body, on: 3, slide: rail, count: 36, play: 1 * Self.turn, radius: 0.03, from: 0.0045 * way, edge: 4.5 * Self.turn * 0.03, number: gear)))
      if gear > 0 { all.append(.synchro(MachineSynchro(body, on: 3, slide: rail, from: 0.0025 * way, through: 0.001, cone: 0.0283, points: 0.02))) }
    }
    for rail in 10...12 {
      all += [.notches(rail, at: [-0.0085, 0, 0.0085], torque: 70), .friction(rail, dry: 8, drag: 0)]
    }
    let throwing = 0.0085 / 0.04
    all += [
      .gate(MachineGate(13, across: 14, rails: [10, 11, 12], at: [-0.12, 0, 0.12], arm: 0.04, places: [
        .init(1, rail: 0, stick: throwing), .init(2, rail: 0, stick: -throwing), .init(3, rail: 1, stick: throwing), .init(4, rail: 1, stick: -throwing),
        .init(5, rail: 2, stick: throwing), .init(-1, rail: 2, stick: -throwing),
      ], push: 20, side: 5, gear: 2)),
      .friction(13, dry: 0.1, drag: 0.02), .friction(14, dry: 0.1, drag: 0.02),
    ]
    let s = try MachineSolver(MachineModel(
      bodies: bodies, couplings: all,
      controls: [MachineControl("speed", engine), MachineControl("clutch", 1), MachineControl("gear", 0), MachineControl("brake", 0)]))
    s.setSpeed(0, engine)
    return s
  }
  private func shift(_ s: MachineSolver, _ gear: Int, wait: Double = 1) -> Double {
    s.setControl(1, 1)
    s.advance(0.1)
    let from = s.time
    s.setControl(2, Double(gear))
    while s.read().gear != gear, s.time - from < wait { s.advance(2e-3) }
    let took = s.time - from
    s.advance(0.1)
    s.setControl(1, 0)
    s.advance(0.8)
    return took
  }

  /// How far the engine turns for one turn of the output. Without a load they knock about in their play.
  private func turns(_ s: MachineSolver) -> Double {
    let from = s.read().positions
    s.advance(0.5)
    let to = s.read().positions
    return (to[0] - from[0]) / (to[3] - from[3])
  }

  func testTheBoxGoesThroughAllItsGears() throws {
    let s = try box()
    for gear in [1, 2, 3, 4, 5, 4, 3, 2, 1] {
      let took = shift(s, gear)
      let now = s.read()
      XCTAssertEqual(now.gear, gear)
      XCTAssertLessThan(took, 0.6, "\(gear)")
      XCTAssertEqual(turns(s), try XCTUnwrap(Self.ratios[gear]), accuracy: 5e-3, "\(gear)")
      // The other rails stay in the middle.
      for rail in 10...12 where abs(now.positions[rail]) < 0.007 { XCTAssertLessThan(abs(now.positions[rail]), 0.0005, "\(gear)") }
      XCTAssertEqual((10...12).filter { abs(now.positions[$0]) > 0.007 }.count, 1)
    }
    // Reverse has no ring: from a stop it goes in.
    s.setControl(1, 1)
    s.setControl(3, 1)
    s.advance(1)
    s.setControl(3, 0)
    XCTAssertLessThan(shift(s, -1), 0.6)
    XCTAssertEqual(turns(s), -3.76, accuracy: 0.02)
    XCTAssertLessThan(Double(s.unsettled), 2e-3 * Double(s.steps))
  }

  func testWithoutTheClutchTheRingKeepsTheGearOut() throws {
    let s = try box(car: 2)
    _ = shift(s, 2)
    XCTAssertEqual(s.read().gear, 2)
    // The clutch stays shut, and the engine holds its speed. Out it comes, in it does not go.
    s.setControl(2, 3)
    s.advance(1.5)
    XCTAssertEqual(s.read().gear, 0)
    XCTAssertEqual(s.read().positions[11], 0.0025, accuracy: 3e-4)
    s.setControl(1, 1)
    s.advance(0.6)
    XCTAssertEqual(s.read().gear, 3)
  }

  func testReverseGrindsWhileTheCarRolls() throws {
    let s = try box(car: 2)
    _ = shift(s, 3)
    let speed = s.read().speeds[3]
    XCTAssertGreaterThan(speed, 50)
    s.setControl(1, 1)
    s.advance(0.1)
    s.setControl(2, -1)
    var deepest = 0.0, back = 0
    var was = 0.0
    for _ in 0..<400 {
      s.advance(1e-3)
      let at = -s.read().positions[12]
      deepest = max(deepest, at)
      if at < was - 1e-4 { back += 1 }
      was = at
    }
    XCTAssertEqual(s.read().gear, 0)
    XCTAssertGreaterThan(deepest, 0.0045)
    XCTAssertGreaterThan(back, 3)
  }

  func testWhatCannotWorkIsRefusedByName() {
    let gear = MachineBody.rotor("gear", inertia: 1), shaft = MachineBody.rotor("shaft", inertia: 1), rail = MachineBody("rail", slides: true, mass: 1)
    func refused(_ c: MachineCoupling, _ part: String, line: UInt = #line) {
      XCTAssertThrowsError(try MachineSolver(MachineModel(bodies: [gear, shaft, rail], couplings: [c], controls: [MachineControl("a", 0)])), line: line) {
        XCTAssertTrue($0.localizedDescription.contains(part), $0.localizedDescription, line: line)
      }
    }
    refused(.synchro(MachineSynchro(0, on: 1, slide: 1, from: 1, through: 1, cone: 1, points: 1)), "shaft turns")
    refused(.synchro(MachineSynchro(0, on: 1, slide: 2, from: 1, through: 0, cone: 1, points: 1)), "synchro gear shaft")
    refused(.gate(MachineGate(0, across: 1, rails: [2], at: [], arm: 1, places: [], push: 1, side: 1, gear: 0)), "gate gear")
    refused(.gate(MachineGate(0, across: 1, rails: [1], at: [0], arm: 1, places: [], push: 1, side: 1, gear: 0)), "shaft turns")
  }
}
