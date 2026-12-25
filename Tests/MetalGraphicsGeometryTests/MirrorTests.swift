@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class MirrorTests: XCTestCase {
  func mirrored(_ mesh: PolyMesh, _ settings: [String: WiredValue] = [:]) throws -> PolyMesh { try mesh.mirrored(input(.mirror, settings, mesh)) }

  /// Every point has its picture there, to the bit.
  func assertSymmetric(_ mesh: PolyMesh, _ axis: Int = 0, line: UInt = #line) {
    let places = Set(mesh.positions)
    for p in mesh.positions { var q = p; q[axis] = 0 - q[axis]; XCTAssertTrue(places.contains(q), "\(p)", line: line) }
  }

  func testAHalfBecomesWhole() throws {
    // The half x ≥ 0 of a cube, open at the mirror.
    let cube = box(.one, 2)
    let faces = (0..<cube.faceCount).filter { cube.center($0).x > 0 }.map { cube.face($0).map { Int(cube.corners[$0]) } }
    let used = Set(faces.flatMap { $0 }).sorted(), number = Dictionary(uniqueKeysWithValues: zip(used, used.indices))
    let half = PolyMesh(points: used.map { cube.positions[$0] }, faces: faces.map { $0.map { number[$0]! } })
    XCTAssertFalse(PolyTopology(half).isClosed)
    let whole = try mirrored(half)
    try assertSolid(whole)
    assertSymmetric(whole)
    XCTAssertEqual([whole.pointCount, whole.faceCount], [26, 24])
    XCTAssertEqual(whole.volume, 8, accuracy: 1e-6)
  }

  func testWhatIsBeyondIsCutOff() throws {
    var lump = box([1, 1, 1], 3)
    for i in lump.positions.indices { let p = lump.positions[i]; lump.positions[i] += [0.3 + 0.1 * p.y * p.z, 0.07 * p.x, 0.05 * p.x * p.y] }
    for axis in 0..<3 {
      for keep in ["positive", "negative"] {
        let out = try mirrored(lump, ["axis": .text(["x", "y", "z"][axis]), "keep": .text(keep)])
        try assertSolid(out)
        assertSymmetric(out, axis)
      }
    }
  }

  func testTheWallAtTheMirrorGoes() throws {
    // A box that stands at the mirror with a face of its own.
    var cube = box()
    cube.positions = cube.positions.map { $0 + [1, 0, 0] }
    let out = try mirrored(cube)
    try assertSolid(out)
    XCTAssertEqual([out.pointCount, out.faceCount], [12, 10])
  }

  func testEverythingOnlyAddsThePicture() throws {
    let out = try mirrored(box(), ["keep": .text("everything"), "at": .number(5)])
    XCTAssertEqual([out.pointCount, out.faceCount], [16, 12])
    XCTAssertEqual(out.volume, 16, accuracy: 1e-4)
    XCTAssertEqual(out.bounds.max.x, 11)
  }

  func testNothingLeft() {
    XCTAssertEqual(fault { _ = try mirrored(box(), ["at": .number(3)]) }, "Nothing is left on this side of the mirror.")
  }

  func testUVAndGroupsAreCutWithTheFaces() throws {
    var flat = sheet(3, 3)
    flat.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, flat.corners.flatMap { [flat.positions[Int($0)].x, flat.positions[Int($0)].z] })
    flat.columns["point.way"] = PolyColumn(.point, .vector, flat.positions.flatMap { _ in [1, 0, 0] as [Float] })
    flat.groups["all"] = PolyPick(.face, Array(repeating: true, count: 9))
    let out = try mirrored(flat)
    try out.check()
    XCTAssertEqual(out.groups["all"]!.count, out.faceCount)
    let uv = out.columns[PolyMesh.uv]!.values
    for (c, p) in out.corners.enumerated() {
      XCTAssertEqual(uv[2 * c], abs(out.positions[Int(p)].x), accuracy: 1e-6)
      XCTAssertEqual(uv[2 * c + 1], out.positions[Int(p)].z, accuracy: 1e-6)
    }
    let way = out.columns["point.way"]!.values
    for (i, p) in out.positions.enumerated() { XCTAssertEqual(way[3 * i], p.x < 0 ? -1 : 1) }
  }
}
