import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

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

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
