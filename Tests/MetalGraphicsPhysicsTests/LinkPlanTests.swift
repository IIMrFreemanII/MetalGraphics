import XCTest
import simd

@testable import MetalGraphicsPhysics

/// The order in which all that hangs together is solved, tried out on equations with numbers at random, in doubles: what comes out has to solve them, whatever is joined to what.
final class LinkPlanTests: XCTestCase {
  private typealias Pair = SIMD2<Int32>

  func testRopes() throws {
    XCTAssertEqual(try check([Pair(0, -1)], 1), [2, 1, 1, 1, 2])
    XCTAssertEqual(try check([Pair(0, 1)], 2), [3, 2, 1, 2, 2])
    // Ten times as long takes a few rounds more, not ten times as many.
    XCTAssertEqual(try check(rope(20), 20), [40, 70, 69, 101, 6])
    XCTAssertEqual(try check(rope(100), 100), [200, 385, 383, 571, 8])
    XCTAssertEqual(try check(rope(1000), 1000), [2000, 3979, 3974, 5959, 11])
  }
  func testNets() throws {
    for (n, most) in [(2, 10), (6, 20), (10, 34), (20, 72)] {
      let (joints, bodies) = net(n)
      XCTAssertLessThan(try check(joints, bodies)[4], most, "\(n)")
    }
  }
  /// A thousand figures side by side take as many rounds as one, and one plan.
  func testDolls() throws {
    let doll = [Pair(1, 0), Pair(2, 1), Pair(14, 2), Pair(3, 14), Pair(4, 2), Pair(5, 4), Pair(6, 5), Pair(7, 2), Pair(8, 7), Pair(9, 8), Pair(10, 0), Pair(11, 10), Pair(12, 0), Pair(13, 12)]
    XCTAssertEqual(try check(doll, 15), [29, 40, 37, 52, 5])
    XCTAssertEqual(try check((0..<100).flatMap { k in doll.map { $0 &+ Int32(15 * k) } }, 1500), [2900, 4000, 3700, 5200, 5])
  }
  /// Other things side by side: what is not joined to each other has numbers of its own.
  func testManyThings() throws {
    let (net, inNet) = net(3)
    var joints = rope(7), bodies = 7
    for (list, count) in [(net, inNet), ([Pair(0, 1)], 2), (rope(30), 30), ([Pair(0, -1)], 1)] {
      joints += list.map { Pair($0.x + Int32(bodies), $0.y < 0 ? -1 : $0.y + Int32(bodies)) }
      bodies += count
    }
    // In any order.
    var r: UInt64 = 5
    for i in joints.indices.reversed() { r = r &* 6364136223846793005 &+ 1442695040888963407; joints.swapAt(i, Int((r >> 33) % UInt64(i + 1))) }
    _ = try check(joints, bodies)
    XCTAssertEqual(Set(try LinkPlan(joints, bodies: bodies).wholes).count, 5)
  }
  func testWhatIsHeldTwiceOver() throws {
    _ = try check((0..<60).map { Pair(Int32($0), Int32(($0 + 1) % 60)) } + [Pair(0, -1), Pair(30, -1)], 60)
    // A wheel with many spokes, and two bodies with three joints between them.
    XCTAssertEqual(try check((0..<300).flatMap { [Pair(Int32($0) + 1, 0), Pair(Int32($0) + 1, -1)] }, 301)[4], 4)
    _ = try check([Pair(0, 1), Pair(1, 0), Pair(0, 1), Pair(1, -1)], 2)
  }
  /// Boxes that are welded to each other on all sides: up to a point, beyond which it is refused.
  func testBlocks() throws {
    _ = try check(block(4), 64)
    XCTAssertThrowsError(try LinkPlan(block(10), bodies: 1000)) { error in
      guard case ComputeError.failed(let text) = error else { return XCTFail("\(error)") }
      XCTAssertEqual(text, "So many joints hold each other that they cannot be solved at once.")
    }
  }
  /// One group of threads does what has little to do in each round, and as many of the others as there are left before it.
  func testWhatAGroupDoes() throws {
    let short = try LinkPlan(rope(20), bodies: 20), long = try LinkPlan(rope(4000), bodies: 4000)
    XCTAssertEqual(short.group.first, 0)
    XCTAssertEqual(short.group.last, 0)
    XCTAssertGreaterThan(long.group.first, 0)
    XCTAssertLessThan(long.group.first, long.rounds.count)
    for plan in [short, long] {
      XCTAssertEqual(plan.rows.count, 2 * plan.rounds.count + 1)
      XCTAssertEqual(plan.rows.last, SIMD4(UInt32(plan.group.first), UInt32(plan.rounds.count), UInt32(plan.group.last), 0))
      XCTAssertLessThanOrEqual(plan.group.last, plan.group.first)
      for x in plan.rounds[plan.group.first...] { XCTAssertLessThanOrEqual(x.columns, 4 * LinkPlan.threads) }
    }
  }

