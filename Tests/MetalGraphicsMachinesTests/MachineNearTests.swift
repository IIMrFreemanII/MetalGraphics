import XCTest
import simd

@testable import MetalGraphicsMachines

/// A vehicle's wheels on things that somebody else moves, who says at every tick what is near them.
final class MachineNearTests: XCTestCase {
  private static func corners(_ size: V3) -> [V3] { LooseSolverTests.box(size) }
  private static let sides: [UInt32] = [0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5, 0, 1, 5, 0, 5, 4, 2, 6, 7, 2, 7, 3, 0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6]
  private static func inertia(_ size: SIMD3<Float>, _ mass: Float) -> SIMD3<Float> { mass / 12 * SIMD3(size.y * size.y + size.z * size.z, size.x * size.x + size.z * size.z, size.x * size.x + size.y * size.y) }
  private func brick(_ size: SIMD3<Float>, at place: SIMD3<Float>, mass: Float, speed: SIMD3<Float> = .zero) throws -> MachineNear {
    MachineNear(try MachineForm(around: Self.corners(V3(size))), at: place, speed: speed, mass: mass, inertia: Self.inertia(size, mass))
  }
  /// Far above the ground, without weight and wind, on stiff springs.
  private func afloat(_ change: (inout MachineModel) -> Void = { _ in }) throws -> MachineRun {
    var m = ChassisSolverTests.car()
    for i in 0..<4 { (m.chassis!.corners[i].spring.rate, m.chassis!.corners[i].spring.bump, m.chassis!.corners[i].spring.rebound) = (4e5, 1e4, 1e4) }
    (m.gravity, m.chassis!.level, m.chassis!.drag) = (.zero, -50, 0)
    change(&m)
    return try MachineRun(m, led: true)
  }

  /// What is said to stand near it holds it as its own ground does, by its triangles or as something without dents, and what goes along at its own speed takes it along.
  func testItRollsOverWhatStandsNearIt() throws {
    let size = V3(0.6, 0.05, 2), corners = Self.corners(size), at = V3(2.2, 0.025, 0)
    var m = ChassisSolverTests.car(speed: 6)
    let led = try [MachineForm(corners: corners, indices: Self.sides), MachineForm(around: corners)].map { (form: $0, run: try MachineRun(m, led: true)) }
    m.world = MachineWorld(ground: [MachineGround("step", corners: corners.map { $0 + at }, indices: Self.sides)])
    let own = try MachineRun(m)
    var highest = 0.0, off = 0.0
    for tick in 0..<180 {
      let there = own.reading(at: tick + 1).reading
      highest = max(highest, there.base!.position.y)
      for (form, run) in led {
        // The body's middle is that of the triangles here, and that of the hull too.
        let gets = run.press(from: tick, on: [MachineNear(form, at: SIMD3<Float>(at), mass: 0, inertia: .zero)])
        XCTAssertEqual(gets.count, 1)
        run.go(from: tick, with: .none)
        let here = run.reading(at: tick + 1).reading
        off = max(off, simd_distance(here.base!.position, there.base!.position), 10 * simd_length(here.base!.turn.imag - there.base!.turn.imag))
      }
    }
    print("MEASURED \(name): it rises by \(1000 * highest) mm, and goes at most \(1000 * off) mm another way than over its own ground")
    XCTAssertGreaterThan(highest, 0.02)
    XCTAssertLessThan(off, 0.002)
  }

