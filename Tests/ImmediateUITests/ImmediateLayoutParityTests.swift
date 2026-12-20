import simd
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib

/// The same screens laid out by both UIs must come out with the same rects (within half a point):
/// the benchmark compares the two only if they build the same thing.
@MainActor
final class ImmediateLayoutParityTests: XCTestCase {
  /// Lays out `tree` the retained way, in a window of `size`, and returns it.
  private func retained(_ size: float2, _ tree: () -> UIElement) -> Frame {
    let context = UIContext()
    let root = Frame(float2())
    root.mounted = true
    context.resizeHitGrid(for: size)
    root.setChild(tree(), context)
    let graphics = Graphics2D()
    context.update(root: root, size: size, input: Input(), graphics: graphics)
    context.update(root: root, size: size, input: Input(), graphics: graphics)
    self.context = context
    return root
  }
  private var context: UIContext?

  private func all<T: UIElement>(_ type: T.Type, in root: UIElement) -> [T] {
    var found: [T] = []
    func visit(_ e: UIElement) {
      if let match = e as? T { found.append(match) }
      e.forEachChild(visit)
    }
    visit(root)
    return found
  }

  private func rect(_ e: Text) -> float4 { float4(e.position.x, e.position.y, e.size.x, e.size.y) }
  private func rect(_ e: Rectangle) -> float4 { float4(e.position.x, e.position.y, e.size.x, e.size.y) }

  private func assertClose(_ a: float4?, _ b: float4, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    guard let a else { return XCTFail("\(what): missing in the immediate layout", file: file, line: line) }
    let d = simd.abs(a - b)
    XCTAssertLessThan(max(max(d.x, d.y), max(d.z, d.w)), 0.51, "\(what): immediate \(a), retained \(b)", file: file, line: line)
  }

