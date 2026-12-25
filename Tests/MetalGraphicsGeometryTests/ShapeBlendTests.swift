import MetalGraphicsGeometry
import XCTest
import simd

final class ShapeBlendTests: XCTestCase {
  typealias V = SIMD3<Float>
  /// A square of 8 by 8 quads, a metre wide, lying in x and y.
  private let points = (0..<81).map { V(Float($0 % 9) / 8 - 0.5, Float($0 / 9) / 8 - 0.5, 0) }
  private let triangles: [SIMD3<UInt32>] = (0..<64).flatMap { i -> [SIMD3<UInt32>] in
    let a = UInt32(i / 8 * 9 + i % 8)
    return [[a, a + 1, a + 10], [a, a + 10, a + 9]]
  }

  private func pose(_ blend: ShapeBlend, _ amounts: [Float], _ room: inout ShapeBlend.Room) -> [(place: V, normal: V)] {
    let rows = [SIMD4<Float>](unsafeUninitializedCapacity: 4 * points.count) { out, count in
      blend.pose(amounts, in: &room, into: out)
      count = out.count
    }
    return points.indices.map { i in
      let m = simd_float3x3(columns: (rows[4 * i].xyz, rows[4 * i + 1].xyz, rows[4 * i + 2].xyz))
      return (m * points[i] + rows[4 * i + 3].xyz, m * V(0, 0, 1))
    }
  }

  func testStepsMoveTurnAndFollowEachOther() throws {
    let right = points.indices.filter { points[$0].x > 0.01 }.map(UInt32.init)
    let blend = try XCTUnwrap(ShapeBlend(points: points, triangles: triangles, steps: [
      .init(right, .along(right.map { _ in V(0, 0, 0.2) })),
      .init(points.indices.map(UInt32.init), .about(V(-0.5, 0, 0), axis: V(0, 3, 0), points.map { $0.x + 0.5 })),
    ]))
    var room = ShapeBlend.Room(blend)
    for (lift, angle) in [(Float(0), Float(0)), (1, 0), (0.5, 40), (0, 90), (1, 90), (0, 0)] {
      let got = pose(blend, [lift, angle], &room)
      // Worked out again, one after the other.
      let want = points.map { p -> V in
        var p = p, share = p.x + 0.5
        if p.x > 0.01 { p.z += 0.2 * lift }
        share *= angle * .pi / 180
        let q = p - V(-0.5, 0, 0)
        return V(q.x * cos(share) + q.z * sin(share), q.y, q.z * cos(share) - q.x * sin(share)) + V(-0.5, 0, 0)
      }
      var normals = [V](repeating: .zero, count: points.count)
      for t in triangles {
        let n = simd_cross(want[Int(t.y)] - want[Int(t.x)], want[Int(t.z)] - want[Int(t.x)])
        for k in 0..<3 { normals[Int(t[k])] += n }
      }
      for i in points.indices {
        XCTAssertLessThan(simd_distance(got[i].place, want[i]), 1e-6)
        XCTAssertLessThan(simd_distance(got[i].normal, simd_normalize(normals[i])), 2e-4)
      }
      if lift == 0, angle == 0 { XCTAssertTrue(zip(got, points).allSatisfy { $0.place == $1 }, "back where it rests, to the last bit") }
    }
  }

  func testStepsThatDoNotFitAreRefused() {
    XCTAssertNil(ShapeBlend(points: points, triangles: triangles, steps: [.init([81], .along([.one]))]))
    XCTAssertNil(ShapeBlend(points: points, triangles: triangles, steps: [.init([1, 2], .along([.one]))]))
    XCTAssertNil(ShapeBlend(points: points, triangles: triangles, steps: [.init([1], .about(.zero, axis: .zero, [1]))]))
    XCTAssertNil(ShapeBlend(points: points, triangles: [[0, 1, 81]], steps: []))
  }

  func testAPoseIsQuick() throws {
    // As many points as a face has, half of them moving. In a release build this takes about a millisecond.
    let n = 180, many = (0..<(n * n)).map { V(Float($0 % n), Float($0 / n), 0) / Float(n) }
    let faces = (0..<((n - 1) * (n - 1))).flatMap { i -> [SIMD3<UInt32>] in
      let a = UInt32(i / (n - 1) * n + i % (n - 1)), w = UInt32(n)
      return [[a, a + 1, a + w + 1], [a, a + w + 1, a + w]]
    }
    let half = (0..<UInt32(n * n / 2)).map { $0 }
    let blend = try XCTUnwrap(ShapeBlend(points: many, triangles: faces, steps: [.init(half, .about(.zero, axis: [1, 0, 0], half.map { _ in 1 }))]))
    var room = ShapeBlend.Room(blend), rows = [SIMD4<Float>](repeating: .zero, count: 4 * n * n)
    let clock = ContinuousClock()
    let times = (1...30).map { k in clock.measure { rows.withUnsafeMutableBufferPointer { blend.pose([Float(k)], in: &room, into: $0) } } }
    let median = times.sorted()[15]
    print("A pose of \(n * n) points: \(median)")
    XCTAssertLessThan(median, .milliseconds(12))
  }
}

private extension SIMD4<Float> {
  var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
