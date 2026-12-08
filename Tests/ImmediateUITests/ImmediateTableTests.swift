import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The table, outline, sidebar, navigation bar and drag and drop, through the harness.
@MainActor
final class ImmediateTableTests: XCTestCase {
  final class State: @unchecked Sendable {
    var selection: Int?
    var sort: TableSort?
    var changes = 0
    var rows = 50
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  // MARK: Pointer helpers

  private func press(_ h: ImmediateHarness, at point: float2) {
    h.move(to: point)
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.step()
  }

  private func release(_ h: ImmediateHarness, at point: float2) {
    h.move(to: point)
    h.input.leftMousePressed = false
    h.input.leftMouseUp = true
    h.step()
  }

  /// Presses at `from`, moves to `to` in a few frames and releases.
  private func drag(_ h: ImmediateHarness, from: float2, to: float2) {
    self.press(h, at: from)
    for i in 1...4 { h.move(to: from + (to - from) * (Float(i) / 4)) }
    self.release(h, at: to)
  }

  // MARK: Table

  private func tableHarness(_ state: State, rows: Int = 50, theme: Theme = .light) -> ImmediateHarness {
    ImmediateHarness(size: float2(320, 240), theme: theme) { ui in
      let changed = ui.table(
        "people", rows: state.rows, columns: 3, selection: &state.selection, sort: &state.sort,
        header: { $0 == 0 ? "Name" : $0 == 1 ? "Age" : "City" }, width: { $0 == 0 ? 120 : 80 }
      ) { row, column in
        ui.text("r\(row)c\(column)", lineLimit: 1)
      }
      if changed { state.changes += 1 }
    }
  }

  func testTableDrawsAHeaderAndRowsInColumns() {
    let state = State()
    let h = tableHarness(state)
    let name = h.rect("Name")!, age = h.rect("Age")!
    XCTAssertLessThan(name.y, h.rect("Row 0")!.y, "the header is over the rows")
    XCTAssertEqual(age.x - name.x, 120, accuracy: 0.5, "the second column starts after the first's width")
    XCTAssertEqual(h.rect("Row 1")!.y - h.rect("Row 0")!.y, ListMetrics.rowHeight, accuracy: 0.01)
    XCTAssertNotNil(h.context.node(labelled: "r0c2"))
    XCTAssertEqual(h.context.automationNodes().first { $0.label == "people" }?.role, .list)
  }

  func testTableRecordsOnlyTheRowsInView() {
    let state = State()
    state.rows = 100_000
    let h = tableHarness(state)
    h.step()
    XCTAssertLessThan(h.context.stats.nodes, 250, "a table of 100 000 rows records a few dozen rows' nodes")
    XCTAssertNil(h.context.node(labelled: "Row 50000"))
    h.context.setScrollOffset("people", float2(0, 24 * 50_000))
    h.step(frames: 2)
    XCTAssertNotNil(h.context.node(labelled: "Row 50000"))
    XCTAssertLessThan(h.context.stats.nodes, 250)
  }

  func testClickingARowSelectsItAndMarksItSelected() {
    let state = State()
    let h = tableHarness(state)
    h.tap("Row 2")
    XCTAssertEqual(state.selection, 2)
    XCTAssertEqual(state.changes, 1)
    let nodes = h.context.automationNodes()
    XCTAssertTrue(nodes.first { $0.label == "Row 2" }!.selected)
    XCTAssertFalse(nodes.first { $0.label == "Row 3" }!.selected)
    XCTAssertEqual(nodes.first { $0.label == "Row 2" }!.role, .row)
    h.tap("Row 4")
    XCTAssertEqual(state.selection, 4)
  }

  func testClickingAHeaderSortsAndAgainReverses() {
    let state = State()
    let h = tableHarness(state)
    h.tap("Age")
    XCTAssertEqual(state.sort, TableSort(column: 1, ascending: true))
    XCTAssertEqual(h.context.node(labelled: "Age")?.value, 1, "ascending")
    XCTAssertNil(h.context.node(labelled: "Name")?.value)
    h.tap("Age")
    XCTAssertEqual(state.sort, TableSort(column: 1, ascending: false))
    XCTAssertEqual(h.context.node(labelled: "Age")?.value, -1, "descending")
    h.tap("Name")
    XCTAssertEqual(state.sort, TableSort(column: 0, ascending: true), "another column starts ascending")
    XCTAssertEqual(state.changes, 3)
    XCTAssertNil(state.selection, "sorting leaves the selection alone")
  }

  func testUpAndDownMoveTheSelectionWhileFocused() {
    let state = State()
    let h = tableHarness(state)
    h.press(.downArrow)
    XCTAssertNil(state.selection, "keys go nowhere before the table has focus")
    h.tap("Row 1")
    h.press(.downArrow)
    XCTAssertEqual(state.selection, 2)
    h.press(.upArrow)
    h.press(.upArrow)
    XCTAssertEqual(state.selection, 0)
    h.press(.upArrow)
    XCTAssertEqual(state.selection, 0, "stops at the first row")
  }