  /// What a wheel gives to something it does not have, whether that can move or not.
  func testWhatOneGetsTheOtherLoses() throws {
    for mass: Float in [0, 4, 400] {
      let run = try afloat(), start = try XCTUnwrap(run.motion(at: 0)), all = run.whole!.mass
      var thing = try brick([0.25, 0.12, 0.25], at: [0.02, 0.63, 0.75], mass: mass, speed: [0, -2, 0])
      var given = V3.zero, twist = V3.zero
      for tick in 0..<120 {
        let gets = run.press(from: tick, on: tick < 30 ? [thing] : [])
        // It flies on as it is pushed, as whoever leads it would have it.
        if let got = gets.first {
          given += got.push
          twist += got.twist + simd_cross(V3(thing.place) - start.place, got.push)
          if mass > 0 { thing.speed += SIMD3<Float>(got.push) / mass }
          thing.place += thing.speed / 120
        }
        run.go(from: tick, with: .none)
      }
      let end = try XCTUnwrap(run.motion(at: 120)), lost = -given / all, turns = run.whole!.inertia.inverse * -twist
      print("MEASURED \(name): something of \(mass) kg gets \(given) N·s, and the car goes at \(end.speed) for \(lost), turns at \(end.spin) for \(turns)")
      XCTAssertGreaterThan(given.y, mass == 4 ? 2 * Double(mass) * 0.9 : 300)
      XCTAssertEqual(simd_distance(end.speed, lost), 0, accuracy: 0.001 * simd_length(lost))
      // The heavy ones turn it over, and the wheel that they hit spins on.
      if mass == 4 { for k in 0..<2 { XCTAssertEqual(end.spin[k], turns[k], accuracy: 0.05 * simd_length(turns)) } }
    }
  }

  /// A brick that lies on the ground bears its wheel, and what lies on another one bears it too.
  func testItRestsOnWhatLiesOnTheGround() throws {
    let size = SIMD3<Float>(0.25, 0.065, 0.12), half = Float(ChassisSolverTests.half)
    var m = ChassisSolverTests.car()
    // It stands on its brakes, one of its front wheels on two bricks.
    m.controls[1].value = 1
    let run = try MachineRun(m, led: true)
    let bricks = try (0..<2).map { try brick(size, at: [0, size.y * (Float($0) + 0.5), half], mass: 4) }
    var given = [V3](), held = given
    for tick in 0..<360 {
      // They come up out of the ground under it.
      let gets = run.press(from: tick, on: bricks.map { b in
        var b = b
        b.place.y -= max(0, 2 * size.y - 0.001 * Float(tick))
        return b
      })
      (given, held) = (gets.map(\.push), gets.map(\.held))
      run.go(from: tick, with: .none)
    }
    let r = run.reading(at: 360).reading.vehicle!
    print("MEASURED \(name): the wheel rose by \(1000 * r.corners[1].lift) mm and bears \(r.corners[1].load) N; the bricks get \(given.map { $0 * 120 }) N and are held by \(held.map { $0 * 120 }) N")
    // Its tyre is pressed in there, and at the end of a tick what it stands on has given by some tenths of a millimetre.
    XCTAssertEqual(r.corners[1].touch?.y ?? 0, 0.13 - r.corners[1].load / 190_000, accuracy: 0.004)
    XCTAssertEqual(given[1].y * 120, -r.corners[1].load, accuracy: 0.1 * r.corners[1].load, "All of it goes into the upper one.")
    XCTAssertEqual(simd_length(given[0]), 0, "What the upper one does to the lower one is up to whoever leads them.")
    XCTAssertEqual(held[1].y, -given[1].y, accuracy: 0.05 * held[1].y)
    XCTAssertGreaterThan(r.corners[1].load, 1000)
  }

