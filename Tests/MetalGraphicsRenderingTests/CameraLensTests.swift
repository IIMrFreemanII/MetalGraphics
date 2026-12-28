import MetalGraphicsEffects
import XCTest
import simd

@testable import MetalGraphicsRendering

/// The camera's lens, lean and shift.
final class CameraLensTests: XCTestCase {
  private let size = SIMD2<Float>(1920, 1080)
  private var aspect: Float { size.x / size.y }
  private var middle: SIMD2<Float> { size / 2 }
  private let degree: Float = .pi / 180

  /// Where a picture shows a point, in pixels from its top left.
  private func pixel(_ camera: OrbitCamera, _ point: SIMD3<Float>, size: SIMD2<Float>? = nil) -> SIMD2<Float> {
    let size = size ?? self.size
    let p = camera.viewProjection(aspect: size.x / size.y) * SIMD4(point, 1)
    return SIMD2(p.x / p.w + 1, 1 - p.y / p.w) * size / 2
  }
  private func assertNear(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ accuracy: Float, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(simd_distance(a, b), accuracy, "\(a) \(b) \(message)", file: file, line: line)
  }

  // The formulas of a camera with a lens of 45 degrees that is level and not shifted.

  private func axes(_ camera: OrbitCamera) -> (position: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, backward: SIMD3<Float>) {
    let pitch = camera.pitch, yaw = camera.yaw
    let backward: SIMD3<Float> = [cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)]
    let right: SIMD3<Float> = [cos(yaw), 0, -sin(yaw)]
    return (camera.target + camera.distance * backward, right, simd_cross(backward, right), backward)
  }

  private func usualViewProjection(_ camera: OrbitCamera, aspect: Float) -> simd_float4x4 {
    let fov: Float = .pi / 4, distance = camera.distance
    let (p, x, y, z) = axes(camera)
    let view = simd_float4x4(columns: (
      [x.x, y.x, z.x, 0], [x.y, y.y, z.y, 0], [x.z, y.z, z.z, 0],
      [-simd_dot(p, x), -simd_dot(p, y), -simd_dot(p, z), 1]
    ))
    if camera.projection == .orthographic {
      let halfHeight = distance * tan(fov * 0.5)
      let far = max(distance * 100, 1000), near = -far
      let ortho = simd_float4x4(columns: (
        [1 / (halfHeight * max(aspect, 0.001)), 0, 0, 0], [0, 1 / halfHeight, 0, 0],
        [0, 0, -1 / (far - near), 0], [0, 0, -near / (far - near), 1]
      ))
      return ortho * view
    }
    let sy = 1 / tan(fov * 0.5)
    let near = max(distance * 0.001, 0.001)
    let far = max(distance * 100, 1000)
    let depth = far / (near - far)
    let projection = simd_float4x4(columns: (
      [sy / max(aspect, 0.001), 0, 0, 0], [0, sy, 0, 0], [0, 0, depth, -1], [0, 0, depth * near, 0]
    ))
    return projection * view
  }

  func testTheUsualCameraIsAsBefore() {
    let sizes: [SIMD2<Float>] = [[1920, 1080], [800, 800], [390, 844], [2390, 1000]]
    let fov: Float = .pi / 4
    for i in 0..<12 {
      let n = Float(i)
      let camera = OrbitCamera(target: [n * 0.7 - 3, 0.6 + n * 0.1, 2 - n], distance: 0.5 + n * 1.3, yaw: n * 0.53 - 2, pitch: n * 0.21 - 1.1,
                               projection: i % 3 == 2 ? .orthographic : .perspective)
      let (position, right, up, backward) = axes(camera)
      XCTAssertEqual(camera.position, position)
      for size in sizes {
        let aspect = size.x / size.y
        XCTAssertEqual(camera.viewProjection(aspect: aspect), usualViewProjection(camera, aspect: aspect))
        let long = min(36, 24 * max(aspect, 1 / aspect)), height = aspect > 1 ? long / aspect : long, focal = height / 2 / tan(fov / 2)
        XCTAssertEqual(camera.lensRadius(fStop: 1.8 + n, viewportSize: size), focal / (1.8 + n) / 2 / 1000)
        for point in [SIMD2<Float>(0, 0), size / 2, size * SIMD2(0.13, 0.87), size] {
          let ndc = 2 * point / size - 1, slope = tan(fov * 0.5), half = camera.distance * slope
          XCTAssertEqual(camera.focalPoint(at: point, viewportSize: size), camera.target + right * (ndc.x * half * size.x / size.y) - up * (ndc.y * half))
          let ray = camera.ray(at: point, viewportSize: size)
          if camera.projection == .orthographic {
            XCTAssertEqual(ray.origin, position + right * (ndc.x * half * aspect) - up * (ndc.y * half))
            XCTAssertEqual(ray.direction, -backward)
          } else {
            XCTAssertEqual(ray.origin, position)
            XCTAssertEqual(ray.direction, simd_normalize(-backward + right * (ndc.x * slope * aspect) - up * ndc.y * slope))
          }
        }
      }
    }
  }

  func testFocalLengths() {
    let usual = OrbitCamera()
    XCTAssertEqual(usual.fieldOfView, OrbitCamera.usualFieldOfView)
    XCTAssertEqual(usual.focalLength(), 24.44, accuracy: 0.01)
    XCTAssertEqual(usual.focalLength(aspect: 1.5), 28.97, accuracy: 0.01)
    XCTAssertEqual(usual.focalLength(aspect: 1), 28.97, accuracy: 0.01)
    XCTAssertEqual(OrbitCamera.fieldOfView(focalLength: 85) / degree, 13.58, accuracy: 0.01)
    for aspect: Float in [16 / 9, 1.5, 1, 9 / 16, 2.39] {
      for focal: Float in [8, 14, 24, 35, 50, 85, 200, 800] {
        var camera = OrbitCamera()
        camera.setFieldOfView(OrbitCamera.fieldOfView(focalLength: focal, aspect: aspect))
        XCTAssertEqual(camera.focalLength(aspect: aspect), focal, accuracy: focal * 1e-3)
      }
    }
  }

  func testAMetreAtTenMetresWithFiftyMillimetres() {
    let camera = OrbitCamera(target: .zero, distance: 10, yaw: 0, pitch: 0, fieldOfView: OrbitCamera.fieldOfView(focalLength: 50))
    let width = pixel(camera, [0.5, 0, 0]).x - pixel(camera, [-0.5, 0, 0]).x
    XCTAssertEqual(width / size.x, 0.1389, accuracy: 0.0001)
  }

  func testRaysAndFocalPointsAreShownWhereTheyBegan() {
    for projection in [CameraProjection.perspective, .orthographic] {
      for roll: Float in [0, 0.4, -2.2] {
        for shift: SIMD2<Float> in [.zero, [0.7, 0], [0, -0.5], [-1.2, 0.9]] {
          for focal: Float in [14, 200] {
            let camera = OrbitCamera(target: [1, 2, 3], distance: 6, yaw: 0.7, pitch: -0.3, projection: projection,
                                     fieldOfView: OrbitCamera.fieldOfView(focalLength: focal), roll: roll, shift: shift)
            let what = "\(projection) \(roll) \(shift) \(focal)"
            var atOrigin = camera
            atOrigin.place(target: camera.target - camera.position)
            let inverse = camera.sightlines(aspect: aspect)
            for point in [middle, [0, 0], size, size * SIMD2(0.9, 0.2)] {
              let ray = camera.ray(at: point, viewportSize: size)
              assertNear(pixel(camera, ray.origin + ray.direction * 7), point, 0.01, "ray \(what)")
              assertNear(pixel(camera, camera.focalPoint(at: point, viewportSize: size)), point, 0.01, "focal point \(what)")
              let ndc = SIMD2(2 * point.x / size.x - 1, 1 - 2 * point.y / size.y)
              let h = inverse * SIMD4(ndc.x, ndc.y, 0.5, 1)
              // Without a perspective the matrix holds a depth of 2 km, of which its inverse in Float is good to a part of a pixel.
              assertNear(pixel(atOrigin, SIMD3(h.x, h.y, h.z) / h.w), point, projection == .orthographic ? 0.25 : 0.01, "sightlines \(what)")
            }
          }
        }
      }
    }
  }

  func testALeanTiltsWhatStandsUpright() {
    let camera = OrbitCamera(target: .zero, distance: 5, yaw: 0, pitch: 0, roll: 10 * degree)
    let along = pixel(camera, [0, 1, 0]) - pixel(camera, .zero)
    XCTAssertLessThan(along.y, 0)
    XCTAssertLessThan(along.x, 0, "to the left")
    XCTAssertEqual(atan(along.x / along.y) / degree, 10, accuracy: 0.001)
  }

  func testLevellingKeepsThePlaceAndTheMiddle() {
    for (roll, shift) in [(Float(0), SIMD2<Float>.zero), (0.3, .zero), (0, [0.4, -0.3]), (-0.5, [-0.6, 0.8])] {
      var camera = OrbitCamera(target: [1, 1, -2], distance: 8, yaw: 0.6, pitch: 0.5, roll: roll, shift: shift)
      let eye = camera.position, seen = camera.focalPoint(at: middle, viewportSize: size)
      XCTAssertTrue(camera.setLevel())
      XCTAssertEqual(camera.pitch, 0)
      XCTAssertEqual(camera.roll, roll)
      XCTAssertEqual(camera.yaw, 0.6)
      XCTAssertLessThanOrEqual(simd_distance(camera.position, eye), 1e-4 * camera.distance)
      assertNear(pixel(camera, seen), middle, 0.05, "\(roll) \(shift)")
      if roll == 0 {
        XCTAssertEqual(pixel(camera, [0, 0, -1]).x, pixel(camera, [0, 2, -1]).x, accuracy: 0.01)
        if shift == .zero { XCTAssertEqual(camera.shift.y, -tan(0.5) / tan(camera.fieldOfView / 2), accuracy: 1e-4) }
      }
    }
    var steep = OrbitCamera(pitch: 85 * degree), flat = OrbitCamera(projection: .orthographic)
    let (before, beforeFlat) = (steep, flat)
    XCTAssertFalse(steep.setLevel())
    XCTAssertFalse(flat.setLevel())
    XCTAssertEqual(steep, before)
    XCTAssertEqual(flat, beforeFlat)
  }

  func testAnotherLensCanKeepTheSize() {
    for shift: SIMD2<Float> in [.zero, [0.3, 0.2]] {
      var camera = OrbitCamera(target: [0, 1, 0], distance: 5, yaw: 0.5, pitch: 0.2, shift: shift)
      let a = camera.focalPoint(at: size * SIMD2(0.3, 0.5), viewportSize: size), b = camera.focalPoint(at: size * SIMD2(0.6, 0.5), viewportSize: size)
      let length = simd_distance(pixel(camera, a), pixel(camera, b))
      camera.setFieldOfView(OrbitCamera.fieldOfView(focalLength: 135), keepingSize: true)
      XCTAssertGreaterThan(camera.distance, 20)
      XCTAssertEqual(camera.shift, shift)
      XCTAssertEqual(simd_distance(pixel(camera, a), pixel(camera, b)) / length, 1, accuracy: 1e-4)
    }
  }

  func testFramingPanningAndZoomingWithAShiftAndALean() {
    let usual = OrbitCamera(target: [0, 1, 0], distance: 6, yaw: 0.4, pitch: 0.3, roll: 0.35, shift: [0.5, -0.4])
    for projection in [CameraProjection.perspective, .orthographic] {
      var camera = usual
      camera.projection = projection

      var cube = SceneObject(shape: .cube)
      cube.transform.position = [3, 2, -4]
      var framed = camera
      framed.frame(cube, aspect: aspect)
      assertNear(pixel(framed, cube.transform.position), middle, 0.1, "one \(projection)")
      framed = camera
      framed.frame([cube], aspect: aspect)
      assertNear(pixel(framed, cube.transform.position), middle, 0.1, "all \(projection)")

      let point: SIMD3<Float> = [1.5, 0.5, -1]
      var focused = camera
      focused.focus(on: point)
      assertNear(pixel(focused, point), middle, 0.1, "focus \(projection)")

      let from = size * SIMD2(0.3, 0.6), move = SIMD2<Float>(120, -70)
      var panned = camera
      let held = camera.focalPoint(at: from, viewportSize: size)
      panned.pan(delta: move, viewportHeight: size.y)
      assertNear(pixel(panned, held), from + move, 0.1, "pan \(projection)")

      let anchor: SIMD3<Float> = [1, 1.5, 0.5]
      var zoomed = camera
      zoomed.zoom(by: 12, toward: anchor)
      XCTAssertLessThan(zoomed.distance, camera.distance)
      assertNear(pixel(zoomed, anchor), pixel(camera, anchor), 0.1, "zoom \(projection)")
    }
  }

  func testOnTheWayBetweenTwoCameras() {
    let a = OrbitCamera(fieldOfView: 0.4, roll: 170 * degree, shift: [0.2, 0]), b = OrbitCamera(fieldOfView: 1.4, roll: -170 * degree, shift: [0.6, -1])
    let half = a.interpolated(to: b, 0.5)
    XCTAssertEqual(tan(half.fieldOfView / 2), (tan(0.2) * tan(0.7)).squareRoot(), accuracy: 1e-5)
    XCTAssertEqual(abs(half.roll), .pi, accuracy: 1e-5)
    assertNear(half.shift, [0.4, -0.5], 1e-6)
    var from = OrbitCamera(fieldOfView: 0.9, roll: 0.3, shift: [0.1, 0.7])
    from.place(distance: 3, yaw: 2)
    let to = OrbitCamera(fieldOfView: 0.9, roll: 0.3, shift: [0.1, 0.7]), between = from.interpolated(to: to, 0.3)
    XCTAssertEqual(between.fieldOfView, to.fieldOfView)
    XCTAssertEqual(between.roll, to.roll)
    XCTAssertEqual(between.shift, to.shift)
  }

  func testLimitsAndWhatIsNotANumber() {
    var camera = OrbitCamera(fieldOfView: 0.6, roll: 0.3, shift: [0.2, 0.4])
    let before = camera
    camera.place(target: [.nan, 0, 0], distance: .infinity, yaw: .nan, pitch: .nan)
    camera.setFieldOfView(.nan)
    camera.setFieldOfView(.infinity, keepingSize: true)
    camera.setRoll(.nan)
    camera.setShift([0, .infinity])
    XCTAssertEqual(camera, before)
    camera.snapAngles()
    XCTAssertEqual(camera.roll, 0)

    camera.place(distance: 1e9, yaw: 9, pitch: 3)
    XCTAssertEqual(camera.distance, 10000)
    XCTAssertEqual(camera.yaw, 9)
    XCTAssertEqual(camera.pitch, .pi / 2)
    camera.setFieldOfView(0)
    XCTAssertEqual(camera.fieldOfView, 0.01)
    camera.setFieldOfView(4)
    XCTAssertEqual(camera.fieldOfView, 2.6)
    camera.setShift([1000, -1000])
    XCTAssertEqual(camera.shift, [100, -100])
    camera.setRoll(-3)
    XCTAssertEqual(camera.roll, -3)
    camera.setRoll(2 * .pi + 0.5)
    XCTAssertEqual(camera.roll, 0.5, accuracy: 1e-5)
    let limited = OrbitCamera(fieldOfView: 9, roll: .nan, shift: [500, 0])
    XCTAssertEqual(limited.fieldOfView, 2.6)
    XCTAssertEqual(limited.roll, 0)
    XCTAssertEqual(limited.shift, [100, 0])
  }

  func testRainIsAllOfThePicture() throws {
    let rain = SceneRain(id: UUID(), fall: RainFall(rate: 20), tops: try TopMap(middle: .zero, size: [8, 8], cell: 0.1, ground: 0), seconds: 10)
    let usual = OrbitCamera(target: [0, 1.5, 0], distance: 6, yaw: 0.3, pitch: 0.1)
    let long = OrbitCamera.fieldOfView(focalLength: 85), short = OrbitCamera.fieldOfView(focalLength: 14)
    for (angle, roll, shift) in [(long, Float(0), SIMD2<Float>.zero), (short, 0, .zero), (OrbitCamera.usualFieldOfView, 0.4, [0.8, -0.6]), (long, -1, [-2, 1.5])] {
      var camera = usual
      camera.setFieldOfView(angle)
      camera.setRoll(roll)
      camera.setShift(shift)
      let view = rain.view(camera, aspect: aspect, live: false).view
      for corner in [SIMD2<Float>(0, 0), [size.x, 0], [0, size.y], size] {
        XCTAssertGreaterThanOrEqual(simd_dot(camera.ray(at: corner, viewportSize: size).direction, view.forward), view.cosine, "\(angle) \(shift) \(corner)")
      }
    }
    var narrow = usual
    narrow.setFieldOfView(long)
    XCTAssertGreaterThan(rain.view(narrow, aspect: aspect, live: false).view.cosine, rain.view(usual, aspect: aspect, live: false).view.cosine)

    for live in [true, false] {
      let ahead = rain.view(usual, aspect: aspect, live: live), around = rain.view(usual, aspect: aspect, live: live, allAround: true)
      XCTAssertEqual(around.view.cosine, -1)
      XCTAssertEqual(around.eye, usual.position)
      XCTAssertEqual(around.view.most, ahead.view.most)
      XCTAssertEqual(around.view.near, ahead.view.near)
    }
    XCTAssertNotEqual(rain.drops(seen: usual, aspect: aspect, live: false, allAround: true).drops, rain.drops(seen: usual, aspect: aspect, live: false).drops)
  }
}
