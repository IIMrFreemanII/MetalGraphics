import Foundation
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

// The rail tab style (icons in a 40 pt column, collapsing to it), kinds with no bar, and the
// theme icons they came with. Driven headlessly: a DockArea over a space with a rail group
// beside a pill group.

private func makeKinds(showsBar: Bool = true) -> [DockPanelKind] {
  func kind(_ id: String, _ icon: ThemeIcon?) -> DockPanelKind {
    let tabIcon: (@Sendable (String) -> (ThemeIcon, float4)?)? = icon.map { icon in
      { @Sendable (_: String) -> (ThemeIcon, float4)? in (icon, float4.secondaryLabel) }
    }
    return DockPanelKind(id, title: id.uppercased(), tabStyle: .rail, tabIcon: tabIcon) { _ in Rectangle(.card).padding(6) }
  }
  return [
    kind("outliner", .layers), kind("inspector", .inspector), kind("lights", .sun), kind("letters", nil),
    DockPanelKind("view", title: "View") { _ in Rectangle(.contentBackground) },
    DockPanelKind("plain", title: "Plain", showsBar: showsBar) { _ in Rectangle(.contentBackground) },
  ]
}

/// main: a row of a rail group [outliner, inspector, lights] and a group [view], 30 / 70.
private func makeSpace() -> DockSpace {
  DockSpace(name: "rail-test", kinds: makeKinds(), persists: false) {
    var layout = DockLayout()
    for (id, kind) in [("o", "outliner"), ("i", "inspector"), ("l", "lights"), ("v", "view"), ("p", "plain")] {
      layout.addPanel(kind: kind, title: id.uppercased(), id: id)
    }
    layout.hosts = [DockHost(id: "main", root: .row([.group(["o", "i", "l"]), .group(["v"])], fractions: [0.3, 0.7]))]
    return layout
  }
}

@MainActor
final class DockRailTests: XCTestCase {
  private func harness(_ space: DockSpace, size: float2 = float2(600, 300)) -> UIHarness {
    UIHarness(size: size) { DockArea(space, host: "main") }
  }

  private func group(holding panel: String, in h: UIHarness) -> DockTabsView {
    h.all(DockTabsView.self).first { $0.panels.contains(panel) && $0.mounted }!
  }

  private func item(_ panel: String, in h: UIHarness) -> DockRailItem {
    h.all(DockRailItem.self).first { $0.panel == panel && $0.mounted }!
  }

  private func content(_ panel: String, in h: UIHarness) -> DockPanelHost {
    h.all(DockPanelHost.self).first { $0.panel.id == panel && $0.mounted }!
  }

  private func center(of item: DockRailItem) -> float2 {
    item.position + item.getSize() * 0.5
  }

  // MARK: - The rail

  func testTheRailIsA40PointColumnOfTilesWithTheContentBesideIt() {
    let h = self.harness(makeSpace())
    let rail = self.group(holding: "o", in: h)
    let origin = rail.rect.min
    XCTAssertEqual(rail.barRect.max.x - rail.barRect.min.x, RailMetrics.width)
    XCTAssertEqual(RailMetrics.width, 40)
    for (index, panel) in ["o", "i", "l"].enumerated() {
      let item = self.item(panel, in: h)
      XCTAssertEqual(item.getSize(), float2(28, 28), "\(panel)")
      // Centred in the 40 pt column; the first at y 8, then every 32.
      XCTAssertEqual(item.position.x - origin.x, 6, "\(panel)")
      XCTAssertEqual(item.position.y - origin.y, [8, 40, 72][index], "\(panel)")
    }
    // The shown panel starts after the column and its hairline, the whole height: no bar over it.
    let shown = self.content("o", in: h)
    XCTAssertEqual(shown.clipRect?.min, origin + float2(40.5, 0))
    XCTAssertEqual(shown.getSize(), float2(rail.size.x - 40.5, rail.size.y))
    // The pill group beside it is unchanged: a 30 pt bar.
    let view = self.group(holding: "v", in: h)
    XCTAssertEqual(view.barRect.max.y - view.barRect.min.y, 30)
  }

  func testClickingATabThatIsNotShownShowsIt() {
    let space = makeSpace()
    let h = self.harness(space)
    h.click(at: self.center(of: self.item("i", in: h)))
    h.settle()
    XCTAssertEqual(space.layout.tabs(holding: "i")?.selected, "i")
    XCTAssertFalse(space.isCollapsed(group: space.group(containing: "i")!))
    XCTAssertTrue(self.item("i", in: h).isSelected)
    XCTAssertFalse(self.item("o", in: h).isSelected)
    XCTAssertEqual(self.content("i", in: h).clipRect?.min.x, self.group(holding: "i", in: h).rect.min.x + 40.5)
  }

