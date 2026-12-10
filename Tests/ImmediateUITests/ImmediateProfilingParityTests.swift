import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib

/// The retained `FrameStrip`, `TimelineTrack` and `FlameGraph` and the immediate `ui.frameStrip`,
/// `ui.timelineTrack` and `ui.flameGraph` draw with one engine each, so given the same data and
/// size they produce the same image. Each is rendered offscreen by its own UI, in the light
/// theme, and the widget's rect compared.
@MainActor
final class ImmediateProfilingParityTests: XCTestCase {
  private let size = float2(520, 200)
  private let pixelsPerPoint: Float = 2

  /// RGBA bytes, rows top to bottom.
  private struct Pixels {
    var bytes: [UInt8]
    var width: Int
  }

  /// `view`, `width` wide, laid out by the retained UI at (16, 16) in a window; and the rect it took.
  private func retained(_ view: ProfilingView, width: Float, height: Float? = nil) -> (Pixels, float4) {
    let context = UIContext()
    let root = Frame(float2())
    root.mounted = true
    var now = 0.0
    context.clock = { now }
    context.resizeHitGrid(for: self.size)
    context.setTheme(.light)
    let sized: UIElement = height.map { view.frame(width: width, height: $0) } ?? view.frame(width: width)
    root.setChild(sized.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.windowBackground), context)
    let graphics = Graphics2D()
    graphics.fitGrid(to: self.size)
    let target = Graphics2D.makeOffscreenTarget(size: self.size, pixelsPerPoint: self.pixelsPerPoint)
    let input = Input()
    input.windowSize = self.size
    input.mousePosition = float2(repeating: -1_000_000)
    for _ in 0..<3 {
      now += 1.0 / 60
      context.update(root: root, size: self.size, input: input, graphics: graphics)
      if context.needsRender {
        graphics.render(into: target, pixelsPerPoint: self.pixelsPerPoint) { _ in context.render(root: root, graphics) }
      }
      input.endFrame()
    }
    let read = graphics.readPixels(target)
    var bytes = read.bgra
    for i in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(i, i + 2) }
    return (Pixels(bytes: bytes, width: read.width), float4(view.hitPosition.x, view.hitPosition.y, view.hitSize.x, view.hitSize.y))
  }

  private func immediate(_ widget: @escaping @Sendable (ImmediateContext) -> Void) -> Pixels {
    let h = ImmediateHarness(size: self.size, pixelsPerPoint: self.pixelsPerPoint, theme: .light) { ui in
      ui.zstack(.fill().background(.windowBackground)) {
        ui.vstack(.padding(16).fill().alignment(.topLeading)) { widget(ui) }
      }
    }
    h.step(frames: 3)
    let image = h.snapshot()
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let space = CGColorSpaceCreateDeviceRGB()
    bytes.withUnsafeMutableBytes { buffer in
      let bitmap = CGContext(
        data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      bitmap?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return Pixels(bytes: bytes, width: image.width)
  }

  /// The share of the pixels in `rect` (points) whose channels differ by more than `tolerance`.
  private func difference(_ a: Pixels, _ b: Pixels, in rect: float4, tolerance: Int = 6) -> Double {
    let x0 = Int(rect.x * self.pixelsPerPoint), y0 = Int(rect.y * self.pixelsPerPoint)
    let w = Int(rect.z * self.pixelsPerPoint), h = Int(rect.w * self.pixelsPerPoint)
    var differing = 0
    for y in y0..<(y0 + h) {
      for x in x0..<(x0 + w) {
        let i = (y * a.width + x) * 4, j = (y * b.width + x) * 4
        for c in 0..<3 where abs(Int(a.bytes[i + c]) - Int(b.bytes[j + c])) > tolerance {
          differing += 1
          break
        }
      }
    }
    return Double(differing) / Double(max(w * h, 1))
  }

  /// How many pixels in `rect` differ from the one in its corner: that something was drawn.
  private func ink(_ a: Pixels, in rect: float4) -> Int {
    let x0 = Int(rect.x * self.pixelsPerPoint), y0 = Int(rect.y * self.pixelsPerPoint)
    let w = Int(rect.z * self.pixelsPerPoint), h = Int(rect.w * self.pixelsPerPoint)
    let corner = (y0 * a.width + x0) * 4
    var count = 0
    for y in y0..<(y0 + h) {
      for x in x0..<(x0 + w) {
        let i = (y * a.width + x) * 4
        if abs(Int(a.bytes[i]) - Int(a.bytes[corner])) > 12 || abs(Int(a.bytes[i + 1]) - Int(a.bytes[corner + 1])) > 12 { count += 1 }
      }
    }
    return count
  }

  func testFrameStripLooksTheSameInBothUIs() {
    let data = ProfilingSampleData.frames, hues = ProfilingSampleData.phaseHues
    let strip = FrameStrip(
      phases: data.phases, phaseCount: 7, kinds: data.kinds, hues: hues, first: 3, selected: 20, range: 40..<46, maxMilliseconds: 20)
    let (r, rect) = self.retained(strip, width: 480, height: 80)
    XCTAssertEqual(rect.w, 80)
    let i = self.immediate { ui in
      ui.frameStrip(
        "Frames", phases: data.phases, phaseCount: 7, kinds: data.kinds, hues: hues, first: 3, selected: 20, range: 40..<46,
        maxMilliseconds: 20, height: 80, .frame(width: 480))
    }
    XCTAssertGreaterThan(self.ink(r, in: rect), 500, "something was drawn")
    XCTAssertGreaterThan(self.ink(i, in: rect), 500)
    XCTAssertLessThan(self.difference(r, i, in: rect), 0.003)
  }

  func testTimelineTrackLooksTheSameInBothUIs() {
    let zones = ProfilingSampleData.track
    let (r, rect) = self.retained(TimelineTrack(zones: zones, selected: 4).visible(start: 0, end: 24), width: 480)
    let i = self.immediate { ui in
      ui.timelineTrack("Main thread", zones: zones, visibleStart: 0, visibleEnd: 24, selected: 4, .frame(width: 480))
    }
    XCTAssertGreaterThan(rect.w, 40)
    XCTAssertGreaterThan(self.ink(r, in: rect), 500, "something was drawn")
    XCTAssertGreaterThan(self.ink(i, in: rect), 500)
    XCTAssertLessThan(self.difference(r, i, in: rect), 0.003)
  }

  func testFlameGraphLooksTheSameInBothUIs() {
    let nodes = ProfilingSampleData.flame
    let (r, rect) = self.retained(FlameGraph(nodes: nodes, selected: 5), width: 480)
    let i = self.immediate { ui in
      ui.flameGraph("Flame", nodes: nodes, selected: 5, .frame(width: 480))
    }
    XCTAssertGreaterThan(rect.w, 40)
    XCTAssertGreaterThan(self.ink(r, in: rect), 500, "something was drawn")
    XCTAssertGreaterThan(self.ink(i, in: rect), 500)
    XCTAssertLessThan(self.difference(r, i, in: rect), 0.003)
  }
}