  func testRowsOfASwatchAndTwoTexts() {
    let size = float2(480, 300)
    let rows = (0..<6).map { ("Row \($0)", "detail \($0 * 7)") }
    let font = TextFont.system(size: 13)
    func row(_ i: Int) -> UIElement {
      HStack(spacing: 8) {
        Rectangle(.accent).frame(width: 12, height: 12)
        Text(rows[i].0).font(font).frame(width: 120, alignment: .leading)
        Text(rows[i].1).font(font)
      }.frame(height: 22)
    }
    let tree = retained(size) {
      VStack(alignment: .leading, spacing: 0) {
        row(0); row(1); row(2); row(3); row(4); row(5)
      }
      .padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    let h = ImmediateHarness(size: size) { ui in
      let role = ui.font(font)
      ui.vstack(.alignment(.topLeading).padding(16).fill()) {
        for (i, row) in rows.enumerated() {
          ui.id(index: i) {
            ui.hstack(.frame(height: 22).spacing(8)) {
              ui.rect(.accent, .frame(width: 12, height: 12).help("swatch \(i)"))
              ui.text(ImText(row.0), role: role, .frame(width: 120, alignment: .leading))
              ui.text(ImText(row.1), role: role)
            }
          }
        }
      }
    }
    let texts = all(Text.self, in: tree)
    let swatches = all(Rectangle.self, in: tree)
    XCTAssertEqual(texts.count, 12)
    for (i, row) in rows.enumerated() {
      let title = texts.first { $0.text == row.0 }!
      let detail = texts.first { $0.text == row.1 }!
      // The immediate title node is the 120-wide frame; its text sits at the frame's leading
      // edge, centred down it, as the retained text does.
      let node = h.rect(row.0)!
      let text = rect(title)
      assertClose(float4(node.x, node.y + (node.w - text.w) * 0.5, 120, text.w), float4(text.x, text.y, 120, text.w), "title \(i)")
      assertClose(h.rect(row.1), rect(detail), "detail \(i)")
      assertClose(h.rect("swatch \(i)"), rect(swatches[i]), "swatch \(i)")
    }
  }

  /// `wrapStack` breaks lines where `WrapStack` does, and places each child on its line the same
  /// way, leading and centred, with a child wider than a line narrowed to it.
  func testWrapStackBreaksAndAlignsLikeTheRetainedOne() {
    let size = float2(400, 300)
    let widths: [Float] = [60, 90, 40, 120, 70, 50, 250, 30]
    let heights: [Float] = [20, 24, 20, 28, 20, 22, 20, 20]
    for alignment in [Alignment.topLeading, .top, .bottomTrailing] {
      let tree = retained(size) {
        WrapStack(alignment: alignment, spacing: 6, lineSpacing: 10) {
          return widths.indices.map { i in Rectangle(.accent).frame(width: widths[i], height: heights[i]) }
        }
        .frame(width: 240, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
      let h = ImmediateHarness(size: size) { ui in
        ui.vstack(.alignment(.topLeading).fill()) {
          ui.box(.frame(width: 240, alignment: .topLeading)) {
            ui.wrapStack(spacing: 6, lineSpacing: 10, alignment: alignment) {
              for i in widths.indices {
                ui.id(index: i) { ui.rect(.accent, .frame(width: widths[i], height: heights[i]).help("chip \(i)")) }
              }
            }
          }
        }
      }
      let rects = all(Rectangle.self, in: tree)
      XCTAssertEqual(rects.count, widths.count)
      for i in widths.indices {
        assertClose(h.rect("chip \(i)"), rect(rects[i]), "chip \(i), \(alignment)")
      }
      XCTAssertEqual(all(WrapStack.self, in: tree).first?.lineCount, 5)
    }
  }

  func testSpacerAndFixedFramesInNestedStacks() {
    let size = float2(400, 200)
    let tree = retained(size) {
      VStack(spacing: 10) {
        HStack(spacing: 0) {
          Rectangle(.red).frame(width: 40, height: 20)
          Spacer()
          Rectangle(.blue).frame(width: 60, height: 20)
        }
        HStack(spacing: 6) {
          Rectangle(.green).frame(width: 30, height: 30)
          Rectangle(.green).frame(width: 50, height: 10)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    let h = ImmediateHarness(size: size) { ui in
      // A retained VStack centres its children and its frame pins it top leading; an immediate
      // node has one alignment for both: centred across, at the top.
      ui.vstack(.alignment(.top).padding(12).fill().spacing(10)) {
        ui.hstack(.frame(maxWidth: .infinity)) {
          ui.rect(.red, .frame(width: 40, height: 20).help("red"))
          ui.spacer()
          ui.rect(.blue, .frame(width: 60, height: 20).help("blue"))
        }
        ui.hstack(.spacing(6)) {
          ui.rect(.green, .frame(width: 30, height: 30).help("green"))
          ui.rect(.green, .frame(width: 50, height: 10).help("wide"))
        }
      }
    }
    let rects = all(Rectangle.self, in: tree)
    XCTAssertEqual(rects.count, 4)
    assertClose(h.rect("red"), rect(rects[0]), "red")
    assertClose(h.rect("blue"), rect(rects[1]), "blue")
    assertClose(h.rect("green"), rect(rects[2]), "green")
    assertClose(h.rect("wide"), rect(rects[3]), "wide")
  }

  func testFirstBaselineRowsMatchTheRetainedOnes() {
    let size = float2(400, 120)
    let big = TextFont.system(size: 20), small = TextFont.system(size: 11)
    let tree = retained(size) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("Title").font(big)
        Text("Note").font(small)
        Rectangle(.red).frame(width: 10, height: 10)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    let h = ImmediateHarness(size: size) { ui in
      let b = ui.font(big), s = ui.font(small)
      ui.hstack(.alignment(.topLeading).fill()) {
        ui.hstack(.spacing(8).alignment(.firstTextBaseline)) {
          ui.text("Title", role: b)
          ui.text("Note", role: s)
          ui.rect(.red, .frame(width: 10, height: 10).help("swatch"))
        }
      }
    }
    let texts = all(Text.self, in: tree)
    XCTAssertEqual(texts.count, 2)
    assertClose(h.rect("Title"), rect(texts[0]), "title")
    assertClose(h.rect("Note"), rect(texts[1]), "note")
    assertClose(h.rect("swatch"), rect(all(Rectangle.self, in: tree)[0]), "swatch")
  }
}
