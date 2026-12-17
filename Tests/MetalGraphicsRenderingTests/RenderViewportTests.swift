import AppKit
import Metal
import MetalGraphicsLib
import MetalGraphicsRendering
import XCTest

/// HeadlessApp runs its window executors sequentially on the test thread.
private final class ViewportProbe: @unchecked Sendable {
  var sizes: [SIMD2<Int>] = []
  var picks: [SIMD2<Float>] = []
  var orbits = SIMD2<Float>.zero
  var pans = SIMD2<Float>.zero
  var zoom: Float = 0
  var text = ""
  let source: TestPatternRenderer

  init(_ device: any MTLDevice) throws { self.source = try TestPatternRenderer(device: device) }

  func viewport() -> RenderViewport {
    let view = RenderViewport { size in
      self.sizes.append(size)
      return try self.source.render(size: size)
    }
    view.onPick = { point, _ in self.picks.append(point) }
    view.onOrbit = { self.orbits += $0 }
    view.onPan = { self.pans += $0 }
    view.onZoom = { self.zoom += $0 }
    view.onError = { XCTFail($0.localizedDescription) }
    return view
  }
}

@MainActor
final class RenderViewportTests: XCTestCase {
  func testRetinaClippingIndependentRedrawAndInput() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let left = try ViewportProbe(device), right = try ViewportProbe(device)
    let scene = RetainedScene("Viewports", id: "main", defaultSize: CGSize(width: 200, height: 100)) { _ in
      HStack(spacing: 0) {
        left.viewport().clipShape(.circle).background([1, 0, 1, 1])
        right.viewport()
      }
    }
    let app = HeadlessApp(scenes: [scene], pixelsPerPoint: 2)
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    let views = window.all(RenderViewport.self)
    XCTAssertEqual(views.count, 2)
    let view = try XCTUnwrap(views.first)
    let size = view.hitSize, center = view.hitPosition + size / 2
    XCTAssertEqual(left.sizes, [SIMD2<Int>(size * 2)])
    XCTAssertEqual(right.sizes.count, 1)
    XCTAssertEqual(window.pixel(at: view.hitPosition + SIMD2(repeating: 1)), [255, 0, 255, 255])
    XCTAssertNotEqual(window.pixel(at: center), [255, 0, 255, 255])
    window.click(at: center)
    XCTAssertEqual(left.picks, [size / 2])
    XCTAssertTrue(right.picks.isEmpty)
    window.drag(from: center, to: center + [8, 12])
    XCTAssertEqual(left.orbits, [8, 12])
    XCTAssertEqual(left.picks.count, 1)
    window.send(.flagsChanged(keyCode: 56, flags: .shift))
    window.drag(from: center, to: center + [9, 6])
    window.send(.flagsChanged(keyCode: 56, flags: []))
    XCTAssertEqual(left.pans, [9, 6])
    window.send(.mouseDown(.middle, center, inView: true, clickCount: 1))
    app.step()
    window.move(to: center + [7, 5])
    window.send(.mouseUp(.middle, center + [7, 5], inView: true))
    app.step()
    XCTAssertEqual(left.pans, [16, 11])
    window.scroll(by: [0, 12], at: center)
    XCTAssertGreaterThan(left.zoom, 0)
    XCTAssertEqual(right.zoom, 0)

