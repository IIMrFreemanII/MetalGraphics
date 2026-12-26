import MetalGraphicsGeometry
import MetalGraphicsNodes
@testable import MetalGraphicsRendering
import simd
import XCTest

/// Operations that a Swift recipe calls (docs/Operations.md, "In a recipe").
final class OperationRecipeTests: XCTestCase {
  static let plate = Geometry { Extrude(.rectangle(width: Dimension("Width", 1, in: 0.5...2), depth: 1), height: 0.2) }
  /// A plate with a hole, whose cut edges are rounded, and relief on what lies far out.
  static let bracket = plate.operations {
    MeshStep(.subtract, with: Geometry { Extrude(.circle(radius: Dimension("Hole", 0.2, in: 0.1...0.3)), height: 1) })
    MeshStep(.bevel, ["width": .slider("Edge", 0.02, in: 0...0.05), "segments": 3], only: .made)
    MeshStep(.noise, ["height": .slider("Relief", 0, in: -0.01...0.01), "size": 0.2], mask: "smoothstep(0.3, 0.5, abs(position.x))")
  }

  func testEveryOperationIsThere() {
    let called = Set(MeshOperation.allCases.map { $0.kind })
    let left = OperationKind.allCases.filter { !called.contains($0) }
    XCTAssertEqual(Set(left), [.object, .other, .group, .output, .scatter, .copy], "a recipe has other words for these, or none")
  }

  func testStepsWorkOnASolid() throws {
    let plain = try Self.plate.polyMesh()
    XCTAssertEqual(plain.faceCount, 6, "a solid comes with its faces whole")
    XCTAssertEqual(plain.pointCount, 8)
    let made = try Self.bracket.polyMesh(), topology = PolyTopology(made)
    XCTAssertTrue(topology.isClosed, "no seam and no hole")
    let volume = made.volume, round = Double.pi * 0.04 * 0.2
    XCTAssertEqual(volume, 0.2 - round, accuracy: 0.002)
    let drawn = try Self.bracket.mesh()
    XCTAssertFalse(drawn.inner.isEmpty, "the wireframe knows the faces")
    XCTAssertEqual(try Self.bracket.mesh().positions, drawn.positions, "the same bits every time")
  }

  func testSlidersOfTheShapesAndOfTheSteps() throws {
    XCTAssertEqual(try Self.bracket.parameters().compactMap(\.name), ["Width", "Hole", "Edge", "Relief"])
    let at = try Self.bracket.polyMesh()
    let wide = try Self.bracket.polyMesh(overrides: ["Width": 2]), hole = try Self.bracket.polyMesh(overrides: ["Hole": 0.3])
    XCTAssertGreaterThan(wide.volume, at.volume * 1.9)
    XCTAssertLessThan(hole.volume, at.volume)
    XCTAssertNotEqual(try Self.bracket.polyMesh(overrides: ["Relief": -0.01]).positions, at.positions, "a step's slider may go below 0")
    XCTAssertThrowsError(try Self.bracket.mesh(overrides: ["Width": 3]))
    XCTAssertThrowsError(try Self.bracket.mesh(overrides: ["Depth": 1]))
  }

  func testALaterStepLeavesTheEarlierAlone() throws {
    let operated = try XCTUnwrap(Self.bracket.operated), cook = GeometryCook()
    _ = try operated.worked([:], cook)
    XCTAssertEqual(try operated.worked(["Relief": 0.01], cook).worked, 1)
    XCTAssertEqual(try operated.worked(["Relief": 0.01], cook).worked, 0)
    XCTAssertEqual(try operated.worked(["Relief": 0.01, "Width": 1.5], cook).worked, 4, "the shape itself, and all that comes after it")
  }

  func testARecipeIsData() throws {
    let read = try JSONDecoder().decode(Geometry.self, from: JSONEncoder().encode(Self.bracket))
    XCTAssertEqual(read, Self.bracket)
    XCTAssertEqual(try read.mesh().positions, try Self.bracket.mesh().positions)
    let old = try XCTUnwrap(String(data: JSONEncoder().encode(Self.plate), encoding: .utf8))
    XCTAssertFalse(old.contains("operated"), "a recipe without operations is written as before")
  }

  /// The same steps in a recipe and in an object's list give the same shape.
  func testTheSameAsAnObjectsList() throws {
    var object = SceneObject(shape: .mesh, name: "Plate"), graph = GeometryGraph.list()
    object.generator = GeneratorInstance(GeneratorDefinition(source: "", geometry: Self.plate))
    object.mesh = try Self.plate.mesh()
    let bevel = try graph.insert(.bevel), noise = try graph.insert(.noise)
    try graph.set(bevel, "width", .number(0.03))
    try graph.set(noise, "height", .number(0.01))
    try object.setOperations(graph)
    let listed = try XCTUnwrap(object.workOut(GeometryCook())).mesh
    let called = try Self.plate.operations { MeshStep(.bevel, ["width": 0.03]); MeshStep(.noise, ["height": 0.01]) }.polyMesh()
    XCTAssertEqual(called.positions, listed.positions)
    XCTAssertEqual(called.corners, listed.corners)
    XCTAssertEqual(called.pointIDs, listed.pointIDs)
  }

