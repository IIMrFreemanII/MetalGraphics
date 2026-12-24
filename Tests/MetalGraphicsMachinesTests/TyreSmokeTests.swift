import XCTest
import simd

@testable import MetalGraphicsMachines

/// The smoke over sliding tyres, from scuffs made up for each test.
final class TyreSmokeTests: XCTestCase {
  private typealias Scuffs = (Int, Int) -> Scuff

  private static func burning(_ burns: Float = 30_000, at: SIMD3<Float> = .zero) -> Scuff {
    Scuff(at: at, burns: burns, ahead: [1, 0], slides: .zero)
  }

  private func puffs(_ tick: Int, part: Float = 0, corners: Int = 1, _ scuffs: Scuffs) -> [SmokePuff] {
    var out = [SmokePuff]()
    TyreSmoke.puffs(at: tick, part: part, corners: corners, scuffs: scuffs, into: &out)
    return out
  }

  /// The one puff of the first six ticks, born at tick 5.
  private let single: Scuffs = { tick, _ in tick < 6 ? TyreSmokeTests.burning() : .air }

  /// Four corners far enough apart to tell them from one another, burning so much that even the oldest puffs are not too thin to see.
  private let four: Scuffs = { _, corner in TyreSmokeTests.burning(30_000_000, at: [Float(corner) * 100, 0, 0]) }

  func testNothingBurntOrInTheAir() {
    var out = [SmokePuff(ball: .one, depth: 1)]
    TyreSmoke.puffs(at: 500, corners: 4, scuffs: { _, _ in TyreSmokeTests.burning(0) }, into: &out)
    XCTAssertTrue(out.isEmpty)
    XCTAssertTrue(puffs(500, corners: 4) { _, _ in .air }.isEmpty)
    XCTAssertTrue(puffs(0) { _, _ in TyreSmokeTests.burning() }.isEmpty)
  }

  func testOneSecondOfBurningOnTheSpot() {
    let scuffs: Scuffs = { tick, _ in tick < 120 ? TyreSmokeTests.burning() : .air }
    // The twentieth is born at this moment, so it has no depth yet.
    XCTAssertEqual(puffs(119, scuffs).count, 19)
    XCTAssertEqual(puffs(119, part: 0.5, scuffs).count, 20)
    XCTAssertTrue(puffs(120 + 408 + 6, scuffs).isEmpty)
  }

  func testOnePuffOverItsLife() {
    var life = [SmokePuff]()
    var ended = 0
    for tick in 5...(5 + 410) {
      let now = puffs(tick, single)
      XCTAssertLessThanOrEqual(now.count, 1)
      if let puff = now.first {
        XCTAssertEqual(ended, 0, "it came back")
        life.append(puff)
      } else if !life.isEmpty, ended == 0 {
        ended = tick
      }
    }
    XCTAssertGreaterThan(life.count, 300)
    XCTAssertGreaterThan(ended, 0)
    let greatest = life.map(\.depth).max()!
    for (i, (a, b)) in zip(life, life.dropFirst()).enumerated() {
      XCTAssertGreaterThan(b.ball.w, a.ball.w)
      XCTAssertGreaterThan(b.ball.y, a.ball.y)
      XCTAssertLessThan(simd_distance(SIMD3(a.ball.x, a.ball.y, a.ball.z), SIMD3(b.ball.x, b.ball.y, b.ball.z)), 0.1)
      XCTAssertLessThan(b.ball.w - a.ball.w, 0.1)
      // `life` starts one tick after the birth.
      if i + 1 >= 6 { XCTAssertLessThan(abs(b.depth - a.depth), greatest / 10, "tick \(i + 1)") }
    }
    XCTAssertLessThan(life.last!.depth, 0.01)
  }

  func testWhatThereIsOfSmokeOnlyFalls() {
    var before = Float.infinity
    for tick in (5 + 6)...(5 + 407) {
      guard let puff = puffs(tick, single).first else { continue }
      let amount = puff.depth * puff.ball.w * puff.ball.w
      XCTAssertLessThanOrEqual(amount, before * 1.00001, "tick \(tick)")
      before = amount
    }
    XCTAssertLessThan(before, 0.1)
  }

