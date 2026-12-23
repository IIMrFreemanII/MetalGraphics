import AppKit
import Metal
import MetalGraphicsLib
import MetalGraphicsRendering
import simd
import XCTest

/// What two fingers on a trackpad do over a viewport, and the camera moves behind it.
@MainActor
final class TrackpadNavigationTests: XCTestCase {
  /// What the viewport reported, on the test's thread as `HeadlessApp` runs its windows there.
  private final class Log: @unchecked Sendable {
    var orbit = SIMD2<Float>.zero, snap = SIMD2<Float>.zero, pan = SIMD2<Float>.zero
    var zoom: Float = 0
    var zoomPoint: SIMD2<Float>?
    var focused: [SIMD2<Float>] = []
    var frames = 0
    var navigating: [Bool] = []
    let source: TestPatternRenderer

    init() throws { self.source = try TestPatternRenderer(device: XCTUnwrap(MTLCreateSystemDefaultDevice())) }
  }

  private func open(_ log: Log) throws -> (app: HeadlessApp, window: HeadlessWindow, view: RenderViewport) {
    let scene = RetainedScene("Trackpad", id: "main", defaultSize: CGSize(width: 240, height: 100)) { _ in
      HStack(spacing: 0) {
        VStack { TextField("Name", text: "") }.frame(width: 40)
        RenderViewport { try log.source.render(size: $0) }
      }
    }
    let app = HeadlessApp(scenes: [scene])
    let window = try XCTUnwrap(app.launch())
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    window.perform {
      view.onOrbit = { log.orbit += $0 }
      view.onSnapOrbit = { log.snap += $0 }
      view.onPan = { log.pan += $0 }
      view.onZoomAt = { log.zoom += $0; log.zoomPoint = $1 }
      view.onFocusPoint = { point, _ in log.focused.append(point) }
      view.onFrameSelection = { log.frames += 1 }
      view.onNavigatingChanged = { log.navigating.append($0) }
    }
    return (app, window, view)
  }

  func testSwipesOrbitPanZoomAndSnapByWhatIsHeld() throws {
    let log = try Log()
    let (app, window, view) = try open(log)
    defer { app.close() }
    let local = SIMD2<Float>(30, 40), point = view.hitPosition + local
    window.swipe(by: [40, 12], at: point, momentum: [200, 80])
    XCTAssertEqual(log.orbit, [40, 12], "the momentum turns nothing")
    XCTAssertEqual(log.navigating, [true, false], "once each, however many events")
    window.swipe(by: [8, 4], at: point, modifiers: .shift)
    XCTAssertEqual(log.pan, [8, 4])
    window.swipe(by: [20, 0], at: point, modifiers: .option)
    XCTAssertEqual(log.snap, [20, 0])
    XCTAssertEqual(log.zoom, 0)
    window.swipe(by: [0, -20], at: point, modifiers: .command)
    XCTAssertEqual(log.zoom, 4, accuracy: 0.001, "fingers up come closer")
    XCTAssertEqual(log.zoomPoint, local)
    XCTAssertEqual(log.orbit, [40, 12])
    // A wheel has no fingers: it zooms, as before.
    window.scroll(by: [0, 10], at: point)
    XCTAssertEqual(log.zoom, 6, accuracy: 0.001)
    window.pinch(by: 0.5, at: point)
    XCTAssertEqual(log.zoom, 20, accuracy: 0.001)
    XCTAssertEqual(log.navigating.count, 10)
    XCTAssertEqual(log.navigating.last, false)
    // Without a snap of its own an Option-swipe orbits.
    window.perform { view.onSnapOrbit = nil }
    window.swipe(by: [2, 2], at: point, modifiers: .option)
    XCTAssertEqual(log.orbit, [42, 14])
    // Nothing keeps drawing or running after the fingers lift.
    XCTAssertNotNil(app.settle())
    let renders = window.renders
    app.step(frames: 20)
    XCTAssertEqual(window.renders, renders)
  }

