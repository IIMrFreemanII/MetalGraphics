import XCTest
import simd

@testable import MetalGraphicsMachines

/// Things that lie about: how they fall, stand, slide, roll and knock each other, by what a book says they do.
final class LooseSolverTests: XCTestCase {
  private typealias Q = simd_quatd
  private static let tick = 1 / 120.0

  /// The things alone, on level ground and whatever else is given.
  private final class Yard {
    let ground: GroundPlan
    let loose: LooseSolver
    private let vehicle: LooseSolver.Frame
    init(_ things: [MachineLoose], ground: [MachineGround] = [], solids: [(frame: Int, axle: V3?, points: [V3])] = [], vehicle: LooseSolver.Frame = .init()) throws {
      let c = MachineChassis(mass: 1, center: .zero, inertia: M3(1), corners: [], ground: ground)
      self.ground = try GroundPlan(c, up: [0, 1, 0], controls: 0)
      self.vehicle = vehicle
      loose = try LooseSolver(things, solids: solids, ground: self.ground, gravity: [0, -9.81, 0])
      loose.weigh(1e9, .zero, M3(diagonal: V3(repeating: 1e9)))
    }
    func run(_ seconds: Double, each: ((Double) -> Void)? = nil) {
      let h = MachineGroup.interval, steps = Int((LooseSolverTests.tick / h).rounded(.up))
      for t in 0..<Int((seconds / LooseSolverTests.tick).rounded()) {
        loose.begin(LooseSolverTests.tick)
        for _ in 0..<steps {
          loose.act(LooseSolverTests.tick / Double(steps)) { _ in vehicle }
          loose.advance(LooseSolverTests.tick / Double(steps))
        }
        each?(Double(t + 1) * LooseSolverTests.tick)
      }
    }
    subscript(_ i: Int) -> MachinePlacement { loose.read()[i] }
    func speed(_ i: Int) -> V3 { let s = loose.state + i * LooseSolver.size + 7; return V3(s[0], s[1], s[2]) }
    func spin(_ i: Int) -> V3 { let s = loose.state + i * LooseSolver.size + 10; return V3(s[0], s[1], s[2]) }
  }

  static func box(_ size: V3) -> [V3] { (0..<8).map { V3($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5) * size } }
  /// A flat square of `cells` by `cells`, each of two triangles.
  static func floor(_ size: Double, cells: Int, tilt: Double = 0, grip: Double = 1, height: Double = 0) -> MachineGround {
    var corners = [V3](), indices = [UInt32]()
    let q = Q(angle: tilt, axis: [0, 0, 1])
    for i in 0...cells { for j in 0...cells { corners.append(q.act([(Double(i) / Double(cells) - 0.5) * size, height, (Double(j) / Double(cells) - 0.5) * size])) } }
    for i in 0..<cells { for j in 0..<cells {
      let a = UInt32(i * (cells + 1) + j), b = a + 1, c = a + UInt32(cells + 1), d = c + 1
      indices += [a, b, d, a, d, c]
    } }
    return MachineGround("floor", corners: corners, indices: indices, grip: grip)
  }

  func testHullsWeighWhatTheyShould() throws {
    let h = try HullShape(Self.box([2, 1, 0.5]).map { $0 + [3, 0, 0] } + [[3.2, 0.1, 0.05]], name: "box")
    XCTAssertEqual(h.points.count, 8)
    XCTAssertEqual(h.faces.count, 6)
    XCTAssertEqual(h.edges.count, 3)
    XCTAssertEqual(h.rims.count, 12)
    XCTAssertEqual(h.volume, 1, accuracy: 1e-12)
    XCTAssertEqual(simd_distance(h.center, [3, 0, 0]), 0, accuracy: 1e-12)
    XCTAssertEqual(h.inertia[0][0], (1 + 0.25) / 12, accuracy: 1e-12)
    XCTAssertEqual(h.inertia[1][1], (4 + 0.25) / 12, accuracy: 1e-12)
    XCTAssertEqual(h.inertia[2][2], (4 + 1) / 12.0, accuracy: 1e-12)
    // Many points of a ball come down to a few and stay round.
    let ball = try HullShape((0..<2000).map { i in
      let y = 1 - 2 * (Double(i) + 0.5) / 2000, r = (1 - y * y).squareRoot(), a = Double(i) * 2.399963
      return V3(r * cos(a), y, r * sin(a))
    }, name: "ball")
    XCTAssertLessThanOrEqual(ball.points.count, HullShape.most)
    XCTAssertEqual(ball.volume, 4 / 3.0 * .pi, accuracy: 0.5)
    XCTAssertThrowsError(try HullShape([[0, 0, 0], [1, 0, 0], [0, 0, 1], [1, 0, 1]], name: "sheet"))
  }

