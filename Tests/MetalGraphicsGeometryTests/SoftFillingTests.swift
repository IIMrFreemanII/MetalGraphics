import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

/// A closed surface filled with boxes, for something that is soft all through.
final class SoftFillingTests: XCTestCase {
  typealias V = SIMD3<Float>
  typealias Surface = (points: [V], triangles: [SIMD3<UInt32>])
  private let still = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

  private func surface(_ mesh: PolyMesh, at: V = .zero) -> Surface {
    let soft = SoftSurface(mesh)
    return (soft.points.map { $0 + at }, soft.triangles)
  }
  private func ball(_ radius: Float = 1, around: Int = 100, rings: Int = 50, at: V = .zero) -> Surface {
    var points = [V](), triangles = [SIMD3<UInt32>]()
    for j in 1..<rings {
      for i in 0..<around {
        let a = Float(i) / Float(around) * 2 * .pi, b = Float(j) / Float(rings) * .pi
        points.append(at + radius * V(sin(b) * cos(a), cos(b), sin(b) * sin(a)))
      }
    }
    let top = UInt32(points.count), bottom = top + 1
    points += [at + [0, radius, 0], at - [0, radius, 0]]
    func n(_ i: Int, _ j: Int) -> UInt32 { UInt32((j - 1) * around + i % around) }
    for i in 0..<around {
      triangles.append([top, n(i + 1, 1), n(i, 1)])
      triangles.append([bottom, n(i, rings - 1), n(i + 1, rings - 1)])
      for j in 1..<rings - 1 {
        triangles.append([n(i, j), n(i + 1, j), n(i + 1, j + 1)])
        triangles.append([n(i, j), n(i + 1, j + 1), n(i, j + 1)])
      }
    }
    return (points, triangles)
  }
  /// An outline in x and y, gone round with the left hand up, drawn out along z.
  private func prism(_ outline: [SIMD2<Float>], _ deep: Float) -> Surface {
    let n = outline.count
    let points = outline.map { V($0.x, $0.y, 0) } + outline.map { V($0.x, $0.y, deep) }
    var faces = [(0..<n).reversed().map { $0 }, (n..<2 * n).map { $0 }]
    for i in 0..<n { faces.append([i, (i + 1) % n, (i + 1) % n + n, i + n]) }
    return surface(PolyMesh(points: points, faces: faces))
  }
  private func joined(_ a: Surface, _ b: Surface, turned: Bool = false) -> Surface {
    let n = UInt32(a.points.count)
    return (a.points + b.points, a.triangles + b.triangles.map { t in turned ? [t.x + n, t.z + n, t.y + n] : [t.x + n, t.y + n, t.z + n] })
  }
  private func volume(_ s: Surface) -> Float {
    Float(s.triangles.reduce(0.0) { sum, t in
      let a = SIMD3<Double>(s.points[Int(t.x)]), b = SIMD3<Double>(s.points[Int(t.y)]), c = SIMD3<Double>(s.points[Int(t.z)])
      return sum + dot(a, cross(b, c))
    } / 6)
  }
  private func filled(_ s: Surface, _ cell: Float, file: StaticString = #filePath, line: UInt = #line) throws -> SoftFilling {
    let f = try SoftFilling(s.points, s.triangles, cell: cell)
    XCTAssertEqual(f.cells.count, f.fill.count, file: file, line: line)
    XCTAssertEqual(f.fill.reduce(0, +) * f.size.x * f.size.y * f.size.z, f.volume, accuracy: 1e-4 * f.volume, file: file, line: line)
    let (joints, shares) = f.ties(s.points, s.triangles)
    var worst: Float = 0
    for (i, p) in s.points.enumerated() {
      XCTAssertGreaterThanOrEqual(shares[i].min(), 0, file: file, line: line)
      XCTAssertEqual(shares[i].sum(), 1, accuracy: 1e-5, file: file, line: line)
      var at = V.zero
      for k in 0..<4 { at += f.nodes[Int(joints[i][k])] * shares[i][k] }
      worst = max(worst, simd_reduce_max(simd_abs(at - p) / f.size))
    }
    XCTAssertLessThan(worst, 0.002, "ties give the place back", file: file, line: line)
    return f
  }
  /// How many pieces the boxes are in, two that share a node being in one.
  private func pieces(_ f: SoftFilling) -> Int {
    var up = Array(0..<f.nodes.count)
    func root(_ i: Int) -> Int {
      var i = i
      while up[i] != i { i = up[i] }
      return i
    }
    for c in f.cells { for k in 1..<8 { up[root(Int(c[k]))] = root(Int(c[0])) } }
    return Set(up.indices.map(root)).count
  }
  private func middle(_ f: SoftFilling, _ c: Int) -> V { (f.nodes[Int(f.cells[c][0])] + f.nodes[Int(f.cells[c][7])]) / 2 }

