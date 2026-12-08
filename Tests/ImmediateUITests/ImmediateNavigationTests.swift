import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The navigation stack: push and pop by the app's path, back by button and keys, slides, and
/// covered pages keeping their widgets' state; the split view's layout.
@MainActor
final class ImmediateNavigationTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var path: [Int] = []
    var note = ""
  }

  private func harness(_ model: Model) -> ImmediateHarness {
    ImmediateHarness(size: float2(360, 300)) { ui in
      ui.navigationStack("routes", depth: model.path.count, .fill(),
                         title: { $0 == 0 ? "Routes" : "Route \(model.path[$0 - 1])" },
                         onBack: { model.path.removeLast() }) { level in
        ui.vstack(.padding(12).spacing(8).fill().alignment(.topLeading)) {
          if level == 0 {
            ui.textField("Note", text: &model.note)
            for r in 1...3 {
              ui.id(index: r) { if ui.button("Open \(r)") { model.path.append(r) } }
            }
          } else {
            ui.text("Detail of \(model.path[level - 1])")
            if ui.button("Deeper") { model.path.append(model.path[level - 1] * 10) }
          }
        }
      }
    }
  }

  private func shows(_ h: ImmediateHarness, _ label: String) -> Bool {
    h.context.automationNodes().contains { $0.label == label }
  }

  func testPushShowsTheNewPageAndBackGoesBack() {
    let model = Model()
    let h = harness(model)
    h.step(frames: 2)
    XCTAssertTrue(shows(h, "Routes"))
    XCTAssertFalse(shows(h, "Back"), "no Back on the root")
    h.tap("Open 2")
    h.step()
    XCTAssertEqual(model.path, [2])
    XCTAssertTrue(shows(h, "Route 2"), "the bar shows the top page's title")
    XCTAssertTrue(shows(h, "Detail of 2"))
    XCTAssertFalse(shows(h, "Open 1"), "the covered page is not recorded")
    XCTAssertEqual(h.context.ghosts.count, 1, "the covered page slides away as a ghost")
    h.step(frames: 30)
    XCTAssertEqual(h.context.ghosts.count, 0)
    h.tap("Back")
    h.step()
    XCTAssertEqual(model.path, [])
    XCTAssertTrue(shows(h, "Open 1"))
  }

  func testEscapeAndCommandBracketGoBack() {
    let model = Model()
    model.path = [1, 10]
    let h = harness(model)
    h.step(frames: 2)
    h.press(.escape)
    h.step()
    XCTAssertEqual(model.path, [1])
    h.press(KeyEquivalent("["), characters: "[", modifiers: .command)
    h.step()
    XCTAssertEqual(model.path, [])
    h.press(.escape)
    h.step()
    XCTAssertEqual(model.path, [], "nothing to pop on the root")
  }

  /// A covered page's field keeps its caret and selection state through eviction cycles: its pool
  /// entries are pinned while it is covered.
  func testACoveredPageKeepsItsState() {
    let model = Model()
    let h = harness(model)
    h.step(frames: 2)
    h.tap("Note")
    for ch in "hi" { h.press(KeyEquivalent(ch), characters: String(ch)); h.step() }
    XCTAssertEqual(model.note, "hi")
    let fieldID = h.context.automationNodes().first { $0.label == "Note" }!.id
    XCTAssertGreaterThanOrEqual(h.context.fields.existing(fieldID), 0)
    h.tap("Open 1")
    h.step(frames: 200)  // three eviction passes
    XCTAssertGreaterThanOrEqual(h.context.fields.existing(fieldID), 0, "the covered field's state survived eviction")
    h.tap("Back")
    h.step(frames: 2)
    XCTAssertTrue(shows(h, "Note"))
    XCTAssertTrue(h.context.pinnedFrames.count == 0, "nothing stays pinned once the page is shown again")
  }

  func testTransitionsSettleAndTheWindowGoesIdle() {
    let model = Model()
    let h = harness(model)
    h.step(frames: 2)
    h.tap("Open 3")
    h.step()
    XCTAssertTrue(h.context.wantsMoreFrames, "sliding")
    h.step(frames: 40)
    XCTAssertFalse(h.context.wantsMoreFrames, "settled")
  }

  func testSplitViewPutsTheSidebarBesideTheDetail() {
    final class Box: @unchecked Sendable { var page = 0 }
    let box = Box()
    let h = ImmediateHarness(size: float2(600, 300)) { ui in
      ui.splitView("mail", .fill(), sidebar: {
        if ui.sidebarLink("Inbox", selected: box.page == 0) { box.page = 0 }
        if ui.sidebarLink("Sent", selected: box.page == 1) { box.page = 1 }
      }, detail: {
        ui.text(box.page == 0 ? "Inbox mail" : "Sent mail")
      })
    }
    h.step()
    let link = h.context.automationNodes().first { $0.label == "Sent" }!.rect
    let detail = h.context.automationNodes().first { $0.label == "Inbox mail" }!.rect
    XCTAssertLessThan(link.x + link.z, detail.x, "the detail is right of the sidebar")
    h.tap("Sent")
    h.step()
    XCTAssertTrue(h.context.automationNodes().contains { $0.label == "Sent mail" })
  }

  /// Release only: a pushed stack's steady frames allocate nothing.
  func testASteadyStackAllocatesNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    model.path = [1, 10]
    let h = harness(model)
    h.step(frames: 40)
    guard let count = AllocationCounter.measure({ for _ in 0..<20 { h.update() } }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(count, 0)
  }
}
