import MetalGraphicsRendering
import XCTest
import simd

final class SurfacePanelTests: XCTestCase {
  private let plane = SurfacePanel { u, v in [2 * u, v, 0] }

  /// A patch has a single perimeter. A wrapped sheet has two rims and a through-hole.
  private func closed(
    _ g: Geometry, wrapped: Bool = false, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> SceneMesh {
    let s = try XCTUnwrap(g.surface, file: file, line: line)
    let edges = try s.halfEdges()
    XCTAssertTrue(edges.allSatisfy { $0.twin != nil }, file: file, line: line)
    XCTAssertEqual(
      s.points.count - edges.count / 2 + s.primitives.count, wrapped ? 0 : 2,
      file: file, line: line)
    let mesh = try g.mesh()
    var volume = 0.0
    for j in stride(from: 0, to: mesh.indices.count, by: 3) {
      let p = mesh.positions[Int(mesh.indices[j])]
      let q = mesh.positions[Int(mesh.indices[j + 1])]
      let r = mesh.positions[Int(mesh.indices[j + 2])]
      let area = cross(q - p, r - p)
      XCTAssertGreaterThan(length_squared(area), 0, file: file, line: line)
      volume += Double(dot(p, area)) / 6
    }
    XCTAssertGreaterThan(volume, 0, file: file, line: line)
    return mesh
  }

  func testShellOffsetsInwardForEitherWinding() throws {
    for flip in [false, true] {
      let bounds = try closed(plane.shell(10, 6, flipped: flip, thickness: 0.1)).bounds
      XCTAssertEqual(bounds.min.z, flip ? 0 : -0.1, accuracy: 1e-5)
      XCTAssertEqual(bounds.max.z, flip ? 0.1 : 0, accuracy: 1e-5)
      XCTAssertEqual(bounds.max.x - bounds.min.x, 2, accuracy: 1e-5)
      XCTAssertEqual(bounds.max.y - bounds.min.y, 1, accuracy: 1e-5)
    }
  }

  func testAdjacentTrimsShareOnePhysicalGap() throws {
    func half(_ start: Float) throws -> SceneMesh {
      try closed(
        plane.shell(
          8, 8, thickness: 0.1, gap: 0.04,
          trim: { u, v in
            [start + 0.5 * u, v]
          }))
    }
    let a = try half(0).bounds
    let b = try half(0.5).bounds
    XCTAssertEqual(a.min.x, 0.02, accuracy: 1e-5)
    XCTAssertEqual(a.max.x, 0.98, accuracy: 1e-5)
    XCTAssertEqual(b.min.x - a.max.x, 0.04, accuracy: 1e-5)
    XCTAssertEqual(b.max.y, 0.98, accuracy: 1e-5)
  }

  func testRoundedRimVariesAcrossOnePanel() throws {
    let mesh = try closed(
      plane.shell(
        12, 10, thickness: 0.1, segments: 4,
        radius: { u, _ in
          0.01 + 0.025 * u
        }))
    // On the flat face the first point away from a tangent fillet sits one radius inside the wall.
    let face = mesh.positions.filter { abs($0.y - 0.5) < 0.04 && abs($0.z) < 1e-6 }
    XCTAssertEqual(try XCTUnwrap(face.map(\.x).min()), 0.01, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(face.map(\.x).max()), 2 - 0.035, accuracy: 1e-4)
    XCTAssertTrue(mesh.positions.contains { $0.x < 0.01 && $0.z < -0.0001 && $0.z > -0.0099 })
  }

  func testCurvedTrimAndWrappedCylinder() throws {
    let arch = try closed(
      plane.shell(
        16, 8, thickness: 0.05,
        trim: { u, v in
          [u, v * (1 + 0.25 * sin(.pi * u))]
        }))
    XCTAssertEqual(arch.bounds.max.y, 1.25, accuracy: 1e-5)
    let cylinder = SurfacePanel { a, y in [sin(a), y, cos(a)] }
    let shell = try cylinder.shell(
      32, 8, wrapped: true, thickness: 0.1,
      trim: { u, v in [2 * .pi * u, v] }, radius: { _, v in 0.01 + 0.01 * v })
    let mesh = try closed(shell, wrapped: true)
    for v in mesh.positions {
      let r = length(SIMD2(v.x, v.z))
      XCTAssertTrue((0.899...1.001).contains(r))
    }
  }

  func testInvalidSamplingAndOffsetsThrow() {
    XCTAssertThrowsError(try plane.shell(0, 8, thickness: 0.1))
    XCTAssertThrowsError(try plane.shell(8, -1, thickness: 0.1))
    XCTAssertThrowsError(try plane.shell(2, 8, wrapped: true, thickness: 0.1))
    XCTAssertThrowsError(try plane.shell(8, 8, thickness: 0))
    XCTAssertThrowsError(try plane.shell(8, 8, thickness: .nan))
    XCTAssertThrowsError(try plane.shell(8, 8, thickness: 0.1, gap: -.infinity))
    XCTAssertThrowsError(try plane.shell(8, 8, thickness: 0.1, radius: { _, _ in 0.06 }))
    XCTAssertThrowsError(try plane.shell(8, 8, thickness: 0.1, radius: { _, _ in .nan }))
    XCTAssertThrowsError(try plane.shell(8, 8, thickness: 0.1, trim: { u, _ in [u, .infinity] }))
    let invalid = SurfacePanel { _, _ in [.nan, 0, 0] }
    XCTAssertThrowsError(try invalid.shell(8, 8, thickness: 0.1))
  }
}
