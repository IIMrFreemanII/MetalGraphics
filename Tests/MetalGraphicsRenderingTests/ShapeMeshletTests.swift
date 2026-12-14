import XCTest
import simd

@_spi(MeshletTesting) @testable import MetalGraphicsRendering

final class ShapeMeshletTests: XCTestCase {
  func testFoldFollowsGeometricCreaseWithoutFragmentingFlatFaces() throws {
    // Two 6 × 32 quad sheets meet at 90°. Give the entire mesh identical
    // shading normals so only the triangle geometry reveals the crease.
    let fold = 6
    let width = 2 * fold
    let rows = 32
    var positions = [SIMD3<Float>]()
    var indices = [UInt32]()
    for y in 0...rows {
      for x in 0...width {
        positions.append([Float(min(x, fold)), Float(y), Float(max(x - fold, 0))])
        guard x > 0, y > 0 else { continue }
        let d = UInt32(positions.count - 1)
        let b = d - UInt32(width + 1)
        indices += [b - 1, b, d, d, d - 1, b - 1]
      }
    }
    var object = SceneObject(shape: .mesh)
    object.mesh = try SceneMesh(
      positions: positions, normals: Array(repeating: [0, 0, 1], count: positions.count),
      indices: indices)

    func cuts(_ builder: MeshletBuilder) throws -> (crease: Int, flat: Int) {
      let data = try StudioGeometry([object], builder: builder, trackIDs: true)
      var groups = Array(repeating: -1, count: indices.count / 3)
      for (group, batch) in data.batches.enumerated() {
        let start = Int(batch.range.z) / 3
        for face in data.sourceTriangles[start..<(start + Int(batch.range.w))] {
          groups[Int(face)] = group
        }
      }
      var crease = 0
      var flat = 0
      for y in 0..<rows {
        for x in 0..<width {
          let face = 2 * (y * width + x)
          if groups[face] != groups[face + 1] { flat += 1 }  // Quad diagonal.
          if y > 0 && groups[face] != groups[face - 2 * width + 1] { flat += 1 }
          if x > 0 && groups[face + 1] != groups[face - 2] {
            if x == fold { crease += 1 } else { flat += 1 }
          }
        }
      }
      return (crease, flat)
    }

    let shape = try cuts(.shape)
    let morton = try cuts(.morton)
    let connected = try cuts(.connected)
    XCTAssertGreaterThanOrEqual(shape.crease, 3 * rows / 4)
    XCTAssertGreaterThan(shape.crease, morton.crease)
    XCTAssertGreaterThan(shape.crease, connected.crease)
    XCTAssertLessThan(shape.flat, morton.flat)
  }

  func testCoincidentSheetsAndPointContactsStaySeparate() throws {
    // The second sheet duplicates positions across an attribute seam.
    // The final triangle touches the first sheet at just one vertex.
    let square: [SIMD3<Float>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]]
    var object = SceneObject(shape: .mesh)
    object.mesh = try SceneMesh(
      positions: square + square + [[-1, 0, 0], [0, -1, 0]],
      indices: [0, 1, 2, 4, 5, 6, 0, 8, 9, 0, 2, 3, 4, 6, 7])
    let data = try StudioGeometry([object], builder: .shape, trackIDs: true)
    let groups = data.batches.map { batch -> [UInt32] in
      let start = Int(batch.range.z) / 3
      return data.sourceTriangles[start..<(start + Int(batch.range.w))].sorted()
    }
    XCTAssertEqual(Set(groups), Set([[0, 3], [1, 4], [2]]))
  }
}