  func testAGestureTakesTheKeyboardAndFocusesUnderThePointer() throws {
    let log = try Log()
    let (app, window, view) = try open(log)
    defer { app.close() }
    let local = SIMD2<Float>(60, 30), point = view.hitPosition + local
    window.click(at: [20, 50])
    XCTAssertNotNil(window.perform { window.context.focused }, "the field has the keyboard")
    window.press("f")
    XCTAssertEqual(log.frames, 0)
    window.scroll(by: [0, 10], at: point)
    window.press("f")
    XCTAssertEqual(log.frames, 0, "a wheel leaves the keyboard where it is")
    window.swipe(by: [10, 0], at: point)
    window.press("f")
    XCTAssertEqual(log.frames, 1)
    window.press("f", modifiers: .shift)
    XCTAssertEqual(log.focused, [local])
    window.press("f", modifiers: .command)
    XCTAssertEqual(log.focused.count, 1)
    window.smartMagnify(at: point + [5, 5])
    XCTAssertEqual(log.focused, [local, local + [5, 5]])
    // Off the viewport there is no spot to focus: Shift-F frames, as F does.
    window.move(to: [10, 90])
    window.press("f", modifiers: .shift)
    XCTAssertEqual(log.focused.count, 2)
    XCTAssertEqual(log.frames, 2)
    window.smartMagnify(at: [10, 90])
    XCTAssertEqual(log.focused.count, 2)
  }

  func testASwipeStaysWithWhatItBeganOver() throws {
    let log = try Log()
    let (app, window, view) = try open(log)
    defer { app.close() }
    let point = view.hitPosition + [30, 40]
    let events = InputEvent.swipe(by: [30, 0], steps: 3, momentum: [90, 0])
    window.move(to: point)
    window.send(events[0])
    app.step()
    window.move(to: [10, 50])
    for event in events.dropFirst() { window.send(event); app.step() }
    XCTAssertEqual(log.orbit, [30, 0])
    XCTAssertEqual(log.navigating, [true, false])
    // One that began elsewhere does not turn the view with its momentum.
    window.send(events[0])
    app.step()
    window.send(events[3])
    window.move(to: point)
    window.send(events[4])
    app.step()
    XCTAssertEqual(log.orbit, [30, 0])
    XCTAssertEqual(log.zoom, 0)
  }

  // MARK: Camera

  private func screen(_ p: SIMD3<Float>, _ camera: OrbitCamera, _ size: SIMD2<Float>) -> SIMD2<Float> {
    let clip = camera.viewProjection(aspect: size.x / size.y) * SIMD4(p, 1)
    return (SIMD2(clip.x, -clip.y) / clip.w + 1) * 0.5 * size
  }

  private func assertEqual(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ accuracy: Float, line: UInt = #line) {
    XCTAssertLessThan(simd_distance(a, b), accuracy, "\(a) is not \(b)", line: line)
  }

  func testZoomKeepsWhatIsUnderThePointerThere() throws {
    let size = SIMD2<Float>(400, 300), pointer = SIMD2<Float>(290, 90)
    var sphere = SceneObject(shape: .sphere, name: "Ball")
    sphere.transform.position = [1, 0.8, 0.5]
    let scene = RenderScene(objects: [sphere])
    for projection in CameraProjection.allCasesForTest {
      let camera = OrbitCamera(target: [0, 0.6, 0], distance: 6, projection: projection)
      let at = screen(sphere.transform.position, camera, size)
      let hit = try XCTUnwrap(camera.hit(at: at, viewportSize: size, scene: scene))
      XCTAssertEqual(hit.id, sphere.id)
      XCTAssertEqual(simd_distance(hit.point, sphere.transform.position), 0.5, accuracy: 0.001)
      assertEqual(screen(hit.point, camera, size), at, 0.05)
      for anchor in [hit.point, camera.focalPoint(at: pointer, viewportSize: size)] {
        let before = screen(anchor, camera, size)
        for amount: Float in [10, -14] {
          var next = camera
          next.zoom(by: amount, toward: anchor)
          assertEqual(screen(anchor, next, size), before, 0.05)
          XCTAssertEqual(next.distance, 6 * exp(-amount * 0.035), accuracy: 0.001)
          XCTAssertEqual(next.yaw, camera.yaw)
        }
      }
      assertEqual(screen(camera.focalPoint(at: pointer, viewportSize: size), camera, size), pointer, 0.05)
    }
    XCTAssertNil(OrbitCamera().hit(at: [1, 1], viewportSize: size, scene: scene))
  }

