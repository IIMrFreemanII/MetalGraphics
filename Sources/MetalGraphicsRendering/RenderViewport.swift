import AppKit
import GameController
import Metal
import MetalGraphicsLib
import simd

/// A completed image or a GPU-side promise of one. Supply a shader-readable 2D color texture on
/// the compositor's device, with premultiplied alpha and the top-left pixel at (0, 0). Each
/// changed image needs a fresh texture. The compositor can sample it until the frame is replaced.
public struct ViewportFrame {
  public let texture: any MTLTexture
  public let readyEvent: (any MTLSharedEvent)?
  public let readyValue: UInt64
  fileprivate let bitmap: BitmapTexture

  public init(texture: any MTLTexture, readyEvent: (any MTLSharedEvent)? = nil, readyValue: UInt64 = 0) {
    self.texture = texture
    self.readyEvent = readyEvent
    self.readyValue = readyValue
    let pixels = SIMD2(texture.width, texture.height)
    self.bitmap = BitmapTexture(texture: texture, pixelSize: pixels, pointSize: SIMD2<Float>(pixels),
                                readyEvent: readyEvent, readyValue: readyValue)
  }
}

public enum ViewportError: LocalizedError {
  case incompatibleTexture

  public var errorDescription: String? {
    "The viewport requires a shader-readable 2D color texture on the compositor’s Metal device."
  }
}

/// A retained canvas for a 2D or 3D renderer. Its draw closure runs on the host's UI render
/// thread when the backing size changes or requestRedraw() is called. Modify the scene and
/// request redraws on that thread, as for other retained UI elements.
public final class RenderViewport: UIRenderableElement, Hittable, CanvasInputTarget {
  private let draw: (SIMD2<Int>) throws -> ViewportFrame?
  private weak var context: UIContext?
  private var frame: ViewportFrame?
  private var requestedSize: SIMD2<Int>?
  private var dirty = true

  /// Called on click with local coordinates and the viewport size in points, y down.
  public var onPick: ((SIMD2<Float>, SIMD2<Float>) -> Void)?
  /// Receives a click in local points, the viewport size, and whether Command was held.
  /// When set, replaces `onPick`.
  public var onPickModified: ((SIMD2<Float>, SIMD2<Float>, Bool) -> Void)?
  /// Opt into marquee selection at press time. Option-drag still orbits, middle drag pans.
  public var allowsBoxSelection: (() -> Bool)?
  /// Local start, optional end (nil for a click), and press modifiers.
  public var onSelection: ((SIMD2<Float>, SIMD2<Float>?, NSEvent.ModifierFlags) -> Void)?
  /// Return true to capture a primary press at this local point and suppress picking and orbiting.
  /// Shift-primary pans and Command-primary bypasses manipulation. The second argument is the viewport size in points.
  public var onBeginManipulation: ((SIMD2<Float>, SIMD2<Float>) -> Bool)?
  /// Absolute local pointer position after a captured press crosses the drag threshold, y down.
  public var onManipulate: ((SIMD2<Float>) -> Void)?
  /// Ends a captured press on release, loss of window focus, or unmount.
  public var onEndManipulation: (() -> Void)?
  /// How far a primary-button drag or two fingers on a trackpad moved, in points, y down. While
  /// it is nil a trackpad's swipe zooms, as a wheel does. The momentum after a swipe is ignored.
  public var onOrbit: ((SIMD2<Float>) -> Void)?
  /// An Option-swipe's delta, for an orbit that goes from one straight view to the next. While
  /// it is nil the swipe goes to `onOrbit`.
  public var onSnapOrbit: ((SIMD2<Float>) -> Void)?
  /// Shift-primary or middle-button drag, or Shift-swipe, delta in points, y down.
  public var onPan: ((SIMD2<Float>) -> Void)?
  /// Secondary-button drag delta in points, y down.
  public var onLook: ((SIMD2<Float>) -> Void)?
  /// While the secondary button is held, receives right/up/forward input, seconds and Shift boost.
  public var onFly: ((SIMD3<Float>, Float, Bool) -> Void)?
  /// Called when F is pressed while the viewport has keyboard focus. A click gives it that, and so
  /// does a trackpad's swipe or pinch over it.
  public var onFrameSelection: (() -> Void)?
  /// Shift-F with the pointer over the viewport, or a double tap with two fingers: the pointer's
  /// local point and the viewport's size. While it is nil Shift-F is F.
  public var onFocusPoint: ((SIMD2<Float>, SIMD2<Float>) -> Void)?
  /// Called for a key press (down) while the viewport has keyboard focus and the camera is not
  /// flying: with the press's physical key, characters and modifiers. Return true when handled.
  /// It sees Option shortcuts too, which the viewport's own keys ignore.
  public var onKey: ((KeyPress) -> Bool)?
  /// Called with true when an orbit, pan, look, fly, swipe or pinch gesture starts and with false
  /// when it ends, once each per gesture. A pan by the middle button has no end signal and is not reported.
  public var onNavigatingChanged: ((Bool) -> Void)?
  /// Wheel, pinch or Command-swipe amount. Positive moves closer: fingers apart, or swiping up.
  public var onZoom: ((Float) -> Void)?
  /// The same with the pointer's local point, to zoom toward. When set, replaces `onZoom`.
  public var onZoomAt: ((Float, SIMD2<Float>) -> Void)?
  /// Delivered once per failed draw attempt. The last successful frame stays visible.
  public var onError: ((Error) -> Void)?
  /// Draws over the frame using its compositor origin, local size in points, effect scale and opacity.
  /// Apply `.clipped()` to the viewport to keep overlay primitives inside its bounds.
  public var drawOverlay: ((Graphics2D, SIMD2<Float>, SIMD2<Float>, Float, Float) -> Void)?

