import XCTest
import simd

@testable import MetalGraphicsMachines

/// The tree against trying every triangle.
final class MeshTreeTests: XCTestCase {
  /// SplitMix64.
  private struct Random {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
    mutating func within(_ low: Double, _ high: Double) -> Double { low + (high - low) * Double(next() >> 11) * 0x1p-53 }
    mutating func point(_ low: V3, _ high: V3) -> V3 { V3(within(low.x, high.x), within(low.y, high.y), within(low.z, high.z)) }
  }

  private struct Mesh {
    var corners = [V3](), indices = [UInt32]()
  }

  /// A square of 100 by 100 cells of 0.25 m, two triangles each.
  private func terrain(cells: Int = 100) -> Mesh {
    var random = Random(state: 1), mesh = Mesh()
    for z in 0...cells {
      for x in 0...cells { mesh.corners.append(V3(Double(x) * 0.25, random.within(0, 0.4), Double(z) * 0.25)) }
    }
    for z in 0..<cells {
      for x in 0..<cells {
        let a = UInt32(z * (cells + 1) + x), b = a + 1, c = a + UInt32(cells + 1), d = c + 1
        mesh.indices += [a, c, b, b, c, d]
      }
    }
    return mesh
  }

  private func soup() -> Mesh {
    var random = Random(state: 2), mesh = Mesh()
    for i in 0..<3000 {
      let centre = random.point(V3(repeating: 0), V3(repeating: 10))
      for _ in 0..<3 { mesh.corners.append(centre + random.point(V3(repeating: -0.4), V3(repeating: 0.4))) }
      mesh.indices += [UInt32(3 * i), UInt32(3 * i + 1), UInt32(3 * i + 2)]
    }
    return mesh
  }

  private func near(_ tree: MeshTree, _ low: V3, _ high: V3, room: Int) -> (count: Int, out: [Int32]) {
    var out = [Int32](repeating: -1, count: room)
    let count = out.withUnsafeMutableBufferPointer { tree.near(low, high, into: $0) }
    return (count, out)
  }

  private struct Box {
    let ax, ay, az, bx, by, bz: Double
  }

  private func checkBoxes(_ mesh: Mesh, seed: UInt64) throws {
    let tree = try MeshTree(corners: mesh.corners, indices: mesh.indices)
    XCTAssertEqual(tree.triangleCount, mesh.indices.count / 3)
    var boxes = [Box]()
    for i in 0..<tree.triangleCount {
      let a = mesh.corners[Int(mesh.indices[3 * i])], b = mesh.corners[Int(mesh.indices[3 * i + 1])], c = mesh.corners[Int(mesh.indices[3 * i + 2])]
      let low = simd_min(a, simd_min(b, c)), high = simd_max(a, simd_max(b, c))
      boxes.append(Box(ax: low.x, ay: low.y, az: low.z, bx: high.x, by: high.y, bz: high.z))
    }
    var random = Random(state: seed), some = 0, wrong = 0
    for n in 0..<2000 {
      var low = random.point(tree.lower - V3(repeating: 0.5), tree.upper + V3(repeating: 0.5))
      var high = low + random.point(V3.zero, V3(repeating: n % 100 == 0 ? 8 : 1))
      // Some boxes only touch a triangle's box, at one of its corners.
      if n % 10 == 1 {
        let box = boxes[Int(random.next() % UInt64(boxes.count))]
        low = V3(box.bx, box.by, box.bz)
        high = low + V3(repeating: 0.1)
      }
      var expected = [Int32]()
      for (i, box) in boxes.enumerated()
      where box.ax <= high.x && box.bx >= low.x && box.ay <= high.y && box.by >= low.y && box.az <= high.z && box.bz >= low.z {
        expected.append(Int32(i))
      }
      let got = near(tree, low, high, room: tree.triangleCount)
      if got.count != expected.count || Array(got.out.prefix(got.count)) != expected { wrong += 1 }
      some += expected.isEmpty ? 0 : 1
    }
    XCTAssertEqual(wrong, 0)
    XCTAssertGreaterThan(some, 500)
  }

