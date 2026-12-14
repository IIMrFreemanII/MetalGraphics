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
