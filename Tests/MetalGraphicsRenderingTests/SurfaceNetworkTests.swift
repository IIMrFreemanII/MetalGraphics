import Metal
import MetalGraphicsRendering
import XCTest
import simd

final class SurfaceNetworkTests: XCTestCase {
  typealias P = SIMD3<Float>
  private var plane: SurfacePanel { SurfacePanel { [$0, $1, 0] } }

  private func tiles() -> [[SurfacePanel]] {
    [
      [
        SurfacePanel { u, v in [u, v, 0] },
        SurfacePanel { u, v in [1 + u, v, 0.04 - 0.13 * u] },
      ],
      [
        SurfacePanel { u, v in [u, 1 + v, -0.03 + 0.11 * v] },
        SurfacePanel { u, v in [1 + u, 1 + v, 0.07 + 0.09 * u + 0.06 * v] },
      ],
    ]
  }

  func testFourTileCornerCorrectsAllJoins() throws {
    let n = try SurfaceNetwork(patches: tiles(), width: 0.25)
    let raw = try n.audit(samples: 9, blended: false)
    let smooth = try n.audit(samples: 9)
    XCTAssertEqual(smooth.seams, 4)
    XCTAssertEqual(smooth.corners, 1)
    XCTAssertEqual(smooth.samples, 40)
    XCTAssertGreaterThan(raw.maxGap, 0.09)
    XCTAssertGreaterThan(raw.maxAngleDegrees, 4)
    XCTAssertLessThan(smooth.maxGap, 1e-6)
    XCTAssertLessThan(smooth.maxAngleDegrees, 0.1)
    XCTAssertLessThan(smooth.maxCurvatureJump, 0.1)
    let p = n.panel
    XCTAssertEqual(p.point(0.5, 0.5).z, 0.02, accuracy: 1e-6)
    XCTAssertEqual(p.point(0.25, 0.25), [0.5, 0.5, 0])
    XCTAssertEqual(p.point(1, 1), tiles()[1][1].point(1, 1))
    let wall = try n.repairedShell(20, 20, thickness: 0.025, minimumThickness: 0.017, radius: 0.002)
    XCTAssertEqual(wall.attempts, 1)
    let mesh = try XCTUnwrap(wall.geometry.surface)
    XCTAssertTrue(try mesh.halfEdges().allSatisfy { $0.twin != nil })
  }

  func testOrientsTransposedAndReflectedPatches() throws {
    let f = SurfacePanel { u, v in [u, v, u * v] }
    let right = SurfacePanel { u, v in [1 + v, 1 - u, (1 + v) * (1 - u)] }
    let upper = SurfacePanel { u, v in [1 - u, 2 - v, (1 - u) * (2 - v)] }
    let last = SurfacePanel { u, v in [1 + v, 1 + u, (1 + v) * (1 + u)] }
    let patches = [[f, right], [upper, last]]
    let atlas = try SurfaceNetwork.oriented(patches, maximumGap: 1e-6)
    XCTAssertEqual(try atlas.audit(blended: false).maxGap, 0, accuracy: 1e-6)
    XCTAssertLessThan(try atlas.audit().maxNormalDegrees, 0.1)
    for row in 0...20 {
      for col in 0...20 {
        let u = Float(col) / 20
        let v = Float(row) / 20
        XCTAssertLessThan(distance(atlas.panel.point(u, v), [2 * u, 2 * v, 4 * u * v]), 1e-5)
      }
    }
    XCTAssertThrowsError(try SurfaceNetwork.oriented([[f, last]], maximumGap: 0.1))
    let zero = SurfacePanel { _, _ in .zero }
    XCTAssertThrowsError(try SurfaceNetwork.oriented([[zero, zero]], maximumGap: 0.001))
    let singular = SurfacePanel { u, v in [u + v, 0, 0] }
    XCTAssertThrowsError(try SurfaceNetwork(patches: [[singular, singular]]).audit())
  }

