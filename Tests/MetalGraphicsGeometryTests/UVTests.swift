@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class UVTests: XCTestCase {
  func unwrapped(_ mesh: PolyMesh, _ settings: [String: WiredValue] = [:]) throws -> PolyMesh {
    let out = try mesh.unwrapped(input(.unwrap, settings, mesh))
    try out.check()
    return out
  }

  func projected(_ mesh: PolyMesh, _ settings: [String: WiredValue], only: PolyPick? = nil) throws -> PolyMesh {
    let out = try mesh.projected(input(.project, settings, mesh, picks: only.map { ["only": $0] } ?? [:]))
    try out.check()
    return out
  }

  /// The boxes of the pieces: faces that have the same picture along an edge are one piece.
  func pieces(_ mesh: PolyMesh) -> [(min: SIMD2<Float>, max: SIMD2<Float>)] {
    let topology = PolyTopology(mesh), uv = mesh.columns[PolyMesh.uv]!.values
    func at(_ c: Int) -> SIMD2<Float> { [uv[2 * c], uv[2 * c + 1]] }
    var parent = Array(0..<mesh.faceCount)
    func root(_ f: Int) -> Int { parent[f] == f ? f : root(parent[f]) }
    for c in mesh.corners.indices where topology.twin[c] >= 0 {
      let other = Int(topology.twin[c])
      if simd_distance(at(c), at(Int(topology.next[other]))) < 1e-5, simd_distance(at(Int(topology.next[c])), at(other)) < 1e-5 {
        parent[root(Int(topology.faceOf[c]))] = root(Int(topology.faceOf[other]))
      }
    }
    var boxes = [Int: (min: SIMD2<Float>, max: SIMD2<Float>)]()
    for f in 0..<mesh.faceCount {
      for c in mesh.face(f) {
        let box = boxes[root(f)] ?? (at(c), at(c))
        boxes[root(f)] = (simd_min(box.min, at(c)), simd_max(box.max, at(c)))
      }
    }
    return Array(boxes.values)
  }

  func assertApart(_ mesh: PolyMesh, _ padding: Float, line: UInt = #line) {
    let boxes = pieces(mesh), room = padding * 0.99
    for (i, a) in boxes.enumerated() {
      XCTAssertTrue(a.min.min() >= room && a.max.max() <= 1 - room, "\(a) at the border", line: line)
      for b in boxes[(i + 1)...] {
        let gap = simd_max(b.min - a.max, a.min - b.max)
        XCTAssertGreaterThanOrEqual(gap.max(), room, "\(a) \(b)", line: line)
      }
    }
  }

  func testACubeGivesSixPieces() throws {
    var cube = box([1, 0.5, 2], 2)
    cube.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, cube.corners.flatMap { _ in [7, 7] as [Float] })
    let out = try unwrapped(cube, ["padding": .number(0.02)])
    XCTAssertEqual(pieces(out).count, 6)
    assertApart(out, 0.02)
    let scales = (0..<out.faceCount).map { uvArea(out, $0) / (simd_length(out.areaVector($0)) / 2) }
    XCTAssertGreaterThan(scales.min()!, 0, "mirrored")
    XCTAssertEqual(scales.max()! / scales.min()!, 1, accuracy: 1e-3)
    // The longest border edge lies along u.
    for piece in pieces(out) { XCTAssertGreaterThanOrEqual(piece.max.x - piece.min.x, piece.max.y - piece.min.y - 1e-5) }
    XCTAssertEqual(out, try unwrapped(cube, ["padding": .number(0.02)]))
  }

  func testARoundShape() throws {
    let sphere = try PolyMesh.sphere(input(.sphere, ["segments": .number(24), "rings": .number(12)]))
    let out = try unwrapped(sphere)
    XCTAssertGreaterThan(pieces(out).count, 5)
    assertApart(out, 0.005)
    for f in 0..<out.faceCount { XCTAssertGreaterThan(uvArea(out, f), 0, "face \(f) mirrored") }
  }

  func testAFaceWithoutAreaJoins() throws {
    let mesh = PolyMesh(points: [[0, 0, 0], [1, 0, 0], [0, 0, -1], [2, 0, 0]], faces: [[0, 1, 2], [1, 0, 3], [1, 3, 2]])
    let out = try unwrapped(mesh)
    XCTAssertTrue(out.columns[PolyMesh.uv]!.values.allSatisfy { $0 >= 0 && $0 <= 1 })
  }

  func testTooManyPiecesForThePadding() {
    XCTAssertNil(fault { _ = try unwrapped(box(.one, 4), ["padding": .number(0.1)]) }, "six pieces fit")
    let cube = box()
    let apart = try! cube.arrayed(input(.array, ["count": .number(40), "step": .vector([3, 0, 0])], cube))
    XCTAssertEqual(fault { _ = try unwrapped(apart, ["padding": .number(0.1)]) }, "There are 240 pieces; that is too many for this padding.")
  }

  func testNoFaceRunsBackAcrossThePicture() throws {
    let sphere = try PolyMesh.sphere(input(.sphere, ["segments": .number(16), "rings": .number(8)]))
    for from in ["cylinder", "ball"] {
      for axis in ["x", "y", "z"] {
        let out = try projected(sphere, ["from": .text(from), "axis": .text(axis)])
        let uv = out.columns[PolyMesh.uv]!.values
        // Thrown along another axis than the sphere's own, a face may lie around the picture's axis.
        guard axis == "y" else { continue }
        for f in 0..<out.faceCount {
          let u = out.face(f).map { uv[2 * $0] }
          XCTAssertLessThanOrEqual(u.max()! - u.min()!, 0.5, "\(from) face \(f)")
          XCTAssertGreaterThan(uvArea(out, f), 0, "\(from) face \(f) mirrored")
        }
      }
    }
  }

  func testFlat() throws {
    let flat = sheet(2, 4)
    let fit = try projected(flat, ["axis": .text("y")]).columns[PolyMesh.uv]!.values
    XCTAssertEqual([fit.min(), fit.max()], [0, 1])
    let sized = try projected(flat, ["axis": .text("y"), "fit": .flag(false), "size": .number(2)])
    for (c, p) in sized.corners.enumerated() {
      XCTAssertEqual(sized.columns[PolyMesh.uv]!.values[2 * c], sized.positions[Int(p)].x / 2, accuracy: 1e-6)
      XCTAssertEqual(sized.columns[PolyMesh.uv]!.values[2 * c + 1], -sized.positions[Int(p)].z / 2, accuracy: 1e-6)
    }
    // As the grid's own picture, and not mirrored seen from the axis' far end.
    let grid = try PolyMesh.grid(input(.grid))
    for (a, b) in zip(try projected(grid, ["axis": .text("y")]).columns[PolyMesh.uv]!.values, grid.columns[PolyMesh.uv]!.values) {
      XCTAssertEqual(a, b, accuracy: 1e-6)
    }
    let cube = try PolyMesh.cube(input(.cube))
    for (axis, name) in ["x", "y", "z"].enumerated() {
      let out = try projected(cube, ["axis": .text(name)])
      for f in 0..<6 where out.areaVector(f)[axis] > 0 { XCTAssertGreaterThan(uvArea(out, f), 0, name) }
    }
  }

  func testTrueSizeAroundACylinder() throws {
    let tube = try PolyMesh.cylinder(input(.cylinder, ["caps": .flag(false), "height": .number(3)]))
    let uv = try projected(tube, ["from": .text("cylinder"), "fit": .flag(false), "size": .number(0.5)]).columns[PolyMesh.uv]!.values
    let v = stride(from: 1, to: uv.count, by: 2).map { uv[$0] }
    XCTAssertEqual(v.max()! - v.min()!, 6, accuracy: 1e-5)
    let u = stride(from: 0, to: uv.count, by: 2).map { uv[$0] }
    XCTAssertEqual(u.max()! - u.min()!, 2 * .pi, accuracy: 1e-4)
  }

  func testOnlyLeavesTheRest() throws {
    let cube = try PolyMesh.cube(input(.cube))
    let only = PolyPick(.face, (0..<6).map { $0 == 2 })
    let out = try projected(cube, ["axis": .text("x")], only: only)
    let old = cube.columns[PolyMesh.uv]!.values, new = out.columns[PolyMesh.uv]!.values
    XCTAssertNotEqual(old, new)
    for f in 0..<6 where f != 2 { for c in cube.face(f) { XCTAssertEqual([new[2 * c], new[2 * c + 1]], [old[2 * c], old[2 * c + 1]]) } }
    var bare = cube
    bare.columns = [:]
    let fresh = try projected(bare, [:], only: only)
    for f in 0..<6 where f != 2 { for c in fresh.face(f) { XCTAssertEqual(fresh.columns[PolyMesh.uv]!.values[2 * c], 0) } }
  }
}
