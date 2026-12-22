import XCTest
import simd

@testable import MetalGraphicsRendering

final class ProceduralMeshTests: XCTestCase {
  private func volume(_ m: SceneMesh, file: StaticString = #filePath, line: UInt = #line) -> Double
  {
    var sum = 0.0
    for i in stride(from: 0, to: m.indices.count, by: 3) {
      let a = Int(m.indices[i])
      let p = m.positions[a]
      let q = m.positions[Int(m.indices[i + 1])]
      let r = m.positions[Int(m.indices[i + 2])]
      let area = cross(q - p, r - p)
      XCTAssertGreaterThan(dot(area, m.normals[a]), 0, file: file, line: line)
      sum += Double(dot(p, area)) / 6
    }
    return sum
  }
  func testCoplanarAndNestedBooleanVolumes() throws {
    let square = Profile.rectangle(width: 2, depth: 2)
    for (op, expected) in [(BooleanOperation.union, 12.0), (.intersect, 4), (.subtract, 4)] {
      let g = Geometry {
        Extrude(square, height: 2)
        Extrude(square, height: 2, at: [1, 0, 0], operation: op)
      }
      XCTAssertEqual(volume(try g.mesh()), expected, accuracy: 0.0001)
    }
    let restored = Geometry {
      Extrude(square, height: 2)
      Extrude(square, height: 2, operation: .subtract)
      Extrude(square, height: 2)
    }
    XCTAssertEqual(volume(try restored.mesh()), 8, accuracy: 0.0001)
    let bore = Geometry {
      Extrude(square, height: 2)
      Extrude(.circle(radius: 0.5), height: 3, operation: .subtract)
    }
    XCTAssertEqual(volume(try bore.mesh()), 8 - 8 * sin(Double.pi / 16), accuracy: 0.0001)
    XCTAssertNil(try bore.mesh().hit([0, 2, 0], [0, -1, 0]))
    XCTAssertNotNil(try bore.mesh().hit([0.8, 2, 0], [0, -1, 0]))
  }
  /// The normals at every point of a rounded solid must be those of the shape it stands for.
  func testRoundedSolidsShadeAndMeasureAsCurves() throws {
    let r = 0.5, h = 0.4, b = 0.1
    let disc = Geometry { Extrude(.circle(radius: 0.5), height: 0.8, bevel: 0.1, rounded: 16) }
    let mesh = try disc.mesh()
    for (p, n) in zip(mesh.positions, mesh.normals) {
      // The nearest point of the disc shrunk by the edge's radius, then outward from it.
      let flat = SIMD2(Double(p.x), Double(p.z)), out = length(flat)
      let core = min(out, r - b), level = min(max(Double(p.y), b - h), h - b)
      let across = out < 1e-9 ? .zero : flat / out * (out - core)
      let expected = normalize(SIMD3(across.x, Double(p.y) - level, across.y))
      XCTAssertEqual(length(SIMD3<Double>(n)), 1, accuracy: 1e-5)
      XCTAssertGreaterThan(dot(expected, SIMD3<Double>(n)), 0.9999, "\(p) \(n)")
    }
    // Pappus: a straight middle, and at each end a rim swept about a smaller disc.
    let c = r - b
    let exact = Double.pi * (r * r * 2 * (h - b) + 2 * (c * c * b + .pi * b * b / 2 * c + 2 * b * b * b / 3))
    XCTAssertEqual(volume(mesh), exact, accuracy: exact * 0.005)

    // Cut by another solid, the rest keeps its curve, and a hole's wall faces into the hole.
    let bore = try Geometry {
      Extrude(.circle(radius: 0.5), height: 0.8, bevel: 0.1, rounded: 16)
      Extrude(.circle(radius: 0.2), height: 2, rounded: 16, operation: .subtract)
    }.mesh()
    for (p, n) in zip(bore.positions, bore.normals) where abs(length(SIMD2(p.x, p.z)) - 0.2) < 0.001 && abs(n.y) < 0.5 {
      XCTAssertLessThan(dot(normalize(SIMD2(p.x, p.z)), SIMD2(n.x, n.z)), -0.999)
    }
    XCTAssertEqual(volume(bore), exact - .pi * 0.04 * 0.8, accuracy: exact * 0.005)

    // A square profile keeps its upright edges and rounds only its rims.
    let box = try Geometry { Extrude(.rectangle(width: 1, depth: 1), height: 1, bevel: 0.1, rounded: 9) }.mesh()
    XCTAssertTrue(box.normals.allSatisfy { min(abs($0.x), abs($0.z)) < 1e-5 })
    XCTAssertGreaterThan(volume(box), 0.95)
    let slab = try Geometry { Extrude(.rectangle(width: 2, depth: 1, corner: 0.3), height: 1, bevel: 0.1, rounded: 9) }.mesh()
    XCTAssertGreaterThan(volume(slab), 1.8)

    XCTAssertThrowsError(try Geometry { Extrude(.circle(radius: 1), height: 1, rounded: 2) }.mesh())
  }
  /// Shapes saved before the option existed open without it, and shade flat.
  func testASolidWithoutRoundingIsUnchanged() throws {
    let flat = Extrude(.rectangle(width: 1, depth: 1, corner: 0.2), height: 1, bevel: 0.1)
    let json = try JSONEncoder().encode(flat)
    XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("rounded"))
    XCTAssertEqual(try JSONDecoder().decode(Extrude.self, from: json), flat)
    let mesh = try Geometry { flat }.mesh()
    // Two ends, and three bands of 36 faces: each face has one normal.
    XCTAssertEqual(Set(mesh.normals.map { SIMD3<Int>($0 * 1000) }).count, 2 + 3 * 36)
  }
  func testParametersBevelAndValidation() throws {
    let g = Geometry {
      Extrude(.rectangle(width: 2, depth: 2), height: 2, bevel: Dimension("Trim", 0, in: 0...1))
      for x in [-0.5, 0.5] {
        Extrude(.circle(radius: 0.1), height: 3, at: [x, 0, 0], operation: .subtract)
      }
    }
    XCTAssertLessThan(volume(try g.mesh(overrides: ["Trim": 0.1])), volume(try g.mesh()))
    XCTAssertThrowsError(try g.mesh(overrides: ["Trim": 1]))
    XCTAssertThrowsError(try g.mesh(overrides: ["Trim": Double.nan]))
    XCTAssertThrowsError(try g.mesh(overrides: ["Other": 1]))
    XCTAssertThrowsError(try Geometry {}.mesh())
    XCTAssertThrowsError(
      try Geometry {
        Extrude(.circle(radius: 1), height: 1)
        Extrude(.circle(radius: 1), height: 1, operation: .subtract)
      }.mesh())
  }
}