  func testTensorBlendIsIndependentOfAxisOrder() throws {
    let original = tiles()
    let source = try SurfaceNetwork(patches: original).panel
    let transposed = (0..<2).map { i in
      (0..<2).map { j in SurfacePanel { u, v in original[j][i].point(v, u) } }
    }
    let swapped = try SurfaceNetwork(patches: transposed).panel
    for j in -5...5 {
      for i in -5...5 {
        let u = 0.5 + Float(i) * 0.014
        let v = 0.5 + Float(j) * 0.014
        XCTAssertLessThan(distance(source.point(u, v), swapped.point(v, u)), 1e-6)
      }
    }
  }

  func testCurvatureChangeIsDetectedAndReduced() throws {
    let right = SurfacePanel { u, v in [1 + u, v, 0.35 * u * u] }
    let n = try SurfaceNetwork(patches: [[plane, right]], width: 0.22)
    let before = try n.audit(blended: false)
    XCTAssertLessThan(before.maxGap, 1e-6)
    XCTAssertLessThan(before.maxAngleDegrees, 0.01)
    XCTAssertEqual(before.maxCurvatureJump, 0.7, accuracy: 0.002)
    XCTAssertLessThan(try n.audit().maxCurvatureJump, 0.04)
  }

  func testSplitEditKeepsUnrelatedTilesAndRejectsBadAddresses() throws {
    let n = try SurfaceNetwork.split(plane, columns: 3, rows: 2)
    let replacement = SurfacePanel { u, v in [(1 + u) / 3, (1 + v) / 2, 0.01] }
    let edit = try n.replacing(column: 1, row: 1, with: replacement)
    XCTAssertEqual(n.panel.point(0.5, 0.75).z, 0)
    XCTAssertEqual(edit.panel.point(0.5, 0.75).z, 0.01, accuracy: 1e-6)
    XCTAssertEqual(n.panel.point(0.92, 0.1), edit.panel.point(0.92, 0.1))
    XCTAssertThrowsError(try n.replacing(column: -1, row: 1, with: plane))
    XCTAssertThrowsError(try n.replacing(column: 1, row: 2, with: plane))
    XCTAssertThrowsError(try SurfaceNetwork(patches: [[plane], []]))
    XCTAssertThrowsError(try SurfaceNetwork(patches: [[plane]], width: 0.31))
    XCTAssertThrowsError(try SurfaceNetwork.split(plane, columns: Int.max, rows: Int.max))
    XCTAssertThrowsError(try n.audit(samples: 0))
  }

  func testWallRepairRespectsThicknessAndRefusesIrregularPanels() throws {
    let n = try SurfaceNetwork(patches: [[plane]])
    let safe = try n.repairedShell(12, 12, thickness: 0.1, minimumThickness: 0.09, radius: 0.2)
    XCTAssertLessThan(safe.radius, safe.thickness / 2)
    XCTAssertGreaterThanOrEqual(safe.thickness, 0.09)
    XCTAssertThrowsError(try n.repairedShell(8, 8, thickness: 0.01, minimumThickness: 0.015))
    let zero = SurfacePanel { _, _ in .zero }
    let singular = try SurfaceNetwork(patches: [[zero, zero]])
    XCTAssertThrowsError(try singular.audit())
    XCTAssertThrowsError(try singular.repairedShell(4, 4, thickness: 0.02, minimumThickness: 0.005))
  }

  func testRepairCanBackOffAnInvertedInnerWall() throws {
    let tube = SurfacePanel { u, v in
      let t = u * 2 * .pi
      return [0.10 * cos(t), 0.10 * sin(t), v]
    }
    let n = try SurfaceNetwork(patches: [[tube]])
    let result = try n.repairedShell(16, 6, wrapped: true, thickness: 0.12, minimumThickness: 0.02)
    XCTAssertGreaterThan(result.attempts, 1)
    XCTAssertLessThan(result.thickness, 0.10)
    XCTAssertGreaterThanOrEqual(result.thickness, 0.02)
  }

  private func cylinder(_ count: Int = 12) throws -> SurfaceCage {
    try SurfaceCage(
      panel: SurfacePanel { u, v in
        let t = 2 * Float.pi * u
        return [cos(t), sin(t), v]
      }, columns: count, rows: 4, wrapped: true)
  }