  func testNearOnTerrainIsAsTryingEveryTriangle() throws { try checkBoxes(terrain(), seed: 3) }
  func testNearOnSoupIsAsTryingEveryTriangle() throws { try checkBoxes(soup(), seed: 4) }

  /// A triangle's plane (normal and offset) as plain numbers, which the test's build handles fast.
  private struct Plane {
    let x, y, z, d: Double
    let a, b, c: V3
  }

  /// Another way than the tree's: where the line crosses the plane, and whether that is inside all three edges.
  private func crossing(_ plane: Plane, _ from: V3, _ to: V3) -> Double? {
    let s0 = plane.x * from.x + plane.y * from.y + plane.z * from.z - plane.d
    let s1 = plane.x * to.x + plane.y * to.y + plane.z * to.z - plane.d
    if (s0 > 0 && s1 > 0) || (s0 < 0 && s1 < 0) || s0 == s1 { return nil }
    let t = s0 / (s0 - s1), p = from + (to - from) * t
    let n = V3(plane.x, plane.y, plane.z), area = simd_dot(simd_cross(plane.b - plane.a, plane.c - plane.a), n)
    for (u, v) in [(plane.a, plane.b), (plane.b, plane.c), (plane.c, plane.a)] where simd_dot(simd_cross(v - u, p - u), n) < -1e-12 * area {
      return nil
    }
    return t
  }

  private func checkLines(_ mesh: Mesh, seed: UInt64) throws {
    let tree = try MeshTree(corners: mesh.corners, indices: mesh.indices)
    let planes = (0..<tree.triangleCount).map { i in
      let (a, b, c, n) = tree.triangle(i)
      return Plane(x: n.x, y: n.y, z: n.z, d: simd_dot(n, a), a: a, b: b, c: c)
    }
    var random = Random(state: seed), hits = 0, wrong = 0
    for n in 0..<2000 {
      let from = random.point(tree.lower - V3(repeating: 0.5), tree.upper + V3(repeating: 0.5))
      var to = from + random.point(V3(repeating: -1), V3(repeating: 1))
      if n % 20 == 0 { to = random.point(tree.lower, tree.upper) }
      // Some run straight along an axis.
      if n % 20 == 1 { to = from - V3(0, 2, 0) }
      var best: (t: Double, triangle: Int)?
      for (i, plane) in planes.enumerated() {
        if let t = crossing(plane, from, to), t < best?.t ?? .infinity { best = (t, i) }
      }
      let got = tree.hit(from: from, to: to)
      if let best, let got {
        hits += 1
        if abs(got.t - best.t) > 1e-12 { wrong += 1 }
        if got.triangle != best.triangle, crossing(planes[got.triangle], from, to).map({ abs($0 - best.t) > 1e-12 }) ?? true { wrong += 1 }
      } else if (best == nil) != (got == nil) {
        wrong += 1
      }
    }
    XCTAssertEqual(wrong, 0)
    XCTAssertGreaterThan(hits, 100)
  }

  func testHitOnTerrainIsAsTryingEveryTriangle() throws { try checkLines(terrain(), seed: 5) }
  func testHitOnSoupIsAsTryingEveryTriangle() throws { try checkLines(soup(), seed: 6) }

  func testTriangleKeepsItsCornersAndNormal() throws {
    let tree = try MeshTree(corners: [V3(0, 0, 0), V3(2, 0, 0), V3(0, 3, 0)], indices: [0, 1, 2])
    let t = tree.triangle(0)
    XCTAssertEqual([t.a, t.b, t.c, t.normal], [V3(0, 0, 0), V3(2, 0, 0), V3(0, 3, 0), V3(0, 0, 1)])
    XCTAssertEqual(tree.lower, V3(0, 0, 0))
    XCTAssertEqual(tree.upper, V3(2, 3, 0))
  }