  func testArrowKeysScrollTheSelectionIntoView() {
    let state = State()
    let h = tableHarness(state)
    h.tap("Row 0")
    for _ in 0..<20 { h.press(.downArrow) }
    h.step(frames: 2)
    XCTAssertEqual(state.selection, 20)
    let row = h.rect("Row 20")
    XCTAssertNotNil(row, "the selected row is in view")
    XCTAssertLessThanOrEqual(row!.y + row!.w, 240.5)
  }

  func testDraggingAHeaderDividerResizesTheColumn() {
    let state = State()
    let h = tableHarness(state)
    let before = h.rect("Age")!.x
    let handle = h.context.node(labelled: "Resize column 0")!
    self.drag(h, from: handle.center, to: handle.center + float2(30, 0))
    h.step()
    XCTAssertEqual(h.rect("Age")!.x, before + 30, accuracy: 1)
    XCTAssertEqual(h.rect("r0c1")!.x - h.rect("r0c0")!.x, 150, accuracy: 1, "the rows follow the header")
    XCTAssertNil(state.selection, "a resize is not a click on a row")
    XCTAssertEqual(state.sort, nil, "nor a click on the title")
    // Never narrower than the minimum.
    let again = h.context.node(labelled: "Resize column 0")!
    self.drag(h, from: again.center, to: again.center + float2(-400, 0))
    XCTAssertEqual(h.rect("Age")!.x - h.rect("Name")!.x, ListMetrics.minColumnWidth, accuracy: 1)
  }

  // MARK: Outline

  /// A tree of A (A1, A2 (A2a)) and B (B1), flattened to what its expanded rows show.
  final class Tree: @unchecked Sendable {
    let names = ["A", "A1", "A2", "A2a", "B", "B1"]
    let depths = [0, 1, 1, 2, 0, 1]
    let parents = [-1, 0, 0, 2, -1, 4]
    var expanded: Set<Int> = [0]
    var selection: Int?
    var visible: [Int] = []
    var toggled: [Int] = []

    func hasChildren(_ n: Int) -> Bool { self.parents.contains(n) }

    func flatten() {
      self.visible = self.names.indices.filter { n in
        var p = self.parents[n]
        while p >= 0 {
          if !self.expanded.contains(p) { return false }
          p = self.parents[p]
        }
        return true
      }
    }
  }

  private func outlineHarness(_ tree: Tree, theme: Theme = .light) -> ImmediateHarness {
    ImmediateHarness(size: float2(240, 200), theme: theme) { ui in
      tree.flatten()
      ui.outline(
        "tree", count: tree.visible.count, depth: { tree.depths[tree.visible[$0]] },
        hasChildren: { tree.hasChildren(tree.visible[$0]) }, isExpanded: { tree.expanded.contains(tree.visible[$0]) },
        selection: &tree.selection,
        onToggle: { row in
          let n = tree.visible[row]
          if tree.expanded.contains(n) { tree.expanded.remove(n) } else { tree.expanded.insert(n) }
          tree.toggled.append(n)
        }
      ) { row in
        ui.text(ImText(tree.names[tree.visible[row]]), lineLimit: 1)
      }
    }
  }

  func testOutlineIndentsByDepthAndShowsIndicators() {
    let tree = Tree()
    let h = outlineHarness(tree)
    // A expanded: A, A1, A2, B (A2a hidden under collapsed A2, B1 under B).
    XCTAssertNotNil(h.context.node(labelled: "A1"))
    XCTAssertNil(h.context.node(labelled: "A2a"))
    XCTAssertNil(h.context.node(labelled: "B1"))
    let a = h.rect("A")!, a1 = h.rect("A1")!
    XCTAssertEqual(a1.x - a.x, ListMetrics.indent, accuracy: 0.5)
    XCTAssertNotNil(h.context.node(labelled: "Toggle 0"))
    XCTAssertNil(h.context.node(labelled: "Toggle 1"), "a leaf has no indicator")
    XCTAssertEqual(h.context.node(labelled: "Toggle 0")?.value, 1, "A is expanded")
    XCTAssertEqual(h.context.node(labelled: "Toggle 2")?.value, 0, "A2 is collapsed")
  }

  func testClickingTheIndicatorTogglesWithoutSelecting() {
    let tree = Tree()
    let h = outlineHarness(tree)
    h.tap("Toggle 2")
    h.step()
    XCTAssertEqual(tree.toggled, [2])
    XCTAssertNotNil(h.context.node(labelled: "A2a"), "A2 is expanded now")
    XCTAssertNil(tree.selection, "the indicator does not select")
    h.tap("Toggle 0")
    h.step()
    XCTAssertNil(h.context.node(labelled: "A1"), "A is collapsed")
    XCTAssertNotNil(h.context.node(labelled: "B"))
  }

