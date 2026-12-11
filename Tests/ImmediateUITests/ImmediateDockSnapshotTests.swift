import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Golden images of a dock area, light and dark: three panels in two groups, one of them shown
/// from a group of two, and a tab hovered.
@MainActor
final class ImmediateDockSnapshotTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var layout: DockLayout

    init() {
      var layout = DockLayout()
      for (id, title) in [("scene", "Scene"), ("assets", "Assets"), ("inspector", "Inspector")] {
        layout.addPanel(kind: "test", title: title, id: id)
      }
      let left = DockNode.tabs(DockTabs(id: "left", panels: ["scene", "assets"], selected: "scene"))
      let right = DockNode.tabs(DockTabs(id: "right", panels: ["inspector"], selected: "inspector"))
      let root = DockNode.split(DockSplit(id: "root", axis: .horizontal, children: [left, right], fractions: [0.6, 0.4]))
      layout.hosts = [DockHost(id: "main", root: root)]
      self.layout = layout
    }
  }

  private func harness(_ theme: Theme) -> ImmediateHarness {
    let m = Model()
    return ImmediateHarness(size: float2(420, 260), theme: theme) { ui in
      ui.dockArea("dock", layout: &m.layout, host: "main") { id in
        ui.vstack(.padding(12).spacing(6).frame(maxWidth: .infinity, alignment: .topLeading)) {
          ui.text(ImText(id == "scene" ? "Scene" : "Inspector"), role: .headline)
          ui.text("Panel content", color: .secondaryLabel)
        }
      }
    }
  }

  func testLight() {
    let h = harness(.light)
    h.step(frames: 4)
    h.move(to: h.rect("Assets").map { float2($0.x + $0.z * 0.5, $0.y + $0.w * 0.5) } ?? .zero)
    h.step(frames: 20)
    assertSnapshot(h.snapshot(), named: "dock-light", testCase: self)
  }

  func testDark() {
    let h = harness(.dark)
    h.step(frames: 4)
    h.move(to: h.rect("Assets").map { float2($0.x + $0.z * 0.5, $0.y + $0.w * 0.5) } ?? .zero)
    h.step(frames: 20)
    assertSnapshot(h.snapshot(), named: "dock-dark", testCase: self)
  }

  /// The same layout with a float of Notes over it, and, for `markers`, the Assets tab dragged over
  /// the right group's middle.
  private func floatHarness(_ theme: Theme, markers: Bool = false) -> ImmediateHarness {
    let m = Model()
    m.layout.addPanel(kind: "test", title: "Notes", id: "notes")
    m.layout.hosts[0].floating = [
      DockFloat(
        id: "fl", node: .tabs(DockTabs(id: "fg", panels: ["notes"], selected: "notes")),
        frame: DockRect(x: 40, y: 70, width: 190, height: 130))
    ]
    let h = ImmediateHarness(size: float2(420, 260), theme: theme) { ui in
      ui.dockArea("dock", layout: &m.layout, host: "main") { id in
        ui.vstack(.padding(12).spacing(6).frame(maxWidth: .infinity, alignment: .topLeading)) {
          ui.text(ImText(id == "scene" ? "Scene" : id == "notes" ? "Notes" : "Inspector"), role: .headline)
          ui.text("Panel content", color: .secondaryLabel)
        }
      }
    }
    h.step(frames: 4)
    guard markers, let tab = h.rect("Assets") else { return h }
    let start = float2(tab.x + tab.z * 0.5, tab.y + tab.w * 0.5)
    h.input.mousePosition = start
    h.input.prevMousePosition = start
    h.input.isPointerInView = true
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.step()
    h.input.leftMouseDown = false
    // Over the right group (252...420), on its right marker.
    for point in [float2(280, 90), float2(336 + 34, 130)] {
      h.input.mouseDelta = point - h.input.mousePosition
      h.input.mousePosition = point
      h.input.drag = true
      h.step()
    }
    h.step(frames: 20)
    return h
  }

  func testFloatLight() {
    let h = floatHarness(.light)
    assertSnapshot(h.snapshot(), named: "dock-float-light", testCase: self)
  }

  func testFloatDark() {
    let h = floatHarness(.dark)
    assertSnapshot(h.snapshot(), named: "dock-float-dark", testCase: self)
  }

  func testMarkersLight() {
    let h = floatHarness(.light, markers: true)
    XCTAssertNotNil(h.rect("Dock right"))
    assertSnapshot(h.snapshot(), named: "dock-markers-light", testCase: self)
  }

  func testMarkersDark() {
    let h = floatHarness(.dark, markers: true)
    XCTAssertNotNil(h.rect("Dock right"))
    assertSnapshot(h.snapshot(), named: "dock-markers-dark", testCase: self)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