  func testABoxIsFilledWhole() throws {
    let low = V(0.3, -1.7, 2.2), s = surface(box([0.5, 1, 1.5]), at: low + [0.5, 1, 1.5]), f = try filled(s, 0.25)
    XCTAssertEqual(f.cells.count, 4 * 8 * 12)
    XCTAssertEqual(f.nodes.count, 5 * 9 * 13)
    XCTAssertTrue(f.fill.allSatisfy { $0 == 1 })
    XCTAssertEqual(f.volume, 6, accuracy: 1e-5)
    XCTAssertEqual(f.open, 0)
    let least = s.points.reduce(s.points[0], simd_min), most = s.points.reduce(s.points[0], simd_max)
    XCTAssertEqual(f.nodes.reduce(f.nodes[0], simd_min), least)
    XCTAssertEqual(f.nodes.reduce(f.nodes[0], simd_max), most)
    for c in f.cells {
      for k in 0..<8 { XCTAssertLessThan(distance(f.nodes[Int(c[k])], f.nodes[Int(c[0])] + f.size * V(Float(k & 1), Float(k >> 1 & 1), Float(k >> 2))), 1e-5) }
    }
  }
  func testAnL() throws {
    func l(_ step: Float) -> Surface { prism([[0, 0], [2, 0], [2, step], [step, step], [step, 2], [0, 2]], 1) }
    let even = try filled(l(1), 0.25)
    XCTAssertEqual(even.cells.count, (64 - 16) * 4)
    XCTAssertTrue(even.fill.allSatisfy { $0 == 1 })
    for c in even.cells.indices { let m = middle(even, c); XCTAssertTrue(m.x < 1 || m.y < 1) }
    let odd = try filled(l(1.1), 0.25)
    XCTAssertEqual(odd.volume, volume(l(1.1)), accuracy: 1e-4)
    XCTAssertEqual(pieces(odd), 1)
  }
  func testABall() throws {
    let s = ball(), f = try filled(s, 2 / 12)
    XCTAssertEqual(f.volume, volume(s), accuracy: 0.002 * volume(s))
    XCTAssertEqual(f.open, 0)
    XCTAssertLessThan(f.fill.max()!, 1.01)
    for c in f.cells.indices where length(middle(f, c)) < 1 - length(f.size) / 2 - 0.02 { XCTAssertEqual(f.fill[c], 1, accuracy: 0.01) }
    XCTAssertEqual(pieces(f), 1)
  }
  func testABallTurnedInsideOutAndHoled() throws {
    let s = ball(), turn = simd_quatf(angle: 1.1, axis: normalize([1, 2, 3]))
    let askew = (s.points.map { turn.act($0) }, s.triangles), f = try filled(askew, 2 / 12)
    XCTAssertEqual(f.volume, volume(askew), accuracy: 0.002 * volume(askew))
    XCTAssertEqual(f.open, 0)
    let inside = try filled((askew.0, askew.1.map { [$0.x, $0.z, $0.y] }), 2 / 12)
    XCTAssertEqual(inside.nodes, f.nodes)
    XCTAssertEqual(inside.cells, f.cells)
    XCTAssertEqual(inside.fill, f.fill)
    let holed = try filled((askew.0, askew.1.enumerated().filter { $0.offset != 2001 }.map(\.element)), 2 / 12)
    XCTAssertGreaterThan(holed.open, 0)
    XCTAssertLessThan(holed.open, 0.01)
    XCTAssertEqual(Float(holed.cells.count), Float(f.cells.count), accuracy: 0.01 * Float(f.cells.count))
    XCTAssertEqual(holed.volume, f.volume, accuracy: 0.01 * f.volume)
    let half = try SoftFilling(s.points, s.triangles.filter { t in (0..<3).allSatisfy { s.points[Int(t[$0])].y > -0.01 } }, cell: 2 / 12)
    XCTAssertGreaterThan(half.open, 0.2)
  }
  func testTheArmsOfAUDoNotKnowOfEachOther() throws {
    let outline: [SIMD2<Float>] = [[-1, 0], [1, 0], [1, 1.5], [0.2, 1.5], [0.2, 0.5], [0.05, 0.5], [0.05, 1.5], [-1, 1.5]]
    let soft = SoftSurface(PolyMesh(points: prism(outline, 0.5).points, faces: prism(outline, 0.5).triangles.map { [Int($0.x), Int($0.y), Int($0.z)] })).split(longest: 0.1)
    let s: Surface = (soft.points, soft.triangles), f = try filled(s, 0.25), joints = f.ties(s.points, s.triangles).joints
    var left = Set<UInt32>(), right = Set<UInt32>()
    for (i, p) in s.points.enumerated() where p.y > 1 && p.z > 0.05 && p.z < 0.45 {
      if abs(p.x - 0.05) < 1e-4 { left.formUnion((0..<4).map { joints[i][$0] }) }
      if abs(p.x - 0.2) < 1e-4 { right.formUnion((0..<4).map { joints[i][$0] }) }
    }
    XCTAssertFalse(left.isEmpty || right.isEmpty)
    XCTAssertTrue(left.isDisjoint(with: right))
    XCTAssertEqual(pieces(f), 1)
  }
  func testTwoThingsInOnePlace() throws {
    let s = joined(surface(box([0.1, 0.1, 0.1]), at: [0.1, 0.1, 0.1]), surface(box([0.1, 0.1, 0.1]), at: [0.9, 0.9, 0.9])), f = try filled(s, 1)
    XCTAssertEqual(f.cells.count, 2)
    XCTAssertEqual(f.nodes.count, 16)
    XCTAssertEqual(pieces(f), 2)
  }
  func testHollowAndOverlapping() throws {
    let hollow = try filled(joined(ball(), ball(0.6), turned: true), 2 / 12)
    for c in hollow.cells.indices { XCTAssertGreaterThan(length(middle(hollow, c)), 0.6 - length(hollow.size) / 2) }
    XCTAssertEqual(hollow.volume, volume(ball()) - volume(ball(0.6)), accuracy: 0.002 * hollow.volume)
    let two = try filled(joined(ball(), ball(at: [1, 0, 0])), 2 / 12)
    // Both, but for what they have in common.
    let both = 2 * volume(ball()) - Float.pi * 5 / 12
    XCTAssertEqual(two.volume, both, accuracy: 0.01 * both)
    XCTAssertEqual(pieces(two), 1)
  }
  func testAThinPlateAskew() throws {
    let turn = simd_quatf(angle: 0.6, axis: normalize([2, 1, 1])), flat = surface(box([1, 0.0125, 0.7]))
    let s = (flat.points.map { turn.act($0) }, flat.triangles), f = try filled(s, 0.25)
    XCTAssertEqual(pieces(f), 1)
    XCTAssertEqual(f.volume, volume(s), accuracy: 1e-4 * volume(s))
  }
  func testWhatCannotBeFilled() {
    XCTAssertThrowsError(try SoftFilling([], [], cell: 0.1)) { XCTAssertEqual($0 as? SoftFilling.Fault, .empty) }
    XCTAssertThrowsError(try SoftFilling([.zero, [1, 0, 0], [0, 0, 1]], [[0, 1, 2]], cell: 0.1)) { XCTAssertEqual($0 as? SoftFilling.Fault, .empty) }
    let s = surface(box(.one))
    XCTAssertThrowsError(try SoftFilling(s.points, s.triangles, cell: 0.01)) { XCTAssertEqual($0 as? SoftFilling.Fault, .tooMany(8_000_000)) }
  }

