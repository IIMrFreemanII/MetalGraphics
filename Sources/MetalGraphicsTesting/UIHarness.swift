import AppKit
import Metal
import MetalGraphicsCore
import MetalGraphicsLib
import simd

/// A retained-mode UI tree running headlessly: no window, no view, no display link.
///
/// It runs the app's frame (`RootViewRenderer.frame(drawable:)`) by hand: `step()` feeds whatever
/// input the helpers set into `UIContext.update`, and renders into an offscreen texture when
/// the context needs it. Time is a fake clock that only moves when a step moves it, so
/// animations land on exact values.
///
///     let h = UIHarness(size: float2(320, 240)) { Button("Save") { saved += 1 } }
///     h.click(at: float2(160, 120))
///     XCTAssertEqual(saved, 1)
///
/// Like a window's tree, it belongs to the thread that made it: the main thread for most tests,
/// a `WindowThread` for the ones about windows on threads of their own.
public final class UIHarness {
  public let context = UIContext()
  public let input = Input()
  public let graphics: Graphics2D
  public let root = Frame(float2())

  /// Seconds on the fake clock; starts at 0.
  public private(set) var now: Double = 0
  public let size: float2
  public let pixelsPerPoint: Float
  private let target: MTLTexture
  /// Frames stepped, and those of them that were drawn.
  public private(set) var frames = 0
  public private(set) var renders = 0

  public init(size: float2 = float2(320, 240), pixelsPerPoint: Float = 2, _ tree: () -> UIElement) {
    self.size = size
    self.pixelsPerPoint = pixelsPerPoint

    self.input.windowSize = size
    self.graphics = Graphics2D()
    self.target = Graphics2D.makeOffscreenTarget(size: size, pixelsPerPoint: pixelsPerPoint)

    // Parked far away, as `RetainedLayerView.mouseExited` does, so nothing starts hovered.
    let outside = float2(repeating: -1_000_000)
    self.input.mousePosition = outside
    self.input.prevMousePosition = outside

    self.context.clock = { [unowned self] in self.now }
    // As the app's resize does: the hit grid covers the whole harness, as the render grid does.
    self.context.resizeHitGrid(for: size)
    self.root.mounted = true
    self.root.setChild(tree(), self.context)
    self.step()
  }

  // MARK: - Frames

  /// One frame: advance the clock by `dt`, update, and draw if anything changed.
  public func step(_ dt: Double = 1.0 / 60) {
    self.now += dt
    self.frames += 1
    self.context.update(root: self.root, size: self.size, input: self.input, graphics: self.graphics)
    guard self.context.needsRender else {
      self.input.endFrame()
      return
    }
    self.draw()
  }

  public func step(frames count: Int, _ dt: Double = 1.0 / 60) {
    for _ in 0 ..< count { self.step(dt) }
  }

  /// Steps `seconds` of fake time at 60 frames per second.
  public func advance(_ seconds: Double) {
    self.step(frames: max(1, Int((seconds * 60).rounded(.up))))
  }

  /// Steps until nothing animates and nothing needs drawing. Returns the frames it took, or
  /// nil if it was still busy after `maxFrames`.
  @discardableResult
  public func settle(maxFrames: Int = 600) -> Int? {
    for i in 0 ..< maxFrames {
      if self.isIdle { return i }
      self.step()
    }
    return self.isIdle ? maxFrames : nil
  }

  public var isIdle: Bool { self.context.animator.isIdle && !self.context.needsRender }

  /// Leaves each frame running on the GPU while the next one is built, as a window does,
  /// instead of waiting for it. `targetPixels` still sees every frame finished.
  public var pipelined = false

  private func draw() {
    self.renders += 1
    self.graphics.render(into: self.target, pixelsPerPoint: self.pixelsPerPoint, waitsForGPU: !self.pipelined) { _ in
      self.context.render(root: self.root, self.graphics)
    }
    // No window: native views only record where they would go (`NativeViewHost.placement`).
    self.graphics.nativeViews.commit(handle: nil)
    self.input.endFrame()
  }

  // MARK: - Mouse

  /// Moves the pointer to `point` (points, window top left origin, y down) and steps.
  public func move(to point: float2) {
    self.setMouse(point)
    self.step()
  }

  /// A press and a release at `point`, a frame each, as a real click arrives. `count` is the
  /// click's number in a run of them: 2 for the second click of a double click.
  public func click(at point: float2, count: Int = 1) {
    self.setMouse(point)
    self.input.leftMousePressed = true
    self.input.leftMouseDown = true
    self.input.clickCount = count
    self.step()
    self.input.leftMousePressed = false
    self.input.leftMouseUp = true
    self.step()
  }

