import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Rounded clips (a clipping node with a corner radius or a capsule clips its subtree to that
/// shape), first and last baseline alignment in an hstack, and `divider(thickness:)`.
@MainActor
final class ImmediateClipBaselineTests: XCTestCase {
  nonisolated static let solid = """
    <svg xmlns="http://www.w3.org/2000/svg" width="40" height="40" viewBox="0 0 40 40">\
    <rect x="0" y="0" width="40" height="40" fill="#cc2222"/></svg>
    """

  private func isRed(_ p: SIMD4<UInt8>) -> Bool { p.x > 150 && p.y < 90 && p.z < 90 }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  // MARK: Rounded clips

  private static let clips: @Sendable (ImmediateContext) -> Void = { ui in
    let img = ui.loadImage(svg: solid)
    ui.zstack(.fill().background(.windowBackground)) {
      ui.vstack(.spacing(16).padding(16).fill().alignment(.topLeading)) {
        ui.box(.frame(width: 100, height: 60).cornerRadius(12).clipped().help("rounded")) {
          ui.image(img, mode: .stretch, .frame(width: 100, height: 60))
        }
        ui.box(.frame(width: 100, height: 40).capsule().clipped().help("capsule")) {
          ui.image(img, mode: .stretch, .frame(width: 100, height: 40))
        }
        ui.box(.frame(width: 100, height: 60).clipped().help("square")) {
          ui.image(img, mode: .stretch, .frame(width: 100, height: 60))
        }
        // A rounded clip inside a rectangular scroll clip.
        ui.scroll("scroll", .frame(width: 140, height: 70)) {
          ui.box(.frame(width: 100, height: 60).cornerRadius(20).clipped().help("nested")) {
            ui.image(img, mode: .stretch, .frame(width: 100, height: 60))
          }
        }
      }
    }
  }

  func testARoundedClipRoundsAnImageAndACapsuleRoundsItFully() {
    for theme in [Theme.light, Theme.dark] {
      let h = ImmediateHarness(size: float2(200, 300), theme: theme, Self.clips)
      h.step(frames: 2)
      for (label, radius) in [("rounded", 12), ("capsule", 20), ("nested", 20)] as [(String, Float)] {
        let r = h.rect(label)!
        XCTAssertTrue(self.isRed(h.pixel(at: float2(r.x + r.z * 0.5, r.y + r.w * 0.5))), "\(label) centre")
        XCTAssertFalse(self.isRed(h.pixel(at: float2(r.x + 1, r.y + 1))), "\(label): the top left corner is cut")
        XCTAssertFalse(self.isRed(h.pixel(at: float2(r.x + r.z - 2, r.y + r.w - 2))), "\(label): the bottom right corner is cut")
        // Along the edge, past the curve, the image shows.
        XCTAssertTrue(self.isRed(h.pixel(at: float2(r.x + radius + 4, r.y + 1))), "\(label): the straight edge shows")
      }
      let square = h.rect("square")!
      XCTAssertTrue(self.isRed(h.pixel(at: float2(square.x + 1, square.y + 1))), "a rectangular clip keeps its corners")
    }
  }

  func testRoundedClipsGolden() {
    for (theme, name) in [(Theme.light, "light"), (Theme.dark, "dark")] {
      let h = ImmediateHarness(size: float2(200, 300), theme: theme, Self.clips)
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "rounded-clips-\(name)", testCase: self)
    }
  }

  // MARK: Baselines

  private func baseline(_ font: TextFont, last: Bool = false) -> Float {
    let layout = layoutText(
      runs: [TextRunInput(string: "Title", style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: nil), maxSize: nil,
      keepsFirstLine: true
    )
    return (last ? layout.lines.last : layout.lines.first)!.baseline
  }

  func testTextsOfDifferentSizesShareTheirFirstBaseline() {
    let big = TextFont.system(size: 20), small = TextFont.system(size: 11)
    let h = ImmediateHarness(size: float2(300, 100)) { ui in
      let b = ui.font(big), s = ui.font(small)
      ui.hstack(.spacing(8).alignment(.firstTextBaseline)) {
        ui.text("Title", role: b)
        ui.text("Note", role: s)
      }
    }
    let t = h.rect("Title")!, n = h.rect("Note")!
    XCTAssertEqual(t.y + self.baseline(big), n.y + self.baseline(small), accuracy: 0.5)
    XCTAssertGreaterThan(n.y, t.y, "the small text sits lower than the top of the large one")
    // Centred, they would not line up.
    let c = ImmediateHarness(size: float2(300, 100)) { ui in
      ui.hstack(.spacing(8)) { ui.text("Title", role: ui.font(big)); ui.text("Note", role: ui.font(small)) }
    }
    XCTAssertGreaterThan(abs((c.rect("Title")!.y + self.baseline(big)) - (c.rect("Note")!.y + self.baseline(small))), 1)
  }

  func testAnHStackOnABaselineIsAsTallAsAboveAndBelow() {
    let big = TextFont.system(size: 20), small = TextFont.system(size: 11)
    let h = ImmediateHarness(size: float2(300, 100)) { ui in
      let b = ui.font(big), s = ui.font(small)
      ui.hstack(.alignment(.firstTextBaseline).help("row")) {
        ui.text("Title", role: b)
        ui.text("Note", role: s)
      }
    }
    let t = h.rect("Title")!, n = h.rect("Note")!, row = h.rect("row")!
    XCTAssertEqual(row.w, max(t.w, n.y + n.w - t.y), accuracy: 0.5)
    XCTAssertEqual(min(t.y, n.y), row.y, accuracy: 0.5)
  }

  func testANonTextChildAlignsItsBottomOnTheBaseline() {
    let big = TextFont.system(size: 20)
    let h = ImmediateHarness(size: float2(300, 100)) { ui in
      ui.hstack(.spacing(8).alignment(.firstTextBaseline)) {
        ui.text("Title", role: ui.font(big))
        ui.rect(.accent, .frame(width: 10, height: 10).help("swatch"))
      }
    }
    let t = h.rect("Title")!, r = h.rect("swatch")!
    XCTAssertEqual(r.y + r.w, t.y + self.baseline(big), accuracy: 0.5)
  }

  func testLastBaselineOfAWrappedTextLinesUpWithTheLastLine() {
    let font = TextFont.system(size: 13)
    let long = "one two three four five six seven eight nine ten"
    let h = ImmediateHarness(size: float2(300, 100)) { ui in
      let f = ui.font(font)
      ui.hstack(.spacing(8).alignment(.lastTextBaseline)) {
        ui.text(ImText(long), role: f, .frame(width: 80))
        ui.text("Tail", role: f)
      }
    }
    let wrapped = h.rect(long)!, tail = h.rect("Tail")!
    XCTAssertGreaterThan(wrapped.w, tail.w * 1.5, "the first wraps onto lines")
    XCTAssertEqual(wrapped.y + wrapped.w, tail.y + tail.w, accuracy: 1.0, "the bottoms of the last lines meet")
  }

  // MARK: Divider

  func testDividerThickness() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.vstack(.frame(width: 100).alignment(.topLeading)) {
        ui.divider(thickness: 3, .help("across"))
        ui.divider(.help("hairline"))
      }
      ui.hstack(.frame(height: 40).offset(y: 60)) {
        ui.divider(thickness: 3, .help("down"))
      }
    }
    XCTAssertEqual(h.rect("across")!.w, 3, accuracy: 0.01)
    XCTAssertEqual(h.rect("across")!.z, 100, accuracy: 0.01)
    XCTAssertEqual(h.rect("hairline")!.w, 1, accuracy: 0.01)
    XCTAssertEqual(h.rect("down")!.z, 3, accuracy: 0.01)
  }

  // MARK: Budget

  /// Release only: rounded clips and baseline stacks allocate nothing in a steady frame.
  func testRoundedClipsAndBaselineStacksAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let h = ImmediateHarness(size: float2(320, 400), mode: .continuous) { ui in
      let img = ui.loadImage(svg: Self.solid)
      ui.vstack(.padding(8).spacing(6).fill()) {
        for i in 0..<20 {
          ui.id(index: i) {
            ui.hstack(.spacing(8).alignment(.firstTextBaseline)) {
              ui.text("Title", role: .title)
              ui.text("Note", role: .footnote)
              ui.box(.frame(width: 30, height: 20).cornerRadius(6).clipped()) {
                ui.image(img, mode: .stretch, .frame(width: 30, height: 20))
              }
              ui.box(.frame(width: 30, height: 20).capsule().clipped()) {
                ui.image(img, mode: .stretch, .frame(width: 30, height: 20))
              }
            }
          }
        }
      }
    }
    h.step(frames: 10)
    let growths = ColumnStats.growths
    let graphics = h.graphics, input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
    }) else { throw XCTSkip("the malloc zone can't be wrapped here") }
    XCTAssertEqual(count, 0, "a steady frame allocates nothing")
    XCTAssertEqual(ColumnStats.growths, growths)
  }
}
