import MetalGraphicsRendering
import XCTest
import simd

final class TransformGizmoTests: XCTestCase {
  private let size = SIMD2<Float>(800, 400)
  private let front = OrbitCamera(target: .zero, distance: 8, yaw: 0, pitch: 0)

  func testMoveUsesWorldAxesAndKeepsPointSizeAcrossZoom() throws {
    let transform = SceneTransform(rotation: [20, 90, 35], scale: [-2, 7, 0.5])
    let camera = OrbitCamera(target: .zero, distance: 16, yaw: 0, pitch: 0)
    let near = try XCTUnwrap(TransformGizmo(tool: .move, transform: transform, camera: front, viewportSize: size))
    let far = try XCTUnwrap(TransformGizmo(tool: .move, transform: transform, camera: camera, viewportSize: size))
    let path = try XCTUnwrap(near.paths.first { $0.axis == .x })
    XCTAssertEqual(path.points, far.paths.first { $0.axis == .x }?.points)
    let start = path.points[0], end = path.points[1]
    XCTAssertEqual(start, size / 2)
    XCTAssertGreaterThan(end.x, start.x)
    XCTAssertEqual(end.y, start.y)
    XCTAssertEqual(near.hitTest(end), .x)
    XCTAssertNil(near.hitTest(start))
    XCTAssertFalse(near.paths.contains { $0.axis == .z })
    let delta = end - start
    let moved = near.transform(dragging: .x, from: end, to: end + delta)
    XCTAssertEqual(moved.rotation, transform.rotation)
    XCTAssertEqual(moved.scale, transform.scale)
    XCTAssertEqual(moved.position.y, 0)
    XCTAssertEqual(moved.position.z, 0)
    let clip = front.viewProjection(aspect: 2) * SIMD4(moved.position, 1)
    XCTAssertEqual((1 + clip.x / clip.w) * size.x / 2, end.x, accuracy: 0.001)
    XCTAssertEqual(far.transform(dragging: .x, from: end, to: end + delta).position.x,
                   2 * moved.position.x, accuracy: 0.0001)
  }

  func testMoveHandleDragInOrthographic() throws {
    let camera = OrbitCamera(target: .zero, distance: 8, yaw: 0, pitch: 0, projection: .orthographic)
    let gizmo = try XCTUnwrap(TransformGizmo(tool: .move, transform: SceneTransform(), camera: camera, viewportSize: size))
    let path = try XCTUnwrap(gizmo.paths.first { $0.axis == .x })
    let start = path.points[1]
    XCTAssertEqual(gizmo.hitTest(start), .x)
    let moved = gizmo.transform(dragging: .x, from: start, to: start + SIMD2(50, 0))
    let m = camera.viewProjection(aspect: 2)
    let a = m * SIMD4(moved.position, 1), b = m * SIMD4<Float>(0, 0, 0, 1)
    XCTAssertEqual((a.x / a.w - b.x / b.w) * size.x / 2, 50, accuracy: 0.01)
    XCTAssertEqual(moved.position.y, 0)
    XCTAssertEqual(moved.position.z, 0)
  }

  func testScaleFollowsRotatedLocalAxisAndPreservesReflection() throws {
    let original = SceneTransform(rotation: [0, 0, 90], scale: [-2, 3, 4])
    let gizmo = try XCTUnwrap(TransformGizmo(tool: .scale, transform: original, camera: front, viewportSize: size))
    let path = try XCTUnwrap(gizmo.paths.first { $0.axis == .x })
    let origin = path.points[0], tip = path.points[1], axis = tip - origin
    XCTAssertEqual(axis.x, 0, accuracy: 0.001)
    XCTAssertLessThan(axis.y, 0)
    XCTAssertEqual(gizmo.hitTest(tip), .x)
    let enlarged = gizmo.transform(dragging: .x, from: tip, to: tip + axis / 2)
    XCTAssertEqual(enlarged.scale.x, -3, accuracy: 0.001)
    XCTAssertEqual(enlarged.scale.y, 3)
    XCTAssertEqual(enlarged.scale.z, 4)
    XCTAssertEqual(enlarged.position, original.position)
    XCTAssertEqual(enlarged.rotation, original.rotation)
    let clamped = gizmo.transform(dragging: .x, from: tip, to: origin - axis)
    XCTAssertLessThan(clamped.scale.x, 0)
    XCTAssertGreaterThan(clamped.scale.x, -0.01)
  }