  func testPartJoinsTicks() {
    let scuffs: Scuffs = { tick, _ in TyreSmokeTests.burning(at: [Float(tick) / 12, 0, 0]) }
    for tick in [10, 11, 100, 407, 413, 600] {
      let a = puffs(tick, part: 0.999, scuffs), b = puffs(tick + 1, scuffs)
      XCTAssertEqual(a.count, b.count, "tick \(tick)")
      // The oldest may be gone from the front; the one born at the next tick has no depth yet.
      for (x, y) in zip(a.suffix(b.count), b) {
        XCTAssertLessThan(simd_distance(x.ball, y.ball), 0.01, "tick \(tick)")
      }
    }
  }

  func testAMomentIsAlwaysTheSame() {
    let first = puffs(300, part: 0.25, corners: 4, four)
    _ = puffs(900, corners: 4, four)
    _ = puffs(40, corners: 4, four)
    XCTAssertFalse(first.isEmpty)
    XCTAssertEqual(puffs(300, part: 0.25, corners: 4, four), first)
    let later = puffs(300, part: 0.25, corners: 4) { tick, corner in tick > 300 ? .air : self.four(tick, corner) }
    XCTAssertEqual(later, first)
  }

  func testTheOldestAreLeftOutOfTooMany() {
    var most = 0, fewestDropped = Int.max
    for tick in 405...420 {
      // Each corner on its own has room for all of its puffs.
      let alone = (0..<4).map { only in puffs(tick, corners: 4) { t, corner in corner == only ? self.four(t, corner) : .air } }
      var lists = alone
      let excess = max(0, lists.reduce(0) { $0 + $1.count } - TyreSmoke.most)
      // They are all born together, so the longest list has the oldest; among equals the higher corner goes first.
      for _ in 0..<excess { lists[(0..<4).max { (lists[$0].count, $0) < (lists[$1].count, $1) }!].removeFirst() }
      let all = puffs(tick, corners: 4, four)
      XCTAssertLessThanOrEqual(all.count, TyreSmoke.most)
      XCTAssertEqual(all, lists.flatMap { $0 }, "tick \(tick)")
      most = max(most, all.count)
      if excess > 0 { fewestDropped = min(fewestDropped, excess) }
    }
    XCTAssertEqual(most, TyreSmoke.most)
    XCTAssertLessThan(fewestDropped, Int.max, "never too many")
  }

  func testAPuffStaysBehindAMovingWheel() {
    let scuffs: Scuffs = { tick, _ in tick < 6 ? TyreSmokeTests.burning(at: [Float(tick) / 6, 0, 0]) : .air }
    let birth: Float = 5.0 / 6
    for tick in 6...400 {
      guard let puff = puffs(tick, scuffs).first else { continue }
      let wheel = Float(tick) / 6
      XCTAssertLessThan(puff.ball.x, wheel, "tick \(tick)")
      XCTAssertLessThanOrEqual(simd_length(SIMD2(puff.ball.x - birth, puff.ball.z)), 0.35 * 0.35 * 20 + 0.3, "tick \(tick)")
    }
    XCTAssertGreaterThan(puffs(300, scuffs).first?.ball.x ?? 0, birth + 2)
  }

  func testItIsCheap() {
    let ticks = 600..<700
    var out = [SmokePuff]()
    let start = Date()
    for tick in ticks { TyreSmoke.puffs(at: tick, corners: 4, scuffs: four, into: &out) }
    let took = -start.timeIntervalSinceNow
    print("TyreSmoke: 100 moments in \(took) s")
    XCTAssertLessThan(took, 0.5)
    XCTAssertGreaterThan(out.count, 200)
  }

  func testOnlyTheTicksInReachAreAskedForAndEachOnce() {
    for tick in [0, 3, 5, 200, 419, 420, 1000, 1005] {
      var asked = Set<SIMD2<Int>>()
      var out = [SmokePuff]()
      TyreSmoke.puffs(
        at: tick, part: 0.5, corners: 4,
        scuffs: { t, corner in
          XCTAssertTrue((max(0, tick - TyreSmoke.reach)...tick).contains(t), "\(t) at \(tick)")
          XCTAssertTrue(asked.insert([t, corner]).inserted, "\(t) of \(corner) twice")
          return self.four(t, corner)
        }, into: &out)
    }
  }
}