  func testVariableBatchesMatchCPUAndInterpolateEveryControl() throws {
    let cages = [
      try SurfaceCage(panel: plane, columns: 2, rows: 2),
      try cylinder(),
      try SurfaceCage(panel: SurfaceNetwork(patches: tiles()).panel, columns: 14, rows: 17),
      try cylinder(20),
    ]
    for subdivisions in [1, 3, 8] {
      let gpu = try SurfaceMesher.generate(cages, subdivisions: subdivisions)
      let cpu = try SurfaceMesher.generate(cages, subdivisions: subdivisions, accelerated: false)
      XCTAssertEqual(cpu.backend, "cpu")
      if MTLCreateSystemDefaultDevice() != nil { XCTAssertEqual(gpu.backend, "metal") }
      XCTAssertEqual(cpu.meshes.count, cages.count)
      XCTAssertEqual(gpu.meshes.count, cages.count)
      for (i, cage) in cages.enumerated() {
        let a = gpu.meshes[i]
        let b = cpu.meshes[i]
        XCTAssertEqual(a.indices, b.indices)
        let cells = cage.wrapped ? cage.columns : cage.columns - 1
        XCTAssertEqual(a.columns, cells * subdivisions + (cage.wrapped ? 0 : 1))
        XCTAssertEqual(a.rows, (cage.rows - 1) * subdivisions + 1)
        XCTAssertEqual(a.indices.count, 6 * cells * (cage.rows - 1) * subdivisions * subdivisions)
        for (j, p) in cage.positions.enumerated() {
          let x = j % cage.columns
          let y = j / cage.columns
          XCTAssertLessThan(distance(p, a.positions[(y * a.columns + x) * subdivisions]), 1e-6)
        }
        var maxPoint: Float = 0
        var maxNormal: Float = 0
        for k in b.positions.indices {
          maxPoint = max(maxPoint, distance(a.positions[k], b.positions[k]))
          maxNormal = max(maxNormal, distance(a.normals[k], b.normals[k]))
        }
        XCTAssertLessThan(maxPoint, 1e-5)
        XCTAssertLessThan(maxNormal, 1e-4)
      }
    }
  }

  func testOpenPlaneNormalAndCyclicSeam() throws {
    let line = try SurfaceCage(panel: plane, columns: 2, rows: 2)
    let meshes = try SurfaceMesher.generate([line, cylinder()], subdivisions: 4).meshes
    for (i, p) in meshes[0].positions.enumerated() {
      XCTAssertLessThan(distance(p, [Float(i % 5) / 4, Float(i / 5) / 4, 0]), 1e-6)
      XCTAssertLessThan(distance(meshes[0].normals[i], [0, 0, 1]), 1e-5)
    }
    let tube = meshes[1]
    for (p, n) in zip(tube.positions, tube.normals) {
      XCTAssertGreaterThan(dot(n, normalize(P(p.x, p.y, 0))), 0.999)
    }
    let links = try XCTUnwrap(tube.geometry.surface).halfEdges()
    XCTAssertEqual(links.filter { $0.twin == nil }.count, 2 * tube.columns)
    let wall = try tube.validatedShell(thickness: 0.01, minimumThickness: 0.008)
    XCTAssertTrue(try XCTUnwrap(wall.surface).halfEdges().allSatisfy { $0.twin != nil })
  }

  func testBatchGuardsAndMalformations() throws {
    XCTAssertThrowsError(try SurfaceCage(positions: [], columns: Int.max, rows: 2))
    XCTAssertThrowsError(
      try SurfaceCage(
        positions: Array(repeating: .zero, count: 4), columns: 2, rows: 2, wrapped: true))
    XCTAssertThrowsError(
      try SurfaceCage(positions: Array(repeating: P(.nan, 0, 0), count: 4), columns: 2, rows: 2))
    let collapsed = try SurfaceCage(
      positions: Array(repeating: .zero, count: 4), columns: 2, rows: 2)
    XCTAssertThrowsError(try SurfaceMesher.generate([collapsed]))
    XCTAssertThrowsError(try SurfaceMesher.generate([]))
    XCTAssertThrowsError(try SurfaceMesher.generate([cylinder()], subdivisions: 0))
    let tooLarge = try SurfaceCage(panel: plane, columns: 100, rows: 100)
    XCTAssertThrowsError(try SurfaceMesher.generate([tooLarge], subdivisions: 16))
  }
}
