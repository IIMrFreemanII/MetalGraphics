import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// `render` skips a subtree that misses its clip, unless something in it may draw outside its
/// rect or must be walked: the picture is the one drawn without the skip.
@MainActor
final class ImmediateCullTests: XCTestCase {
  private struct Options: Sendable {
    var shadowRow = -1
    var disabledRow = -1
    var popoverRow = -1
    var wideTextRow = -1
  }

  private nonisolated static let rows = 500

  private func harness(_ o: Options = Options(), culls: Bool = true) -> ImmediateHarness {
    let h = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.fill().padding(8).spacing(8).alignment(.topLeading)) {
        ui.scroll("list", .frame(width: 280, height: 120).background(.controlBackground)) {
          ui.vstack(.alignment(.leading)) {
            for i in 0..<Self.rows {
              ui.id(index: i) {
                var style = Style.frame(width: 260, height: 20)
                if i == o.shadowRow { style = style.background(.green).shadow(color: float4(0, 0, 0, 1), radius: 4, y: -60) }
                if i == o.disabledRow { style = style.disabled() }
                ui.hstack(style) {
                  ui.text(i == o.wideTextRow ? "A row with a very long text that runs past the end of its box \(i)" : "Row \(i)", lineLimit: 1)
                  if i == o.popoverRow {
                    ui.popover("p", isPresented: true, placement: .center, onDismiss: {}) { ui.text("Popped") }
                  }
                }
              }
            }
          }
        }
        ui.text("After the list", .padding(4).disabled())
        ui.box(.frame(width: 100, height: 30).background(.blue).clipped()) { ui.text("Clipped") }
        ui.text("The end")
      }
    }
    h.context.cullsOffscreen = culls
    h.context.invalidateRender()
    h.step()
    return h
  }

  private func pixels(_ h: ImmediateHarness) -> [UInt8] {
    let image = h.snapshot()
    guard let data = image.dataProvider?.data else { return [] }
    return Array(CFDataGetBytePtr(data).map { UnsafeBufferPointer(start: $0, count: CFDataGetLength(data)) } ?? UnsafeBufferPointer(start: nil, count: 0))
  }

  func testAScrollOf500RowsDrawsOnlyTheRowsInView() {
    let h = harness()
    let n = h.context.nodes.count
    XCTAssertGreaterThan(n, 1000)
    let culled = h.context.culledNodes
    // About six rows of 500 are in view: what is drawn is the rest of the window plus those.
    let drawn = n - culled
    XCTAssertLessThan(drawn, 120, "drew \(drawn) of \(n) nodes")
    XCTAssertGreaterThan(culled, n * 9 / 10)
    // Without the skip it draws every node.
    let all = harness(culls: false)
    XCTAssertEqual(all.context.culledNodes, 0)
  }

  func testTheSkipDrawsTheSamePicture() {
    let o = Options(shadowRow: 7, disabledRow: 300, popoverRow: 450, wideTextRow: 8)
    let culled = harness(o, culls: true)
    let full = harness(o, culls: false)
    XCTAssertGreaterThan(culled.context.culledNodes, 0)
    let a = pixels(culled), b = pixels(full)
    XCTAssertFalse(a.isEmpty)
    XCTAssertEqual(a.count, b.count)
    XCTAssertTrue(a == b, "the culled frame differs from the full one")
  }

  func testAShadowJustOutsideTheClipStillDraws() {
    let plain = harness(Options(), culls: true)
    let shadowed = harness(Options(shadowRow: 7), culls: true)
    // Row 7 sits below the 120-point viewport (rows 0...5 are in view); its shadow, thrown 60
    // points up, lands inside it.
    let nodes = shadowed.context.nodes
    var row = -1
    for i in 0..<nodes.count where nodes.kind[i] == .hstack && nodes.effect[i] >= 0 { row = i; break }
    XCTAssertGreaterThan(row, 0, "the shadowed row has an effect")
    XCTAssertTrue(nodes.flags[row].contains(.escapes))
    XCTAssertNotEqual(pixels(plain), pixels(shadowed), "the shadow shows in the view")
    let r = nodes.rect[row]
    XCTAssertGreaterThan(r.y, 8 + 120 - 1, "the row itself is outside the clip")
  }

  func testWhatMustBeWalkedIsNotSkipped() {
    let h = harness(Options(popoverRow: 450))
    let nodes = h.context.nodes
    var popover = -1
    for i in 0..<nodes.count where nodes.flags[i].contains(.overlay) { popover = i }
    XCTAssertGreaterThan(popover, 0)
    var p = Int(nodes.parent[popover])
    while p >= 0 {
      XCTAssertTrue(nodes.flags[p].contains(.holdsDrawing), "ancestor \(p) of the overlay keeps drawing")
      p = Int(nodes.parent[p])
    }
  }
}