    window.perform {
      view.drawOverlay = { renderer, origin, localSize, scale, opacity in
        XCTAssertEqual(localSize, size)
        let boxSize = localSize * scale
        renderer.draw(square: Square(position: origin + boxSize / 2, size: boxSize, color: [0, 1, 0, opacity]))
      }
      view.requestOverlayRedraw()
    }
    app.step()
    XCTAssertEqual(window.pixel(at: center), [0, 255, 0, 255])
    XCTAssertEqual(window.pixel(at: view.hitPosition + SIMD2(repeating: 1)), [255, 0, 255, 255])
    XCTAssertEqual(left.sizes.count, 1)
    window.perform {
      view.drawOverlay = nil
      view.requestRedraw()
    }
    app.step()
    XCTAssertEqual(left.sizes.count, 2)
    XCTAssertEqual(right.sizes.count, 1)
    XCTAssertNotNil(app.settle())
    let renders = window.renders
    app.step(frames: 12)
    XCTAssertEqual(window.renders, renders)
    window.resize(to: [250, 120])
    XCTAssertEqual(left.sizes.last, SIMD2<Int>(view.hitSize * 2))
    XCTAssertEqual(left.sizes.count, 3)
    XCTAssertEqual(right.sizes.count, 2)
  }

  func testPointerMovesReportLocalPointsAndLeaving() throws {
    let probe = try ViewportProbe(XCTUnwrap(MTLCreateSystemDefaultDevice()))
    let scene = RetainedScene("Hover", id: "main", defaultSize: CGSize(width: 200, height: 100)) { _ in
      HStack(spacing: 0) {
        Rectangle(.black).frame(width: 40)
        probe.viewport()
      }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    var points: [SIMD2<Float>?] = []
    window.perform { view.onPointerMove = { points.append($0) } }
    window.move(to: view.hitPosition + [12, 15])
    window.move(to: view.hitPosition + [30, 20])
    window.move(to: [10, 10])
    XCTAssertEqual(points, [SIMD2(12, 15), SIMD2(30, 20), nil])
    // Unset, it reports nothing.
    window.perform { view.onPointerMove = nil }
    window.move(to: view.hitPosition + [12, 15])
    XCTAssertEqual(points.count, 3)
  }

  func testCapturedPrimaryPressUsesLocalPointsAndEndsOnReleaseKeyLossOrUnmount() throws {
    let probe = try ViewportProbe(XCTUnwrap(MTLCreateSystemDefaultDevice()))
    let scene = RetainedScene("Manipulation", id: "main", defaultSize: CGSize(width: 200, height: 100)) { _ in
      HStack(spacing: 0) {
        Rectangle(.black).frame(width: 40)
        probe.viewport()
      }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    let local = SIMD2<Float>(12, 15), start = view.hitPosition + local
    let viewportSize = view.hitSize
    var begins = 0, ends = 0, moves: [SIMD2<Float>] = []
    window.perform {
      view.onBeginManipulation = { point, size in
        begins += 1
        XCTAssertEqual(size, viewportSize)
        return point == local
      }
      view.onManipulate = { moves.append($0) }
      view.onEndManipulation = { ends += 1 }
    }
    window.mouseDown(at: start)
    window.mouseDrag(to: start + [1, 1])
    window.scroll(by: [0, 12], at: start)
    window.send(.mouseDown(.middle, start, inView: true, clickCount: 1))
    app.step()
    let outside = start - [16, 0]
    window.mouseDrag(to: outside)
    window.send(.mouseUp(.middle, outside, inView: true))
    window.mouseUp(at: outside - [1, 0])
    XCTAssertEqual(moves, [local - [16, 0], local - [17, 0]])
    XCTAssertEqual(ends, 1)
    XCTAssertEqual(probe.pans, .zero)
    XCTAssertEqual(probe.zoom, 0)
    XCTAssertEqual(probe.orbits, .zero)

    window.click(at: start)
    XCTAssertTrue(probe.picks.isEmpty)
    XCTAssertEqual(ends, 2)
    window.click(at: start + [5, 0])
    XCTAssertEqual(probe.picks, [local + [5, 0]])
    window.drag(from: start + [5, 0], to: start + [12, 0])
    XCTAssertEqual(probe.orbits, [7, 0])
    window.send(.flagsChanged(keyCode: 56, flags: .shift))
    window.drag(from: start, to: start + [8, 0])
    window.send(.flagsChanged(keyCode: 56, flags: []))
    XCTAssertEqual(probe.pans, [8, 0])
    XCTAssertEqual(begins, 4)

    window.mouseDown(at: start)
    window.send(.resignKey)
    app.step()
    XCTAssertEqual(ends, 3)
    XCTAssertEqual(moves.count, 2)
    window.send(.becomeKey(pointer: start))
    app.step()
    window.mouseDown(at: start)
    window.close()
    XCTAssertEqual(ends, 4)
  }

  func testCompositorWaitsForFrameAndTracksReplacementPixels() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let scene = RetainedScene("Fenced frame", id: "test", defaultSize: CGSize(width: 48, height: 48)) { _ in
      var alternate = false
      return RenderViewport { _ in
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let event = try XCTUnwrap(device.makeSharedEvent())
        let color: SIMD4<UInt8> = alternate ? [0, 0, 255, 255] : [255, 0, 0, 255]
        alternate.toggle()
        // Delay publishing until after the consumer has received the frame. Without its
        // GPU-side wait the compositor can finish shading before the texture is populated.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(30)) {
          withUnsafeBytes(of: color) { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: 4)
          }
          event.signaledValue = 1
        }
        return ViewportFrame(texture: texture, readyEvent: event, readyValue: 1)
      }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    let viewport = try XCTUnwrap(window.first(RenderViewport.self))
    XCTAssertEqual(window.pixel(at: [24, 24]), [255, 0, 0, 255])
    window.perform { viewport.requestRedraw() }
    app.step()
    XCTAssertEqual(window.pixel(at: [24, 24]), [0, 0, 255, 255])
  }

  func testSecondaryCaptureMovesOnHeldKeysAndStopsCleanly() throws {
    let probe = try ViewportProbe(XCTUnwrap(MTLCreateSystemDefaultDevice()))
    let scene = RetainedScene("Flight", id: "main", defaultSize: CGSize(width: 200, height: 100)) { _ in
      HStack(spacing: 0) {
        Rectangle(.black).frame(width: 40)
        probe.viewport()
      }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    let start = view.hitPosition + SIMD2(12, 15)
    let w = InputEvent.Key(keyCode: 13, characters: "w", charactersIgnoringModifiers: "w", modifiers: [])
    let d = InputEvent.Key(keyCode: 2, characters: "D", charactersIgnoringModifiers: "d", modifiers: .shift)
    var look = SIMD2<Float>.zero
    var flight: [(direction: SIMD3<Float>, dt: Float, fast: Bool)] = []
    var frames = 0
    window.perform {
      view.onLook = { look += $0 }
      view.onFly = { flight.append(($0, $1, $2)) }
      view.onFrameSelection = { frames += 1 }
    }
    window.press("f")
    XCTAssertEqual(frames, 0)
    window.click(at: start)
    window.press("f")
    window.press("f", modifiers: .command)
    XCTAssertEqual(frames, 1)
    window.click(at: [10, 20])
    window.press("f")
    XCTAssertEqual(frames, 1)

    window.send(.mouseDown(.right, start, inView: true, clickCount: 1))
    app.step()
    XCTAssertTrue(app.isIdle)
    window.send(.pointer(start - [16, 0], inView: true))
    app.step()
    XCTAssertEqual(look, [-16, 0])
    window.send(.keyDown(w))
    app.step()
    XCTAssertFalse(app.isIdle)
    app.step(0.04)
    XCTAssertEqual(flight.last?.direction, [0, 0, 1])
    XCTAssertEqual(try XCTUnwrap(flight.last?.dt), 0.04, accuracy: 0.0001)
    XCTAssertEqual(flight.last?.fast, false)

    let shortcutModifiers: [(UInt16, NSEvent.ModifierFlags)] = [(58, .option), (63, .function)]
    for (code, flags) in shortcutModifiers {
      let beforeShortcut = flight.count
      window.send(.flagsChanged(keyCode: code, flags: flags))
      app.step(frames: 4)
      XCTAssertEqual(flight.count, beforeShortcut)
      XCTAssertTrue(app.isIdle)
      window.send(.flagsChanged(keyCode: code, flags: []))
      app.step()
    }

    window.send(.keyDown(d))
    app.step(0.24)
    XCTAssertEqual(flight.last?.direction, [1, 0, 1])
    XCTAssertEqual(try XCTUnwrap(flight.last?.dt), 0.1, accuracy: 0.0001)
    XCTAssertEqual(flight.last?.fast, true)
    window.send(.keyUp(w))
    window.send(.keyUp(d))
    window.send(.flagsChanged(keyCode: 56, flags: []))
    app.step()
    XCTAssertTrue(app.isIdle)

    window.send(.keyDown(w))
    app.step(frames: 2)
    let beforeRelease = flight.count
    window.send(.mouseUp(.right, start, inView: true))
    app.step(frames: 4)
    XCTAssertEqual(flight.count, beforeRelease)
    XCTAssertTrue(app.isIdle)

    window.send(.mouseDown(.right, start, inView: true, clickCount: 1))
    app.step(frames: 2)
    XCTAssertGreaterThan(flight.count, beforeRelease)
    let beforeEscape = flight.count
    window.press(.escape)
    app.step(frames: 4)
    XCTAssertEqual(flight.count, beforeEscape)
    XCTAssertTrue(app.isIdle)

    window.send(.mouseUp(.right, start, inView: true))
    app.step()
    window.send(.mouseDown(.right, start, inView: true, clickCount: 1))
    app.step(frames: 2)
    XCTAssertGreaterThan(flight.count, beforeEscape)
    let beforeResign = flight.count
    window.send(.resignKey)
    app.step(frames: 4)
    XCTAssertEqual(flight.count, beforeResign)
    XCTAssertTrue(app.isIdle)

    window.send(.becomeKey(pointer: start))
    window.send(.mouseDown(.right, start, inView: true, clickCount: 1))
    window.send(.keyDown(w))
    app.step(frames: 2)
    XCTAssertGreaterThan(flight.count, beforeResign)
    let beforeClose = flight.count
    window.close()
    app.step(frames: 4)
    XCTAssertEqual(flight.count, beforeClose)
    XCTAssertTrue(app.isIdle)
  }

  func testCommandClickBypassesPrimaryCaptureAndDeliversPickModifier() throws {
    let probe = try ViewportProbe(XCTUnwrap(MTLCreateSystemDefaultDevice()))
    let scene = RetainedScene("Command click", id: "main", defaultSize: CGSize(width: 200, height: 100)) { _ in
      probe.viewport()
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    let local = SIMD2<Float>(12, 15), start = view.hitPosition + local
    var captures = 0
    var toggles: [Bool] = []
    window.perform {
      view.onBeginManipulation = { _, _ in
        captures += 1
        return captures == 1
      }
      view.onPickModified = { point, size, toggling in
        XCTAssertEqual(point, local)
        XCTAssertEqual(size, view.hitSize)
        toggles.append(toggling)
      }
    }
    window.click(at: start)
    window.send(.flagsChanged(keyCode: 55, flags: .command))
    window.mouseDown(at: start)
    window.send(.flagsChanged(keyCode: 55, flags: []))
    window.mouseUp(at: start)
    window.click(at: start)
    XCTAssertEqual(captures, 2)
    XCTAssertEqual(toggles, [true, false])
    XCTAssertTrue(probe.picks.isEmpty)
  }

  func testSecondaryCaptureLeavesTextFocusedAndSuppressesContextMenu() throws {
    let probe = try ViewportProbe(XCTUnwrap(MTLCreateSystemDefaultDevice()))
    let scene = RetainedScene("Typing", id: "main", defaultSize: CGSize(width: 300, height: 100)) { _ in
      HStack(spacing: 0) {
        TextField("Name", text: Binding(get: { probe.text }, set: { probe.text = $0 })).frame(width: 100)
        probe.viewport().contextMenu { Button("Viewport action") {} }
      }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    let start = view.hitPosition + SIMD2(12, 15)
    let field = try XCTUnwrap(window.first(FocusableElement.self))
    let key = InputEvent.Key(keyCode: 13, characters: "w", charactersIgnoringModifiers: "w", modifiers: [])
    var look = SIMD2<Float>.zero
    var flightTicks = 0
    var frames = 0
    window.perform {
      view.onLook = { look += $0 }
      view.onFly = { _, _, _ in flightTicks += 1 }
      view.onFrameSelection = { frames += 1 }
    }
    window.click(at: field.position + field.size / 2)
    window.send(.mouseDown(.right, start, inView: true, clickCount: 1))
    app.step()
    window.send(.pointer(start + [8, 4], inView: true))
    app.step()
    window.send(.keyDown(key))
    app.step(frames: 3)
    window.send(.keyUp(key))
    window.press("f")
    XCTAssertEqual(look, [8, 4])
    XCTAssertEqual(flightTicks, 0)
    XCTAssertEqual(frames, 0)
    XCTAssertEqual(probe.text, "wf")
    XCTAssertFalse(window.shows("Viewport action"))
  }

  func testDockedViewportRendersAndReceivesInputInDetachedWindow() throws {
    let probe = try ViewportProbe(XCTUnwrap(MTLCreateSystemDefaultDevice()))
    let space = DockSpace(name: "viewport-test", kinds: [
      DockPanelKind("list", title: "Objects") { _ in Text("Objects") },
      DockPanelKind("view", title: "Viewport") { _ in probe.viewport() }
    ], persists: false) {
      var layout = DockLayout()
      layout.addPanel(kind: "list", title: "Objects", id: "list")
      layout.addPanel(kind: "view", title: "Viewport", id: "view")
      layout.hosts = [DockHost(id: "main", root: .row([.group(["list"]), .group(["view"])]))]
      return layout
    }
    let scene = RetainedScene("Docked", id: "main", defaultSize: CGSize(width: 480, height: 320)) { _ in
      DockArea(space, host: "main")
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    app.manageDocking(space)
    let main = try XCTUnwrap(app.launch())
    try main.panel("view").drag(toScreen: main.origin + [700, 200])
    app.settle()
    let detached = try XCTUnwrap(app.window("dock"))
    let view = try XCTUnwrap(detached.first(RenderViewport.self))
    let center = view.hitPosition + view.hitSize / 2
    let pixel = detached.pixel(at: center)
    XCTAssertGreaterThan(pixel.z, pixel.x)
    detached.click(at: center)
    XCTAssertEqual(probe.picks.last, view.hitSize / 2)
    XCTAssertNil(main.first(RenderViewport.self))
  }
}