  func testClickingARowSelectsItAndKeysMoveAndFold() {
    let tree = Tree()
    let h = outlineHarness(tree)
    h.tap("Row 2")
    XCTAssertEqual(tree.selection, 2)
    XCTAssertTrue(h.context.automationNodes().first { $0.label == "Row 2" }!.selected)
    h.press(.upArrow)
    XCTAssertEqual(tree.selection, 1)
    h.press(.upArrow)
    XCTAssertEqual(tree.selection, 0)
    h.press(.leftArrow)
    h.step()
    XCTAssertEqual(tree.toggled, [0], "Left collapses the selected row")
    XCTAssertNil(h.context.node(labelled: "A1"))
    h.press(.leftArrow)
    XCTAssertEqual(tree.toggled, [0], "already collapsed")
    h.press(.rightArrow)
    h.step()
    XCTAssertEqual(tree.toggled, [0, 0], "Right expands it")
    XCTAssertNotNil(h.context.node(labelled: "A1"))
    h.press(.downArrow)
    XCTAssertEqual(tree.selection, 1)
  }

  func testOutlineRecordsOnlyTheRowsInView() {
    final class Big: @unchecked Sendable { var selection: Int? }
    let big = Big()
    let h = ImmediateHarness(size: float2(240, 200)) { ui in
      ui.outline(
        "big", count: 100_000, depth: { $0 % 4 }, hasChildren: { $0 % 3 == 0 }, isExpanded: { _ in false },
        selection: &big.selection, onToggle: { _ in }
      ) { row in ui.text("n\(row)", lineLimit: 1) }
    }
    h.step()
    XCTAssertLessThan(h.context.stats.nodes, 200)
  }

  // MARK: Sidebar and navigation bar

  final class Nav: @unchecked Sendable {
    var page = 0
    var backs = 0
  }

  private func navHarness(_ nav: Nav, theme: Theme = .light) -> ImmediateHarness {
    ImmediateHarness(size: float2(480, 240), theme: theme) { ui in
      ui.hstack(.fill().alignment(.topLeading)) {
        ui.sidebar {
          ui.sidebarSection("Demos")
          if ui.sidebarLink("Form", selected: nav.page == 0) { nav.page = 0 }
          if ui.sidebarLink("Table", selected: nav.page == 1) { nav.page = 1 }
          if ui.sidebarLink("Outline", selected: nav.page == 2) { nav.page = 2 }
        }
        ui.vstack(.fill().alignment(.topLeading)) {
          ui.navigationBar(
            "Settings", .frame(maxWidth: .infinity),
            leading: { if ui.button("Back") { nav.backs += 1 } },
            trailing: { ui.text("Edit", color: .accent) })
          ui.text("Page \(nav.page)", .padding(12))
        }
      }
    }
  }

  func testSidebarLinksSelectOnClick() {
    let nav = Nav()
    let h = navHarness(nav)
    XCTAssertTrue(h.context.automationNodes().first { $0.label == "Form" }!.selected)
    XCTAssertFalse(h.context.automationNodes().first { $0.label == "Table" }!.selected)
    h.tap("Table")
    h.step()
    XCTAssertEqual(nav.page, 1)
    let nodes = h.context.automationNodes()
    XCTAssertTrue(nodes.first { $0.label == "Table" }!.selected)
    XCTAssertFalse(nodes.first { $0.label == "Form" }!.selected)
    XCTAssertEqual(nodes.first { $0.label == "Table" }!.role, .row)
    XCTAssertNotNil(h.context.node(labelled: "Page 1"))
    XCTAssertNotNil(h.context.node(labelled: "Demos"), "the section heading")
  }

  func testSidebarGeometryMatchesTheRetainedOne() {
    let h = navHarness(Nav())
    let form = h.context.automationNodes().first { $0.label == "Form" && $0.role == .row }!.rect
    let table = h.context.automationNodes().first { $0.label == "Table" && $0.role == .row }!.rect
    XCTAssertEqual(form.z, ListMetrics.sidebarWidth - 2 * ListMetrics.sidebarInset, accuracy: 0.5)
    XCTAssertEqual(form.x, ListMetrics.sidebarInset, accuracy: 0.5)
    XCTAssertEqual(form.w, 26, accuracy: 0.01, "a link is 26 high")
    XCTAssertEqual(table.y - form.y, 26 + 2, accuracy: 0.5, "2 points apart")
  }

