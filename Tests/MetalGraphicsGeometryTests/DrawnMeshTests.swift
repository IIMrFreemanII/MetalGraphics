@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class DrawnMeshTests: XCTestCase {
  func testACubeHasFlatSides() {
    let drawn = box().drawn()
    XCTAssertEqual([drawn.positions.count, drawn.indices.count, drawn.inner.count], [24, 36, 12])
    XCTAssertTrue(drawn.normals.allSatisfy { abs($0).max() == 1 })
    XCTAssertEqual(drawn.inner.map { $0.nonzeroBitCount }, Array(repeating: 1, count: 12))
    var soft = box()
    soft.sharpAngle = 91
    XCTAssertEqual(soft.drawn().positions.count, 8)
    soft.columns[PolyMesh.hard] = PolyColumn(.edge, .number, Array(repeating: 1, count: 12))
    XCTAssertEqual(soft.drawn().positions.count, 24, "what an edge says goes before the angle")
  }

  func testASeamSplitsOnlyTheVertices() {
    var flat = sheet(2)
    XCTAssertEqual(flat.drawn().positions.count, 9)
    flat.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, (0..<4).flatMap { f in (0..<4).flatMap { k in [Float(f), Float(k)] } })
    let drawn = flat.drawn()
    XCTAssertEqual(drawn.positions.count, 16)
    XCTAssertTrue(drawn.normals.allSatisfy { $0 == [0, 1, 0] })
  }

  func testBackFromTriangles() throws {
    for mesh in [box(.one, 3), sheet(4), try box().subdivided(input(.subdivide, ["levels": .number(2)], box()), creases: nil)] {
      let back = PolyMesh(mesh.drawn())
      try back.check()
      XCTAssertEqual([back.pointCount, back.faceCount, back.corners.count], [mesh.pointCount, mesh.faceCount, mesh.corners.count])
      XCTAssertEqual(PolyTopology(back).isClosed, PolyTopology(mesh).isClosed)
      XCTAssertEqual(back.volume, mesh.volume, accuracy: 1e-5)
      XCTAssertEqual(back.drawn().positions.count, mesh.drawn().positions.count, "the same edges show")
    }
    let many = PolyMesh(points: (0..<12).map { [cos(Float($0) * .pi / 6), 0, -sin(Float($0) * .pi / 6)] }, faces: [Array(0..<12)])
    let back = PolyMesh(many.drawn())
    XCTAssertEqual([back.faceCount, back.corners.count], [1, 12])
    XCTAssertGreaterThan(back.areaVector(0).y, 0)
  }

  func testPlainTrianglesStayTriangles() throws {
    var drawn = box().drawn()
    drawn.inner = []
    let mesh = PolyMesh(drawn)
    try assertSolid(mesh)
    XCTAssertEqual([mesh.pointCount, mesh.faceCount], [8, 12])
    // A triangle without an area is not a face.
    drawn.indices += [0, 0, 1]
    XCTAssertEqual(PolyMesh(drawn).faceCount, 12)
  }

  func testZeroHasOnePlace() {
    let (mesh, _) = PolyMesh.joined([[0, 0, 0], [1, 0, 0], [0, 1, 0], [-0.0, 0, 0], [0, 1, 0], [-1, 0, 0]], corners: [0, 1, 2, 3, 4, 5], starts: [0, 3, 6])
    XCTAssertEqual(mesh.pointCount, 4)
  }
}