  func testACrateFallsAndStands() throws {
    let yard = try Yard([MachineLoose("crate", .hull(Self.box([0.5, 0.5, 0.5])), at: [0, 1.25, 0], mass: 20)])
    var lowest = 1.0, touched = 0.0
    yard.run(2) { t in
      lowest = min(lowest, yard[0].position.y)
      if touched == 0, yard[0].position.y < 0.2505 { touched = t }
    }
    XCTAssertEqual(touched, (2 / 9.81).squareRoot(), accuracy: 0.012)
    XCTAssertGreaterThan(lowest, 0.24)
    XCTAssertEqual(yard[0].position.y, 0.25, accuracy: 1e-4)
    XCTAssertEqual(simd_length(yard[0].turn.imag), 0, accuracy: 1e-3)
    XCTAssertTrue(yard.loose.sleeps(0))
  }

  func testAStackStands() throws {
    let yard = try Yard((0..<6).map { MachineLoose("crate \($0)", .hull(Self.box([0.4, 0.4, 0.4])), at: [0, 0.2 + 0.4 * Double($0), 0], mass: 15) })
    yard.run(4)
    for i in 0..<6 {
      XCTAssertEqual(yard[i].position.y, 0.2 + 0.4 * Double(i), accuracy: 0.003)
      XCTAssertEqual(simd_length(yard[i].position * [1, 0, 1]), 0, accuracy: 0.002)
      XCTAssertTrue(yard.loose.sleeps(i), "crate \(i)")
    }
  }

  func testSlidesByItsGripOnASlope() throws {
    // 20 degrees: it holds with 0.5, and with 0.2 it slides at g (sin - 0.2 cos). The slope is of many triangles.
    let tilt = 20 * Double.pi / 180, q = Q(angle: tilt, axis: [0, 0, 1])
    for grip in [0.5, 0.2] {
      let yard = try Yard([MachineLoose("crate", .hull(Self.box([0.4, 0.3, 0.4])), at: q.act([6, 0.15, 0.05]) , turn: q, mass: 10, grip: grip)], ground: [Self.floor(20, cells: 40, tilt: tilt)])
      yard.run(1)
      let gone = simd_dot(q.act([6, 0.15, 0.05]) - yard[0].position, q.act([1, 0, 0]))
      let want = grip > 0.4 ? 0 : 0.5 * 9.81 * (sin(tilt) - grip * cos(tilt))
      XCTAssertEqual(gone, want, accuracy: 0.02, "grip \(grip)")
      XCTAssertEqual(simd_dot(yard[0].position, q.act([0, 1, 0])), 0.15, accuracy: 0.002)
      XCTAssertEqual(yard[0].position.z, 0.05, accuracy: 0.002)
    }
  }

  func testABallRolls() throws {
    // Without slip a full ball goes down a slope with 5/7 of what a thing without friction would.
    let tilt = 10 * Double.pi / 180, q = Q(angle: tilt, axis: [0, 0, 1])
    let yard = try Yard([MachineLoose("ball", .ball(center: .zero, radius: 0.2), at: q.act([6, 0.2, 0.03]), mass: 5)], ground: [Self.floor(20, cells: 40, tilt: tilt)])
    yard.run(1)
    let gone = simd_dot(q.act([6, 0.2, 0.03]) - yard[0].position, q.act([1, 0, 0]))
    XCTAssertEqual(gone, 0.5 * 5 / 7 * 9.81 * (sin(tilt) - 0.01 * cos(tilt)), accuracy: 0.03)
    XCTAssertEqual(simd_length(yard.spin(0)) * 0.2, simd_length(yard.speed(0)), accuracy: 0.03)
  }

  func testBounces() throws {
    let yard = try Yard([MachineLoose("ball", .ball(center: .zero, radius: 0.1), at: [0, 1.1, 0], mass: 1, bounce: 0.7)])
    var top = 0.0, down = false
    yard.run(1.0) { _ in
      if yard.speed(0).y > 0 { down = true }
      if down { top = max(top, yard[0].position.y - 0.1) }
    }
    XCTAssertEqual(top, 0.49, accuracy: 0.05)
  }

  func testWhatOneGetsTheOtherLoses() throws {
    // No ground under them and no weight: two crates and a ball fly into each other off centre.
    let c = MachineChassis(mass: 1, center: .zero, inertia: M3(1), corners: [], level: -100)
    let ground = try GroundPlan(c, up: [0, 1, 0], controls: 0)
    let loose = try LooseSolver([
      MachineLoose("a", .hull(Self.box([0.5, 0.5, 0.5])), at: [-1, 0.1, 0], turn: Q(angle: 0.3, axis: simd_normalize([1, 1, 0])), mass: 20, speed: [4, 0, 0]),
      MachineLoose("b", .hull(Self.box([0.3, 0.8, 0.5])), at: [1, 0, 0.1], mass: 8, speed: [-3, 0, 0], spin: [0, 1, 2]),
      MachineLoose("c", .ball(center: .zero, radius: 0.2), at: [0, 1, 0], mass: 5, speed: [0, -3, 0]),
    ], solids: [], ground: ground, gravity: .zero)
    func spin() -> V3 {
      (0..<3).reduce(V3.zero) { sum, i in
        let s = loose.state + i * LooseSolver.size, x = V3(s[0], s[1], s[2]), v = V3(s[7], s[8], s[9]), w = V3(s[10], s[11], s[12]), m = [20.0, 8, 5][i]
        let t = M3(loose.read()[i].turn)
        let own = i == 0 ? M3(diagonal: V3(repeating: 20 * 0.5 / 12)) : i == 1 ? M3(diagonal: [8 * (0.64 + 0.25) / 12, 8 * (0.09 + 0.25) / 12, 8 * (0.09 + 0.64) / 12]) : M3(diagonal: V3(repeating: 0.4 * 5 * 0.04))
        return sum + simd_cross(x, v * m) + t * own * t.transpose * w
      }
    }
    let before = loose.momentum, turning = spin()
    var knocked = false
    for _ in 0..<120 {
      loose.begin(Self.tick)
      for _ in 0..<34 {
        loose.act(Self.tick / 34) { _ in .init() }
        loose.advance(Self.tick / 34)
      }
      if simd_distance(V3(loose.state[7], loose.state[8], loose.state[9]), [4, 0, 0]) > 1 { knocked = true }
    }
    XCTAssertTrue(knocked)
    XCTAssertEqual(simd_distance(loose.momentum, before), 0, accuracy: 1e-9)
    XCTAssertEqual(simd_distance(spin(), turning), 0, accuracy: 0.05)
  }

