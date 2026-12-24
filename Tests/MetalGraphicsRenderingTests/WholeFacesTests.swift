import XCTest
import simd

@testable @_spi(MeshletTesting) import MetalGraphicsRendering

/// Meshes are triangles, and remember which of their sides only cut a face with more corners.
final class WholeFacesTests: XCTestCase {
  /// A pentagon with a notch, a square and a triangle in one plane.
  private let mixed = PolygonSurface(
    points: [[0, 0, 0], [2, 0, 0], [2, 2, 0], [1, 0.5, 0], [0, 2, 0], [3, 0, 0], [3, 2, 0], [4, 0, 0]],
    primitives: [[0, 1, 2, 3, 4], [1, 5, 6, 2], [5, 7, 6]])

  /// The sides that are left are those of the faces, each once in its direction.
  private func sides(_ indices: [UInt32], _ inner: [UInt8]) -> Set<SIMD2<Int>> {
    var result = Set<SIMD2<Int>>()
    for (t, bits) in inner.enumerated() {
      for k in 0..<3 where bits >> k & 1 == 0 {
        XCTAssertTrue(result.insert([Int(indices[3 * t + k]), Int(indices[3 * t + (k + 1) % 3])]).inserted)
      }
    }
    return result
  }
  private func sides(_ surface: PolygonSurface) -> Set<SIMD2<Int>> {
    Set(surface.primitives.flatMap { face in face.indices.map { SIMD2(face[$0], face[($0 + 1) % face.count]) } })
  }

  func testTheCutsThroughFacesAreKnown() throws {
    let mesh = try mixed.triangulate(copies: nil)
    XCTAssertEqual(mesh.inner.count, 6)
    XCTAssertEqual(sides(mesh.indices, mesh.inner), sides(mixed))
    let triangles = PolygonSurface(points: mixed.points, primitives: [[5, 7, 6]])
    XCTAssertEqual(try triangles.triangulate(copies: nil).inner, [])
  }

  func testAMesherKeepsItsSquares() throws {
    let model = try SignedVolume.sphere(.zero, radius: 1).remesh(minimum: [-1.5, -1.5, -1.5], maximum: [1.5, 1.5, 1.5], resolution: 12)
    XCTAssertTrue(model.surface.primitives.allSatisfy { $0.count == 4 })
    let mesh = try model.geometry().mesh()
    XCTAssertEqual(mesh.inner.count, 2 * model.surface.primitives.count)
    XCTAssertEqual(sides(mesh.indices, mesh.inner), sides(model.surface))
  }

  func testMeshletsCarryThem() throws {
    let surface = try SignedVolume.sphere(.zero, radius: 1).remesh(minimum: [-1.5, -1.5, -1.5], maximum: [1.5, 1.5, 1.5], resolution: 16).surface
    var object = SceneObject(shape: .mesh)
    object.mesh = try surface.triangulate(copies: nil, modeled: true)
    for builder in MeshletBuilder.allCases {
      let data = try StudioGeometry([object], builder: builder, trackIDs: true)
      XCTAssertGreaterThan(data.batches.count, 1)
      for (t, source) in data.sourceTriangles.enumerated() {
        let bits = (0..<3).reduce(UInt8(0)) { $0 | (data.local[3 * t + $1] >> 6) << UInt8($1) }
        XCTAssertEqual(bits, object.mesh!.inner[Int(source)])
      }
    }
  }

  func testTheBuiltInShapesHaveThem() {
    let shapes = PrimitiveMeshes()
    XCTAssertEqual(shapes.innerSides(.cube), Array(repeatElement([4, 1], count: 6).joined()))
    XCTAssertEqual(shapes.innerSides(.plane), [4, 1])
    let ball = shapes.innerSides(.sphere)
    XCTAssertEqual(ball.count, shapes.spans[.sphere]!.count / 3)
    XCTAssertEqual(ball.filter { $0 == 0 }.count, 2 * 64)
  }

  func testAFileKeepsThem() throws {
    let geometry = Geometry(surface: mixed)
    var object = SceneObject(shape: .mesh)
    object.generator = GeneratorInstance(GeneratorDefinition(source: "", geometry: geometry))
    object.mesh = try geometry.mesh()
    let data = try JSONEncoder().encode(object)
    XCTAssertEqual(try JSONDecoder().decode(SceneObject.self, from: data), object)

    // A file from before has no such key, and its generator still knows the faces.
    var file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var mesh = try XCTUnwrap(file["mesh"] as? [String: Any])
    XCTAssertNotNil(mesh.removeValue(forKey: "inner"))
    file["mesh"] = mesh
    let old = try JSONSerialization.data(withJSONObject: file)
    XCTAssertEqual(try JSONDecoder().decode(SceneObject.self, from: old).mesh, object.mesh)
  }
}
