@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class FractureTests: XCTestCase {
  /// A vase with a wall: an outline turned about y, then a shell.
  static func vase(_ segments: Int = 64) throws -> PolyMesh {
    let line = try PolyMesh.made(.curve, ["points": .numbers([0.001, 0, 0, 0.09, 0.0, 0, 0.14, 0.12, 0, 0.1, 0.27, 0, 0.055, 0.36, 0, 0.08, 0.42, 0])])
    let outside = try OperationKind.revolve.perform(input(.revolve, ["segments": .number(Double(segments)), "caps": .flag(false)], line))
    return try OperationKind.shell.perform(input(.shell, ["thickness": .number(0.009)], outside.welded(within: 0.0015)))
  }

  func broken(_ mesh: PolyMesh, _ settings: [String: WiredValue], marks: [String] = []) throws -> PolyMesh {
    try OperationKind.fracture.perform(input(.fracture, settings, mesh), marks: marks)
  }

  /// Every piece closed and facing out, nothing lost, and as many as asked for.
  func assertPieces(_ out: PolyMesh, of mesh: PolyMesh, _ count: Int, file: StaticString = #filePath, line: UInt = #line) throws {
    try out.check()
    let pieces = out.pieces()
    XCTAssertEqual(pieces.count, count, file: file, line: line)
    XCTAssertEqual(out.pieceCount, count, file: file, line: line)
    XCTAssertEqual(pieces.reduce(0) { $0 + $1.volume }, mesh.volume, accuracy: 1e-5 * mesh.volume, file: file, line: line)
    for piece in pieces {
      XCTAssertTrue(PolyTopology(piece).isClosed, file: file, line: line)
      XCTAssertGreaterThan(piece.volume, 0, file: file, line: line)
    }
    XCTAssertEqual(Set(out.faceIDs).count, out.faceCount, "two faces with one identity", file: file, line: line)
    XCTAssertEqual(Set(out.pointIDs).count, out.pointCount, "two points with one identity", file: file, line: line)
  }

  func testAVaseBreaksInPieces() throws {
    let vase = try Self.vase()
    XCTAssertTrue(PolyTopology(vase).isClosed)
    for rough in [0, 0.5, 1] {
      let out = try broken(vase, ["pieces": .number(50), "rough": .number(rough)])
      try assertPieces(out, of: vase, 50)
      XCTAssertEqual(out, try broken(vase, ["pieces": .number(50), "rough": .number(rough)]), "not the same twice")
    }
    XCTAssertNotEqual(try broken(vase, ["pieces": .number(50)]), try broken(vase, ["pieces": .number(50), "seed": .number(1)]))
  }

  /// What was not to be seen is in a pick, and lies on two pieces everywhere.
  func testPiecesFitTogether() throws {
    let cube = box([0.5, 0.5, 0.5], 4)
    let out = try broken(cube, ["pieces": .number(12)], marks: ["inside"])
    try assertPieces(out, of: cube, 12)
    let inside = try XCTUnwrap(out.groups.first { $0.key.hasSuffix("inside") }?.value)
    let numbers = out.columns[PolyMesh.piece]!.values
    var pieces = [SIMD3<Float>: Set<Float>](), sum = SIMD3<Float>.zero, area: Float = 0
    for f in 0..<out.faceCount where inside.members[f] {
      sum += out.areaVector(f)
      area += simd_length(out.areaVector(f))
      for c in out.face(f) { pieces[out.positions[Int(out.corners[c])], default: []].insert(numbers[f]) }
    }
    XCTAssertGreaterThan(area, 1)
    XCTAssertLessThan(simd_length(sum), 1e-4 * area)
    XCTAssertTrue(pieces.values.allSatisfy { $0.count > 1 }, "a gap")
    // What lay outside lies there still.
    for f in 0..<out.faceCount where !inside.members[f] {
      XCTAssertEqual(simd_abs(out.center(f)).max(), 0.5, accuracy: 1e-5)
    }
  }

  func testDenserNearAPoint() throws {
    let bar = box([1, 0.1, 0.1], 1)
    let out = try broken(bar, ["pieces": .number(60), "denser": .number(1), "center": .vector([-1, 0, 0])]).pieces()
    XCTAssertEqual(out.count, 60)
    let near = out.filter { $0.bounds.max.x < -0.5 }.count
    XCTAssertGreaterThan(near, 40)
    let even = try broken(bar, ["pieces": .number(60)]).pieces().filter { $0.bounds.max.x < -0.5 }.count
    XCTAssertLessThan(even, 20)
  }

  /// Until the pieces move, light falls on the outside as it did on the whole.
  func testTheOutsideShadesAsBefore() throws {
    let ball = try PolyMesh.made(.sphere, ["segments": .number(48), "rings": .number(24)])
    let out = try broken(ball, ["pieces": .number(20)], marks: ["inside"])
    let inside = out.groups.first { $0.key.hasSuffix("inside") }!.value.members
    let normals = out.cornerNormals()
    for f in 0..<out.faceCount where !inside[f] {
      for c in out.face(f) { XCTAssertGreaterThan(simd_dot(normals[c], simd_normalize(out.positions[Int(out.corners[c])])), 0.997) }
    }
    // One piece alone too.
    let piece = out.pieces()[3]
    XCTAssertNotNil(piece.columns[PolyMesh.shading])
    XCTAssertNil(piece.columns[PolyMesh.piece])
    let drawn = piece.drawn()
    XCTAssertTrue(drawn.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 })
  }

  /// Before the pieces move the outside is one surface without a gap, also as it is drawn: each edge has its other side, from the very same
  /// place to the very same place, and no triangle that could show looks the other way.
  func testNothingShowsBeforeItBreaks() throws {
    struct Edge: Hashable { let from, to: SIMD3<Float> }
    let vase = try Self.vase()
    for rough in [0, 0.5, 1] {
      let out = try broken(vase, ["pieces": .number(50), "rough": .number(rough)], marks: ["inside"])
      let inside = out.groups.first { $0.key.hasSuffix("inside") }!.value.members
      var edges = [Edge: Int](), whole: Float = 0, turned: Float = 0
      for f in 0..<out.faceCount where !inside[f] {
        let normal = simd_normalize(out.areaVector(f))
        for t in out.triangles(of: f) {
          let p = (0..<3).map { out.positions[Int(out.corners[t[$0]])] }
          for i in 0..<3 {
            edges[Edge(from: p[i], to: p[(i + 1) % 3]), default: 0] += 1
            edges[Edge(from: p[(i + 1) % 3], to: p[i]), default: 0] -= 1
          }
          let area = simd_dot(simd_cross(p[1] - p[0], p[2] - p[0]), normal) / 2
          whole += abs(area)
          turned = max(turned, -area)
        }
      }
      // With the roughest walls a sliver thinner than a thousandth of a millimetre may be missing.
      let gap = edges.reduce(SIMD3<Float>.zero) { $1.value > 0 ? $0 + simd_cross($1.key.from, $1.key.to) * Float($1.value) / 2 : $0 }
      if rough < 1 { XCTAssertEqual(edges.values.count { $0 != 0 }, 0, "gaps with roughness \(rough)") }
      XCTAssertLessThan(simd_length(gap), 1e-8, "a gap with roughness \(rough)")
      // A fold of the crack that lies back on itself is less than a pixel.
      XCTAssertLessThan(turned, rough < 1 ? 1e-7 : 3e-7, "a triangle turned over with roughness \(rough), of \(whole) in all")
    }
  }

  func testItIsForgottenWhenTheShapeChanges() throws {
    var graph = GeometryGraph.list()
    try graph.set(try graph.insert(.fracture), "pieces", .number(8))
    let start = { box([1, 1, 1], 4) }
    let still = try GeometryCook().cook(graph, start: start)
    XCTAssertNotNil(still.mesh.columns[PolyMesh.shading])
    XCTAssertEqual(still.mesh.namedColumns, [PolyMesh.piece])
    try graph.set(try graph.insert(.twist), "angle", .number(60))
    let bent = try GeometryCook().cook(graph, start: start)
    XCTAssertNil(bent.mesh.columns[PolyMesh.shading])
    XCTAssertEqual(bent.mesh.pieceCount, 8)
  }

  func testTwoShapesAndFaults() throws {
    let two = box([0.2, 0.2, 0.2], 1).joined(box([0.2, 0.2, 0.2], 1).moved([1, 0, 0]), by: 7)
    try assertPieces(try broken(two, ["pieces": .number(9)]), of: two, 9)
    XCTAssertNotNil(fault { _ = try broken(sheet(4), [:]) })
    XCTAssertEqual(fault { _ = try broken(try broken(box(), ["pieces": .number(3)]), [:]) }, "It is in pieces already.")
  }

  /// `FRACTURE_FUZZ=60` tries more of them.
  func testManySeeds() throws {
    let count = ProcessInfo.processInfo.environment["FRACTURE_FUZZ"].flatMap(Int.init) ?? 6
    let vase = try Self.vase(24), cube = box([0.5, 0.5, 0.5], 1)
    for seed in 0..<count {
      for (mesh, pieces) in [(vase, 40), (cube, 7), (cube, 150), (vase, 2)] {
        let settings: [String: WiredValue] = ["pieces": .number(Double(pieces)), "seed": .number(Double(seed)), "rough": .number(Double(seed % 3) / 2), "denser": .number(Double(seed % 4) / 3)]
        do { try assertPieces(try broken(mesh, settings), of: mesh, pieces) } catch { XCTFail("seed \(seed), \(pieces) pieces: \(error.localizedDescription)") }
      }
    }
  }
}

private extension PolyMesh {
  func moved(_ by: SIMD3<Float>) -> PolyMesh {
    PolyMesh(points: positions.map { $0 + by }, faces: (0..<faceCount).map { face($0).map { Int(corners[$0]) } })
  }
}