  // MARK: what is joined

  private func rope(_ n: Int) -> [Pair] { (0..<n).map { Pair(Int32($0), Int32($0) - 1) } }
  private func net(_ n: Int) -> ([Pair], Int) {
    var joints = [Pair](), bodies = Int32((n + 1) * (n + 1))
    func at(_ i: Int, _ k: Int) -> Int32 { Int32(i * (n + 1) + k) }
    func tie(_ a: Int32, _ b: Int32) { joints += [Pair(bodies, a), Pair(bodies, b)]; bodies += 1 }
    for i in 0...n { for k in 0...n { if i < n { tie(at(i, k), at(i + 1, k)) }; if k < n { tie(at(i, k), at(i, k + 1)) } } }
    return (joints + [(0, 0), (0, n), (n, 0), (n, n)].map { Pair(at($0.0, $0.1), -1) }, Int(bodies))
  }
  private func block(_ n: Int) -> [Pair] {
    func at(_ x: Int, _ y: Int, _ z: Int) -> Int32 { Int32(x + n * (y + n * z)) }
    var all = [Pair]()
    for z in 0..<n { for y in 0..<n { for x in 0..<n {
      if x + 1 < n { all.append(Pair(at(x, y, z), at(x + 1, y, z))) }
      if y + 1 < n { all.append(Pair(at(x, y, z), at(x, y + 1, z))) }
      if z + 1 < n { all.append(Pair(at(x, y, z), at(x, y, z + 1))) }
    } } }
    return all
  }

  // MARK: the equations