  func testItIsTheSameHoweverOneGetsThere() throws {
    let m = ChassisSolverTests.car(speed: 9), run = try MachineRun(m, led: true), again = try MachineRun(m, led: true)
    let brick = try brick([0.25, 0.065, 0.12], at: [2.3, 0.0325, 0.6], mass: 4)
    func near(_ tick: Int) -> [MachineNear] { (15..<60).contains(tick) ? [brick] : [] }
    var told = [[(push: V3, twist: V3, held: V3)]]()
    for tick in 0..<100 {
      told.append(run.press(from: tick, on: near(tick)))
      run.go(from: tick, with: tick == 30 ? MachineBlow(impulse: [-300, 0, 0]) : .none)
    }
    XCTAssertGreaterThan(told.map { $0.reduce(0) { $0 + simd_length($1.push) } }.max()!, 5)
    // Asked again of a tick gone by it has nothing to say, and nothing changes.
    XCTAssertEqual(run.press(from: 20, on: [brick]).map(\.push), [.zero])
    for tick in 0..<100 {
      // Whoever asks for other ticks in between, listens, or is told twice, gets the same.
      if tick == 25 { again.listen(for: [.wheel(1, .load)]) }
      _ = again.reading(at: tick / 2, part: 0.3)
      for _ in 0..<2 { XCTAssertEqual(again.press(from: tick, on: near(tick)).map(\.push), told[tick].map(\.push), "\(tick)") }
      again.go(from: tick, with: tick == 30 ? MachineBlow(impulse: [-300, 0, 0]) : .none)
    }
    for (tick, part) in [(20, 0.0), (22, 0.6), (31, 0), (100, 0)] { XCTAssertEqual(again.reading(at: tick, part: part).reading, run.reading(at: tick, part: part).reading, "\(tick)") }
    XCTAssertEqual(again.told(from: 10)?.values.count, again.told(from: 40)?.values.count)
    // Back, and on again.
    let end = run.reading(at: 100).reading
    run.forget(after: 28)
    for tick in 28..<100 {
      XCTAssertEqual(run.press(from: tick, on: near(tick)).map(\.twist), told[tick].map(\.twist), "\(tick)")
      run.go(from: tick, with: tick == 30 ? MachineBlow(impulse: [-300, 0, 0]) : .none)
    }
    XCTAssertEqual(run.reading(at: 100).reading, end)
  }

  /// In slow motion the others see it press for as long as they do.
  func testInSlowMotion() throws {
    var given = [Double]()
    for time in [1, 0.1] {
      var m = ChassisSolverTests.car()
      m.controls[1].value = 1
      m.controls.append(MachineControl("time", time))
      m.timeScale = 3
      let run = try MachineRun(m, led: true), brick = try brick([0.25, 0.065, 0.12], at: [0, 0.0325, Float(ChassisSolverTests.half)], mass: 4)
      var last = 0.0
      for tick in 0..<Int(120 / time) {
        last = run.press(from: tick, on: [brick]).first!.push.y
        run.go(from: tick, with: .none)
      }
      given.append(last * 120)
    }
    // As it sees them it presses for a tenth of the time, and all of that is spread over what they see: what lies there bears a tenth of it.
    print("MEASURED \(name): \(given) N")
    XCTAssertEqual(given[1], 0.1 * 0.1 * given[0], accuracy: 0.05 * abs(0.01 * given[0]))
  }

  func testWhereItsWheelsMayTouchSomething() throws {
    let run = try MachineRun(ChassisSolverTests.car(speed: 12), led: true), all = run.reaches(at: 0)
    XCTAssertEqual(all.count, 4)
    XCTAssertEqual(run.reaches(at: 1).count, 0, "It has not got there.")
    for (i, r) in all.enumerated() {
      XCTAssertEqual(simd_distance(r.place, [i < 2 ? 0 : -ChassisSolverTests.base, ChassisSolverTests.radius, (i % 2 == 0 ? -1 : 1) * ChassisSolverTests.half]), 0, accuracy: 0.02)
      XCTAssertEqual(abs(r.axle.z), 1, accuracy: 0.01)
      XCTAssertEqual(r.radius, ChassisSolverTests.radius + 0.1, accuracy: 0.002)
    }
  }

  /// How long a tick takes beside many things.
  func testManyAreQuick() throws {
    var line = ""
    for many in [0, 8, 32, 96] {
      let run = try MachineRun(ChassisSolverTests.car(speed: 9), led: true)
      let bricks = try (0..<many).map { i in try brick([0.25, 0.065, 0.12], at: [0.3 + 0.3 * Float(i / 8), 0.0325 + 0.066 * Float(i / 2 % 4), (i % 2 == 0 ? 1 : -1) * 0.6], mass: 4) }
      let ticks = 20, start = DispatchTime.now().uptimeNanoseconds
      for tick in 0..<ticks {
        _ = run.press(from: tick, on: bricks)
        run.go(from: tick, with: .none)
      }
      line += " \(many): \(String(format: "%.3f", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 / Double(ticks))) ms;"
    }
    print("MEASURED \(name):\(line)")
  }
}
