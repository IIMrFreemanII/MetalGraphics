import MetalGraphicsGeometry
import MetalGraphicsRendering
import simd
import XCTest

/// What the pointer finds on a mesh that is worked on.
final class EditedMeshTests: XCTestCase {
  private let size = SIMD2<Float>(800, 600)
  private var cube: EditedMesh { get throws { EditedMesh(try PolyMesh.made(.cube)) } }

  private func view(_ mesh: EditedMesh, _ camera: OrbitCamera = OrbitCamera(target: .zero, distance: 4), _ transform: SceneTransform = SceneTransform(),
                    through: Bool = false) throws -> EditedMesh.View {
    try XCTUnwrap(EditedMesh.View(mesh, camera, size: size, transform: transform, seesThrough: through))
  }

  func testWhatIsUnderThePointer() throws {
    let mesh = try cube
    var flat = OrbitCamera(target: .zero, distance: 4)
    flat.projection = .orthographic
    let placed = SceneTransform(position: [0.4, -0.2, 0.3], rotation: [20, 40, 5], scale: [1, 1.5, 0.7])
    for camera in [OrbitCamera(target: .zero, distance: 4), flat] {
      for transform in [SceneTransform(), placed] {
        let view = try view(mesh, camera, transform)
        var seen = 0
        for f in 0..<mesh.mesh.faceCount where view.isVisible(mesh.center(.face, f)) {
          let at = try XCTUnwrap(view.screen(mesh.center(.face, f)))
          XCTAssertEqual(view.element(at: at, .face), f)
          XCTAssertEqual(simd_distance(try XCTUnwrap(view.face(at: at)).place, mesh.center(.face, f)), 0, accuracy: 1e-3)
          seen += 1
        }
        XCTAssertEqual(seen, 3)
        for e in mesh.topology.edges.indices {
          let at = try XCTUnwrap(view.screen(mesh.center(.edge, e)))
          if view.isVisible(mesh.center(.edge, e)) { XCTAssertEqual(view.element(at: at + [2, 1], .edge), e) } else { XCTAssertNotEqual(view.element(at: at, .edge), e) }
        }
        XCTAssertEqual((0..<8).filter { view.isVisible(mesh.center(.point, $0)) }.count, 7)
      }
    }
    let ahead = try view(mesh)
    XCTAssertNil(ahead.element(at: [2, 2], .face))
    XCTAssertNil(ahead.element(at: [2, 2], .edge))
  }

  func testABoxTakesWhatShowsUnlessItIsSeenThrough() throws {
    let mesh = try cube
    for (domain, seen, all) in [(PolyDomain.point, 7, 8), (.edge, 9, 12), (.face, 3, 6)] {
      XCTAssertEqual(try view(mesh).elements(in: .zero, size, domain).count, seen)
      XCTAssertEqual(try view(mesh, through: true).elements(in: size, .zero, domain).count, all)
    }
    XCTAssertEqual(try view(mesh).elements(in: .zero, [30, 30], .face).count, 0)
  }

  func testFromVeryNear() throws {
    // The camera stands inside the length of an edge: the part behind it does not count.
    let mesh = try cube
    let camera = OrbitCamera(target: [0, 0.52, 0], distance: 0.05, yaw: 0, pitch: 0.2)
    let view = try view(mesh, camera)
    XCTAssertNotNil(view.element(at: size * [0.5, 0.9], .face))
    XCTAssertNil(view.element(at: size / 2, .edge))
  }

  func testNamesFindTheSameAgain() throws {
    let mesh = try PolyMesh.made(.sphere), topology = PolyTopology(mesh)
    for (domain, count) in [(PolyDomain.point, mesh.pointCount), (.edge, topology.edges.count), (.face, mesh.faceCount)] {
      let pick = PolyPick(domain, (0..<count).map { $0 % 7 == 3 })
      let names = mesh.names(of: pick, topology)
      XCTAssertEqual(names.count, pick.count)
      XCTAssertEqual(mesh.named(by: names, domain, topology), pick)
    }
  }

  func testAPointerOverALargeMesh() throws {
    let mesh = EditedMesh(try PolyMesh.made(.sphere, ["segments": .number(256), "rings": .number(200)]))
    let view = try view(mesh), clock = ContinuousClock.now
    for i in 0..<20 { XCTAssertNotNil(view.element(at: size / 2 + Float(i), .edge, reach: 20)) }
    print("an edge under the pointer among \(mesh.topology.edges.count): \((ContinuousClock.now - clock) / 20)")
  }
}
