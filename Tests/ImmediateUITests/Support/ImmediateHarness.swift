import AppKit
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// Runs an immediate-mode frame closure headlessly, as `UIHarness` runs a retained tree: no
/// window, synthetic input, a fake clock, offscreen Metal. Each `step()` is one frame: update,
/// then draw into an offscreen texture if anything changed.
@MainActor
final class ImmediateHarness {
  let size: float2
  let pixelsPerPoint: Float
  let input = Input()
  let graphics = Graphics2D()
  let content: ImmediateContent
  var context: ImmediateContext { self.content.context }
  private let target: MTLTexture
  private(set) var now: Double = 0
  private(set) var frames = 0
  private(set) var renders = 0

  init(
    size: float2 = float2(320, 240), pixelsPerPoint: Float = 2, theme: Theme = .light, mode: ImmediateContent.Mode = .onDemand,
    _ frame: @escaping @Sendable (ImmediateContext) -> Void
  ) {
    self.size = size
    self.pixelsPerPoint = pixelsPerPoint
    self.content = ImmediateContent(mode: mode, frame: frame)
    self.target = Graphics2D.makeOffscreenTarget(size: size, pixelsPerPoint: pixelsPerPoint)
    self.input.windowSize = size
    let outside = float2(repeating: -1_000_000)
    self.input.mousePosition = outside
    self.input.prevMousePosition = outside
    ThemeStore.shared.appearanceOverride = theme.appearance
    self.content.clock = { [unowned self] in self.now }
    self.graphics.fitGrid(to: size)
    self.step()
  }

  /// One frame: advance the clock, update, draw if anything changed.
  func step(_ dt: Double = 1.0 / 60) {
    self.now += dt
    self.frames += 1
    self.content.update(size: self.size, input: self.input, graphics: self.graphics)
    if self.content.needsRender {
      self.renders += 1
      self.graphics.render(into: self.target, pixelsPerPoint: self.pixelsPerPoint) { _ in
        self.content.render(self.graphics)
      }
    }
    self.input.endFrame()
  }

  /// One frame's update and layout without drawing: what the allocation tests measure.
  func update(_ dt: Double = 1.0 / 60) {
    self.now += dt
    self.frames += 1
    self.content.update(size: self.size, input: self.input, graphics: self.graphics)
    self.input.endFrame()
  }

  func step(frames count: Int) {
    for _ in 0..<count { self.step() }
  }

  var isIdle: Bool { self.content.isIdle }

  // MARK: Pointer

  func move(to point: float2) {
    self.setMouse(point)
    self.step()
  }

  /// A press and a release at `point`, a frame each, as a real click arrives.
  func click(at point: float2) {
    self.setMouse(point)
    self.input.leftMousePressed = true
    self.input.leftMouseDown = true
    self.input.clickCount = 1
    self.step()
    self.input.leftMousePressed = false
    self.input.leftMouseUp = true
    self.step()
  }

  /// A right-button press and release at `point`, a frame each.
  func rightClick(at point: float2) {
    self.setMouse(point)
    self.input.rightMousePressed = true
    self.input.rightMouseDown = true
    self.step()
    self.input.rightMousePressed = false
    self.input.rightMouseUp = true
    self.step()
  }

  /// One key press, down, in one frame.
  func press(_ key: KeyEquivalent, characters: String = "", modifiers: NSEvent.ModifierFlags = []) {
    self.input.keyPresses = [KeyPress(key: key, characters: characters, modifiers: modifiers, phase: .down)]
    self.step()
    self.input.keyPresses = []
  }

  /// Taps the visible node labelled `label`; fails the test if there is none.
  func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    guard let node = self.context.node(labelled: label) else {
      XCTFail("No visible node labelled \"\(label)\"", file: file, line: line)
      return
    }
    self.click(at: node.center)
  }

  func scroll(by delta: float2, at point: float2) {
    self.setMouse(point)
    // As a trackpad reports it: points, with the wheel's lines a twelfth of them.
    self.input.scrollDelta = delta
    self.input.mouseScroll = delta / 12
    self.step()
  }

  private func setMouse(_ point: float2) {
    self.input.mouseDelta = point - self.input.prevMousePosition
    if self.input.mouseDelta == .zero { self.input.mouseDelta = float2(0, 0.001) }
    self.input.mousePosition = point
    self.input.prevMousePosition = point
    self.input.isPointerInView = point.x >= 0 && point.y >= 0 && point.x < self.size.x && point.y < self.size.y
  }

  // MARK: Reading

  /// The rect of the visible node labelled `label`.
  func rect(_ label: String) -> float4? {
    self.context.node(labelled: label)?.rect
  }

  func snapshot() -> CGImage {
    let pixels = self.graphics.readPixels(self.target)
    return makeImage(width: pixels.width, height: pixels.height, bgra: pixels.bgra)
  }

  func pixel(at point: float2) -> SIMD4<UInt8> {
    let pixels = self.graphics.readPixels(self.target)
    let x = min(pixels.width - 1, Int(point.x * self.pixelsPerPoint))
    let y = min(pixels.height - 1, Int(point.y * self.pixelsPerPoint))
    let i = (y * pixels.width + x) * 4
    return SIMD4(pixels.bgra[i + 2], pixels.bgra[i + 1], pixels.bgra[i], pixels.bgra[i + 3])
  }
}

import XCTest

/// A BGRA byte buffer as an opaque image.
func makeImage(width: Int, height: Int, bgra: [UInt8]) -> CGImage {
  let data = CFDataCreate(nil, bgra, bgra.count)!
  return CGImage(
    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
    provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
  )!
}