  public private(set) var hitPosition = SIMD2<Float>.zero
  public private(set) var hitSize = SIMD2<Float>.zero
  public var isHovered = false
  public var isPressed = false
  public private(set) var pointer: PointerHandlers?
  /// Called as the pointer moves over the viewport with its local point (points, top left origin),
  /// and with nil when it leaves. Hover picking hangs off this; it costs nothing while unset.
  public var onPointerMove: ((SIMD2<Float>?) -> Void)? {
    didSet {
      guard let move = onPointerMove else {
        pointer?.onContinuousHover = nil
        return
      }
      let handlers = pointer ?? PointerHandlers()
      handlers.onContinuousHover = { phase in
        switch phase {
        case .active(let point): move(point)
        case .ended: move(nil)
        }
      }
      pointer = handlers
    }
  }
  public var onTap: ((Input) -> Void)? { nil }
  public var onHover: ((Bool, Input) -> Void)? { nil }
  public private(set) var onPress: ((Bool, Input) -> Void)?
  public private(set) var onDrag: ((Input) -> Void)?

  private var pressOrigin = SIMD2<Float>.zero
  private var lastPoint = SIMD2<Float>.zero
  private var lastMiddlePoint = SIMD2<Float>.zero
  private var lastSecondaryPoint = SIMD2<Float>.zero
  private var lastFlightTime: Double?
  private var dragged = false
  private var panning = false
  private var togglingPick = false
  private var selectionModifiers: NSEvent.ModifierFlags?
  private var selectionCancelled = false
  private var boxing: Bool { selectionModifiers != nil && selectionModifiers?.contains(.option) == false && !manipulating }
  private var manipulating = false
  private var flying = false
  public private(set) var isNavigating = false
  /// How many presses in a row the last one was: 2 for a double click. Read it in `onSelection`, `onPick` or `onBeginManipulation`.
  public private(set) var clickCount = 1

  private func setNavigating(_ value: Bool) {
    guard value != self.isNavigating else { return }
    self.isNavigating = value
    self.onNavigatingChanged?(value)
  }

  /// Return nil to keep the prior frame while resources are prepared. The producer
  /// must request a redraw on the viewport thread once a frame can be submitted.
  public init(draw: @escaping (SIMD2<Int>) throws -> ViewportFrame?) {
    self.draw = draw
    super.init()
    self.onPress = { [weak self] down, input in self?.press(down, input: input) }
    self.onDrag = { [weak self] input in self?.drag(to: input.mousePosition) }
  }

  public func requestRedraw() {
    self.dirty = true
    self.requestOverlayRedraw()
  }

