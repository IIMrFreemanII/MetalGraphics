@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class PolyMeshTests: XCTestCase {
  func testNeighbours() throws {
    let cube = box(), t = PolyTopology(cube)
    XCTAssertEqual([cube.pointCount, t.edges.count, cube.faceCount], [8, 12, 6])
    try assertSolid(cube)
    XCTAssertEqual(cube.volume, 8, accuracy: 1e-9)
    for c in cube.corners.indices { XCTAssertEqual(Int(t.twin[Int(t.twin[c])]), c) }
    let flat = sheet(3), s = PolyTopology(flat)
    XCTAssertFalse(s.isClosed)
    XCTAssertEqual(s.faces.filter { $0 == 1 }.count, 12)
    XCTAssertGreaterThan(flat.areaVector(0).y, 0, "faces up")
  }

  func testThreeFacesAtAnEdgeAreDescribedNotRefused() {
    let fan = PolyMesh(points: [[0, 0, 0], [0, 1, 0], [1, 0, 0], [-1, 0, 0], [0, 0, 1]], faces: [[0, 1, 2], [1, 0, 3], [0, 1, 4]])
    let t = PolyTopology(fan)
    XCTAssertEqual(t.faces.max(), 3)
    XCTAssertTrue(t.twin.allSatisfy { $0 == -1 })
  }

  func testCheckSaysWhatIsWrong() {
    XCTAssertNil(fault { try box().check() })
    var mesh = box()
    mesh.positions[2].y = .nan
    XCTAssertEqual(fault { try mesh.check() }, "A point went out to infinity.")
    XCTAssertEqual(fault { try PolyMesh(points: [.zero, .one, [1, 0, 0]], faces: [[0, 1, 0, 2]]).check() }, "A face touches one of its own points twice.")
    XCTAssertEqual(fault { try PolyMesh(points: [.zero], faces: [[0, 1, 2]]).check() }, "A face has a corner without a point.")
    mesh = box()
    mesh.columns["edge.crease"] = PolyColumn(.edge, .number, [1])
    XCTAssertEqual(fault { try mesh.check() }, "The values of \"edge.crease\" do not fit the mesh.")
  }

  func testPicksGoFromOneDomainToAnother() {
    let cube = box(), t = PolyTopology(cube)
    let one = PolyPick(.face, (0..<6).map { $0 == 0 })
    XCTAssertEqual(one.to(.point, in: cube, t).count, 4)
    XCTAssertEqual(one.to(.edge, in: cube, t).count, 4)
    XCTAssertEqual(one.to(.corner, in: cube, t).count, 4)
    XCTAssertEqual(one.to(.point, in: cube, t).to(.face, in: cube, t), one)
    XCTAssertEqual(one.to(.edge, in: cube, t).to(.face, in: cube, t), one)
    XCTAssertEqual(one.to(.point, in: cube, t).to(.edge, in: cube, t).count, 4)
  }

  func testWeightsFadeAlongTheSurface() {
    let flat = sheet(10, 10)
    let middle = PolyPick(.point, flat.positions.map { simd_length($0) < 0.1 })
    let hard = flat.weights(middle, soft: 0), soft = flat.weights(middle, soft: 4)
    XCTAssertEqual(hard.reduce(0, +), 1)
    for (p, w) in zip(flat.positions, soft) {
      let way = abs(p.x) + abs(p.z)
      let t = max(0, 1 - way / 4)
      XCTAssertEqual(w, t * t * (3 - 2 * t), accuracy: 1e-5)
    }
  }

  func testTrianglesOfAFace() {
    // An L: five corners out, one in.
    let ell = PolyMesh(points: [[0, 0, 0], [2, 0, 0], [2, 1, 0], [1, 1, 0], [1, 2, 0], [0, 2, 0]], faces: [[0, 1, 2, 3, 4, 5]])
    let area = ell.triangles(of: 0).map { t in
      let p = [t.x, t.y, t.z].map { ell.positions[Int(ell.corners[$0])] }
      return cross(p[1] - p[0], p[2] - p[0]).z / 2
    }
    XCTAssertEqual(area.count, 4)
    XCTAssertTrue(area.allSatisfy { $0 >= 0 })
    XCTAssertEqual(area.reduce(0, +), 3, accuracy: 1e-6)
    XCTAssertEqual(box().triangles(of: 0).count, 2)
  }

  func testWeld() throws {
    var loose = PolyMesh(points: [], faces: [])
    let cube = box()
    for f in 0..<6 {
      let points = cube.face(f).map { cube.positions[Int(cube.corners[$0])] + SIMD3(repeating: Float(f) * 1e-5) }
      loose = PolyMesh(points: loose.positions + points, faces: (0..<loose.faceCount).map { loose.face($0).map { Int(loose.corners[$0]) } } + [Array(loose.pointCount..<loose.pointCount + 4)])
    }
    XCTAssertFalse(PolyTopology(loose).isClosed)
    let whole = try loose.welded(within: 1e-3)
    try assertSolid(whole)
    XCTAssertEqual(whole.pointCount, 8)
    // Two boxes side by side lose the wall between them.
    let left = box([1, 1, 1]), right = box([1, 1, 1])
    let pair = PolyMesh(points: left.positions + right.positions.map { $0 + [2, 0, 0] },
                        faces: (0..<6).map { left.face($0).map { Int(left.corners[$0]) } } + (0..<6).map { right.face($0).map { Int(right.corners[$0]) + 8 } })
    let one = try pair.welded(within: 1e-3)
    try assertSolid(one)
    XCTAssertEqual([one.pointCount, one.faceCount], [12, 10])
    XCTAssertEqual(one.volume, 16, accuracy: 1e-6)
    XCTAssertEqual(try cube.welded(within: 0), cube)
    XCTAssertEqual(try cube.welded(within: 1e-3), cube)
  }
}
