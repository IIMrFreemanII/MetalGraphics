@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// A `Text` that did not change since last frame copies last frame's glyphs instead of building
/// them again (`Graphics2D.draw(textLayout:…stamp:)`). Same pixels as building, and anything
/// that changes what the glyphs are builds them.
@MainActor
final class TextReplayTests: XCTestCase {
  /// The tests' labels are short: replay them all, as the default does only from 16 glyphs on.
  override func setUp() {
    super.setUp()
    Graphics2D.replayMinGlyphs = 0
  }

  override func tearDown() {
    Graphics2D.replaysText = true
    Graphics2D.replayMinGlyphs = 16
    super.tearDown()
  }

  /// `columns` columns of `rows` labels in a colour of their own, so a theme change leaves them be.
  private func labels(columns: Int, rows: Int) -> UIElement {
    let outer = HStack(alignment: .top)
    outer.applyContent((0..<columns).map { c in
      let column = VStack(alignment: .leading)
      column.applyContent((0..<rows).map { r in
        Text("label \(c)-\(r)").font(.system(size: 8)).foregroundColor(.red)
      })
      return column
    })
    return outer
  }

  /// Two frames: the first stamps every text, the second replays them.
  private func warm(_ h: UIHarness) {
    for _ in 0..<2 {
      h.context.invalidate()
      h.step()
    }
  }

  // MARK: - Same pixels

  private func frames(replaying: Bool) -> (pixels: [[UInt8]], replays: Int) {
    Graphics2D.replaysText = replaying
    let mover = EffectElement { Rectangle(.blue).frame(width: 30, height: 30) }
    let h = UIHarness(size: float2(600, 400)) {
      ZStack {
        self.labels(columns: 10, rows: 20)
        mover
      }
    }
    var pixels: [[UInt8]] = []
    for i in 0..<30 {
      mover.offset = float2(Float(i) * 7, Float(i) * 3)
      h.context.invalidate()
      h.step()
      pixels.append(h.targetPixels())
    }
    return (pixels, h.graphics.textReplays)
  }

  func testReplayDrawsTheSamePixelsAsBuilding() {
    let built = self.frames(replaying: false)
    let copied = self.frames(replaying: true)
    XCTAssertEqual(built.replays, 0)
    XCTAssertGreaterThan(copied.replays, 200 * 25, "200 labels, replayed from the second frame on")
    for i in built.pixels.indices {
      XCTAssertTrue(built.pixels[i] == copied.pixels[i], "frame \(i) differs")
    }
  }

  // MARK: - What changes the glyphs builds them

  /// Replays in the frame `change` causes, with five other labels around `target`.
  private func replaysAfter(_ change: (Text, EffectElement, UIHarness) -> Void) -> Int {
    Graphics2D.replaysText = true
    let target = Text("target").font(.system(size: 12)).foregroundColor(.green)
    let effect = EffectElement { target.frame(width: 200, height: 40) }
    let h = UIHarness(size: float2(300, 200)) {
      VStack {
        effect
        self.labels(columns: 1, rows: 5)
      }
    }
    self.warm(h)
    let before = h.graphics.textReplays
    change(target, effect, h)
    h.step()
    return h.graphics.textReplays - before
  }

  func testAnUnchangedFrameReplaysEverything() {
    XCTAssertEqual(self.replaysAfter { _, _, h in h.context.invalidate() }, 6)
  }

  func testAChangedColourIsBuilt() {
    XCTAssertEqual(self.replaysAfter { t, _, h in t.setForegroundColor(.blue, h.context) }, 5)
  }

  func testChangedTextIsBuilt() {
    XCTAssertEqual(self.replaysAfter { t, _, h in t.setText("another", h.context) }, 5)
  }

  func testAMovedLabelIsBuilt() {
    XCTAssertEqual(self.replaysAfter { _, e, h in e.offset = float2(3, 5); h.context.invalidate() }, 5)
  }

  func testAChangedOpacityIsBuilt() {
    XCTAssertEqual(self.replaysAfter { _, e, h in e.opacity = 0.5; h.context.invalidate() }, 5)
  }

  func testAChangedScaleIsBuilt() {
    XCTAssertEqual(self.replaysAfter { _, e, h in e.scale = 1.5; h.context.invalidate() }, 5)
  }

  func testAChangedFontSizeIsBuilt() {
    XCTAssertEqual(self.replaysAfter { t, _, h in t.setFont(.system(size: 20), h.context) }, 5)
  }

  func testAThemeChangeBuildsWhatTheThemeColours() {
    Graphics2D.replaysText = true
    let role = Text("role").font(.system(size: 12))
    let h = UIHarness(size: float2(300, 200)) {
      VStack {
        role
        self.labels(columns: 1, rows: 5)
      }
    }
    self.warm(h)
    let before = h.graphics.textReplays
    h.context.setTheme(.dark)
    h.step()
    h.context.setTheme(.light)
    XCTAssertEqual(h.graphics.textReplays - before, 5, "the five red ones; the role-coloured label is built")
  }

  // MARK: - Shadows and blur

  func testShadowedAndBlurredTextsAreNeverReplayed() {
    Graphics2D.replaysText = true
    let h = UIHarness(size: float2(300, 200)) {
      VStack {
        Text("shadowed").shadow(radius: 4)
        Text("blurred").blur(radius: 2)
        Text("plain")
      }
    }
    self.warm(h)
    let before = h.graphics.textReplays
    h.context.invalidate()
    h.step()
    XCTAssertEqual(h.graphics.textReplays - before, 1, "only the plain one")
  }

  // MARK: - Short texts

  func testShortTextsAreBuiltAndLongOnesReplayed() {
    Graphics2D.replayMinGlyphs = 16
    let h = UIHarness(size: float2(600, 200)) {
      VStack {
        Text("short")
        Text("a label long enough to be copied")
      }
    }
    self.warm(h)
    let before = h.graphics.textReplays
    h.context.invalidate()
    h.step()
    XCTAssertEqual(h.graphics.textReplays - before, 1, "only the long one")
  }
}
