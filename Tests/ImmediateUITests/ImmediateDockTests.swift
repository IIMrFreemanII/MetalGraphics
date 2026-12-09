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

  /// A group shows the tabs of the panel it shows: document tabs (a 28 pt pill on a 40 pt bar) for
  /// a document panel, panel tabs (22 on 30) for the others, whatever the area's own style.
  func testAGroupsTabsFollowTheStyleOfItsShownPanel() {
    let m = Model()
    func heights(_ h: ImmediateHarness) -> (left: Float, right: Float) {
      (nodes(h, "Scene").first!.rect.w, nodes(h, "Inspector").first!.rect.w)
    }
    final class Flag: @unchecked Sendable { var documents = true }
    let flag = Flag()
    let h = ImmediateHarness(size: float2(500, 300)) { ui in
      _ = ui.dockArea("dock", layout: &m.layout, host: "main", panel: { id in ui.text(ImText("content of \(id)")) }, panelInfo: { id in
        ImmediateContext.DockTabInfo(.empty, style: flag.documents && (id == "scene" || id == "assets") ? .document : nil)
      })
    }
    h.step(frames: 4)
    XCTAssertEqual(heights(h).left, 28, "the document group's pills")
    XCTAssertEqual(heights(h).right, 22, "the panel group's")
    XCTAssertEqual(nodes(h, "Assets").first!.rect.w, 28, "every tab of the group")
    // The group's bar: documents 40, panels 30 (the content starts under it).
    let top = nodes(h, "content of scene").first!.rect.y - nodes(h, "dock").first!.rect.y
    let other = nodes(h, "content of inspector").first!.rect.y - nodes(h, "dock").first!.rect.y
    XCTAssertEqual(top - other, 10, accuracy: 4, "the bars differ by 10 pt")
    flag.documents = false
    h.content.invalidateRender()
    h.step(frames: 3)
    XCTAssertEqual(heights(h).left, 22, "no style on a panel: the area's")
  }

  /// A dock in a flexible parent (a split view's detail, under a toolbar) takes what it is
  /// offered: its groups' fixed sizes do not hold the pane open past the window.
  func testDockInSplitViewDetailFillsWhatIsLeftUnderAToolbar() {
    for size in [float2(900, 600), float2(700, 500)] {
    let m = Model()
    let h = ImmediateHarness(size: size) { ui in
      ui.splitView("main", sidebarWidth: 200, sidebar: { ui.text("Sidebar") }, detail: {
        ui.hstack(.padding(8)) {
          ui.text("Toolbar")
          ui.spacer()
          ui.button("Trailing")
        }
        _ = ui.dockArea("dock", layout: &m.layout, host: "main", .fill()) { id in ui.text(ImText("content of \(id)")) }
      })
    }
    h.step(frames: 6)
    do {
      let trailing = self.nodes(h, "Trailing").first
      XCTAssertNotNil(trailing)
      if let t = trailing { XCTAssertLessThanOrEqual(t.rect.x + t.rect.z, size.x, "the toolbar's button stays in the window at \(size.x)") }
      let toolbar = self.nodes(h, "Toolbar").first
      let dock = self.nodes(h, "dock").first
      XCTAssertNotNil(dock)
      if let d = dock, let t = toolbar {
        XCTAssertEqual(d.rect.x + d.rect.z, size.x, accuracy: 1, "the dock reaches the window's right edge, no further")
        XCTAssertEqual(d.rect.y + d.rect.w, size.y, accuracy: 1, "and its bottom")
        XCTAssertGreaterThanOrEqual(d.rect.y, t.rect.y + t.rect.w - 1, "under the toolbar")
      }
    }
    }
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

  func testAnUnclosableTabHasNoCloseButtonAndStays() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.dockArea(
        "dock", layout: &m.layout, host: "main", panel: { id in ui.text(ImText("content of \(id)")) },
        panelInfo: { id in ImmediateContext.DockTabInfo(.empty, closable: id != "scene") })
    }
    h.step(frames: 3)
    XCTAssertNil(h.context.node(labelled: "Close Scene"), "no cross on the unclosable tab")
    XCTAssertNotNil(h.context.node(labelled: "Close Assets"))
    XCTAssertNotNil(h.rect("Scene"), "the tab is there")
    h.tap("Scene")
    h.step(frames: 2)
    XCTAssertNotNil(m.layout.panels["scene"])
    h.tap("Close Assets")
    h.step(frames: 2)
    XCTAssertNil(m.layout.panels["assets"], "the other closes")
    XCTAssertNotNil(m.layout.panels["scene"])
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
    // On the right group's right marker: its middle (300, 150) and 34 points along.
    drag(h, from: tab, via: [float2(250, 100)], to: float2(334, 150))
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

  // MARK: Floats and markers

  /// The row of `Model`, and over it the float "fl" of one group "fg" holding Notes, at (60, 60) of
  /// 180 x 120. `second` adds a float of Log at (220, 140).
  private func floatModel(second: Bool = false) -> Model {
    let m = Model()
    m.layout.addPanel(kind: "test", title: "Notes", id: "notes")
    var floats = [
      DockFloat(
        id: "fl", node: .tabs(DockTabs(id: "fg", panels: ["notes"], selected: "notes")),
        frame: DockRect(x: 60, y: 60, width: 180, height: 120))
    ]
    if second {
      m.layout.addPanel(kind: "test", title: "Log", id: "log")
      floats.append(
        DockFloat(
          id: "fl2", node: .tabs(DockTabs(id: "fg2", panels: ["log"], selected: "log")),
          frame: DockRect(x: 220, y: 140, width: 160, height: 120)))
    }
    m.layout.hosts[0].floating = floats
    return m
  }

  /// Presses at `start` and moves the pointer through `points` with the button held, a frame each,
  /// leaving it held.
  private func hold(_ h: ImmediateHarness, at start: float2, through points: [float2]) {
    h.input.mousePosition = start
    h.input.prevMousePosition = start
    h.input.isPointerInView = true
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.step()
    h.input.leftMouseDown = false
    for point in points {
      h.input.mouseDelta = point - h.input.mousePosition
      h.input.mousePosition = point
      h.input.drag = true
      h.step()
    }
  }

  private func release(_ h: ImmediateHarness) {
    h.input.leftMousePressed = false
    h.input.drag = false
    h.input.leftMouseUp = true
    h.step()
    h.input.leftMouseUp = false
    h.step(frames: 2)
  }

  func testAFloatIsDrawnAtItsFrameOverTheDockedContent() {
    let m = floatModel()
    let h = harness(m)
    let card = h.rect("Floating Notes")!
    XCTAssertEqual(card.x, 60, accuracy: 0.5)
    XCTAssertEqual(card.y, 60, accuracy: 0.5)
    XCTAssertEqual(card.z, 180, accuracy: 0.5)
    XCTAssertEqual(card.w, 120, accuracy: 0.5)
    XCTAssertEqual(nodes(h, "Floating Notes").first?.role, .group)
    // Its tab bar and content are inside the card, the bar at the top.
    let tab = h.rect("Notes")!
    XCTAssertGreaterThanOrEqual(tab.x, card.x)
    XCTAssertLessThan(tab.y, card.y + 30)
    let content = h.rect("content of notes")!
    XCTAssertEqual(content.y, 60 + 30, accuracy: 0.5)
    XCTAssertEqual(nodes(h, "Move Notes").first?.role, .button)
    // What is under it is still drawn, and the float is hit first.
    XCTAssertNotNil(h.rect("content of scene"))
    h.tap("Notes")
    XCTAssertEqual(m.layout.tabs(holding: "scene")?.shown, "scene")
  }

  func testMovingAFloatByItsTitleBarWritesTheLayoutOnRelease() {
    let m = floatModel()
    let h = harness(m)
    let handle = h.rect("Move Notes")!
    // Empty bar space, right of the tab.
    let start = float2(handle.x + handle.z - 20, handle.y + handle.w * 0.5)
    hold(h, at: start, through: [start + float2(20, 10), start + float2(40, 20), start + float2(60, 30)])
    // Drawn moved, the layout still where it was.
    XCTAssertEqual(h.rect("Floating Notes")!.x, 120, accuracy: 0.5)
    XCTAssertEqual(h.rect("Floating Notes")!.y, 90, accuracy: 0.5)
    XCTAssertEqual(m.layout.host("main")!.floating[0].frame.x, 60)
    let changes = m.changes
    release(h)
    let frame = m.layout.host("main")!.floating[0].frame
    XCTAssertEqual(frame.x, 120, accuracy: 0.5)
    XCTAssertEqual(frame.y, 90, accuracy: 0.5)
    XCTAssertEqual(m.changes, changes + 1)
    XCTAssertEqual(h.rect("Floating Notes")!.x, 120, accuracy: 0.5)
  }

  func testAFloatIsKeptInTheArea() {
    let m = floatModel()
    let h = harness(m)
    let handle = h.rect("Move Notes")!
    let start = float2(handle.x + handle.z - 20, handle.y + handle.w * 0.5)
    hold(h, at: start, through: [start + float2(100, 100), start + float2(1000, 1000)])
    release(h)
    let frame = m.layout.host("main")!.floating[0].frame
    XCTAssertEqual(frame.x, 400 - 60, accuracy: 0.5)
    XCTAssertEqual(frame.y, 300 - 30, accuracy: 0.5)
  }

  func testAFloatsTabDocksOntoAGroupsMiddle() {
    let m = floatModel()
    let h = harness(m)
    drag(h, from: center(h.rect("Notes")!), via: [float2(250, 100)], to: float2(300, 150))
    XCTAssertEqual(m.layout.tabs(holding: "notes")?.id, m.layout.tabs(holding: "inspector")?.id)
    XCTAssertEqual(m.layout.tabs(holding: "inspector")?.panels, ["inspector", "notes"])
    XCTAssertTrue(m.layout.host("main")!.floating.isEmpty)
    XCTAssertNil(h.rect("Floating Notes"))
  }

  func testAFloatsTabDocksOntoAnEdge() {
    let m = floatModel()
    let h = harness(m)
    drag(h, from: center(h.rect("Notes")!), via: [float2(250, 100)], to: float2(334, 150))
    XCTAssertTrue(m.layout.host("main")!.floating.isEmpty)
    guard case .split(let split)? = m.layout.host("main")?.root else { return XCTFail("no split") }
    XCTAssertEqual(split.children.count, 3)
    XCTAssertEqual(split.children.last?.panels, ["notes"])
  }

  func testADockedTabDroppedInEmptyAreaBecomesAFloat() {
    let m = Model()
    let h = harness(m)
    // On no marker of the left group (its middle is (100, 150)).
    drag(h, from: center(h.rect("Assets")!), via: [float2(120, 220)], to: float2(100, 250))
    XCTAssertEqual(m.layout.tabs(holding: "scene")?.panels, ["scene"])
    let floats = m.layout.host("main")!.floating
    XCTAssertEqual(floats.count, 1)
    XCTAssertEqual(floats[0].node.panels, ["assets"])
    // The pointer is held near the bar's left: 40 points in, half a bar down.
    XCTAssertEqual(floats[0].frame.x, 60, accuracy: 0.5)
    XCTAssertEqual(floats[0].frame.y, 235, accuracy: 0.5)
    XCTAssertNotNil(h.rect("Floating Assets"))
    XCTAssertNotNil(h.rect("content of assets"))
  }

  /// Out of the area, a tab is torn out into a detached host, which `dockWindows` shows in a window.
  func testADragOutsideTheAreaTearsThePanelOut() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.fill()) {
        ui.dockArea(
          "dock", layout: &m.layout, host: "main", .frame(height: 200), panel: { id in ui.text(ImText("content of \(id)")) })
        ui.text("below")
      }
    }
    h.step(frames: 3)
    drag(h, from: center(h.rect("Assets")!), via: [float2(100, 100)], to: float2(100, 280))
    XCTAssertTrue(m.layout.host("main")!.floating.isEmpty, "not a float in this area")
    let detached = m.layout.hosts.filter(\.isDetached)
    XCTAssertEqual(detached.count, 1, "a detached host of its own")
    XCTAssertEqual(m.layout.host(containing: "assets")?.id, detached.first?.id)
    XCTAssertNotEqual(m.layout.tabs(holding: "assets")?.id, m.layout.tabs(holding: "scene")?.id)
  }

  func testAFloatsOnlyTabDroppedInEmptyAreaMovesItsFloat() {
    let m = floatModel()
    let h = harness(m)
    let tab = center(h.rect("Notes")!)
    // Off the float's own markers (its middle is (150, 120)), still inside it.
    let drop = float2(215, 165)
    drag(h, from: tab, via: [tab + float2(10, 10)], to: drop)
    let floats = m.layout.host("main")!.floating
    XCTAssertEqual(floats.count, 1)
    XCTAssertEqual(floats[0].id, "fl")
    XCTAssertEqual(floats[0].frame.x, 60 + drop.x - tab.x, accuracy: 0.5)
    XCTAssertEqual(floats[0].frame.y, 60 + drop.y - tab.y, accuracy: 0.5)
  }

  func testMarkersShowWhileATabIsDraggedAndTheHoveredOneIsMarked() {
    let m = Model()
    let h = harness(m)
    XCTAssertTrue(nodes(h, "Dock here").isEmpty)
    hold(h, at: center(h.rect("Assets")!), through: [float2(250, 100), float2(334, 150)])
    h.step()
    for label in ["Dock here", "Dock left", "Dock right", "Dock top", "Dock bottom"] {
      XCTAssertEqual(nodes(h, label).count, 1, label)
      XCTAssertEqual(nodes(h, label).first?.role, .button, label)
    }
    // Over the right group's right marker.
    XCTAssertEqual(nodes(h, "Dock right").first?.value, 1)
    XCTAssertEqual(nodes(h, "Dock left").first?.value, 0)
    XCTAssertEqual(nodes(h, "Dock here").first?.value, 0)
    let middle = center(h.rect("Dock here")!)
    XCTAssertEqual(middle.x, 300, accuracy: 0.5)
    XCTAssertEqual(middle.y, 150, accuracy: 0.5)
    XCTAssertEqual(center(h.rect("Dock right")!).x, 334, accuracy: 0.5)
    // Moved to the middle, that one is marked.
    h.input.mouseDelta = float2(-34, 0)
    h.input.mousePosition = float2(300, 150)
    h.step()
    XCTAssertEqual(nodes(h, "Dock here").first?.value, 1)
    XCTAssertEqual(nodes(h, "Dock right").first?.value, 0)
    release(h)
    XCTAssertTrue(nodes(h, "Dock here").isEmpty)
    XCTAssertTrue(nodes(h, "Dock left").isEmpty)
  }

  func testAGroupTooSmallToSplitShowsItsMiddleMarkerOnly() {
    let m = Model()
    let h = harness(m, size: float2(400, 60))
    hold(h, at: center(h.rect("Assets")!), through: [float2(300, 40)])
    XCTAssertEqual(nodes(h, "Dock here").count, 1)
    XCTAssertTrue(nodes(h, "Dock left").isEmpty)
    release(h)
  }

  func testTheMarkersAreOverAFloatAndNotTheGroupUnderIt() {
    let m = floatModel()
    let h = harness(m)
    // Over the float (60...240, 60...180), whose group's middle is (150, 120).
    hold(h, at: center(h.rect("Assets")!), through: [float2(120, 100), float2(150, 120)])
    h.step()
    XCTAssertEqual(nodes(h, "Dock here").count, 1)
    XCTAssertEqual(center(h.rect("Dock here")!).x, 150, accuracy: 0.5)
    XCTAssertEqual(center(h.rect("Dock here")!).y, 120, accuracy: 0.5)
    release(h)
    // Dropped on the float's middle: Assets joins Notes.
    XCTAssertEqual(m.layout.tabs(holding: "assets")?.id, "fg")
  }

  /// Release only: with two floats, a steady frame allocates nothing.
  func testSteadyFramesWithTwoFloatsAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let m = floatModel(second: true)
    let h = ImmediateHarness(size: float2(400, 300), mode: .continuous) { ui in
      ui.dockArea("dock", layout: &m.layout, host: "main", panel: { id in ui.text(ImText("content of \(id)")) })
    }
    h.step(frames: 10)
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 {
        h.content.update(size: h.size, input: input, graphics: graphics)
      }
    }) else {
      throw XCTSkip("the malloc zone can't be wrapped here")
    }
    XCTAssertEqual(count, 0, "a steady frame with two floats allocates nothing")
  }
}
