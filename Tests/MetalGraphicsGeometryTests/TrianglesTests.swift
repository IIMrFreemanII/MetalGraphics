@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class TrianglesTests: XCTestCase {
  private func lay(_ mesh: PolyMesh, _ edge: Double, sharp: Bool = true, scale: SIMD3<Float> = .one, note: @escaping (String) -> Void = { _ in }) throws -> PolyMesh {
    let node = GeometryNode(id: "t", kind: .triangles, settings: ["edge": .number(edge), "sharp": .flag(sharp)])
    let out = try mesh.inTriangles(OperationInput(node, mesh, frame: GeometryFrame(scale: scale), note: note))
    try out.check()
    XCTAssertTrue((0..<out.faceCount).allSatisfy { out.face($0).count == 3 })
    XCTAssertEqual(Set(out.pointIDs).count, out.pointCount)
    XCTAssertEqual(Set(out.faceIDs).count, out.faceCount)
    return out
  }

  /// The sides over `edge`, and the angles in degrees, smallest first.
  private func measure(_ mesh: PolyMesh, _ edge: Double) -> (sides: [Double], angles: [Double]) {
    var sides = [Double](), angles = [Double]()
    for f in 0..<mesh.faceCount {
      let p = mesh.face(f).map { SIMD3<Double>(mesh.positions[Int(mesh.corners[$0])]) }
      for k in 0..<3 {
        let a = p[(k + 1) % 3] - p[k], b = p[(k + 2) % 3] - p[k]
        sides.append(length(a) / edge)
        angles.append(atan2(length(cross(a, b)), dot(a, b)) * 180 / .pi)
      }
    }
    return (sides.sorted(), angles.sorted())
  }

  private func report(_ name: String, _ mesh: PolyMesh, _ edge: Double) -> (sides: [Double], angles: [Double]) {
    let m = measure(mesh, edge), a = m.angles
    print("\(name): \(mesh.faceCount) triangles, sides \(m.sides.first!)…\(m.sides.last!) of the edge, angles \(a.first!)…\(a.last!)°, 1% below \(a[a.count / 100])°")
    return m
  }

  private func area(_ mesh: PolyMesh) -> Double { (0..<mesh.faceCount).reduce(0) { $0 + Double(length(mesh.areaVector($1))) / 2 } }

  private func rimPoints(_ mesh: PolyMesh) -> Set<Int> {
    let topology = PolyTopology(mesh)
    return Set(topology.edges.indices.filter { topology.faces[$0] == 1 }.flatMap { [Int(topology.edges[$0].x), Int(topology.edges[$0].y)] })
  }

  private func quad() -> PolyMesh {
    var mesh = PolyMesh(points: [[-0.5, 0, -0.3], [-0.5, 0, 0.3], [0.5, 0, 0.3], [0.5, 0, -0.3]], faces: [[0, 1, 2, 3]])
    mesh.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, mesh.corners.flatMap { c -> [Float] in
      let p = mesh.positions[Int(c)]
      return [p.x + 0.5, p.z * 2]
    })
    return mesh
  }

  func testASheetOfOneQuad() throws {
    let mesh = quad(), out = try lay(mesh, 0.03)
    let m = report("sheet", out, 0.03)
    XCTAssertEqual(Double(out.faceCount), 0.6 / (0.433 * 0.0009), accuracy: 0.1 * 0.6 / (0.433 * 0.0009))
    XCTAssertGreaterThan(m.sides.first!, 0.45)
    XCTAssertLessThan(m.sides.last!, 1.6)
    XCTAssertGreaterThan(m.angles[m.angles.count / 100], 28)
    XCTAssertEqual(area(out), 0.6, accuracy: 1e-5)
    for p in mesh.positions.indices {
      let at = try XCTUnwrap(out.pointIDs.firstIndex(of: mesh.pointIDs[p]))
      XCTAssertEqual(out.positions[at], mesh.positions[p])
    }
    for p in rimPoints(out) {
      let at = out.positions[p]
      XCTAssertTrue(abs(abs(at.x) - 0.5) < 1e-6 || abs(abs(at.z) - 0.3) < 1e-6, "\(at) is off the rim")
    }
    XCTAssertTrue(out.positions.allSatisfy { $0.y == 0 })
    let uv = out.columns[PolyMesh.uv]!.values
    for (c, p) in out.corners.enumerated() {
      XCTAssertEqual(uv[2 * c], out.positions[Int(p)].x + 0.5, accuracy: 1e-5)
      XCTAssertEqual(uv[2 * c + 1], out.positions[Int(p)].z * 2, accuracy: 1e-5)
    }
  }

  /// A plane is a square that its object makes longer and wider: as that shows them the triangles are even, and as many as on the square.
  func testAStretchedObjectShowsThemEven() throws {
    let mesh = sheet(1)
    for scale in [SIMD3<Float>(4, 1, 1), [-0.6, 0.02, 1.8]] {
      let out = try lay(mesh, 0.03, scale: scale), size = Double(abs(scale.x * scale.z)).squareRoot()
      var shown = out
      shown.positions = out.positions.map { $0 * scale }
      let m = report("stretched \(scale)", shown, 0.03 * size)
      XCTAssertEqual(Double(out.faceCount), 1 / (0.433 * 0.0009), accuracy: 0.1 / (0.433 * 0.0009))
      XCTAssertGreaterThan(m.sides[m.sides.count / 50], 0.65)
      XCTAssertLessThan(m.sides[m.sides.count * 49 / 50], 1.35)
      XCTAssertGreaterThan(m.angles[m.angles.count / 100], 28)
      XCTAssertEqual(area(out), 1, accuracy: 1e-5)
      XCTAssertTrue(out.positions.allSatisfy { max(abs($0.x), abs($0.z)) < 0.500001 })
    }
    // One that is only larger, turned over or flat has those that it has by itself.
    let plain = try lay(mesh, 0.03)
    for scale in [SIMD3<Float>(repeating: 7), [3, -3, 3], [2, 0, 1]] { XCTAssertEqual(try lay(mesh, 0.03, scale: scale), plain, "\(scale)") }
    // What is kept of one is not given to another.
    var graph = GeometryGraph.list()
    try graph.set(graph.insert(.triangles), "edge", .number(0.05))
    let cook = GeometryCook()
    func cooked(_ scale: SIMD3<Float>) throws -> PolyMesh { try cook.cook(graph, frame: GeometryFrame(scale: scale), start: { mesh }).mesh }
    let long = try cooked([4, 1, 1]), square = try cooked(.one)
    XCTAssertNotEqual(long, square)
    XCTAssertEqual(try cooked([8, 2, 2]), long)
    XCTAssertEqual(try cooked([5, 5, 5]), square)
  }

  /// Halves of halves of a square would all be too small or too large, but for a few sizes.
  func testASquareGetsTheSizeThatWasAskedFor() throws {
    for edge in [0.024, 0.027, 0.031, 0.035, 0.04, 0.05] {
      let out = try lay(sheet(1), edge), m = report("square", out, edge)
      XCTAssertEqual(Double(out.faceCount) * 0.433 * edge * edge, 1, accuracy: 0.1, "\(edge)")
      XCTAssertGreaterThan(m.sides[m.sides.count / 50], 0.65)
      XCTAssertGreaterThan(m.angles.first!, 20)
      XCTAssertGreaterThan(m.angles[m.angles.count / 100], 35)
    }
  }

  func testACubeKeepsItsEdgesAndSides() throws {
    var mesh = box(.one, 1)
    mesh.sharpAngle = 30
    let topology = PolyTopology(mesh)
    func flat(_ p: SIMD3<Float>, _ side: SIMD3<Float>) -> [Float] {
      let n = abs(side), axis = n.x >= n.y && n.x >= n.z ? 0 : n.y >= n.z ? 1 : 2
      return [p[(axis + 1) % 3] + (side[axis] > 0 ? 10 : 20) + Float(axis) * 100, p[(axis + 2) % 3]]
    }
    mesh.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, mesh.corners.indices.flatMap {
      flat(mesh.positions[Int(mesh.corners[$0])], mesh.center(Int(topology.faceOf[$0])))
    })
    let out = try lay(mesh, 0.2)
    _ = report("cube", out, 0.2)
    try assertSolid(out)
    XCTAssertEqual(out.volume, 8, accuracy: 1e-4)
    let t = PolyTopology(out), shown = out.shownEdges(t)
    var long: Float = 0
    for (e, ends) in t.edges.enumerated() {
      let a = out.positions[Int(ends.x)], b = out.positions[Int(ends.y)]
      let onEdge = (0..<3).filter { abs(abs(a[$0]) - 1) < 1e-6 && a[$0] == b[$0] }.count == 2
      XCTAssertEqual(shown[e], onEdge)
      if shown[e] { long += simd_distance(a, b) }
    }
    XCTAssertEqual(long, 24, accuracy: 1e-4)
    let uv = out.columns[PolyMesh.uv]!.values
    for c in out.corners.indices {
      let want = flat(out.positions[Int(out.corners[c])], out.center(Int(t.faceOf[c])))
      XCTAssertEqual(uv[2 * c], want[0], accuracy: 1e-4)
      XCTAssertEqual(uv[2 * c + 1], want[1], accuracy: 1e-5)
    }
    let round = try lay(mesh, 0.2, sharp: false)
    XCTAssertNil(round.columns[PolyMesh.hard])
    XCTAssertTrue(PolyTopology(round).isClosed)
  }

  func testABallWithPoles() throws {
    let mesh = try PolyMesh.made(.sphere), size = Double(mesh.bounds.max.y - mesh.bounds.min.y) / 2
    let out = try lay(mesh, size / 10)
    let m = report("ball", out, size / 10)
    try assertSolid(out)
    let surface = Distance(mesh)
    XCTAssertLessThan(out.positions.reduce(0) { max($0, surface(SIMD3<Double>($1), within: 100)) }, 1e-5)
    XCTAssertGreaterThan(m.angles[m.angles.count / 100], 25)
    XCTAssertLessThan(m.sides.last! / m.sides.first!, 4)
  }

  func testATubeWithASeam() throws {
    let around = 48
    var points = [SIMD3<Float>](), faces = [[Int]](), uv = [Float]()
    for y in [Float(0), 1] {
      for k in 0..<around {
        let turn = Float(k) / Float(around) * 2 * .pi
        points.append([0.2 * sin(turn), y, 0.2 * cos(turn)])
      }
    }
    for k in 0..<around {
      let n = (k + 1) % around, u = Float(k) / Float(around), v = Float(k + 1) / Float(around)
      faces.append([k, n, around + n, around + k])
      uv += [u, 0, v, 0, v, 1, u, 1]
    }
    var mesh = PolyMesh(points: points, faces: faces)
    mesh.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, uv)
    let out = try lay(mesh, 0.05)
    _ = report("tube", out, 0.05)
    let inner = cos(Float.pi / Float(around)) * 0.2
    for p in rimPoints(out) {
      let at = out.positions[p], far = length(SIMD2(at.x, at.z))
      XCTAssertTrue(abs(at.y) < 1e-6 || abs(at.y - 1) < 1e-6, "\(at) is off the rims")
      XCTAssertTrue(far > inner - 1e-5 && far < 0.2 + 1e-5)
    }
    let t = PolyTopology(out), values = out.columns[PolyMesh.uv]!.values
    var seam = [Int: [Float]]()
    for c in out.corners.indices {
      let p = out.positions[Int(out.corners[c])], middle = out.center(Int(t.faceOf[c]))
      XCTAssertEqual(values[2 * c + 1], p.y, accuracy: 1e-5)
      XCTAssertLessThan(abs(values[2 * c] - (atan2(middle.x, middle.z) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)), 0.12, "from the right side")
      if abs(p.x) < 1e-6, p.z > 0 { seam[Int(out.corners[c]), default: []].append(values[2 * c]) }
    }
    XCTAssertGreaterThan(seam.count, 10)
    for (_, list) in seam {
      XCTAssertTrue(list.allSatisfy { abs($0) < 1e-5 || abs($0 - 1) < 1e-5 })
      XCTAssertTrue(list.contains { $0 < 0.5 } && list.contains { $0 > 0.5 }, "both sides of the seam")
    }
  }

  func testValuesAndGroupsGoAlong() throws {
    var mesh = box(.one, 6)
    for i in mesh.positions.indices { mesh.positions[i] = normalize(mesh.positions[i]) }
    mesh.sharpAngle = 180
    mesh.columns["point.x"] = PolyColumn(.point, .number, mesh.positions.map(\.x))
    mesh.columns["face.up"] = PolyColumn(.face, .number, (0..<mesh.faceCount).map { mesh.center($0).y > 0 ? 1 : 0 })
    mesh.groups["up"] = PolyPick(.face, (0..<mesh.faceCount).map { mesh.center($0).y > 0 })
    mesh.groups["right"] = PolyPick(.point, mesh.positions.map { $0.x > 0 })
    let topology = PolyTopology(mesh)
    mesh.groups["equator"] = PolyPick(.edge, topology.edges.map { abs(mesh.positions[Int($0.x)].y) < 1e-6 && abs(mesh.positions[Int($0.y)].y) < 1e-6 })
    let out = try lay(mesh, 0.15)
    try assertSolid(out)
    for (p, x) in zip(out.positions, out.columns["point.x"]!.values) { XCTAssertEqual(p.x, x, accuracy: 0.02) }
    for (p, isIn) in zip(out.positions, out.groups["right"]!.members) where abs(p.x) > 0.2 { XCTAssertEqual(isIn, p.x > 0) }
    for f in 0..<out.faceCount {
      XCTAssertEqual(out.groups["up"]!.members[f], out.center(f).y > 0)
      XCTAssertEqual(out.columns["face.up"]!.values[f], out.center(f).y > 0 ? 1 : 0)
    }
    let t = PolyTopology(out), line = out.groups["equator"]!.members
    var long: Float = 0, before: Float = 0
    for (e, ends) in t.edges.enumerated() where line[e] { long += simd_distance(out.positions[Int(ends.x)], out.positions[Int(ends.y)]) }
    for (e, ends) in topology.edges.enumerated() where mesh.groups["equator"]!.members[e] { before += simd_distance(mesh.positions[Int(ends.x)], mesh.positions[Int(ends.y)]) }
    XCTAssertEqual(long, before, accuracy: 0.032, "Its points slide along it, so it may cut its 24 corners.")
  }

  func testAnUnevenSheetBecomesEven() throws {
    let rows: [Float] = [0, 0.001, 0.4, 0.41, 0.42, 1]
    var points = [SIMD3<Float>](), faces = [[Int]]()
    for z in rows { for x in [Float(0), 0.5, 1] { points.append([x, 0, z]) } }
    for z in 0..<rows.count - 1 { for x in 0..<2 { let a = z * 3 + x; faces.append([a, a + 3, a + 4, a + 1]) } }
    var note = ""
    let out = try lay(PolyMesh(points: points, faces: faces), 0.04, note: { note = $0 })
    let m = report("uneven", out, 0.04)
    XCTAssertEqual(area(out), 1, accuracy: 1e-5)
    XCTAssertGreaterThan(m.angles[m.angles.count / 20], 25)
    XCTAssertGreaterThan(m.sides[m.sides.count / 20], 0.6)
    XCTAssertLessThan(m.sides.last!, 1.6)
    XCTAssertEqual(note, "", "only the few at the narrow row")
  }

  func testTornShapesComeThrough() throws {
    let fin = PolyMesh(points: [[0, 0, 0], [1, 0, 0], [0.5, 1, 0], [0.5, -0.5, 0.8], [0.5, -0.5, -0.8]], faces: [[0, 1, 2], [0, 1, 3], [0, 1, 4]])
    let out = try lay(fin, 0.08)
    let topology = PolyTopology(out)
    XCTAssertTrue(topology.faces.contains(3), "the three faces still share an edge")
    XCTAssertTrue(topology.edges.indices.allSatisfy { topology.faces[$0] != 1 || abs(out.positions[Int(topology.edges[$0].x)].y) + abs(out.positions[Int(topology.edges[$0].x)].z) > 1e-6
      || abs(out.positions[Int(topology.edges[$0].y)].y) + abs(out.positions[Int(topology.edges[$0].y)].z) > 1e-6 }, "no crack along it")
    var two = box(.one, 2)
    let other = box(.one, 2), count = two.pointCount
    var faces = (0..<two.faceCount).map { two.face($0).map { Int(two.corners[$0]) } }
    let corner = try XCTUnwrap(two.positions.firstIndex(of: [1, 1, 1])), meeting = try XCTUnwrap(other.positions.firstIndex(of: [-1, -1, -1]))
    faces += (0..<other.faceCount).map { other.face($0).map { Int(other.corners[$0]) == meeting ? corner : Int(other.corners[$0]) + count } }
    two = PolyMesh(points: two.positions + other.positions.map { $0 + [2, 2, 2] }, faces: faces)
    let laid = try lay(two, 0.3)
    XCTAssertTrue(PolyTopology(laid).isClosed)
    XCTAssertEqual(laid.volume, 16, accuracy: 1e-4)
    XCTAssertTrue(laid.pointIDs.contains(two.pointIDs[corner]))
  }

  /// What was picked on the faces that were there before is where it was, and laid otherwise the points are others.
  func testWhatWasPickedIsFoundAgain() throws {
    let plane = sheet(1, 1), topology = PolyTopology(plane), one = try lay(plane, 0.1), two = try lay(plane, 0.04)
    func left(_ mesh: PolyMesh) -> [Bool] { mesh.positions.map { $0.x < -0.4999 } }
    func corners(_ mesh: PolyMesh) -> [Bool] { mesh.positions.map { abs(abs($0.x) - 0.5) < 1e-4 && abs(abs($0.z) - 0.5) < 1e-4 } }
    // Its corners are four points, one of its sides all that lie there, and its only face all.
    XCTAssertEqual(one.points(under: PolyPick(.point, [true, true, true, true]), of: plane).members, corners(one))
    let side = try XCTUnwrap(topology.edges.firstIndex { plane.positions[Int($0.x)].x < 0 && plane.positions[Int($0.y)].x < 0 })
    XCTAssertEqual(one.points(under: PolyPick(.edge, topology.edges.indices.map { $0 == side }), of: plane).members, left(one))
    XCTAssertEqual(one.points(under: PolyPick(.face, [true]), of: plane).count, one.pointCount)
    // A row of points is one on finer triangles, and on coarser ones.
    XCTAssertEqual(two.points(under: PolyPick(.point, left(one)), of: one, filling: true).members, left(two))
    XCTAssertEqual(one.points(under: PolyPick(.point, left(two)), of: two, filling: true).members, left(one))
    XCTAssertEqual(two.points(under: PolyPick(.point, left(one)), of: one).count, left(one).filter { $0 }.count)
    // Faces take what lies in them.
    let right = PolyPick(.face, (0..<one.faceCount).map { f in one.face(f).allSatisfy { one.positions[Int(one.corners[$0])].x > 0 } })
    for (p, isIn) in zip(two.positions, two.points(under: right, of: one).members) where abs(p.x - 0.05) > 0.1 { XCTAssertEqual(isIn, p.x > 0, "\(p)") }
    XCTAssertTrue(Set(one.pointIDs).intersection(two.pointIDs).isSubset(of: plane.pointIDs))
  }

  func testTheSameTwiceAndTooMuch() throws {
    let mesh = try PolyMesh.made(.sphere)
    XCTAssertEqual(try lay(mesh, 0.07), try lay(mesh, 0.07))
    let empty = PolyMesh(points: [], faces: [])
    XCTAssertEqual(try empty.inTriangles(input(.triangles, [:], empty)), empty)
    let large = quad()
    XCTAssertTrue(fault { _ = try large.inTriangles(input(.triangles, ["edge": .number(0.0001)], large)) }?.hasPrefix("This would make") == true)
  }

  func testTheTimeForASquareMetre() throws {
    let mesh = sheet(1), clock = ContinuousClock(), start = clock.now
    let out = try mesh.inTriangles(input(.triangles, ["edge": .number(0.005)], mesh))
    let took = clock.now - start
    print("a square metre at 5 mm in \(took): \(out.pointCount) points")
    _ = report("square metre", out, 0.005)
    XCTAssertLessThan(took, .seconds(3))
    XCTAssertEqual(Double(out.faceCount) * 0.433 * 0.000025, 1, accuracy: 0.1)
  }
}
