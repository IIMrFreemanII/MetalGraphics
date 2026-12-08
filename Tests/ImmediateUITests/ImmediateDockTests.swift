import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The dock area: a row split laid out by fractions, a divider dragged, a tab clicked and closed,
/// a tab dragged onto another group's middle and onto its edge, and what automation sees.
@MainActor
final class ImmediateDockTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var layout: DockLayout
    var changes = 0

    /// Two groups side by side, `fractions` of the width: Scene and Assets (Scene shown) | Inspector.
    init(fractions: [Float] = [0.5, 0.5]) {
      var layout = DockLayout()
      for (id, title) in [("scene", "Scene"), ("assets", "Assets"), ("inspector", "Inspector")] {
        layout.addPanel(kind: "test", title: title, id: id)
      }
      let left = DockNode.tabs(DockTabs(id: "left", panels: ["scene", "assets"], selected: "scene"))
      let right = DockNode.tabs(DockTabs(id: "right", panels: ["inspector"], selected: "inspector"))
      let root = DockNode.split(DockSplit(id: "root", axis: .horizontal, children: [left, right], fractions: fractions))
      layout.hosts = [DockHost(id: "main", root: root)]
      self.layout = layout
    }

    var fractions: [Float] {
      guard case .split(let split)? = self.layout.host("main")?.root else { return [] }
      return split.fractions
    }
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  private func harness(_ m: Model, size: float2 = float2(400, 300)) -> ImmediateHarness {
    let h = ImmediateHarness(size: size) { ui in
      if ui.dockArea("dock", layout: &m.layout, host: "main", panel: { id in ui.text(ImText("content of \(id)")) }) {
        m.changes += 1
      }
    }
    h.step(frames: 3)
    return h
  }

  private func nodes(_ h: ImmediateHarness, _ label: String) -> [ImmediateNode] {
    h.context.automationNodes().filter { $0.label == label }
  }

  private func center(_ rect: float4) -> float2 {
    float2(rect.x + rect.z * 0.5, rect.y + rect.w * 0.5)
  }

  /// A press at `from`, the pointer moved through `via` to `to` with the button held, released.
  private func drag(_ h: ImmediateHarness, from: float2, via: [float2] = [], to: float2) {
    h.input.mousePosition = from
    h.input.prevMousePosition = from
    h.input.isPointerInView = true
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.step()
    h.input.leftMouseDown = false
    for point in via + [to] {
      h.input.mouseDelta = point - h.input.mousePosition
      h.input.mousePosition = point
      h.input.drag = true
      h.step()
    }
    h.input.leftMousePressed = false
    h.input.drag = false
    h.input.leftMouseUp = true
    h.step()
    h.input.leftMouseUp = false
    h.step(frames: 2)
  }

  func testRowSplitLaysOutByFractions() {
    let m = Model(fractions: [0.25, 0.75])
    let h = harness(m)
    // Each group is its share of what the one point gap leaves: 399 * 0.25 and 399 * 0.75.
    let scene = h.rect("Scene")!
    let inspector = h.rect("Inspector")!
    XCTAssertEqual(scene.x, 10, accuracy: 0.5)
    XCTAssertEqual(inspector.x, 399 * 0.25 + 1 + 10, accuracy: 0.5)
    // The content fills its group, below the bar.
    let content = h.rect("content of inspector")!
    XCTAssertEqual(content.x, 399 * 0.25 + 1, accuracy: 0.5)
    XCTAssertEqual(content.y, 30, accuracy: 0.5)
    // Only the shown panel of a group is recorded.
    XCTAssertNotNil(h.rect("content of scene"))
    XCTAssertNil(h.rect("content of assets"))
  }

  func testDraggingTheDividerChangesTheFractions() {
    let m = Model()
    let h = harness(m)
    let divider = nodes(h, "Divider")
    XCTAssertEqual(divider.count, 1)
    let start = center(divider[0].rect)
    drag(h, from: start, to: start + float2(80, 0))
    XCTAssertEqual(m.fractions[0], (399 * 0.5 + 80) / 399, accuracy: 0.01)
    XCTAssertEqual(m.fractions.reduce(0, +), 1, accuracy: 0.0001)
    XCTAssertGreaterThan(m.changes, 0)
    XCTAssertEqual(h.rect("Inspector")!.x, 399 * m.fractions[0] + 1 + 10, accuracy: 0.5)
    // A divider never takes a group under the minimum.
    drag(h, from: center(nodes(h, "Divider")[0].rect), to: float2(5, 100))
    XCTAssertEqual(m.fractions[0] * 399, 60, accuracy: 0.5)
  }

  func testClickingATabShowsItsPanel() {
    let m = Model()
    let h = harness(m)
    XCTAssertEqual(m.layout.tabs(holding: "scene")?.shown, "scene")
    h.tap("Assets")
    h.step(frames: 2)
    XCTAssertEqual(m.layout.tabs(holding: "assets")?.shown, "assets")
    XCTAssertEqual(m.changes, 1)
    XCTAssertNotNil(h.rect("content of assets"))
    XCTAssertNil(h.rect("content of scene"))
    XCTAssertEqual(nodes(h, "Assets").first?.value, 1)
    XCTAssertEqual(nodes(h, "Scene").first?.value, 0)
  }

  func testTheCloseButtonClosesThePanel() {
    let m = Model()
    let h = harness(m)
    h.tap("Close Assets")
    h.step(frames: 2)
    XCTAssertNil(m.layout.panels["assets"])
    XCTAssertEqual(m.layout.tabs(holding: "scene")?.panels, ["scene"])
    XCTAssertNil(h.rect("Assets"))
    XCTAssertEqual(m.changes, 1)
  }

  func testDraggingATabOntoAnotherGroupsMiddleJoinsIt() {
    let m = Model()
    let h = harness(m)
    let tab = center(h.rect("Assets")!)
    let right = float2(300, 150)
    drag(h, from: tab, via: [float2(250, 100)], to: right)
    XCTAssertEqual(m.layout.tabs(holding: "assets")?.id, m.layout.tabs(holding: "inspector")?.id)
    XCTAssertEqual(m.layout.tabs(holding: "inspector")?.panels, ["inspector", "assets"])
    XCTAssertEqual(m.layout.tabs(holding: "scene")?.panels, ["scene"])
    XCTAssertGreaterThan(m.changes, 0)
  }

  func testDraggingATabOntoAnEdgeSplitsThere() {
    let m = Model()
    let h = harness(m)
    let tab = center(h.rect("Assets")!)
    // Inside the right group's outer quarter along its right edge.
    drag(h, from: tab, via: [float2(250, 100)], to: float2(390, 150))
    let assets = m.layout.tabs(holding: "assets")!
    XCTAssertEqual(assets.panels, ["assets"])
    XCTAssertNotEqual(assets.id, m.layout.tabs(holding: "inspector")?.id)
    guard case .split(let split)? = m.layout.host("main")?.root else { return XCTFail("no split") }
    XCTAssertEqual(split.children.count, 3)
    XCTAssertEqual(split.children.last?.panels, ["assets"])
  }

  func testAStationaryPressDoesNotDock() {
    let m = Model()
    let h = harness(m)
    let tab = center(h.rect("Assets")!)
    drag(h, from: tab, via: [tab + float2(2, 0)], to: tab + float2(2, 1))
    XCTAssertEqual(m.layout.tabs(holding: "assets")?.id, m.layout.tabs(holding: "scene")?.id)
  }

  func testEscapeCancelsADrag() {
    let m = Model()
    let h = harness(m)
    let tab = center(h.rect("Assets")!)
    h.input.mousePosition = tab
    h.input.prevMousePosition = tab
    h.input.isPointerInView = true
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.step()
    h.input.leftMouseDown = false
    h.input.mouseDelta = float2(100, 0)
    h.input.mousePosition = float2(300, 150)
    h.step()
    h.press(.escape)
    h.input.leftMousePressed = false
    h.input.leftMouseUp = true
    h.step()
    h.input.leftMouseUp = false
    h.step()
    XCTAssertEqual(m.layout.tabs(holding: "assets")?.id, m.layout.tabs(holding: "scene")?.id)
  }

  func testAutomationFindsTabsByTitle() {
    let m = Model()
    let h = harness(m)
    let tabs = h.context.automationNodes().filter { $0.role == .tab }
    XCTAssertEqual(tabs.map(\.label), ["Scene", "Assets", "Inspector"])
    XCTAssertEqual(tabs.map(\.value), [1, 0, 1])
    XCTAssertEqual(tabs.map(\.enabled), [true, true, true])
  }

  func testASteadyFrameNeedsNoRender() {
    let m = Model()
    let h = harness(m)
    h.step(frames: 5)
    let renders = h.renders
    h.step(frames: 5)
    XCTAssertEqual(h.renders, renders)
  }
}
