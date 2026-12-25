@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class SourceTests: XCTestCase {
  func made(_ kind: OperationKind, _ settings: [String: WiredValue] = [:]) throws -> PolyMesh {
    let mesh = try kind.perform(input(kind, settings))
    try mesh.check()
    XCTAssertEqual(Set(mesh.positions).count, mesh.pointCount, "a point twice")
    return mesh
  }

  /// Every face turns the same way in the picture as on the surface.
  func assertPictureNotMirrored(_ mesh: PolyMesh, line: UInt = #line) {
    let uv = mesh.columns[PolyMesh.uv]!.values
    XCTAssertTrue(uv.allSatisfy { $0 >= 0 && $0 <= 1 }, line: line)
    for f in 0..<mesh.faceCount { XCTAssertGreaterThan(uvArea(mesh, f), 0, "face \(f)", line: line) }
  }

  func testCube() throws {
    for n in [SIMD3<Double>(1, 1, 1), [3, 2, 4]] {
      let cube = try made(.cube, ["size": .vector([1, 2, 3]), "segments": .vector(n)])
      try assertSolid(cube)
      let (a, b, c) = (Int(n.x), Int(n.y), Int(n.z))
      XCTAssertEqual(cube.pointCount, (a + 1) * (b + 1) * (c + 1) - (a - 1) * (b - 1) * (c - 1))
      XCTAssertEqual(cube.faceCount, 2 * (a * b + b * c + c * a))
      XCTAssertEqual(cube.volume, 6, accuracy: 1e-5)
      XCTAssertEqual(cube.bounds.min, [-0.5, -1, -1.5])
      XCTAssertEqual(cube.bounds.max, [0.5, 1, 1.5])
      XCTAssertNil(cube.columns[PolyMesh.hard])
      assertPictureNotMirrored(cube)
      // Six whole pictures.
      XCTAssertEqual((0..<cube.faceCount).reduce(0) { $0 + uvArea(cube, $1) }, 6, accuracy: 1e-5)
    }
  }

  func testSphere() throws {
    let sphere = try made(.sphere)
    try assertSolid(sphere)
    XCTAssertEqual([sphere.pointCount, sphere.faceCount], [64 * 31 + 2, 64 * 32])
    XCTAssertEqual(sphere.volume, Double.pi / 6, accuracy: Double.pi / 6 * 0.006)
    XCTAssertEqual(sphere.bounds.max.y, 0.5)
    XCTAssertEqual(sphere.bounds.min.y, -0.5)
    XCTAssertEqual(sphere.columns[PolyMesh.hard]!.values.max(), 0)
    XCTAssertEqual(sphere.columns[PolyMesh.uv]!.values.max(), 1)
    assertPictureNotMirrored(sphere)
    try assertSolid(made(.sphere, ["segments": .number(3), "rings": .number(2)]))
  }

  func testCylinder() throws {
    let cylinder = try made(.cylinder, ["segments": .number(12), "rings": .number(3), "height": .number(2)])
    try assertSolid(cylinder)
    XCTAssertEqual([cylinder.pointCount, cylinder.faceCount], [48, 38])
    XCTAssertEqual(cylinder.volume, 0.5 * 12 * 0.25 * sin(Double.pi / 6) * 2, accuracy: 1e-5)
    XCTAssertEqual(cylinder.bounds.max.y, 1)
    XCTAssertEqual(cylinder.columns[PolyMesh.hard]!.values.filter { $0 == 1 }.count, 24, "the rims")
    assertPictureNotMirrored(cylinder)

    let open = try made(.cylinder, ["caps": .flag(false), "segments": .number(8)])
    XCTAssertEqual([open.pointCount, open.faceCount], [16, 8])
    XCTAssertFalse(PolyTopology(open).isClosed)
    XCTAssertEqual(open.columns[PolyMesh.hard]!.values.max(), 0)
  }

  func testTorus() throws {
    let torus = try made(.torus)
    try assertSolid(torus, euler: 0)
    XCTAssertEqual([torus.pointCount, torus.faceCount], [768, 768])
    let smooth = 2 * Double.pi * Double.pi * 0.5 * 0.15 * 0.15
    XCTAssertEqual(torus.volume, smooth, accuracy: smooth * 0.04)
    XCTAssertEqual(torus.bounds.max.y, 0.15, accuracy: 1e-6)
    XCTAssertEqual(torus.bounds.max.z, 0.65, accuracy: 1e-6)
    XCTAssertEqual(torus.columns[PolyMesh.hard]!.values.max(), 0)
    assertPictureNotMirrored(torus)
    XCTAssertEqual(fault { _ = try made(.torus, ["tube": .number(0.5)]) },
                   "The tube is thicker than the hole allows: Tube must be less than Radius.")
  }

  func testGrid() throws {
    let grid = try made(.grid, ["width": .number(2), "columns": .number(4), "rows": .number(3)])
    XCTAssertEqual([grid.pointCount, grid.faceCount], [20, 12])
    XCTAssertFalse(PolyTopology(grid).isClosed)
    XCTAssertEqual(grid.bounds.min, [-1, 0, -0.5])
    XCTAssertEqual(grid.bounds.max, [1, 0, 0.5])
    for f in 0..<grid.faceCount { XCTAssertGreaterThan(grid.areaVector(f).y, 0) }
    assertPictureNotMirrored(grid)
  }

  func testNormalsAndFlip() throws {
    var sphere = try made(.sphere, ["segments": .number(8), "rings": .number(4)])
    let sharp = sphere.sharpened(input(.normals, ["angle": .number(12)], sphere))
    XCTAssertEqual(sharp.sharpAngle, 12)
    XCTAssertNil(sharp.columns[PolyMesh.hard])

    let topology = PolyTopology(sphere)
    sphere.columns["edge.name"] = PolyColumn(.edge, .number, topology.edges.map { Float($0.x * 1000 + $0.y) })
    let out = sphere.flipped()
    try out.check()
    XCTAssertEqual(out.volume, -sphere.volume, accuracy: 1e-6)
    XCTAssertEqual(out.faceIDs, sphere.faceIDs)
    XCTAssertEqual(PolyTopology(out).edges.map { Float($0.x * 1000 + $0.y) }, out.columns["edge.name"]!.values)
    let back = out.flipped()
    XCTAssertEqual(back.corners, sphere.corners)
    XCTAssertEqual(back.columns, sphere.columns)
  }
}

/// Of a face in the picture, positive when counter-clockwise.
func uvArea(_ mesh: PolyMesh, _ f: Int) -> Float {
  let uv = mesh.columns[PolyMesh.uv]!.values, range = mesh.face(f)
  var sum: Float = 0
  for c in range {
    let n = c + 1 == range.upperBound ? range.lowerBound : c + 1
    sum += uv[2 * c] * uv[2 * n + 1] - uv[2 * n] * uv[2 * c + 1]
  }
  return sum / 2
}