  func testStepsAfterSteps() throws {
    let once = Self.plate.operations { MeshStep(.bevel, ["width": 0.02]); MeshStep(.subdivide) }
    let twice = Self.plate.operations { MeshStep(.bevel, ["width": 0.02]) }.operations { MeshStep(.subdivide) }
    XCTAssertEqual(once, twice)
    let some = Self.plate.operations { for i in 1...3 { MeshStep(.transform, ["move": [0, Dimension(Double(i)), 0]]) } }
    XCTAssertEqual(try some.polyMesh().positions.map(\.y).min()!, 5.9, accuracy: 1e-5)
  }

  func testSolidsPutTogetherAreWhole() throws {
    let tee = Geometry {
      Extrude(.rectangle(width: 1, depth: 0.4), height: 0.2)
      Extrude(.rectangle(width: 0.2, depth: 0.4), height: 0.8, at: [0, 0.4, 0])
      Extrude(.circle(radius: 0.05), height: 3, operation: .subtract)
    }
    let mesh = try tee.polyMesh()
    XCTAssertTrue(PolyTopology(mesh).isClosed)
    let round = try tee.operations { MeshStep(.bevel, ["width": 0.01], only: ["of": "edges", "rule": "sharper", "angle": 60]) }.polyMesh()
    XCTAssertTrue(PolyTopology(round).isClosed)
    XCTAssertGreaterThan(round.faceCount, mesh.faceCount)
  }

  func testAStepOnARoundedSolid() throws {
    let lid = Geometry { Extrude(.circle(radius: 0.5), height: 0.2, bevel: 0.03, rounded: 4) }
    let cut = try lid.operations { MeshStep(.subtract, with: Geometry { Extrude(.rectangle(width: 0.2, depth: 2), height: 0.1, at: [0, 0.1, 0]) }) }.polyMesh()
    XCTAssertTrue(PolyTopology(cut).isClosed)
    XCTAssertLessThan(cut.volume, try lid.polyMesh().volume)
  }

  func testAShapeToStartFrom() throws {
    let ring = Geometry(.torus, ["radius": .slider("Ring", 0.4, in: 0.2...0.6)]).operations { MeshStep(.quads) }
    XCTAssertEqual(try ring.parameters().compactMap(\.name), ["Ring"])
    XCTAssertGreaterThan(try ring.polyMesh(overrides: ["Ring": 0.6]).bounds.max.x, try ring.polyMesh().bounds.max.x)
    let pipe = Geometry(.curve, ["points": .places([[0, 0, 0], [0, 1, 0], [1, 1, 0]])]).operations {
      MeshStep(.sweep, with: Geometry(.curve, ["points": .places([[-0.1, 0, 0], [0.1, 0, 0], [0, 0.1, 0]]), "closed": true]))
    }
    XCTAssertGreaterThan(try pipe.mesh().indices.count, 0)
    XCTAssertThrowsError(try Geometry(.curve).mesh()) { XCTAssertTrue("\($0.localizedDescription)".contains("curve"), "\($0)") }
  }

  func testWhatIsWrongIsSaid() throws {
    func fault(_ geometry: Geometry, _ words: String, line: UInt = #line) {
      XCTAssertThrowsError(try geometry.mesh(), line: line) {
        XCTAssertTrue($0.localizedDescription.contains(words) || "\($0)".contains(words), "\($0) / \($0.localizedDescription)", line: line)
      }
    }
    fault(Self.plate.operations { MeshStep(.bevel, ["wide": 1]) }, "wide")
    fault(Self.plate.operations { MeshStep(.subtract) }, "needs another shape")
    fault(Self.plate.operations { MeshStep(.bevel, with: Self.plate) }, "takes no other shape")
    fault(Self.plate.operations { MeshStep(.bevel, only: .made) }, "makes something")
    fault(Self.plate.operations { MeshStep(.subtract, ["with": "Cube"], with: Self.plate) }, "with: Geometry")
    fault(Self.plate.operations { MeshStep(.bevel, ["segments": .slider("Round", 2, in: 1...5000)]) }, "Segments")
    fault(Self.plate.operations { MeshStep(.cube) }, "Cube")
    fault(Self.plate.operations { MeshStep(.subtract, with: Geometry { Extrude(.rectangle(width: 5, depth: 5), height: 5) }) }, "Nothing is left")
  }

