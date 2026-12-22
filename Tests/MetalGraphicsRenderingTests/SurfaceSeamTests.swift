import MetalGraphicsRendering
import XCTest
import simd

/// Fillets across the seam of a closed panel, one mesh from two surfaces and their fillet, and plates
/// trimmed on curved panels.
final class SurfaceSeamTests: XCTestCase {
  private typealias P = SIMD3<Float>
  private typealias UV = SIMD2<Float>

  /// A closed oval body that runs along x, and a neck standing on it whose seam is at `start` of a turn.
  private let body = SurfacePanel { u, v in
    let a = 2 * Float.pi * u, wide = 0.1 + 0.02 * v
    return P(0.4 * v, 0.08 * sin(a), wide * cos(a))
  }
  private func neck(_ start: Float) -> SurfacePanel {
    SurfacePanel { u, v in
      let a = 2 * Float.pi * (u + start)
      return P(0.2 + 0.03 * sin(a), 0.05 + 0.07 * v, 0.03 * cos(a))
    }
  }
  private func fillet(_ start: Float, tolerance: Float = 1e-5) throws -> RollingFillet {
    let neck = neck(start)
    let path = try XCTUnwrap(body.intersectionCurves(with: neck, resolution: 48).max { $0.count < $1.count })
    XCTAssertEqual(path.first?.position, path.last?.position)
    return try body.rollingFillet(to: neck, path: path, tolerance: tolerance) { _ in 0.008 }
  }

  func testAFilletIsFoundWhereverTheSeamIs() throws {
    for i in 0..<16 {
      for tolerance: Float in [1e-5, 1e-4] {
        XCTAssertNoThrow(try fillet(Float(i) / 16, tolerance: tolerance), "seam at \(i)/16, \(tolerance)")
      }
    }
  }

  func testBodyFilletAndNeckAreOneMesh() throws {
    let joined = try fillet(0.3).joined(columns: 96, rows: 48)
    XCTAssertEqual(joined.firstRims.count, 2, "the body is open at both ends")
    let open = try joined.surface.halfEdges().filter { $0.twin == nil }.count
    XCTAssertEqual(open, joined.firstRims.map(\.count).reduce(0, +) + joined.secondRim.count)
    XCTAssertEqual(try SurfaceIndex(joined.surface).crossings(), 0)
    // The rim of the neck lies on its end.
    for i in joined.secondRim { XCTAssertEqual(joined.surface.points[i].y, 0.12, accuracy: 1e-5) }
  }

  /// A drilled plate, in metres and in millimetres, on panels up to a tenth as high as they are wide.
  func testDrilledPlatesHaveNoSliversOnDomes() throws {
    func ring(_ c: UV, _ r: Float, _ n: Int) -> [UV] {
      (0..<n).map { let a = Float($0) / Float(n) * 2 * .pi; return c + UV(cos(a), sin(a)) * r }
    }
    let middle = UV(0.5, 0.5)
    let drilled = (0..<20).map { i -> [UV] in
      let a = Float(i) / 20 * 2 * .pi
      return ring(middle + UV(cos(a), sin(a)) * 0.415, 0.012, 12)
    }
    for scale: Float in [0.3, 300] {
      for height: Float in [0, 0.02, 0.1] {
        let dome = SurfacePanel { u, v in
          let d = UV(u, v) - middle
          return P(u, v, -2 * height * dot(d, d)) * scale
        }
        let mesh = try dome.trimmedMesh(
          outer: ring(middle, 0.483, 120), holes: [ring(middle, 0.347, 96)] + drilled, refinement: 1,
          thickness: 0.01 * scale)
        let s = try XCTUnwrap(mesh.surface)
        XCTAssertTrue(try s.halfEdges().allSatisfy { $0.twin != nil })
        let least = s.primitives.filter { $0.count == 3 }.map { face -> Float in
          let p = face.map { s.points[$0] / scale }
          return length(cross(p[1] - p[0], p[2] - p[0])) / 2
        }.min() ?? 0
        XCTAssertGreaterThan(least, 1e-6, "scale \(scale), height \(height)")
      }
    }
  }

  /// The walls of a hole meet the faces at right angles, which the fold check can be told to accept.
  func testWallsCanBeLeftUnchecked() throws {
    let flat = SurfacePanel { [$0, $1, 0] }
    let square: [UV] = [[0, 0], [1, 0], [1, 1], [0, 1]]
    let hole: [UV] = [[0.4, 0.4], [0.6, 0.4], [0.6, 0.6], [0.4, 0.6]]
    let mesh = try flat.trimmedMesh(outer: square, holes: [hole], thickness: 0.5, checksWalls: false)
    XCTAssertTrue(try XCTUnwrap(mesh.surface).halfEdges().allSatisfy { $0.twin != nil })
  }
}