  /// A right-button press and release at `point`, a frame each.
  public func rightClick(at point: float2) {
    self.setMouse(point)
    self.input.rightMousePressed = true
    self.input.rightMouseDown = true
    self.input.clickCount = 1
    self.step()
    self.input.rightMousePressed = false
    self.input.rightMouseUp = true
    self.step()
  }

  /// A press and a release that both land before the next frame, as a fast click can.
  public func clickWithinOneFrame(at point: float2) {
    self.setMouse(point)
    self.input.leftMouseDown = true
    self.input.leftMouseUp = true
    self.input.clickCount = 1
    self.step()
  }

  /// Two clicks at `point`, as AppKit reports a double click: the second counts 2.
  public func doubleClick(at point: float2) {
    self.click(at: point, count: 1)
    self.click(at: point, count: 2)
  }

  /// The pointer leaving the window, as `RetainedLayerView.mouseExited` reports it.
  public func mouseExit() {
    let input = self.input
    let outside = float2(repeating: -1_000_000)
    input.mouseDelta = outside - input.prevMousePosition
    input.mousePosition = outside
    input.mousePositionFromCenter = outside
    input.prevMousePosition = outside
    input.isPointerInView = false
    self.step()
  }

  /// The pointer's shape, as the view would show it.
  public var pointerStyle: PointerStyle { self.context.pointerStyle }

  public func click(on hittable: any Hittable) {
    self.click(at: hittable.hitPosition + hittable.hitSize * 0.5)
  }

  public func click(on focusable: FocusableElement) {
    self.click(at: focusable.position + focusable.size * 0.5)
  }

  /// A wheel or trackpad scroll of `delta` points over `point`; positive y moves content down.
  public func scroll(by delta: float2, at point: float2) {
    self.setMouse(point)
    self.step()
    self.input.scrollDelta = delta
    self.input.mouseScroll = delta
    self.step()
  }

  /// The left button going down at `point`, and staying down until `mouseUp`.
  public func mouseDown(at point: float2) {
    self.setMouse(point)
    self.input.leftMousePressed = true
    self.input.leftMouseDown = true
    self.input.clickCount = 1
    self.step()
  }

  /// Moves the pointer to `point` with the button still down.
  public func mouseDrag(to point: float2) {
    self.setMouse(point)
    self.step()
  }

  /// The left button coming up at `point`.
  public func mouseUp(at point: float2) {
    self.setMouse(point)
    self.input.leftMousePressed = false
    self.input.leftMouseUp = true
    self.step()
  }

  /// A press at `from`, `steps` moves in a straight line to `to`, a frame each, and a release
  /// there, as a real drag arrives.
  public func drag(from: float2, to: float2, steps: Int = 4) {
    self.mouseDown(at: from)
    for step in 1 ... max(steps, 1) {
      self.mouseDrag(to: from + (to - from) * Float(step) / Float(max(steps, 1)))
    }
    self.mouseUp(at: to)
  }

  private func setMouse(_ point: float2) {
    let input = self.input
    input.mouseDelta = point - input.prevMousePosition
    if input.mouseDelta == .zero {
      // `UIContext` hit-tests only when something about the mouse changed.
      input.mouseDelta = float2(0, 0.001)
    }
    input.mousePosition = point
    input.prevMousePosition = point
    input.mousePositionFromCenter = (point - self.size * 0.5) * float2(1, -1)
    input.isPointerInView = ClipRect(position: .zero, size: self.size).contains(point)
  }

  // MARK: - Keys

  /// A key's down and up, both in one frame.
  public func press(_ key: KeyEquivalent, characters: String? = nil, modifiers: NSEvent.ModifierFlags = []) {
    let characters = characters ?? String(key.character)
    self.input.keyPresses.append(KeyPress(key: key, characters: characters, modifiers: modifiers, phase: .down))
    self.input.keyPresses.append(KeyPress(key: key, characters: characters, modifiers: modifiers, phase: .up))
    self.step()
  }

  /// Types `text` a character at a time, a frame each.
  public func type(_ text: String) {
    for character in text {
      self.press(KeyEquivalent(Character(character.lowercased())), characters: String(character))
    }
  }

  /// An input method's composition so far: `text` marked, its selection `selected` (the end
  /// when nil), for the focused text.
  public func compose(_ text: String, selected: NSRange? = nil) {
    let selected = selected ?? NSRange(location: text.utf16.count, length: 0)
    self.input.textInputs.append(.setMarked(text, selected: selected, replacement: nil))
    self.step()
  }