  func testWhatIsDrawnInsideAnotherComesOutGently() throws {
    let yard = try Yard([
      MachineLoose("one", .hull(Self.box([0.4, 0.4, 0.4])), at: [0, 0.2, 0], mass: 10), MachineLoose("two", .hull(Self.box([0.4, 0.4, 0.4])), at: [0.37, 0.2, 0], mass: 10),
      MachineLoose("sunk", .hull(Self.box([0.4, 0.4, 0.4])), at: [3, 0.15, 0], mass: 10),
    ])
    var fastest = 0.0
    yard.run(1.5) { _ in for i in 0..<3 { fastest = max(fastest, simd_length(yard.speed(i))) } }
    XCTAssertLessThan(fastest, 2.5)
    XCTAssertGreaterThan(simd_distance(yard[0].position, yard[1].position), 0.395)
    XCTAssertEqual(yard[2].position.y, 0.2, accuracy: 0.02)
  }

  func testWakesWhenItsSupportGoes() throws {
    let yard = try Yard([
      MachineLoose("under", .hull(Self.box([0.4, 0.4, 0.4])), at: [0, 0.2, 0], mass: 10, grip: 0.1, pushes: [.init(time: 1.5, impulse: [60, 0, 0])]),
      MachineLoose("over", .hull(Self.box([0.4, 0.4, 0.4])), at: [0, 0.6, 0], mass: 10, grip: 0.1),
    ])
    yard.run(1.4)
    XCTAssertTrue(yard.loose.sleeps(0) && yard.loose.sleeps(1))
    yard.run(1.6)
    XCTAssertGreaterThan(yard[0].position.x, 1)
    XCTAssertLessThan(yard[1].position.y, 0.3)
  }

  func testStandsOnBoxesAndTheirEdges() throws {
    // A table of a box mesh that is smaller than the crate, and one that the crate hangs half over.
    func table(_ size: V3, _ at: V3) -> MachineGround {
      let h = try! HullShape(Self.box(size), name: "table")
      return MachineGround("table", corners: h.points.map { $0 + at }, indices: h.triangles)
    }
    let yard = try Yard(
      [MachineLoose("wide", .hull(Self.box([1, 0.2, 1])), at: [0, 0.62, 0], mass: 10), MachineLoose("half", .hull(Self.box([1, 0.2, 1])), at: [3.3, 0.62, 0], mass: 10),
       MachineLoose("off", .hull(Self.box([1, 0.2, 1])), at: [6.45, 0.62, 0], mass: 10)],
      ground: [table([0.3, 0.5, 0.3], [0, 0.25, 0]), table([0.8, 0.5, 0.8], [3, 0.25, 0]), table([0.8, 0.5, 0.8], [6, 0.25, 0])])
    yard.run(3)
    XCTAssertEqual(yard[0].position.y, 0.6, accuracy: 0.002)
    XCTAssertEqual(yard[1].position.y, 0.6, accuracy: 0.002)
    XCTAssertLessThan(yard[2].position.y, 0.5)
  }

  func testATickAloneIsTheSame() throws {
    // From a kept state the rest goes the same way, to the last bit.
    func make() throws -> Yard {
      try Yard((0..<12).map { MachineLoose("crate \($0)", .hull(Self.box([0.4, 0.4, 0.4])), at: [0.02 * Double($0 % 3), 0.3 + 0.45 * Double($0), 0.03 * Double($0 % 2)], mass: 15) })
    }
    let one = try make(), two = try make()
    one.run(1)
    var kept = [Double](repeating: 0, count: one.loose.stateSize)
    kept.withUnsafeMutableBufferPointer { one.loose.save(into: $0.baseAddress!) }
    one.run(1)
    kept.withUnsafeBufferPointer { two.loose.load(from: $0.baseAddress!) }
    two.run(1)
    for i in 0..<one.loose.stateSize { XCTAssertEqual(one.loose.state[i], two.loose.state[i]) }
  }
}