  /// Where the points of a surface are when the nodes are at `now`, as the graphics card works it out.
  private func placed(_ f: SoftFilling, _ s: Surface, _ now: [V], from place: V = .zero, _ turn: simd_quatf? = nil, _ scale: V = .one) -> [V] {
    let ties = f.ties(s.points, s.triangles), matrices = f.joints(now, from: place, turn ?? still, scale)
    return s.points.indices.map { v in
      var at = V.zero
      for k in 0..<4 {
        let m = matrices[Int(ties.joints[v][k])], p = s.points[v], x = m.columns.0 * p.x + m.columns.1 * p.y + m.columns.2 * p.z + m.columns.3
        at += V(x.x, x.y, x.z) * ties.shares[v][k]
      }
      return at
    }
  }
  func testTheSurfaceGoesWithTheNodes() throws {
    let soft = SoftSurface(box([0.5, 0.5, 2], 1)).split(longest: 0.09), s: Surface = (soft.points, soft.triangles), f = try filled(s, 0.25)
    for (a, b) in zip(placed(f, s, f.nodes), s.points) { XCTAssertLessThan(distance(a, b), 4e-5) }
    let turn = simd_quatf(angle: 0.7, axis: normalize([1, 2, 3])), place = V(3, -1, 2), scale = V(repeating: 0.5)
    for (a, b) in zip(placed(f, s, f.nodes.map { place + turn.act($0 * scale) }, from: place, turn, scale), s.points) { XCTAssertLessThan(distance(a, b), 4e-5) }
    let stretch = V(1.3, 0.7, 1.1)
    for (a, b) in zip(placed(f, s, f.nodes.map { $0 * stretch }), s.points) { XCTAssertLessThan(distance(a, b * stretch), 4e-5) }
    // Bent into an arc along z, towards y.
    let r: Float = 3
    func bend(_ p: V) -> V { [p.x, r - (r - p.y) * cos(p.z / r), (r - p.y) * sin(p.z / r)] }
    // How much better it is shows when the boxes are small: at the ends, one box deep, the matrices lean to one side.
    let finely = SoftSurface(box([0.5, 0.5, 2], 1)).split(longest: 0.045), t: Surface = (finely.points, finely.triangles), g = try filled(t, 0.0625)
    let now = g.nodes.map(bend), ties = g.ties(t.points, t.triangles)
    var round: Float = 0, straight: Float = 0
    for (v, at) in placed(g, t, now).enumerated() {
      var plain = V.zero
      for k in 0..<4 { plain += now[Int(ties.joints[v][k])] * ties.shares[v][k] }
      round += distance_squared(at, bend(t.points[v]))
      straight += distance_squared(plain, bend(t.points[v]))
    }
    round = (round / Float(t.points.count)).squareRoot()
    straight = (straight / Float(t.points.count)).squareRoot()
    print("MEASURED bent: \(round * 1000) mm off with the matrices, \(straight * 1000) mm with the nodes alone")
    XCTAssertLessThan(10 * round, straight)
  }

