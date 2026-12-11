import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The data-oriented budget: after warm-up, a frame allocates nothing, no column grows, and the
/// text cache answers every label.
@MainActor
final class ImmediateBudgetTests: XCTestCase {
  /// A screen like the benchmarks': rows of a swatch and two texts in a scroll view, a counter.
  static let screen: @Sendable (ImmediateContext) -> Void = { ui in
    ui.vstack(.padding(16).spacing(8).fill()) {
      ui.text("Frame \(ui.frame % 1)", role: .headline)
      ui.scroll("rows") {
        ui.vstack(.alignment(.leading)) {
          for i in 0..<200 {
            ui.id(index: i) {
              ui.hstack(.frame(height: 22).spacing(8)) {
                ui.rect(.accent, .frame(width: 12, height: 12).cornerRadius(3))
                ui.text("Row \(i)", .frame(width: 120, alignment: .leading))
                ui.text("detail \(i * 7)", color: .secondaryLabel)
              }
            }
          }
        }
      }
    }
  }

  /// Release only (`swift test -c release -Xswiftc -enable-testing --filter ImmediateBudgetTests`):
  /// a debug build boxes what closures capture, which an optimised one keeps on the stack.
  func testSteadyFramesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous, Self.screen)
    h.step(frames: 10)
    let growths = ColumnStats.growths
    // Update and layout only: drawing is Graphics2D's, measured by its own tests.
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 {
        h.content.update(size: h.size, input: input, graphics: graphics)
      }
    }) else {
      throw XCTSkip("the malloc zone can't be wrapped here")
    }
    // The counter works: an allocation is seen.
    let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
    XCTAssertEqual(count, 0, "a steady frame's update and layout allocate nothing")
    XCTAssertEqual(ColumnStats.growths, growths, "no column grows in a steady frame")
  }

  /// Release only: theme scopes, captures, an outline request and a snapshot into a warm
  /// `NodeSnapshot` add no allocation to a steady frame.
  func testScopesAndCapturesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    final class Box: @unchecked Sendable { var snapshot = NodeSnapshot(); var center: float2?; var rect: float4? }
    let box = Box()
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous) { [box] ui in
      ui.vstack(.padding(16).spacing(8).fill()) {
        ui.colorScheme(.dark, .padding(8).background(.windowBackground)) {
          ui.text("Dark \(ui.frame % 1)")
          ui.colorScheme(.light) { ui.rect(.label, .frame(width: 20, height: 8)) }
        }
        ui.capture("Specimen", .padding(4)) {
          ui.hstack {
            _ = ui.button("Go")
            ui.text("Row \(3)")
          }
        }
        ui.outline(captured: "Specimen")
        ui.snapshot(captured: "Specimen", into: &box.snapshot)
        box.center = ui.nodeCenter(captured: "Specimen", label: "Go")
        box.rect = ui.capturedRect("Specimen")
      }
    }
    h.step(frames: 10)
    XCTAssertGreaterThan(box.snapshot.count, 0)
    XCTAssertNotNil(box.center)
    XCTAssertNotNil(box.rect)
    let growths = ColumnStats.growths
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
    }) else {
      throw XCTSkip("the malloc zone can't be wrapped here")
    }
    XCTAssertEqual(count, 0, "scopes, captures, outlines and snapshots allocate nothing in a steady frame")
    XCTAssertEqual(ColumnStats.growths, growths)
  }

  /// `screen` with every row memoised (`ui.memo`), as the benchmarks' s2 and s8 have them.
  static let memoScreen: @Sendable (ImmediateContext) -> Void = { ui in
    ui.vstack(.padding(16).spacing(8).fill()) {
      ui.text("Frame \(ui.frame % 1)", role: .headline)
      ui.scroll("rows") {
        ui.vstack(.alignment(.leading)) {
          for i in 0..<200 {
            ui.memo(index: i, key: MemoKey(i).with(i * 7).value) {
              ui.hstack(.frame(height: 22).spacing(8)) {
                ui.rect(.accent, .frame(width: 12, height: 12).cornerRadius(3))
                ui.text("Row \(i)", .frame(width: 120, alignment: .leading))
                ui.text("detail \(i * 7)", color: .secondaryLabel)
                if i % 10 == 0 { _ = ui.button("Open \(i)") }
              }
            }
          }
        }
      }
    }
  }

  /// Release only: a steady frame of memoised rows copies them (texts moved into the new arena,
  /// focus order, interaction slots kept) and keeps their layout, allocating nothing.
  func testMemoisedRowsAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous, Self.memoScreen)
    h.step(frames: 10)
    let growths = ColumnStats.growths
    let copies = h.context.memoCopies, reuses = h.context.memoReuses, records = h.context.memoRecords
    let flushes = h.context.memoFlushes
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
    }) else {
      throw XCTSkip("the malloc zone can't be wrapped here")
    }
    XCTAssertEqual(count, 0, "a steady frame of memoised rows allocates nothing")
    XCTAssertEqual(ColumnStats.growths, growths, "no column grows in a steady frame")
    XCTAssertEqual(h.context.memoCopies - copies, 20 * 200, "every row was copied")
    XCTAssertEqual(h.context.memoReuses - reuses, 20 * 200, "every copy kept its layout")
    XCTAssertEqual(h.context.memoRecords, records, "no row ran")
    XCTAssertEqual(h.context.memoFlushes - flushes, 20, "the 200 adjacent rows of a frame are copied as one")
  }

  func testTextCacheAnswersEveryLabelOnceWarm() {
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous, Self.screen)
    h.step(frames: 5)
    h.context.resetStats()
    h.step(frames: 10)
    let stats = h.context.stats
    XCTAssertEqual(stats.textMisses, 0)
    XCTAssertGreaterThan(stats.textHits, 0)
  }

  /// Release only: a screen that can present in a window and show torn-out dock windows, with
  /// nothing presented and nothing torn out, makes no closure per frame (the content and title
  /// are autoclosures) and allocates nothing.
  func testUnpresentedWindowsAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    final class Model: @unchecked Sendable { var show = false; var count = 0 }
    let model = Model()
    var layout = DockLayout()
    layout.hosts = [DockHost(id: "main", root: .tabs(DockTabs(id: "t", panels: ["a"], selected: "a")))]
    let store = DockStore(layout)
    let h = ImmediateHarness(size: float2(400, 300), mode: .continuous) { ui in
      ui.vstack(.fill()) {
        if ui.button("Open") { model.show = true }
        ui.presentInWindow("Inspector", kind: .sheet, isPresented: model.show, onDismiss: { model.show = false },
                           content: { ui in ui.text("Count \(model.count)") })
        _ = ui.dockArea("dock", layout: &store.layout, host: "main", .frame(height: 200)) { _ in ui.text("panel") }
        ui.dockWindows(store, home: "main", panel: { ui, _ in ui.text("panel") })
      }
    }
    h.step(frames: 10)
    guard let count = AllocationCounter.measure({ for _ in 0..<20 { h.update() } }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(count, 0)
  }
}