  /// Solves equations in blocks of six as a plan says, and puts what comes out back into them. How many nodes, links, targets, takes and rounds it has.
  private func check(_ joints: [Pair], _ bodies: Int, line: UInt = #line) throws -> [Int] {
    let plan = try LinkPlan(joints, bodies: bodies), N = plan.nodes.count
    var seed: UInt64 = 11
    func any() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double((seed >> 33) & 0xffffff) / Double(0x800000) - 1 }
    XCTAssertEqual(N, bodies + joints.count, line: line)
    // How a joint takes its two bodies, how heavy these are, how much a joint gives way, and the right side: first that of the bodies.
    let sides = joints.map { _ in [(0..<36).map { _ in any() }, (0..<36).map { _ in any() }] }, mass = (0..<bodies).map { _ in 0.5 + abs(any()) }, soft = joints.map { _ in 1e-3 * (1 + abs(any())) }
    let right = (0..<6 * N).map { _ in any() }
    var D = [Double](repeating: 0, count: 36 * N), x = [Double](repeating: 0, count: 6 * N), A = [Double](repeating: .nan, count: 36 * plan.links.count)
    for (p, node) in plan.nodes.enumerated() {
      let isBody = node.y == 1, i = Int(node.x)
      for q in 0..<6 { D[36 * p + 7 * q] = isBody ? -mass[i] : soft[i]; x[6 * p + q] = right[6 * (isBody ? i : bodies + i) + q] }
      XCTAssertEqual(isBody ? Int(plan.bodies[i]) : Int(plan.joints[i].x), p, line: line)
    }
    for (k, j) in plan.joints.enumerated() {
      for (side, link) in [j.y, j.z].enumerated() {
        let moves = joints[k][side] >= 0
        XCTAssertEqual(moves, link != LinkPlan.none, line: line)
        guard moves else { continue }
        let isFromBody = j.w >> UInt32(side) & 1 == 1
        for r in 0..<6 { for q in 0..<6 { A[36 * Int(link) + 6 * r + q] = isFromBody ? sides[k][side][6 * q + r] : sides[k][side][6 * r + q] } }
      }
    }
    for round in plan.rounds {
      for p in round.nodes { D.replaceSubrange(36 * p..<36 * p + 36, with: Self.inverse(Array(D[36 * p..<36 * p + 36]))) }
      XCTAssertEqual(round.most, plan.nodes[round.nodes].map { Int($0.w) }.max(), line: line)
      for (t, target) in plan.targets[round.targets].enumerated() {
        let isNode = t < round.own, to = Int(target.x)
        if target.w == 1 { for q in 0..<36 { A[36 * to + q] = 0 } }
        for take in plan.takes[Int(target.y)..<Int(target.y + target.z)] {
          let k = Int(take.x), row = Int(take.y), column = Int(take.z)
          for q in 0..<(isNode ? 7 : 6) {
            var y = [Double](repeating: 0, count: 6)
            for r in 0..<6 { for l in 0..<6 { y[r] += D[36 * k + 6 * r + l] * (q < 6 ? A[36 * column + 6 * l + q] : x[6 * k + l]) } }
            for r in 0..<6 {
              var v = 0.0
              for l in 0..<6 { v += A[36 * row + 6 * l + r] * y[l] }
              if q == 6 { x[6 * to + r] -= v } else if isNode { D[36 * to + 6 * r + q] -= v } else { A[36 * to + 6 * r + q] -= v }
            }
          }
        }
      }
    }
    for round in plan.rounds.reversed() {
      for p in round.nodes {
        var y = Array(x[6 * p..<6 * p + 6])
        for l in Int(plan.nodes[p].z)..<Int(plan.nodes[p].z + plan.nodes[p].w) {
          let o = Int(plan.links[l])
          XCTAssertGreaterThanOrEqual(o, round.nodes.upperBound, "What it is linked to goes later.", line: line)
          for r in 0..<6 { for q in 0..<6 { y[r] -= A[36 * l + 6 * r + q] * x[6 * o + q] } }
        }
        for r in 0..<6 { x[6 * p + r] = (0..<6).reduce(0) { $0 + D[36 * p + 6 * r + $1] * y[$1] } }
      }
    }
    // What is left of the equations.
    var left = right
    for i in 0..<bodies { for q in 0..<6 { left[6 * i + q] += mass[i] * x[6 * Int(plan.bodies[i]) + q] } }
    for k in joints.indices {
      let own = 6 * Int(plan.joints[k].x)
      for q in 0..<6 { left[6 * (bodies + k) + q] -= soft[k] * x[own + q] }
      for side in 0..<2 where joints[k][side] >= 0 {
        let i = Int(joints[k][side]), at = 6 * Int(plan.bodies[i])
        for r in 0..<6 { for q in 0..<6 {
          left[6 * (bodies + k) + r] -= sides[k][side][6 * r + q] * x[at + q]
          left[6 * i + q] -= sides[k][side][6 * r + q] * x[own + r]
        } }
      }
    }
    XCTAssertLessThan(left.map { abs($0) }.max()!, 1e-6, line: line)
    return [N, plan.links.count, plan.targets.count, plan.takes.count, plan.rounds.count]
  }
  /// Of six rows of six.
  private static func inverse(_ m: [Double]) -> [Double] {
    var a = m, e = (0..<36).map { $0 % 7 == 0 ? 1.0 : 0 }
    for i in 0..<6 {
      let pivot = (i..<6).max { abs(a[$0 * 6 + i]) < abs(a[$1 * 6 + i]) }!
      if pivot != i { for q in 0..<6 { a.swapAt(i * 6 + q, pivot * 6 + q); e.swapAt(i * 6 + q, pivot * 6 + q) } }
      let v = 1 / a[i * 7]
      for q in 0..<6 { a[i * 6 + q] *= v; e[i * 6 + q] *= v }
      for r in 0..<6 where r != i { let f = a[r * 6 + i]; for q in 0..<6 { a[r * 6 + q] -= f * a[i * 6 + q]; e[r * 6 + q] -= f * e[i * 6 + q] } }
    }
    return e
  }
}