  func testClickingTheShownTabCollapsesTheGroupToItsColumnAndAgainRestoresIt() {
    let space = makeSpace()
    let h = self.harness(space)
    let rail = self.group(holding: "o", in: h)
    let view = self.group(holding: "v", in: h)
    let before = (rail.size.x, view.size.x)
    guard case .split(let row) = space.layout.host("main")?.root else { return XCTFail() }
    let fractions = row.fractions
    let id = space.group(containing: "o")!

    h.click(at: self.center(of: self.item("o", in: h)))
    h.settle()
    XCTAssertTrue(space.isCollapsed(group: id))
    XCTAssertEqual(rail.size.x, 40)
    XCTAssertEqual(view.size.x, 600 - DockMetrics.gap - 40)
    XCTAssertEqual(view.rect.min.x, 40 + DockMetrics.gap)
    // Its content is folded away but kept: mounted, not shown.
    let shown = self.content("o", in: h)
    XCTAssertTrue(shown.isHidden)
    XCTAssertTrue(shown.mounted)
    // The stored fractions stay what they were.
    guard case .split(let folded) = space.layout.host("main")?.root else { return XCTFail() }
    XCTAssertEqual(folded.fractions, fractions)

    h.click(at: self.center(of: self.item("o", in: h)))
    h.settle()
    XCTAssertFalse(space.isCollapsed(group: id))
    XCTAssertEqual(rail.size.x, before.0)
    XCTAssertEqual(view.size.x, before.1)
    XCTAssertFalse(shown.isHidden)
  }

  func testClickingAnotherTabOfACollapsedGroupOpensItOnThatTab() {
    let space = makeSpace()
    let h = self.harness(space)
    let id = space.group(containing: "o")!
    space.setCollapsed(true, group: id)
    h.settle()
    XCTAssertEqual(self.group(holding: "o", in: h).size.x, 40)
    h.click(at: self.center(of: self.item("l", in: h)))
    h.settle()
    XCTAssertFalse(space.isCollapsed(group: id))
    XCTAssertEqual(space.layout.tabs(holding: "l")?.selected, "l")
    XCTAssertGreaterThan(self.group(holding: "o", in: h).size.x, 100)
  }

  func testASashNextToACollapsedGroupDoesNothing() {
    let space = makeSpace()
    let h = self.harness(space)
    space.setCollapsed(true, group: space.group(containing: "o")!)
    h.settle()
    let sash = float2(40 + DockMetrics.gap * 0.5, 150)
    h.move(to: sash)
    XCTAssertEqual(h.pointerStyle, .default)
    guard case .split(let before) = space.layout.host("main")?.root else { return XCTFail() }
    h.drag(from: sash, to: sash + float2(80, 0), steps: 3)
    guard case .split(let after) = space.layout.host("main")?.root else { return XCTFail() }
    XCTAssertEqual(after.fractions, before.fractions)
    XCTAssertEqual(self.group(holding: "o", in: h).size.x, 40)
  }

  func testACollapsedGroupInAColumnKeepsItsSize() {
    let space = DockSpace(name: "rail-column", kinds: makeKinds(), persists: false) {
      var layout = DockLayout()
      for (id, kind) in [("o", "outliner"), ("i", "inspector"), ("v", "view")] {
        layout.addPanel(kind: kind, title: id.uppercased(), id: id)
      }
      layout.hosts = [DockHost(id: "main", root: .column([.group(["o", "i"]), .group(["v"])]))]
      return layout
    }
    let h = self.harness(space)
    let rail = self.group(holding: "o", in: h)
    let size = rail.size
    space.setCollapsed(true, group: space.group(containing: "o")!)
    h.settle()
    XCTAssertEqual(rail.size, size)
    XCTAssertTrue(self.content("o", in: h).isHidden)
  }

  func testCollapsedIsANoOpWhenUnchanged() {
    let space = makeSpace()
    let id = space.group(containing: "o")!
    let generation = space.generation
    space.setCollapsed(false, group: id)
    XCTAssertEqual(space.generation, generation)
    space.setCollapsed(true, group: id)
    XCTAssertEqual(space.generation, generation + 1)
    XCTAssertTrue(space.isCollapsed(group: id))
  }

  func testATileDraggedPastTheThresholdPicksThePanelUp() {
    let space = makeSpace()
    let h = self.harness(space)
    let start = self.center(of: self.item("i", in: h))
    h.mouseDown(at: start)
    for step in 1 ... 4 { h.mouseDrag(to: start + float2(30, 20) * Float(step) / 4) }
    let floating = space.layout.host("main")!.floating
    XCTAssertEqual(floating.count, 1)
    XCTAssertEqual(floating[0].node.panels, ["i"])
    h.mouseUp(at: start + float2(30, 20))
    // A drag is not a click: nothing collapsed.
    XCTAssertFalse(space.isCollapsed(group: space.group(containing: "o")!))
  }