  func testTheWayBackToASurface() throws {
    let mesh = try Self.bracket.operations { MeshStep(.expression, ["formula": "position.y * 2", "into": "height"]) }.polyMesh()
    let model = try SurfaceModel(mesh), again = PolyMesh(model)
    XCTAssertEqual(again.faceCount, mesh.faceCount)
    XCTAssertEqual(Set(again.pointIDs), Set(mesh.pointIDs), "points that an edge had split are one again")
    XCTAssertEqual(again.pointCount, mesh.pointCount)
    XCTAssertEqual(again.faceIDs, mesh.faceIDs)
    XCTAssertEqual(again.volume, mesh.volume, accuracy: 1e-6)
    let place = Dictionary(uniqueKeysWithValues: zip(mesh.pointIDs, mesh.positions))
    for (id, p) in zip(again.pointIDs, again.positions) { XCTAssertEqual(place[id], p) }
    let height = try XCTUnwrap(again.columns["height"])
    XCTAssertEqual(height.domain, .point)
    for (value, p) in zip(height.values, again.positions) { XCTAssertEqual(value, p.y * 2, accuracy: 1e-6) }
    XCTAssertNotNil(again.columns[PolyMesh.uv])
    // A surface goes on as one: into the words of a recipe, and into triangles.
    let drawn = try model.geometry().mesh(), direct = try SceneMesh(mesh)
    XCTAssertEqual(drawn.indices.count, direct.indices.count)
  }

  func testGroupsGoAlongIntoTheObjectsOwnList() throws {
    let recipe = Self.plate.operations { MeshStep(.subtract, with: Geometry { Extrude(.circle(radius: 0.2), height: 1) }); MeshStep(.bevel, ["width": 0.01], only: .made) }
    let groups = try recipe.polyMesh().groups
    var object = SceneObject(shape: .mesh, name: "Plate"), graph = GeometryGraph.list()
    object.generator = GeneratorInstance(GeneratorDefinition(source: "", geometry: recipe))
    object.mesh = try recipe.mesh()
    try graph.insert(.subdivide)
    try object.setOperations(graph)
    let start = try object.startGeometry()
    XCTAssertEqual(start.groups.keys.sorted(), groups.keys.sorted())
    XCTAssertEqual(start.faceCount, try recipe.polyMesh().faceCount)
    XCTAssertNotNil(try object.workOut(GeometryCook()))
  }

  func testQuadsAfterOperations() throws {
    let asked = Self.plate.operations { MeshStep(.bevel, ["width": 0.05, "segments": 4]) }.inQuads(edge: 0.1)
    XCTAssertThrowsError(try asked.mesh())
    let laid = try asked.laid()
    XCTAssertNil(laid.operated)
    XCTAssertTrue(try XCTUnwrap(laid.surface).primitives.allSatisfy { $0.count == 4 })
    let after = try asked.operations { MeshStep(.shell, ["thickness": 0.01]) }.laid()
    XCTAssertNotNil(after.operated, "a step after the quads stays a step")
    XCTAssertGreaterThan(try after.polyMesh().faceCount, try laid.polyMesh().faceCount)
  }

  func testAnAssemblysParts() throws {
    let asked = Assembly("Plates") {
      Joint("base")
      Prototype("plate", Self.bracket)
      Part("one", .mesh("plate"), on: "base")
      Part("two", .mesh("plate"), on: "base", at: [0, 1, 0])
    }
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: asked)) { XCTAssertEqual($0 as? GeometryInputError, .unlaid) }
    let laid = try asked.laid()
    XCTAssertNoThrow(try AssemblyPose(AssemblyInstance(AssemblyDefinition(source: "", recipe: laid)), root: SceneObject(shape: .cube)))
    XCTAssertEqual(try laid.laid(), laid)
  }

  func testAShapeInAShapeInAShape() throws {
    let pin = Geometry { Extrude(.circle(radius: 0.1), height: 1) }.operations { MeshStep(.bevel, ["width": .slider("Tip", 0.02, in: 0.01...0.04)]) }
    let block = Self.plate.operations { MeshStep(.union, with: pin.operations { MeshStep(.transform, ["move": [0, 0.3, 0]]) }) }
    XCTAssertEqual(try block.parameters().compactMap(\.name), ["Width", "Tip"])
    XCTAssertTrue(PolyTopology(try block.polyMesh(overrides: ["Tip": 0.03])).isClosed)
    XCTAssertEqual(try block.polyMesh().bounds.max.y, 0.8, accuracy: 1e-5)
  }

  func testCopiesAreOfTheResult() throws {
    XCTAssertEqual(try Geometry(copyTo: .grid(columns: 2, rows: 2, spacing: 2)) { Extrude(.circle(radius: 0.1), height: 0.1) }
      .operations { MeshStep(.subdivide) }.mesh().copies?.count, 4)
    XCTAssertNil(try Self.bracket.mesh().copies)
  }
}