  func testFocusCentresASpotWithoutTurningOrResizingIt() {
    let size = SIMD2<Float>(400, 300), spot = SIMD3<Float>(0.4, 1.1, 0.7)
    for projection in CameraProjection.allCasesForTest {
      let camera = OrbitCamera(target: [0, 0.6, 0], distance: 5, projection: projection)
      var next = camera
      next.focus(on: spot)
      assertEqual(screen(spot, next, size), size / 2, 0.05)
      XCTAssertEqual(next.yaw, camera.yaw)
      XCTAssertEqual(next.pitch, camera.pitch)
      let nearby = spot + [0, 0.05, 0]
      XCTAssertEqual(simd_distance(screen(nearby, next, size), screen(spot, next, size)),
                     simd_distance(screen(nearby, camera, size), screen(spot, camera, size)), accuracy: 0.5)
    }
  }

  func testSnapAndGlide() {
    var camera = OrbitCamera(yaw: 0.45, pitch: 0.06)
    camera.snapAngles()
    XCTAssertEqual(camera.yaw, .pi / 4, accuracy: 1e-5)
    XCTAssertEqual(camera.pitch, 0, accuracy: 1e-5)
    camera.setAngles(yaw: -1.4, pitch: 1.5)
    camera.snapAngles()
    XCTAssertEqual(camera.yaw, -.pi / 2, accuracy: 1e-5)
    XCTAssertEqual(camera.pitch, .pi / 2, accuracy: 1e-5)

    let start = OrbitCamera(target: .zero, distance: 1, yaw: 3, pitch: 0)
    let end = OrbitCamera(target: [2, 0, 0], distance: 4, yaw: -3, pitch: 0.4)
    let half = start.interpolated(to: end, 0.5)
    XCTAssertEqual(half.target.x, 1, accuracy: 1e-5)
    XCTAssertEqual(half.distance, 2, accuracy: 1e-5)
    XCTAssertEqual(half.pitch, 0.2, accuracy: 1e-5)
    XCTAssertEqual(abs(half.yaw), .pi, accuracy: 0.01, "the short way round")
    XCTAssertEqual(start.interpolated(to: end, 1), end)
  }

  func testFramingEverythingLeavesTheGroundOut() {
    var left = SceneObject(shape: .cube, name: "Left"), right = left, ground = SceneObject(shape: .plane, name: "Ground")
    left.transform.position = [-3, 0.5, 0]
    right.transform.position = [1, 2.5, 0]
    ground.transform.scale = [100, 1, 100]
    var camera = OrbitCamera()
    camera.frame([left, right, ground], aspect: 1)
    XCTAssertEqual(simd_distance(camera.target, [-1, 1.5, 0]), 0, accuracy: 1e-4)
    XCTAssertLessThan(camera.distance, 12)
    let framed = camera
    camera.frame([], aspect: 1)
    XCTAssertEqual(camera, framed, "nothing to frame")
    camera.frame([ground], aspect: 1)
    XCTAssertGreaterThan(camera.distance, 100)
  }
}

private extension CameraProjection {
  static var allCasesForTest: [CameraProjection] { [.perspective, .orthographic] }
}
