import XCTest
import simd

@testable import MetalGraphicsMachines

final class SkidMarksTests: XCTestCase {
  /// A tyre on flat ground that goes through `place` (x, z) and points along `ahead`.
  private func scuffs(
    _ ticks: Int, burns: Float = 10_000, ahead: (Float) -> SIMD2<Float> = { _ in [0, 1] }, place: (Float) -> SIMD2<Float>
  ) -> [Scuff] {
    (0 ..< ticks).map {
      let t = Float($0) / 120
      let p = place(t)
      return Scuff(at: [p.x, 0, p.y], burns: burns, ahead: ahead(t), slides: .zero)
    }
  }
  private func straight(_ ticks: Int = 120, burns: Float = 10_000, ahead: SIMD2<Float> = [0, 1]) -> [Scuff] {
    scuffs(ticks, burns: burns, ahead: { _ in ahead }) { [0, 20 * $0] }
  }
  /// Round a circle of 8 m at `speed`, pointing `slip` radians inside of the way it goes.
  private func circle(_ ticks: Int, speed: Float = 12, slip: Float = 0.3, burns: Float = 8_000) -> [Scuff] {
    let turn = speed / 8
    return scuffs(ticks, burns: burns, ahead: { [-sin($0 * turn + slip), cos($0 * turn + slip)] }) { [8 * cos($0 * turn), 8 * sin($0 * turn)] }
  }
  private func marks(_ scuffs: [Scuff]) -> SkidMarks {
    var marks = SkidMarks(corners: 1)
    for s in scuffs { marks.add([s]) }
    return marks
  }

  private func ground(_ v: SIMD4<Float>) -> SIMD2<Float> { [v.x, v.z] }
  private func long(_ m: SkidMark) -> Float { simd_distance(ground(m.from), ground(m.to)) }
  private func half(_ x: Float, _ y: Float) -> Float { simd_length(SIMD2(x, y)) }
  private func area(_ m: SkidMark) -> Float {
    let a = ground(m.from), b = ground(m.to), e = SIMD2(m.edges.x, m.edges.y), f = SIMD2(m.edges.z, m.edges.w)
    let c = [a + e, b + f, b - f, a - e]
    return abs(c.indices.reduce(0) { $0 + c[$1].x * c[($1 + 1) % 4].y - c[($1 + 1) % 4].x * c[$1].y }) / 2
  }
  private func rubber(_ marks: [SkidMark]) -> Float { marks.reduce(0) { $0 + area($1) * ($1.from.w + $1.to.w) / 2 } }
  /// Joules of the ticks after the first contact.
  private func burnt(_ scuffs: [Scuff]) -> Float { scuffs.dropFirst().reduce(0) { $0 + $1.burns / 120 } }
  private func finite(_ m: SkidMark) -> Bool {
    [m.from, m.to, m.edges].allSatisfy { v in (0 ..< 4).allSatisfy { v[$0].isFinite } }
  }
  private func shared(_ a: SkidMark, _ b: SkidMark) -> Bool {
    a.to == b.from && a.edges.z == b.edges.x && a.edges.w == b.edges.y
  }

  func testALockedWheelLeavesOneStrip() {
    let marks = marks(straight()).marks
    XCTAssertFalse(marks.isEmpty)
    for (a, b) in zip(marks, marks.dropFirst()) { XCTAssert(shared(a, b)) }
    for m in marks {
      XCTAssertEqual(half(m.edges.x, m.edges.y), 0.08, accuracy: 1e-4)
      XCTAssertEqual(half(m.edges.z, m.edges.w), 0.08, accuracy: 1e-4)
    }
    XCTAssertEqual(marks[0].from.w, 0)
    XCTAssertEqual(marks[marks.count / 2].to.w, 3125, accuracy: 3125 * 0.02)
    XCTAssertGreaterThan(marks.last!.to.z - marks[0].from.z, 20 - 0.3)
  }

  func testTheRubberIsTheJoulesBurnt() {
    for motion in [straight(), circle(600)] {
      XCTAssertEqual(rubber(marks(motion).marks), burnt(motion), accuracy: burnt(motion) * 0.03)
    }
  }

  func testSidewaysIsAsWideAsTheContactIsLong() {
    let marks = marks(straight(ahead: [1, 0])).marks
    XCTAssertFalse(marks.isEmpty)
    for m in marks { XCTAssertEqual(half(m.edges.z, m.edges.w), 0.06, accuracy: 1e-4) }
  }

  func testCurvesHaveSharedEdges() {
    let gentle = scuffs(240) { [2 * sin($0), 20 * $0] }
    for motion in [gentle, circle(600), circle(600, speed: 2)] {
      let marks = marks(motion).marks
      XCTAssertGreaterThan(marks.count, 50)
      for (a, b) in zip(marks, marks.dropFirst()) { XCTAssert(shared(a, b)) }
      for m in marks {
        // Neither end of the edges goes back, so that no piece is folded over its neighbour.
        let way = ground(m.to) - ground(m.from), turn = SIMD2(m.edges.z - m.edges.x, m.edges.w - m.edges.y)
        XCTAssertGreaterThan(simd_dot(way + turn, way), 0)
        XCTAssertGreaterThan(simd_dot(way - turn, way), 0)
      }
    }
  }