  func testSplit() throws {
    // A cube of side 1 with four vertices to each face, its diagonals not shown by the wireframe.
    var drawn = DrawnMesh()
    for axis in 0..<3 {
      for side: Float in [-0.5, 0.5] {
        let first = UInt32(drawn.positions.count), u = (axis + 1) % 3, v = (axis + 2) % 3
        for (a, b): (Float, Float) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] {
          var p = V.zero, n = V.zero
          p[axis] = side
          p[u] = a
          p[v] = b
          n[axis] = 2 * side
          drawn.positions.append(p)
          drawn.normals.append(n)
          drawn.uv.append([a, b])
        }
        drawn.indices += (side > 0 ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2]).map { first + $0 }
        drawn.inner += side > 0 ? [4, 1] : [1, 4]
      }
    }
    let cube = SoftSurface(drawn), fine = cube.split(longest: 0.2)
    XCTAssertEqual(cube.points.count, 8)
    XCTAssertEqual(Array(fine.points.prefix(8)), cube.points)
    XCTAssertEqual(Array(fine.of.prefix(24)), cube.of)
    XCTAssertEqual(fine.area, 6, accuracy: 1e-4)
    var sides = [SIMD2<UInt32>: Int]()
    for t in fine.triangles {
      for k in 0..<3 {
        let a = t[k], b = t[(k + 1) % 3]
        sides[[min(a, b), max(a, b)], default: 0] += 1
        XCTAssertLessThanOrEqual(distance(fine.points[Int(a)], fine.points[Int(b)]), 0.2)
      }
    }
    XCTAssertTrue(sides.values.allSatisfy { $0 == 2 })
    for t in 0..<fine.drawn.indices.count / 3 {
      let v = (0..<3).map { Int(fine.drawn.indices[3 * t + $0]) }, normal = fine.drawn.normals[v[0]]
      let axis = (0..<3).first { abs(normal[$0]) == 1 }!, u = (axis + 1) % 3, w = (axis + 2) % 3
      for k in 0..<3 {
        let p = fine.drawn.positions[v[k]], q = fine.drawn.positions[v[(k + 1) % 3]]
        XCTAssertEqual(fine.drawn.normals[v[k]], normal)
        XCTAssertLessThan(distance(fine.drawn.uv[v[k]], [p[u], p[w]]), 1e-6)
        XCTAssertEqual(p, fine.points[Int(fine.of[v[k]])])
        // On an edge of the cube both ends are at the ends of the same two axes.
        let onEdge = (0..<3).filter { abs(p[$0]) == 0.5 && p[$0] == q[$0] }.count == 2
        XCTAssertEqual(fine.drawn.inner[t] & (1 << k) == 0, onEdge)
      }
    }
    let same = cube.split(longest: 2)
    XCTAssertEqual(same.points, cube.points)
    XCTAssertEqual(same.triangles, cube.triangles)
    XCTAssertEqual(same.drawn, cube.drawn)
    XCTAssertEqual(same.of, cube.of)
  }
  func testInset() {
    let cube = SoftSurface(box(.one, 3)), inner = cube.inset(by: 0.1)
    for (a, b) in zip(cube.points, inner) where simd_reduce_min(simd_abs(a)) == 1 { XCTAssertLessThan(distance(a - b, 0.1 * simd_sign(a)), 1e-4) }
  }

  func testItIsQuick() throws {
    let s = ball(around: 400, rings: 126), clock = ContinuousClock()
    var f: SoftFilling?
    let took = try clock.measure { f = try SoftFilling(s.points, s.triangles, cell: 2 / 26) }
    var tied = 0
    let tying = clock.measure { tied = f!.ties(s.points, s.triangles).joints.count }
    print("MEASURED \(f!.cells.count) boxes from \(s.triangles.count) triangles in \(took), \(tied) points tied in \(tying)")
    let cube = surface(box(.one)), large = try SoftFilling(cube.points, cube.triangles, cell: 2 / 22)
    var best = Duration.seconds(1)
    for _ in 0..<20 { best = min(best, clock.measure { _ = large.joints(large.nodes, from: .zero, still, .one) }) }
    print("MEASURED matrices of \(large.nodes.count) nodes in \(best)")
  }

  // MARK: The surface around it

  /// What belongs to the points of a surface goes on to those that splitting it lays between them.
  func testWhatItsPointsHaveGoesOnToThoseBetween() {
    let whole = SoftSurface(box([0.5, 1, 1.5])), fine = whole.split(longest: 0.2)
    XCTAssertGreaterThan(fine.points.count, 20 * whole.points.count)
    let at = fine.spread(whole.points, overPoints: true) { ($0 + $1) / 2 }, uv = fine.spread(whole.drawn.uv, overPoints: false) { ($0 + $1) / 2 }
    XCTAssertEqual(at.count, fine.points.count)
    XCTAssertLessThan(zip(at, fine.points).map { distance($0, $1) }.max()!, 1e-6)
    XCTAssertEqual(uv.count, fine.of.count)
    XCTAssertLessThan(zip(uv, fine.drawn.uv).map { distance($0, $1) }.max()!, 1e-6)
    // A group has what lies between two of its points, and nothing else.
    let top = fine.spread(whole.points.map { $0.y > 0.5 }, overPoints: true) { $0 && $1 }
    XCTAssertEqual(top, fine.points.map { $0.y > 0.9999 })
    XCTAssertEqual(whole.spread([1, 2, 3], overPoints: true) { $0 + $1 }, [1, 2, 3])
  }
  /// What others meet of something soft is laid anew in even triangles, whatever its own are like: it stays closed, looks the same way, and has the same form.
  func testItsFormInEvenTriangles() throws {
    func laid(_ s: Surface, _ edge: Float) throws -> SoftSurface {
      try SoftSurface(PolyMesh(points: s.points, faces: s.triangles.map { [Int($0.x), Int($0.y), Int($0.z)] })).even(edge: edge)
    }
    func open(_ s: SoftSurface) -> Int {
      var ways = [SIMD2<UInt32>: Int]()
      for t in s.triangles { for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { ways[[min(a, b), max(a, b)], default: 0] += a < b ? 1 : -1 } }
      return ways.values.count { $0 != 0 }
    }
    let rough = ball(), spiky = (rough.points.map { p in p * (1 + 0.02 * sin(40 * p.x) * sin(37 * p.y) * sin(43 * p.z)) }, rough.triangles)
    for (name, s) in [("box", surface(box([0.5, 1, 1.5]))), ("ball", rough), ("rough ball", spiky)] {
      let edge: Float = 0.2, even = try laid(s, edge), grain = SurfaceGrain(even.points, even.triangles)
      XCTAssertEqual(open(even), 0, name)
      XCTAssertEqual(volume((even.points, even.triangles)), volume(s), accuracy: 0.03 * volume(s), name)
      XCTAssertEqual(grain.side, edge, accuracy: 0.12 * edge, name)
      XCTAssertFalse(grain.isUneven, name)
      XCTAssertLessThan(Float(even.triangles.count), 1.3 * even.area / (0.433 * edge * edge), name)
    }
    // The corners of a box stay where they are.
    let even = try laid(surface(box([0.5, 1, 1.5])), 0.2)
    XCTAssertEqual(even.points.count { simd_abs($0) == [0.5, 1, 1.5] }, 8)
    XCTAssertEqual(volume((even.points, even.triangles)), 6, accuracy: 1e-4)
  }
}