  /// Repaints the compositor using the cached frame when only the overlay has changed.
  public func requestOverlayRedraw() {
    self.context?.invalidate(.render)
  }

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
    context.registerHittableView(self)
  }

  public override func unmount(_ context: UIContext) {
    cancelSelection()
    self.endManipulation()
    self.setNavigating(false)
    context.unregisterHittableView(self)
    context.unregisterRenderableView(self)
    self.context = nil
    self.frame = nil
    self.dirty = true
    self.isPressed = false
    self.isHovered = false
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> SIMD2<Float> {
    simd_max(.zero, proposal.replacingUnspecified(with: SIMD2(320, 240)))
  }

  public override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> {
    self.hitSize = self.sizeThatFits(proposal)
    return self.hitSize
  }

  public override func getSize() -> SIMD2<Float> { self.hitSize }
  public override func calcPosition(_ position: SIMD2<Float>) { self.hitPosition = position }

  public func hitTest(_ point: SIMD2<Float>) -> Bool {
    let local = point - self.hitPosition
    return local.x >= 0 && local.y >= 0 && local.x < self.hitSize.x && local.y < self.hitSize.y
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    let size = self.hitSize * effect.scale
    guard effect.opacity > 0, size.min() > 0, size.x.isFinite, size.y.isFinite else { return }
    // Preserve the aspect ratio even when the view extends past the Metal texture size limit.
    let scale = min(renderer.pixelsPerPoint, 16384 / size.max())
    let pixels = SIMD2<Int>(simd_max(SIMD2(repeating: 1), (size * scale).rounded(.toNearestOrAwayFromZero)))
    if self.dirty || self.requestedSize != pixels {
      self.dirty = false
      self.requestedSize = pixels
      do {
        if let next = try self.draw(pixels) {
          let texture = next.texture
          guard texture.device.registryID == renderer.device.registryID, texture.textureType == .type2D,
                texture.usage.isEmpty || texture.usage.contains(.shaderRead) else {
            throw ViewportError.incompatibleTexture
          }
          self.frame = next
        }
      } catch {
        self.onError?(error)
      }
    }
    if let frame = self.frame {
      let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
      renderer.draw(image: frame.bitmap, at: origin, size: size, tint: SIMD4(1, 1, 1, effect.opacity))
      self.drawOverlay?(renderer, origin, self.hitSize, effect.scale, effect.opacity)
      if boxing && dragged {
        let start = origin + (simd_min(pressOrigin, lastPoint) - hitPosition) * effect.scale
        let extent = simd_max(simd_abs(lastPoint - pressOrigin), SIMD2(repeating: 1)) * effect.scale
        renderer.draw(roundedRect: start, size: extent, radii: .zero, color: .accent.withAlpha(0.15 * effect.opacity))
        renderer.draw(roundedRect: start, size: extent, radii: .zero, color: .accent.withAlpha(effect.opacity),
                      strokeWidth: 1.5 * effect.scale)
      }
    }
  }

  public func cancelSelection() {
    guard selectionModifiers != nil else { return }
    selectionModifiers = nil
    selectionCancelled = true
    requestOverlayRedraw()
  }

  private func press(_ down: Bool, input: Input) {
    let point = input.mousePosition
    if down {
      self.clickCount = max(1, input.clickCount)
      self.pressOrigin = point
      self.lastPoint = point
      self.dragged = false
      selectionCancelled = false
      selectionModifiers = allowsBoxSelection?() == true ? input.heldModifiers : nil
      self.panning = selectionModifiers == nil && input.shiftPressed
      self.togglingPick = input.commandPressed
      self.manipulating = !input.shiftPressed && !self.togglingPick
        && selectionModifiers?.contains(.option) != true
        && (self.onBeginManipulation?(point - self.hitPosition, self.hitSize) == true)
      return
    }
    defer {
      if boxing && dragged { requestOverlayRedraw() }
      selectionModifiers = nil
      self.endManipulation()
      if !self.flying { self.setNavigating(false) }
    }
    guard input.isWindowKey, !selectionCancelled else { return }
    self.drag(to: point)
    if let modifiers = selectionModifiers {
      if !dragged && input.isPointerInView && hitTest(point) {
        onSelection?(point - hitPosition, nil, modifiers)
      } else if boxing && dragged {
        onSelection?(pressOrigin - hitPosition, point - hitPosition, modifiers)
      }
      return
    }
    if !self.manipulating, !self.dragged, !self.panning, input.isPointerInView, self.hitTest(point) {
      let local = point - self.hitPosition
      if let pick = self.onPickModified {
        pick(local, self.hitSize, self.togglingPick)
      } else {
        self.onPick?(local, self.hitSize)
      }
    }
  }

  private func endManipulation() {
    guard self.manipulating else { return }
    self.manipulating = false
    self.onEndManipulation?()
  }

  private func drag(to point: SIMD2<Float>) {
    guard !selectionCancelled else { return }
    if !self.dragged {
      guard simd_distance_squared(point, self.pressOrigin) >= 9 else { return }
      self.dragged = true
    }
    let delta = point - self.lastPoint
    self.lastPoint = point
    guard delta != .zero else { return }
    if boxing {
      requestOverlayRedraw()
    } else if self.manipulating {
      self.onManipulate?(point - self.hitPosition)
    } else {
      self.setNavigating(true)
      (self.panning ? self.onPan : self.onOrbit)?(delta)
    }
  }

  package func beginMiddleDrag(at point: SIMD2<Float>) { self.lastMiddlePoint = point }

  package func moveMiddleDrag(to point: SIMD2<Float>) {
    let delta = point - self.lastMiddlePoint
    self.lastMiddlePoint = point
    if !self.manipulating, !boxing, delta != .zero { self.onPan?(delta) }
  }

  package func beginSecondaryDrag(at point: SIMD2<Float>) -> Bool {
    guard !self.manipulating, !boxing, self.onLook != nil || self.onFly != nil else { return false }
    self.lastSecondaryPoint = point
    self.lastFlightTime = nil
    self.flying = true
    self.setNavigating(true)
    return true
  }

  package func moveSecondaryDrag(to point: SIMD2<Float>) {
    let delta = point - self.lastSecondaryPoint
    self.lastSecondaryPoint = point
    if delta != .zero { self.onLook?(delta) }
  }

  package func endSecondaryDrag() {
    self.lastFlightTime = nil
    self.flying = false
    self.setNavigating(false)
  }

  private static let shortcutModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .function]

  package var takesKeyboardFromGestures: Bool { true }

  package func handleCanvasKey(_ press: KeyPress, captured: Bool, input: Input) -> Bool {
    if !captured, press.key == "f", press.phase == .down, press.modifiers.contains(.shift),
       press.modifiers.isDisjoint(with: Self.shortcutModifiers), self.focus(input) { return true }
    return self.handleCanvasKey(press, captured: captured)
  }

  package func handleSmartMagnify(_ input: Input) -> Bool { self.focus(input) }

  private func focus(_ input: Input) -> Bool {
    guard let focus = self.onFocusPoint, !self.manipulating, !boxing,
          input.isPointerInView, self.hitTest(input.mousePosition) else { return false }
    focus(input.mousePosition - self.hitPosition, self.hitSize)
    return true
  }

  package func handleCanvasKey(_ press: KeyPress, captured: Bool) -> Bool {
    if boxing, press.phase == .down, press.key == .escape {
      cancelSelection()
      return true
    }
    if !captured, press.phase == .down, let key = self.onKey, key(press) { return true }
    guard press.modifiers.intersection(Self.shortcutModifiers).isEmpty else { return false }
    if !captured, press.key == "f", press.phase == .down, let frame = self.onFrameSelection {
      frame()
      return true
    }
    guard captured, self.onFly != nil else { return false }
    switch press.keyCode {
    case .keyW, .keyA, .keyS, .keyD, .keyQ, .keyE: return true
    default: return false
    }
  }

  package func updateSecondaryDrag(_ input: Input, time: Double, allowsKeys: Bool) -> Bool {
    guard allowsKeys, let fly = self.onFly, input.heldModifiers.intersection(Self.shortcutModifiers).isEmpty else {
      self.lastFlightTime = nil
      return false
    }
    let held = input.keysPressed
    let local = SIMD3<Float>(
      (held.contains(.keyD) ? 1 : 0) - (held.contains(.keyA) ? 1 : 0),
      (held.contains(.keyE) ? 1 : 0) - (held.contains(.keyQ) ? 1 : 0),
      (held.contains(.keyW) ? 1 : 0) - (held.contains(.keyS) ? 1 : 0)
    )
    guard local != .zero else {
      self.lastFlightTime = nil
      return false
    }
    let previous = self.lastFlightTime
    self.lastFlightTime = time
    if let previous, time > previous {
      fly(local, Float(min(time - previous, 0.1)), input.heldModifiers.contains(.shift))
    }
    return true
  }

  package func handleScroll(_ input: Input) -> Bool {
    if self.manipulating || boxing { return true }
    if input.isPinching { self.setNavigating(true) }
    guard input.hasSwipe, let orbit = self.onOrbit else {
      return self.zoom(input.scrollDelta.y * 0.20 + input.magnification * 28, input)
    }
    // Momentum moves no finger: it is taken, so nothing around scrolls, and the view stands still.
    let delta = input.swipeDelta, held = input.swipeModifiers
    _ = self.zoom(input.magnification * 28, input)
    guard delta != .zero else { return true }
    self.setNavigating(true)
    if held.contains(.command) {
      _ = self.zoom(-delta.y * 0.20, input)
    } else if held.contains(.shift) {
      self.onPan?(delta)
    } else if held.contains(.option), let snap = self.onSnapOrbit {
      snap(delta)
    } else {
      orbit(delta)
    }
    return true
  }

  package func endGesture(_ input: Input) {
    // A press, a flight or the other gesture may still be moving the camera.
    if !input.isSwiping, !input.isPinching, !self.flying, !self.isPressed { self.setNavigating(false) }
  }

  private func zoom(_ amount: Float, _ input: Input) -> Bool {
    guard amount != 0 else { return false }
    if let zoom = self.onZoomAt {
      zoom(amount, input.mousePosition - self.hitPosition)
    } else if let zoom = self.onZoom {
      zoom(amount)
    } else {
      return false
    }
    return true
  }
}