  func testACuspBreaksTheEdge() {
    for speed: Float in [20, 1] {
      let marks = marks(scuffs(240) { [0, speed * (1 - abs($0 - 1))] }).marks
      var broken = 0
      for (a, b) in zip(marks, marks.dropFirst()) where !shared(a, b) {
        XCTAssertEqual(a.to, b.from)
        broken += 1
      }
      XCTAssertEqual(broken, 1)
      for m in marks {
        XCTAssert(finite(m))
        XCTAssertLessThanOrEqual(max(half(m.edges.x, m.edges.y), half(m.edges.z, m.edges.w)), 0.15)
      }
    }
  }

  func testOnTheSpotItLeavesSpots() {
    let motion = scuffs(120, burns: 30_000) { _ in [3, 4] }
    let marks = marks(motion).marks
    XCTAssertGreaterThan(marks.count, 10)
    for m in marks {
      XCTAssert(finite(m))
      XCTAssertEqual(long(m), 0.12, accuracy: 1e-4)
      XCTAssertEqual(half(m.edges.x, m.edges.y), 0.08, accuracy: 1e-4)
    }
    XCTAssertEqual(rubber(marks), burnt(motion), accuracy: burnt(motion) * 0.1)
  }

  func testNoBurningNoMarks() {
    XCTAssert(marks(straight(burns: 0)).marks.isEmpty)
    XCTAssert(marks(Array(repeating: .air, count: 60)).marks.isEmpty)
  }

  func testTheAirBreaksTheStrip() {
    var motion = straight()
    for i in 40 ..< 43 { motion[i] = .air }
    let marks = marks(motion).marks
    XCTAssertEqual(zip(marks, marks.dropFirst()).filter { $0.to != $1.from }.count, 1)
    for m in marks { XCTAssertFalse(m.from.z < motion[43].at.z && m.to.z > motion[39].at.z) }
  }

  func testAJumpIsNotBridged() {
    var motion = straight()
    for i in 60 ..< motion.count { motion[i].at.z += 5 }
    let marks = marks(motion).marks
    XCTAssertEqual(zip(marks, marks.dropFirst()).filter { $0.to != $1.from }.count, 1)
    for m in marks { XCTAssertLessThan(long(m), 0.7) }
  }

  /// Two tyres that do all of the above, one after the other.
  private var drive: [[Scuff]] {
    var air = straight(20)
    for i in air.indices { air[i] = .air }
    let parts: [[Scuff]] = [
      straight(), air, circle(150), scuffs(90, burns: 30_000) { _ in [1, 1] }, straight(80, burns: 0),
      scuffs(150) { [0, 4 * (0.6 - abs($0 - 0.6))] }, straight(100, burns: 300), straight(60, ahead: [1, 0]),
      scuffs(200, burns: 3_000) { [sin(3 * $0), $0] },
    ]
    let one = parts.flatMap { $0 }
    let other = Array(one.dropFirst(333)) + Array(one.prefix(333))
    return zip(one, other).map { [$0, $1] }
  }

  func testCutAndCountAreThoseOfAFreshOne() {
    let drive = drive
    var fresh = [SkidMarks(corners: 2)]
    for row in drive {
      var next = fresh[fresh.count - 1]
      next.add(row)
      fresh.append(next)
    }
    let full = fresh[fresh.count - 1]
    XCTAssertGreaterThan(full.marks.count, 500)
    XCTAssertEqual(full.tick, drive.count - 1)
    for t in -1 ..< drive.count { XCTAssertEqual(full.count(at: t), fresh[t + 1].marks.count, "tick \(t)") }
    for (a, b) in zip(fresh, fresh.dropFirst()) { XCTAssertEqual(Array(b.marks.prefix(a.marks.count)), a.marks) }

    var cuts = Array(stride(from: -1, to: drive.count, by: 37))
    cuts += [0, 126, 127, 128, 255, 256, drive.count - 2, drive.count - 1]
    var twice = full
    for t in cuts.sorted(by: >) + cuts {
      var cut = full
      cut.cut(after: t)
      XCTAssertEqual(cut.tick, t)
      XCTAssertEqual(cut.marks, fresh[t + 1].marks, "tick \(t)")
      for row in drive.dropFirst(t + 1) { cut.add(row) }
      XCTAssertEqual(cut.marks, full.marks, "after tick \(t)")
      XCTAssertEqual(cut.tick, full.tick)

      // One that is cut again and again.
      twice.cut(after: t)
      for row in drive.dropFirst(twice.tick + 1) { twice.add(row) }
      XCTAssertEqual(twice.marks, full.marks, "after tick \(t)")
      for u in stride(from: 0, to: drive.count, by: 97) { XCTAssertEqual(twice.count(at: u), full.count(at: u)) }
    }
  }

  func testTenMinutesOfFourCornersAreQuick() {
    let one = circle(72_000, speed: 20)
    let rows = one.map { s in
      (0 ..< 4).map { i in Scuff(at: s.at + [Float(i), 0, 0], burns: s.burns, ahead: s.ahead, slides: s.slides) }
    }
    var marks = SkidMarks(corners: 4)
    let took = ContinuousClock().measure {
      for row in rows { marks.add(row) }
    }
    print("SkidMarks: 72 000 ticks of four corners in \(took), \(marks.marks.count) pieces")
    XCTAssertGreaterThan(marks.marks.count, 280_000)
    XCTAssertLessThan(took, .seconds(0.5))
  }
}