  /// An input method committing `text`, in place of the composition or at the selection.
  public func commit(_ text: String) {
    self.input.textInputs.append(.insert(text, replacement: nil))
    self.step()
  }

  // MARK: - From outside the app

  /// Files or images dragged in from another app, over `point`; a frame. Stays over it until
  /// `dropExternal` or `endExternalDrag`.
  public func dragExternal(_ items: [ExternalItem], to point: float2) {
    self.input.apply(.externalDrag(point, items))
    self.step()
  }

  /// What the window's view does when the pointer leaves it during a drag of a
  /// `DragExportable` payload: the drag goes on as an AppKit drag, and the tree's ends with no
  /// drop, its press released at `point` outside the view. Returns what the AppKit drag would
  /// carry; empty, and nothing sent, when the drag in progress stays in the tree.
  @discardableResult
  public func exportDrag(at point: float2) -> [DragExportItem] {
    guard let items = self.context.dragExport.items else { return [] }
    self.input.apply(.dragExported)
    self.input.apply(.mouseUp(.left, point, inView: false))
    self.step()
    return items
  }

  /// The external drag leaving the window, or cancelled.
  public func endExternalDrag() {
    self.input.apply(.externalDragEnded)
    self.step()
  }

  /// Files or images dragged in over `point` and dropped there: a frame over it, a frame for the drop.
  public func dropExternal(_ items: [ExternalItem], at point: float2) {
    self.dragExternal(items, to: point)
    self.input.apply(.externalDrop(point, items))
    self.step()
  }

  /// Another view in the window took the keyboard (an AppKit field beside the tree, a
  /// `NativeView`'s view): the tree's focus goes.
  public func resignFirstResponder() {
    self.input.apply(.resignFirstResponder)
    self.step()
  }

  /// ⌘V with files or an image on the pasteboard and no text: the focused element gets the items.
  public func paste(_ items: [ExternalItem]) {
    self.input.apply(.pasteItems(items))
    self.step()
  }

  // MARK: - Tree

  /// Every element of type `T` in the tree, in pre-order.
  public func all<T: UIElement>(_ type: T.Type) -> [T] {
    var found: [T] = []
    func visit(_ element: UIElement) {
      if let match = element as? T { found.append(match) }
      element.visitChildren(visit)
    }
    visit(self.root)
    return found
  }

  public func first<T: UIElement>(_ type: T.Type) -> T? {
    self.all(type).first
  }

  /// Every element of type `T` in the overlays over the tree — popovers, sheets, alerts — bottom
  /// first, each in pre-order.
  public func overlayAll<T: UIElement>(_ type: T.Type) -> [T] {
    var found: [T] = []
    func visit(_ element: UIElement) {
      if let match = element as? T { found.append(match) }
      element.visitChildren(visit)
    }
    self.context.automationOverlays.forEach(visit)
    return found
  }

  // MARK: - Pixels

  /// The last frame drawn. Steps first if something is waiting to be drawn.
  public func snapshot() -> CGImage {
    if self.context.needsRender { self.step(0) }
    let pixels = self.graphics.readPixels(self.target)
    return makeImage(width: pixels.width, height: pixels.height, bgra: pixels.bgra)
  }

  /// The last frame drawn, as it stands in the target: BGRA bytes, rows top to bottom. Does not
  /// step, so a frame that drew nothing leaves the one before.
  public func targetPixels() -> [UInt8] {
    self.graphics.readPixels(self.target).bgra
  }

  /// The colour at `point` (points) in the last frame drawn, RGBA 0...255.
  public func pixel(at point: float2) -> SIMD4<UInt8> {
    if self.context.needsRender { self.step(0) }
    let pixels = self.graphics.readPixels(self.target)
    let x = min(pixels.width - 1, Int(point.x * self.pixelsPerPoint))
    let y = min(pixels.height - 1, Int(point.y * self.pixelsPerPoint))
    let i = (y * pixels.width + x) * 4
    return SIMD4(pixels.bgra[i + 2], pixels.bgra[i + 1], pixels.bgra[i], pixels.bgra[i + 3])
  }
}

/// A BGRA byte buffer as an opaque image; `compute2D` leaves alpha to the layer.
public func makeImage(width: Int, height: Int, bgra: [UInt8]) -> CGImage {
  let data = CFDataCreate(nil, bgra, bgra.count)!
  return CGImage(
    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
    provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
  )!
}
