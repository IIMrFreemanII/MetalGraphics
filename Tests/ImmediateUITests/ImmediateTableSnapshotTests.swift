import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Golden images of the heavier list widgets, light and dark: a table under a navigation bar
/// (sorted, one row selected, a column resized), a sidebar beside an outline, and a drag in flight
/// over its drop target.
@MainActor
final class ImmediateTableSnapshotTests: XCTestCase {
  final class State: @unchecked Sendable {
    var selection: Int? = 2
    var sort: TableSort? = TableSort(column: 1, ascending: false)
    var page = 1
    var outlineSelection: Int? = 3
    var expanded: Set<Int> = [0, 2]
  }

  nonisolated(unsafe) static let people = [("Ada", 36, "London"), ("Brian", 52, "Dublin"), ("Chen", 29, "Beijing"), ("Dara", 41, "Lagos"), ("Eli", 33, "Oslo"), ("Fay", 47, "Lima")]

  static func tableScreen(_ state: State) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.fill().alignment(.topLeading)) {
        ui.navigationBar("People", leading: { ui.button("Back") }, trailing: { ui.button("Add") })
        ui.table(
          "people", rows: people.count, columns: 3, selection: &state.selection, sort: &state.sort,
          header: { $0 == 0 ? "Name" : $0 == 1 ? "Age" : "City" }, width: { $0 == 0 ? 160 : 90 }
        ) { row, column in
          let p = people[row]
          ui.text(column == 0 ? ImText(p.0) : column == 1 ? "\(p.1)" : ImText(p.2), lineLimit: 1)
        }
      }
    }
  }

  nonisolated(unsafe) static let names = ["Sources", "App", "Models", "Tests", "README"]
  nonisolated(unsafe) static let depths = [0, 1, 1, 0, 0]
  nonisolated(unsafe) static let folders: Set<Int> = [0, 2, 3]

  static func outlineScreen(_ state: State) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.hstack(.fill().alignment(.topLeading)) {
        ui.sidebar {
          ui.sidebarSection("Demos")
          ui.sidebarLink("Form", selected: state.page == 0)
          ui.sidebarLink("Table", selected: state.page == 1)
          ui.sidebarLink("Outline", selected: state.page == 2)
          ui.sidebarSection("Tools")
          ui.sidebarLink("Inspector", selected: false)
        }
        // The caller's visible rows: Sources (open), App, Models (a folder, shut), Tests, README.
        ui.outline(
          "files", count: names.count, depth: { depths[$0] }, hasChildren: { folders.contains($0) },
          isExpanded: { state.expanded.contains($0) && $0 != 2 }, selection: &state.outlineSelection,
          .padding(8), onToggle: { _ in }
        ) { row in
          ui.text(ImText(names[row]), lineLimit: 1)
        }
      }
    }
  }

  static func dragScreen() -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.hstack(.padding(20).spacing(60).alignment(.topLeading)) {
        ui.vstack(.spacing(8)) {
          ui.draggable("Card 1", payload: 1, .padding(10).background(.controlBackground).border(.separator).cornerRadius(6)) { ui.text("Card 1") }
          ui.draggable("Card 2", payload: 2, .padding(10).background(.controlBackground).border(.separator).cornerRadius(6)) { ui.text("Card 2") }
        }
        ui.dropTarget("Inbox", .frame(width: 130, height: 90).border(.separator).cornerRadius(8)) { targeted in
          ui.text(targeted ? "Release" : "Drop here", color: targeted ? .accent : .secondaryLabel)
        }
      }
    }
  }

  private func startDrag(_ h: ImmediateHarness) {
    let card = h.context.node(labelled: "Card 2")!
    let inbox = h.context.node(labelled: "Inbox")!
    h.move(to: card.center)
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.step()
    h.move(to: card.center + float2(30, 0))
    h.move(to: inbox.center)
    h.move(to: inbox.center + float2(8, 0))
  }

  private func check(_ theme: Theme, _ name: String) {
    let table = ImmediateHarness(size: float2(420, 260), theme: theme, Self.tableScreen(State()))
    // Widen the first column a little, as a user dragging its divider would.
    let handle = table.context.node(labelled: "Resize column 0")!
    table.move(to: handle.center)
    table.input.leftMousePressed = true
    table.input.leftMouseDown = true
    table.step()
    table.move(to: handle.center + float2(20, 0))
    table.input.leftMousePressed = false
    table.input.leftMouseUp = true
    table.step()
    table.move(to: float2(-100, -100))
    table.step(frames: 4)
    assertSnapshot(table.snapshot(), named: "table-\(name)", testCase: self)

    let outline = ImmediateHarness(size: float2(520, 200), theme: theme, Self.outlineScreen(State()))
    outline.step(frames: 4)
    assertSnapshot(outline.snapshot(), named: "outline-\(name)", testCase: self)

    let drag = ImmediateHarness(size: float2(340, 150), theme: theme, Self.dragScreen())
    self.startDrag(drag)
    assertSnapshot(drag.snapshot(), named: "drag-\(name)", testCase: self)
  }

  func testLight() { self.check(.light, "light") }
  func testDark() { self.check(.dark, "dark") }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