  func testDroppingOnTheMiddleOfARailGroupAddsATab() {
    let space = makeSpace()
    let h = self.harness(space)
    let rail = self.group(holding: "o", in: h)
    let start = h.all(DockTabItem.self).first { $0.panel == "v" && $0.mounted }!.position + float2(10, 10)
    h.mouseDown(at: start)
    for step in 1 ... 4 { h.mouseDrag(to: start + float2(0, 30) * Float(step) / 4) }
    // The pill group left, so the rail group fills the area: its middle is read after that.
    let middle = (rail.rect.min + rail.rect.max) * 0.5
    h.mouseDrag(to: middle)
    h.mouseDrag(to: middle + float2(1, 0))
    h.mouseUp(at: middle + float2(1, 0))
    h.settle()
    XCTAssertEqual(space.layout.tabs(holding: "v")?.panels, ["o", "i", "l", "v"])
  }

  func testATileShowsItsTitleAsATooltip() {
    let h = self.harness(makeSpace())
    let tile = self.item("i", in: h)
    h.move(to: self.center(of: tile))
    h.advance(HelpElement.delay + 0.1)
    let help = h.all(HelpElement.self).first { $0.text == "I" }!
    XCTAssertTrue(help.isShowingTooltip)
  }

  func testATilesTooltipOpensOnItsRightClearOfTheTilesBelow() throws {
    let h = self.harness(makeSpace())
    let tile = self.item("i", in: h)
    h.move(to: self.center(of: tile))
    h.advance(HelpElement.delay + 0.1)
    let help = try XCTUnwrap(h.all(HelpElement.self).first { $0.text == "I" })
    XCTAssertEqual(help.edge, .trailing)
    let layer = try XCTUnwrap(help.tooltipLayer)
    XCTAssertEqual(layer.tipOrigin.x, tile.position.x + RailMetrics.tile + TooltipLayer.gap, accuracy: 0.5)
    // Centred on the tile, so it covers neither neighbour.
    let tileMid = tile.position.y + RailMetrics.tile / 2
    XCTAssertEqual(layer.tipOrigin.y + layer.tipSize.y / 2, tileMid, accuracy: 1)
  }

  func testAFoldedRailSelectsNoTile() {
    let space = makeSpace()
    let h = self.harness(space)
    XCTAssertTrue(self.item("o", in: h).isSelected)
    h.click(at: self.center(of: self.item("o", in: h)))
    h.settle()
    XCTAssertTrue(space.isCollapsed(group: space.group(containing: "o")!))
    XCTAssertFalse(self.item("o", in: h).isSelected)
    XCTAssertFalse(self.item("i", in: h).isSelected)
    h.click(at: self.center(of: self.item("o", in: h)))
    h.settle()
    XCTAssertTrue(self.item("o", in: h).isSelected)
  }

  func testATileWithNoIconDrawsTheFirstLetterOfItsTitle() {
    let space = DockSpace(name: "rail-letters", kinds: makeKinds(), persists: false) {
      var layout = DockLayout()
      layout.addPanel(kind: "letters", title: "Shader", id: "s")
      layout.addPanel(kind: "outliner", title: "Outliner", id: "o")
      layout.hosts = [DockHost(id: "main", root: .group(["s", "o"]))]
      return layout
    }
    let h = self.harness(space, size: float2(300, 200))
    let letters = h.all(Text.self).filter { $0.mounted && !$0.isHidden && $0.text == "S" }
    XCTAssertEqual(letters.count, 1)
    assertSnapshot(h.snapshot(), named: "rail-letter-tile", testCase: self)
  }

  // MARK: - Saved layouts

  func testALayoutSavedWithoutCollapsedDecodesAsExpanded() throws {
    var layout = DockLayout()
    layout.addPanel(kind: "outliner", title: "O", id: "o")
    layout.hosts = [DockHost(id: "main", root: .group(["o"]))]
    let id = layout.hosts[0].root!.id
    layout.setCollapsed(true, group: id)
    let encoded = try JSONEncoder().encode(layout)
    XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains("\"collapsed\":true"))
    XCTAssertEqual(try JSONDecoder().decode(DockLayout.self, from: encoded), layout)