  func testRotatedRingSignedQuarterTurnsMatchLocalQuaternionComposition() throws {
    let original = SceneTransform(position: [1, 2, -1], rotation: [28, 46, 31], scale: [-2, 1.4, 0.2])
    let camera = OrbitCamera(target: original.position, distance: 5, yaw: -0.4, pitch: 0.54)
    let gizmo = try XCTUnwrap(TransformGizmo(tool: .rotate, transform: original, camera: camera, viewportSize: size))
    let ring = try XCTUnwrap(gizmo.paths.first { $0.axis == .y })
    XCTAssertEqual(ring.points.first, ring.points.last)
    let n = ring.points.count - 1, start = n / 8
    XCTAssertEqual(gizmo.hitTest(ring.points[start]), .y)
    for sign in [-1, 1] {
      let end = (start + sign * n / 4 + n) % n
      let rotated = gizmo.transform(dragging: .y, from: ring.points[start], to: ring.points[end])
      let initial = SceneTransform(rotation: original.rotation).matrix
      let expected = initial * simd_float4x4(simd_quatf(angle: Float(sign) * .pi / 2, axis: [0, 1, 0]))
      assertRotation(rotated, equals: expected)
      XCTAssertEqual(rotated.scale, original.scale)
      XCTAssertEqual(rotated.position, original.position)
    }
  }

  func testEdgeOnRingUsesConsistentTangentAndLockedEulerRemainsStable() throws {
    let edge = try XCTUnwrap(TransformGizmo(tool: .rotate, transform: .init(), camera: front, viewportSize: size))
    let start = size / 2 + SIMD2<Float>(30, 0)
    XCTAssertEqual(edge.hitTest(start), .y)
    let result = edge.transform(dragging: .y, from: start, to: start + [20, 0])
    XCTAssertGreaterThan(result.rotation.y, 5)
    XCTAssertLessThan(result.rotation.y, 30)

    for tilt: Float in [-90, 90] {
      let original = SceneTransform(rotation: [340, tilt, 27])
      let gizmo = try XCTUnwrap(TransformGizmo(tool: .rotate, transform: original, camera: front, viewportSize: size))
      let ring = try XCTUnwrap(gizmo.paths.first { $0.axis == .x })
      let quarter = (ring.points.count - 1) / 4
      let turned = gizmo.transform(dragging: .x, from: ring.points[0], to: ring.points[quarter])
      XCTAssertEqual(turned.rotation.x, 430, accuracy: 0.001)
      XCTAssertEqual(turned.rotation.y, tilt, accuracy: 0.001)
      XCTAssertEqual(turned.rotation.z, 27, accuracy: 0.001)
      assertRotation(turned, equals: SceneTransform(rotation: [430, tilt, 27]).matrix)
    }
  }

  func testRejectsClippedPivotsAndInvalidInputs() throws {
    for z: Float in [8, 7.999, 9, -10000] {
      XCTAssertNil(TransformGizmo(tool: .move, transform: .init(position: [0, 0, z]), camera: front, viewportSize: size))
    }
    XCTAssertNil(TransformGizmo(tool: .move, transform: .init(), camera: front, viewportSize: [0, 400]))
    XCTAssertNil(TransformGizmo(tool: .move, transform: .init(rotation: [.nan, 0, 0]), camera: front, viewportSize: size))
    let gizmo = try XCTUnwrap(TransformGizmo(tool: .move, transform: .init(), camera: front, viewportSize: size))
    XCTAssertEqual(gizmo.transform(dragging: .x, from: size / 2, to: [.infinity, 0]), .init())
  }

  func testCullsDistantOffscreenPivotsButKeepsPartiallyVisibleHandles() {
    for position: SIMD3<Float> in [[1e20, 0, 0], [0, -1e20, 0], [-20, 0, 0], [0, 10, 0]] {
      XCTAssertNil(TransformGizmo(tool: .rotate, transform: .init(position: position), camera: front, viewportSize: size))
    }
    // The pivot projects about 22 points beyond the right edge. Its ring is visible.
    XCTAssertNotNil(TransformGizmo(tool: .rotate, transform: .init(position: [7, 0, 0]), camera: front, viewportSize: size))
  }

  private func assertRotation(_ transform: SceneTransform, equals expected: simd_float4x4,
                              file: StaticString = #filePath, line: UInt = #line) {
    let actual = SceneTransform(rotation: transform.rotation).matrix
    for column in 0..<3 {
      XCTAssertLessThan(simd_distance(actual[column], expected[column]), 0.0001, file: file, line: line)
    }
  }
}