  func testNavigationBarCentresItsTitleBetweenItems() {
    let nav = Nav()
    let h = navHarness(nav)
    let sidebarWidth = ListMetrics.sidebarWidth
    let title = h.rect("Settings")!
    let barCentre = sidebarWidth + (480 - sidebarWidth) * 0.5
    XCTAssertEqual(title.x + title.z * 0.5, barCentre, accuracy: 1)
    XCTAssertEqual(title.y + title.w * 0.5, ListMetrics.barHeight * 0.5, accuracy: 1)
    let back = h.rect("Back")!
    XCTAssertLessThan(back.x, title.x, "leading items are before the title")
    XCTAssertGreaterThan(h.rect("Edit")!.x, title.x + title.z, "trailing items after it")
    h.tap("Back")
    XCTAssertEqual(nav.backs, 1)
  }

  // MARK: Drag and drop

  final class Board: @unchecked Sendable {
    var dropped: [Int] = []
    var targetedFrames = 0
    var sawTargeted = false
  }

  private func dragHarness(_ board: Board, theme: Theme = .light) -> ImmediateHarness {
    ImmediateHarness(size: float2(320, 200), theme: theme) { ui in
      ui.hstack(.padding(16).spacing(60).alignment(.topLeading)) {
        ui.vstack(.spacing(8)) {
          ui.draggable("Card 7", payload: 7, .padding(10).background(.controlBackground).cornerRadius(6)) { ui.text("Card 7") }
          ui.draggable("Card 9", payload: 9, .padding(10).background(.controlBackground).cornerRadius(6)) { ui.text("Card 9") }
        }
        let payload = ui.dropTarget("Inbox", .frame(width: 120, height: 100).border(.separator).cornerRadius(6)) { targeted in
          board.sawTargeted = board.sawTargeted || targeted
          ui.text(targeted ? "Release" : "Drop here")
        }
        if let payload { board.dropped.append(payload) }
      }
    }
  }

  func testDroppingADraggableOnATargetReturnsItsPayloadOnce() {
    let board = Board()
    let h = dragHarness(board)
    let card = h.context.node(labelled: "Card 9")!
    let inbox = h.context.node(labelled: "Inbox")!
    self.drag(h, from: card.center, to: inbox.center)
    XCTAssertEqual(board.dropped, [9])
    h.step(frames: 3)
    XCTAssertEqual(board.dropped, [9], "delivered once")
  }

  func testTheTargetIsTargetedOnlyWhileADragHoversIt() {
    let board = Board()
    let h = dragHarness(board)
    let card = h.context.node(labelled: "Card 7")!
    let inbox = h.context.node(labelled: "Inbox")!
    XCTAssertNotNil(h.context.node(labelled: "Drop here"))
    // Hovering with no drag does not target it.
    h.move(to: inbox.center)
    XCTAssertFalse(board.sawTargeted)
    self.press(h, at: card.center)
    h.move(to: card.center + float2(20, 0))
    XCTAssertNotNil(h.context.node(labelled: "7"), "the payload follows the pointer")
    XCTAssertNil(h.context.node(labelled: "Release"))
    h.move(to: inbox.center)
    h.move(to: inbox.center + float2(1, 0))
    XCTAssertNotNil(h.context.node(labelled: "Release"), "targeted while the drag is over it")
    XCTAssertTrue(board.sawTargeted)
    h.move(to: card.center)
    XCTAssertNil(h.context.node(labelled: "Release"), "and not once it leaves")
    self.release(h, at: card.center)
    XCTAssertEqual(board.dropped, [], "released away from the target")
    h.step()
    XCTAssertNil(h.context.node(labelled: "7"), "the drag image is gone")
    XCTAssertNotNil(h.context.node(labelled: "Drop here"))
  }

  func testPressingAndMovingLessThanTheThresholdIsNotADrag() {
    let board = Board()
    let h = dragHarness(board)
    let card = h.context.node(labelled: "Card 7")!
    let inbox = h.context.node(labelled: "Inbox")!
    self.press(h, at: card.center)
    h.move(to: card.center + float2(2, 1))
    XCTAssertNil(h.context.node(labelled: "7"))
    XCTAssertEqual(h.context.node(labelled: "Card 7")?.value, 0)
    self.release(h, at: card.center + float2(2, 1))
    XCTAssertEqual(board.dropped, [])
    // A target takes nothing while no drag is going on, a click on it included.
    h.tap("Inbox")
    XCTAssertEqual(board.dropped, [])
    _ = inbox
  }

  func testAClickOnADraggableStillReachesItsContent() {
    final class Clicks: @unchecked Sendable { var count = 0 }
    let clicks = Clicks()
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.draggable("Box", payload: 1, .padding(8)) {
        if ui.button("Inner") { clicks.count += 1 }
      }
    }
    h.tap("Inner")
    XCTAssertEqual(clicks.count, 1)
  }
}