    // As an older build saved it: no `collapsed` key anywhere.
    let object = try JSONSerialization.jsonObject(with: encoded)
    func stripped(_ value: Any) -> Any {
      if let dict = value as? [String: Any] {
        return dict.filter { $0.key != "collapsed" }.mapValues(stripped)
      }
      if let array = value as? [Any] { return array.map(stripped) }
      return value
    }
    let old = try JSONSerialization.data(withJSONObject: stripped(object))
    XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("collapsed"))
    let decoded = try JSONDecoder().decode(DockLayout.self, from: old)
    guard case .tabs(let tabs) = decoded.hosts[0].root else { return XCTFail() }
    XCTAssertFalse(tabs.collapsed)
    XCTAssertEqual(tabs.panels, ["o"])
  }

  // MARK: - showsBar

  private func barlessSpace(showsBar: Bool) -> DockSpace {
    DockSpace(name: "rail-bar-\(showsBar)", kinds: makeKinds(showsBar: showsBar), persists: false) {
      var layout = DockLayout()
      layout.addPanel(kind: "plain", title: "Plain", id: "p")
      layout.addPanel(kind: "view", title: "View", id: "v")
      layout.hosts = [DockHost(id: "main", root: .row([.group(["p"]), .group(["v"])]))]
      return layout
    }
  }

  func testAGroupOfOneBarlessPanelIsAllContent() {
    let space = self.barlessSpace(showsBar: false)
    let h = self.harness(space, size: float2(400, 200))
    let group = self.group(holding: "p", in: h)
    XCTAssertEqual(self.content("p", in: h).clipRect?.min, group.rect.min)
    XCTAssertEqual(self.content("p", in: h).getSize(), group.size)
    XCTAssertTrue(h.all(DockTabItem.self).filter { $0.mounted && $0.panel == "p" }.isEmpty)
    // Two panels: the bar is back.
    space.move(.panel("v"), to: .node(group.id, .center))
    h.settle()
    let both = self.group(holding: "p", in: h)
    XCTAssertEqual(both.panels.count, 2)
    XCTAssertEqual(self.content("v", in: h).clipRect?.min.y, both.rect.min.y + 30)
    XCTAssertEqual(h.all(DockTabItem.self).filter(\.mounted).count, 2)
  }

  func testAKindThatShowsItsBarKeepsItWithOnePanel() {
    let h = self.harness(self.barlessSpace(showsBar: true), size: float2(400, 200))
    let group = self.group(holding: "p", in: h)
    XCTAssertEqual(self.content("p", in: h).clipRect?.min.y, group.rect.min.y + 30)
  }

  // MARK: - Icons

  private static let sizes: [ThemeIcon: float2] = [
    .layers: [16, 16], .inspector: [16, 16], .sun: [16, 16], .photo: [16, 14], .plus: [12, 12],
    .ellipsis: [14, 4], .sparkle: [16, 16], .shading: [12, 12], .refresh: [12, 12],
  ]

  func testTheNewIconsHaveTheirDocumentedSizes() {
    for (icon, size) in Self.sizes {
      let h = UIHarness(size: float2(60, 60)) { Image(icon: icon) }
      let image = h.first(Image.self)!
      XCTAssertEqual(image.getSize(), size, "\(icon)")
      XCTAssertTrue(icon.svg.contains("currentColor"), "\(icon)")
    }
  }

  func testTheNewIconsLookRight() {
    let icons: [ThemeIcon] = [.layers, .inspector, .sun, .photo, .plus, .ellipsis, .sparkle, .shading, .refresh]
    func row() -> UIElement {
      let row = HStack(spacing: 16) {}
      row.applyContent(icons.map { Image(icon: $0).foregroundColor(.label) })
      return row
    }
    let h = UIHarness(size: float2(300, 100)) {
      VStack(spacing: 0) {
        row().frame(maxWidth: .infinity, maxHeight: .infinity).background(.contentBackground)
        row().frame(maxWidth: .infinity, maxHeight: .infinity).background(.contentBackground).colorScheme(.dark)
      }
    }
    h.settle()
    assertSnapshot(h.snapshot(), named: "new-icons-light-dark", testCase: self)
  }

  func testAnIconWithNoAnimatedGlyphShowsNoneInAPillTab() {
    XCTAssertNil(AnimatedGlyph(matching: .layers))
    XCTAssertEqual(AnimatedGlyph(matching: .plus), .plus)
    XCTAssertEqual(AnimatedGlyph(matching: .refresh), .refresh)
    // A pill tab asked for such an icon does not trap.
    let h = UIHarness(size: float2(300, 60)) {
      DockTabBar(tabs: [.init("Outliner", icon: .layers)], style: .document)
    }
    h.settle()
    XCTAssertEqual(h.all(DockTabItem.self).count, 1)
  }
}