  private func cube() throws -> MeshTree {
    let corners = (0..<8).map { V3(Double($0 & 1), Double($0 >> 1 & 1), Double($0 >> 2 & 1)) }
    let faces: [[UInt32]] = [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4], [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]]
    return try MeshTree(corners: corners, indices: faces.flatMap { [$0[0], $0[1], $0[2], $0[0], $0[2], $0[3]] })
  }

  func testLinesThroughEdgesAndCornersOfACubeHit() throws {
    let tree = try cube()
    // Through two opposite corners.
    XCTAssertEqual(try XCTUnwrap(tree.hit(from: V3(repeating: -1), to: V3(repeating: 2))).t, 1.0 / 3, accuracy: 1e-12)
    // Along an edge: the two faces that hold it are never crossed, the one across its end is met at the corner.
    XCTAssertEqual(try XCTUnwrap(tree.hit(from: V3(-1, 0, 0), to: V3(2, 0, 0))).t, 1.0 / 3, accuracy: 1e-12)
    XCTAssertEqual(try XCTUnwrap(tree.hit(from: V3(1, 1, 3), to: V3(1, 1, -1))).t, 0.5, accuracy: 1e-12)
    // Through the middle of an edge, and through the edge the two triangles of a face share.
    XCTAssertEqual(try XCTUnwrap(tree.hit(from: V3(-1, -1, 0.5), to: V3(1, 1, 0.5))).t, 0.5, accuracy: 1e-12)
    XCTAssertEqual(try XCTUnwrap(tree.hit(from: V3(0.5, 0.5, -1), to: V3(0.5, 0.5, 1))).t, 0.5, accuracy: 1e-12)
    // From inside, so the back of a face, and a line that stops short.
    XCTAssertEqual(try XCTUnwrap(tree.hit(from: V3(0.5, 0.25, 0.25), to: V3(1.5, 0.25, 0.25))).t, 0.5, accuracy: 1e-12)
    XCTAssertNil(tree.hit(from: V3(0.5, 0.25, 0.25), to: V3(0.9, 0.25, 0.25)))
    XCTAssertNil(tree.hit(from: V3(-1, 2, 0), to: V3(2, 2, 0)))
  }

  func testOfTwoAtTheSameDistanceTheLowerNumberIsHit() throws {
    let corners = [V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0)]
    let tree = try MeshTree(corners: corners, indices: Array([[UInt32]](repeating: [0, 1, 2], count: 20).joined()))
    XCTAssertEqual(tree.hit(from: V3(0.25, 0.25, 1), to: V3(0.25, 0.25, -1))?.triangle, 0)
  }

  func testAFullOutTakesTheLowestNumbersAndCountsAll() throws {
    let tree = try MeshTree(corners: soup().corners, indices: soup().indices)
    let low = V3(2, 2, 2), high = V3(7, 7, 7)
    let all = near(tree, low, high, room: 3000)
    XCTAssertGreaterThan(all.count, 100)
    let expected = Array(all.out.prefix(all.count))
    for room in [0, 1, 2, 7, 64, all.count - 1, all.count] {
      let got = near(tree, low, high, room: room)
      XCTAssertEqual(got.count, all.count)
      XCTAssertEqual(got.out, Array(expected.prefix(room)))
    }
    // Only the given part of a buffer is written.
    var buffer = [Int32](repeating: -1, count: 10)
    let count = buffer.withUnsafeMutableBufferPointer { tree.near(low, high, into: UnsafeMutableBufferPointer(rebasing: $0[0..<4])) }
    XCTAssertEqual(count, all.count)
    XCTAssertEqual(buffer, Array(expected.prefix(4)) + [Int32](repeating: -1, count: 6))
  }

  func testTrianglesOfNoAreaAreLeftOut() throws {
    let corners = [V3(0, 0, 0), V3(1, 1, 1), V3(2, 2, 2), V3(1, 0, 0), V3(0, 1, 0)]
    let tree = try MeshTree(corners: corners, indices: [0, 1, 2, 0, 3, 4, 3, 3, 4, 1, 3, 4])
    XCTAssertEqual(tree.triangleCount, 2)
    XCTAssertEqual(tree.triangle(0).b, V3(1, 0, 0))
    XCTAssertEqual(tree.triangle(1).a, V3(1, 1, 1))
    XCTAssertEqual(tree.upper, V3(1, 1, 1))
    let got = near(tree, V3(repeating: -5), V3(repeating: 5), room: 4)
    XCTAssertEqual(got.count, 2)
    XCTAssertEqual(got.out, [0, 1, -1, -1])
  }

  func testMeshesThatCannotBeTaken() {
    let corners = [V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0)]
    func refused(_ corners: [V3], _ indices: [UInt32], _ words: String, line: UInt = #line) {
      XCTAssertThrowsError(try MeshTree(corners: corners, indices: indices), line: line) { error in
        XCTAssertTrue((error as? MachineError)?.message.contains(words) == true, "\(error)", line: line)
      }
    }
    refused(corners, [0, 1, 3], "index 3")
    refused(corners + [V3(.nan, 0, 0)], [0, 1, 2], "Corner 3")
    refused(corners + [V3(0, .infinity, 0)], [0, 1, 2], "Corner 3")
    refused(corners, [0, 1], "multiple of three")
    refused(corners, [], "no triangle")
    refused(corners, [0, 0, 1], "no triangle")
  }

  /// Many triangles in one place, and sizes that each split at the middle would peel off one by one.
  func testAwkwardMeshesStayShallow() throws {
    var corners = [V3](), indices = [UInt32]()
    for i in 0..<600 {
      let x = pow(2.0, Double(i - 300))
      corners += [V3(x, 0, 0), V3(x * 1.5, 0, 0), V3(x, 1, 0)]
    }
    for _ in 0..<600 { corners += [V3(-1, 0, 0), V3(-2, 0, 0), V3(-1, 1, 0)] }
    indices = (0..<UInt32(corners.count)).map { $0 }
    let tree = try MeshTree(corners: corners, indices: indices)
    XCTAssertEqual(near(tree, V3(repeating: -1e100), V3(repeating: 1e100), room: 0).count, 1200)
    XCTAssertEqual(tree.hit(from: V3(-1.2, 0.2, 1), to: V3(-1.2, 0.2, -1))?.triangle, 600)
  }

  func testTimes() throws {
    let big = terrain(cells: 224), mesh = terrain()
    let clock = ContinuousClock()
    var built: MeshTree?
    let building = try clock.measure { built = try MeshTree(corners: big.corners, indices: big.indices) }
    let tree = try MeshTree(corners: mesh.corners, indices: mesh.indices)
    var random = Random(state: 7)
    let places = (0..<20_000).map { _ in random.point(V3(0, 0, 0), V3(25, 0.4, 25)) }
    var found = 0, hits = 0, out = [Int32](repeating: 0, count: 256)
    let nearing = out.withUnsafeMutableBufferPointer { out in
      clock.measure {
        for p in places { found += tree.near(p - V3(repeating: 0.35), p + V3(repeating: 0.35), into: out) }
      }
    }
    let hitting = clock.measure {
      for p in places where tree.hit(from: p + V3(0, 0.4, 0), to: p - V3(0.1, 0.4, 0.1)) != nil { hits += 1 }
    }
    let count = Double(places.count)
    print("MeshTree: \(built?.triangleCount ?? 0) triangles built in \(building / .milliseconds(1)) ms")
    print("MeshTree: near \(nearing / .microseconds(1) / count) µs, \(Double(found) / count) triangles each")
    print("MeshTree: hit \(hitting / .microseconds(1) / count) µs, \(Double(hits) / count) of lines hit")
  }
}
