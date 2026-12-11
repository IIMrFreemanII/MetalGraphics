import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// `ui.memo`: a subtree whose key did not change is copied from last frame instead of recorded,
/// and laid out from last frame's sizes. What is drawn, hit and focused is what the plain
/// recording gives.
@MainActor
final class ImmediateMemoTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var versions = [Int](repeating: 0, count: ImmediateMemoTests.rows)
    var runs = 0
    var clicked = -1
    var width: Float = 280
  }

  nonisolated static let rows = 500

  /// A header, a button before and after, and a scroll view of 500 rows, each a swatch, a text
  /// made in the frame's arena, a text made before the memo began, and every third a button.
  private func harness(_ m: Model, memo: Bool, size: float2 = float2(360, 300)) -> ImmediateHarness {
    let h = ImmediateHarness(size: size) { ui in
      ui.vstack(.fill().padding(8).spacing(6).alignment(.topLeading)) {
        ui.text("Header \(m.versions.count)")
        if ui.button("Before") { m.clicked = -2 }
        ui.scroll("list", .frame(width: 320, height: 200).background(.controlBackground)) {
          ui.vstack(.alignment(.leading).spacing(2).frame(width: m.width)) {
            for i in 0..<Self.rows {
              let tag: ImText = "#\(i * 3)"
              ui.memo(index: i, key: MemoKey(i).with(m.versions[i]).value) {
                m.runs += 1
                ui.hstack(.frame(height: 20).spacing(6).fill(.horizontal)) {
                  ui.rect(.accent, .frame(width: 10, height: 10).cornerRadius(2))
                  ui.text("Row \(i) v\(m.versions[i])", lineLimit: 1)
                  ui.text(tag, color: .secondaryLabel, lineLimit: 1)
                  ui.spacer()
                  if i % 3 == 0, ui.button("Go \(i)") { m.clicked = i }
                }
              }
            }
          }
        }
        if ui.button("After") { m.clicked = -3 }
      }
    }
    h.context.memoEnabled = memo
    h.context.invalidateRender()
    h.step()
    return h
  }

  private func pixels(_ h: ImmediateHarness) -> [UInt8] {
    let image = h.snapshot()
    guard let data = image.dataProvider?.data else { return [] }
    return Array(UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: CFDataGetLength(data)))
  }

  /// Steps both, drawing both, and fails if their pictures differ.
  private func stepBoth(_ a: ImmediateHarness, _ b: ImmediateHarness, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    a.context.invalidateRender()
    b.context.invalidateRender()
    a.step()
    b.step()
    let pa = pixels(a), pb = pixels(b)
    XCTAssertFalse(pa.isEmpty, file: file, line: line)
    XCTAssertTrue(pa == pb, "memoised and plain frames differ: \(what)", file: file, line: line)
  }

  /// Whether a text node of this frame reads `string` (in view or not).
  private func hasText(_ h: ImmediateHarness, _ string: String) -> Bool {
    let nodes = h.context.nodes
    for i in 0..<nodes.count where nodes.kind[i] == .text && h.context.string(nodes.texts[nodes.payload[i]].text) == string {
      return true
    }
    return false
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  func testAMemoisedListDrawsAsThePlainOneAcrossKeyChanges() {
    let mm = Model(), pm = Model()
    let memo = harness(mm, memo: true), plain = harness(pm, memo: false)
    for frame in 0..<6 {
      stepBoth(memo, plain, "steady frame \(frame)")
    }
    XCTAssertGreaterThan(memo.context.memoCopies, Self.rows * 4, "the rows were copied")
    XCTAssertGreaterThan(memo.context.memoReuses, Self.rows * 4, "their layout was kept")
    XCTAssertEqual(plain.context.memoCopies, 0)
    for (round, rows) in [[0, 1, 2], [5, 250, 499], [1]].enumerated() {
      for r in rows {
        mm.versions[r] += 1
        pm.versions[r] += 1
      }
      stepBoth(memo, plain, "after changing rows \(rows)")
      stepBoth(memo, plain, "a frame after changing rows \(rows) (round \(round))")
    }
    // The same frame hash as the plain one: presentation decisions are unchanged.
    XCTAssertEqual(memo.context.hashFrame(), plain.context.hashFrame())
    XCTAssertEqual(memo.context.nodes.count, plain.context.nodes.count)
  }

  func testAChangedKeyRecordsOnlyItsRow() {
    let m = Model()
    let h = harness(m, memo: true)
    h.step(frames: 3)
    m.runs = 0
    h.step(frames: 3)
    XCTAssertEqual(m.runs, 0, "nothing changed: no row ran")
    m.versions[42] += 1
    h.step()
    XCTAssertEqual(m.runs, 1, "only row 42 ran")
    XCTAssertTrue(hasText(h, "Row 42 v1"), "its new text is recorded")
    XCTAssertTrue(hasText(h, "Row 43 v0"), "its neighbour's copy is kept")
    m.runs = 0
    h.step(frames: 2)
    XCTAssertEqual(m.runs, 0)
  }

  func testArenaTextSurvivesFramesOfCopying() {
    let m = Model()
    let h = harness(m, memo: true)
    m.runs = 0
    // Past the text cache's eviction (every 60 frames, of what went unused for 120).
    h.step(frames: 200)
    XCTAssertEqual(m.runs, 0, "every row was copied for 200 frames")
    for label in ["Row 0 v0", "Row 4 v0", "#12", "Go 3", "Header 500"] {
      XCTAssertNotNil(h.context.node(labelled: label), "\(label) reads back after 200 copies")
    }
    // Every text node's bytes, read from this frame's arena, are its row's.
    let nodes = h.context.nodes
    var checked = 0
    for i in 0..<nodes.count where nodes.kind[i] == .text {
      let text = h.context.string(nodes.texts[nodes.payload[i]].text)
      XCTAssertTrue(text.hasPrefix("Row ") || text.hasPrefix("#") || text.hasPrefix("Header") || text.hasPrefix("Go ")
        || text == "Before" || text == "After", "unexpected text \(text)")
      checked += 1
    }
    XCTAssertGreaterThan(checked, Self.rows * 2)
    let plain = harness(Model(), memo: false)
    stepBoth(h, plain, "after 200 frames of copying")
  }

  func testAButtonInAMemoisedRowIsClickedAndHovered() {
    let mm = Model(), pm = Model()
    let memo = harness(mm, memo: true), plain = harness(pm, memo: false)
    memo.step(frames: 3)
    plain.step(frames: 3)
    guard let go = memo.rect("Go 3") else { return XCTFail("no Go 3") }
    let center = float2(go.x + go.z / 2, go.y + go.w / 2)
    mm.runs = 0
    memo.move(to: center)
    plain.move(to: center)
    XCTAssertGreaterThan(mm.runs, 0, "the hovered row ran")
    XCTAssertLessThan(mm.runs, 4, "only the hovered row ran")
    stepBoth(memo, plain, "hovering Go 3")
    // Off it: drawn unhovered again.
    memo.move(to: float2(2, 2))
    plain.move(to: float2(2, 2))
    stepBoth(memo, plain, "after leaving Go 3")
    stepBoth(memo, plain, "a frame after leaving Go 3")
    memo.tap("Go 3")
    XCTAssertEqual(mm.clicked, 3, "the click reached the memoised button")
    plain.tap("Go 3")
    stepBoth(memo, plain, "after clicking Go 3")
    memo.move(to: float2(2, 2))
    plain.move(to: float2(2, 2))
    stepBoth(memo, plain, "after clicking and leaving Go 3")
  }

  func testFocusAndTabMoveThroughMemoisedRows() {
    let mm = Model(), pm = Model()
    let memo = harness(mm, memo: true), plain = harness(pm, memo: false)
    memo.tap("Before")
    plain.tap("Before")
    let before = memo.context.focusID
    XCTAssertNotEqual(before, 0)
    var seen: Set<UInt64> = [before]
    for k in 0..<4 {
      memo.press(.tab)
      plain.press(.tab)
      XCTAssertEqual(memo.context.focusID, plain.context.focusID, "Tab \(k + 1) focuses the same widget")
      seen.insert(memo.context.focusID)
      // Steady frames: the rows are copied, the focused one recorded, and focus stays.
      let copies = memo.context.memoCopies
      memo.step(frames: 2)
      plain.step(frames: 2)
      XCTAssertGreaterThan(memo.context.memoCopies, copies)
      XCTAssertEqual(memo.context.focusID, plain.context.focusID, "focus stays after Tab \(k + 1)")
      stepBoth(memo, plain, "focus ring after Tab \(k + 1)")
    }
    XCTAssertEqual(seen.count, 5, "four rows' buttons took focus in turn")
    // Back out of the rows to the button before them.
    for _ in 0..<4 {
      memo.press(.tab, modifiers: .shift)
      plain.press(.tab, modifiers: .shift)
    }
    XCTAssertEqual(memo.context.focusID, before, "⇧Tab leaves the rows")
    XCTAssertEqual(plain.context.focusID, before)
    stepBoth(memo, plain, "focus back on Before")
  }

  func testAThemeSwitchRecordsEveryRow() {
    let mm = Model(), pm = Model()
    let memo = harness(mm, memo: true), plain = harness(pm, memo: false)
    memo.step(frames: 2)
    mm.runs = 0
    memo.step()
    XCTAssertEqual(mm.runs, 0)
    ThemeStore.shared.appearanceOverride = .dark
    memo.step()
    plain.step()
    XCTAssertEqual(mm.runs, Self.rows, "the switch ran every row")
    stepBoth(memo, plain, "in dark")
    mm.runs = 0
    memo.step()
    XCTAssertEqual(mm.runs, 0, "copied again once the theme holds")
    stepBoth(memo, plain, "a frame later in dark")
  }

  func testACopyOfferedOtherRoomIsLaidOutAgain() {
    let mm = Model(), pm = Model()
    let memo = harness(mm, memo: true), plain = harness(pm, memo: false)
    memo.step(frames: 2)
    plain.step(frames: 2)
    for width: Float in [200, 300, 260] {
      mm.width = width
      pm.width = width
      mm.runs = 0
      let reuses = memo.context.memoReuses
      stepBoth(memo, plain, "at width \(width)")
      XCTAssertEqual(mm.runs, 0, "no row ran: they were copied and laid out again")
      XCTAssertEqual(memo.context.memoReuses, reuses, "no copy kept its layout on the frame the width changed")
      stepBoth(memo, plain, "a frame after width \(width)")
    }
  }

  func testSeveralRootsAndNestedMemosDrawAsThePlainOnes() {
    final class Box: @unchecked Sendable { var version = 0; var inner = 0 }
    func make(_ box: Box, memo: Bool) -> ImmediateHarness {
      let h = ImmediateHarness(size: float2(300, 200)) { ui in
        ui.hstack(.padding(8).spacing(4).alignment(.topLeading)) {
          ui.text("Left")
          // Two roots side by side in the hstack, then a sibling after them.
          ui.memo("pair", key: UInt64(box.version)) {
            ui.text("A\(box.version)")
            ui.rect(.accent, .frame(width: 10, height: 10))
          }
          ui.vstack {
            // The outer key covers what its content reads, the inner memo's data included: the
            // inner one is plain content of the outer's recording.
            ui.memo("outer", key: MemoKey(box.version).with(box.inner).value) {
              ui.text("Outer")
              ui.memo("inner", key: UInt64(box.inner)) { ui.text("Inner \(box.inner)") }
            }
          }
          ui.text("Right")
        }
      }
      h.context.memoEnabled = memo
      return h
    }
    let mb = Box(), pb = Box()
    let memo = make(mb, memo: true), plain = make(pb, memo: false)
    for k in 0..<6 {
      if k == 2 { mb.version += 1; pb.version += 1 }
      if k == 4 { mb.inner += 1; pb.inner += 1 }
      stepBoth(memo, plain, "frame \(k)")
      XCTAssertEqual(memo.context.nodes.count, plain.context.nodes.count)
      for label in ["Left", "Right", "Outer", "A\(mb.version)", "Inner \(mb.inner)"] {
        XCTAssertEqual(memo.rect(label), plain.rect(label), "\(label) at frame \(k)")
      }
    }
    XCTAssertGreaterThan(memo.context.memoCopies, 0)
  }

  func testMemoisedRowsOfALazyListFollowItsScroll() {
    final class Box: @unchecked Sendable { var runs = 0 }
    func make(_ box: Box, memo: Bool) -> ImmediateHarness {
      let h = ImmediateHarness(size: float2(300, 200)) { ui in
        ui.list("rows", count: 300, rowHeight: 20, padding: 4) { i in
          ui.memo(index: i, key: UInt64(i)) {
            box.runs += 1
            ui.hstack(.spacing(6)) {
              ui.rect(.accent, .frame(width: 8, height: 8))
              ui.text("Item \(i)")
            }
          }
        }
      }
      h.context.memoEnabled = memo
      return h
    }
    let mb = Box(), pb = Box()
    let memo = make(mb, memo: true), plain = make(pb, memo: false)
    stepBoth(memo, plain, "at the top")
    for k in 0..<4 {
      memo.scroll(by: float2(0, -45), at: float2(100, 100))
      plain.scroll(by: float2(0, -45), at: float2(100, 100))
      stepBoth(memo, plain, "after scroll \(k)")
      memo.move(to: float2(-10, -10))
      plain.move(to: float2(-10, -10))
      stepBoth(memo, plain, "after scroll \(k), pointer away")
    }
    mb.runs = 0
    memo.step(frames: 3)
    XCTAssertEqual(mb.runs, 0, "still rows are copied")
  }

  func testUnsafeContentIsNeverCopied() {
    final class Box: @unchecked Sendable { var runs = 0; var on = false }
    let box = Box()
    let h = ImmediateHarness(size: float2(300, 200)) { ui in
      ui.vstack {
        ui.memo("toggle", key: 1) {
          box.runs += 1
          _ = ui.toggle("Flag", isOn: &box.on)
        }
        ui.memo("plain", key: 1) { ui.text("Plain") }
      }
    }
    h.step(frames: 3)
    box.runs = 0
    h.step(frames: 3)
    XCTAssertEqual(box.runs, 3, "a toggle keeps pool state a copy would lose: it runs every frame")
    XCTAssertNotNil(h.context.node(labelled: "Plain"))
  }

  func testAnAnimationInAMemoKeepsRunningIt() {
    final class Box: @unchecked Sendable { var runs = 0 }
    let box = Box()
    let h = ImmediateHarness(size: float2(300, 200), mode: .continuous) { ui in
      ui.memo("pulse", key: 7) {
        box.runs += 1
        let t = ui.repeating(period: 1)
        ui.rect(.accent, .frame(width: 10 + 50 * t, height: 10))
      }
    }
    h.step(frames: 2)
    box.runs = 0
    h.step(frames: 5)
    XCTAssertEqual(box.runs, 5, "it asks for frames: it runs every frame")
  }

  // MARK: Batched copies

  final class BatchModel: @unchecked Sendable {
    var versions = [Int](repeating: 0, count: 12)
    var runs = 0
    /// Rows 0..<6 under one container and 6..<12 under another.
    var split = false
    /// Rows inside a scroll view.
    var scrolled = false
  }

  private func batchHarness(_ m: BatchModel, batching: Bool) -> ImmediateHarness {
    let h = ImmediateHarness(size: float2(360, 400)) { ui in
      @inline(__always) func row(_ i: Int) {
        ui.memo(index: i, key: MemoKey(i).with(m.versions[i]).value) {
          m.runs += 1
          ui.hstack(.frame(height: 20).spacing(6).fill(.horizontal)) {
            ui.rect(.accent, .frame(width: 10, height: 10))
            ui.text("Item \(i) v\(m.versions[i])", lineLimit: 1)
            if i % 4 == 0 { _ = ui.button("Tap \(i)") }
          }
        }
      }
      ui.vstack(.fill().padding(8).spacing(2).alignment(.topLeading)) {
        ui.text("Header")
        if m.scrolled {
          ui.scroll("list", .frame(width: 340, height: 300)) {
            ui.vstack(.alignment(.leading).spacing(2)) { for i in 0..<12 { row(i) } }
          }
        } else if m.split {
          ui.vstack(.alignment(.leading).spacing(2)) { for i in 0..<6 { row(i) } }
          ui.vstack(.alignment(.leading).spacing(2)) { for i in 6..<12 { row(i) } }
        } else {
          ui.vstack(.alignment(.leading).spacing(2)) { for i in 0..<12 { row(i) } }
        }
        ui.text("Footer")
      }
    }
    h.context.memoBatching = batching
    h.context.invalidateRender()
    h.step(frames: 3)
    return h
  }

  /// What a frame's node columns say, with side-column rows read through (their indices move
  /// when a widget appends side rows before the batch is flushed).
  private func dump(_ h: ImmediateHarness) -> [String] {
    let n = h.context.nodes
    var out: [String] = []
    for i in 0..<n.count {
      var line = "\(i) \(n.kind[i]) p\(n.parent[i]) f\(n.firstChild[i]) l\(n.lastChild[i]) n\(n.nextSibling[i]) e\(n.end[i])"
      line += " id\(n.id[i]) fl\(n.flags[i].rawValue) th\(n.themeIndex[i]) i\(n.interact[i] >= 0)"
      line += " r\(n.rect[i]) c\(n.clip[i]) s\(n.size[i]) m\(n.minSize[i]) sp\(n.spec[i].spacing)"
      if n.paint[i] >= 0 { line += " paint\(n.paints[n.paint[i]].fill)" }
      if n.kind[i] == .text {
        let t = n.texts[n.payload[i]]
        line += " text'\(h.context.string(t.text))' \(t.hash) \(t.color)"
      }
      if n.meta[i] >= 0 { line += " meta'\(h.context.string(n.metas[n.meta[i]].label))'" }
      out.append(line)
    }
    return out
  }

  func testAdjacentMemosCopyAsOneBatch() {
    let m = BatchModel()
    let h = batchHarness(m, batching: true)
    let c = h.context
    m.runs = 0
    let copies = c.memoCopies, flushes = c.memoFlushes
    h.step()
    XCTAssertEqual(m.runs, 0)
    XCTAssertEqual(c.memoCopies - copies, 12, "every row was copied")
    XCTAssertEqual(c.memoFlushes - flushes, 1, "twelve adjacent rows made as one copy")
  }

  func testABatchIsBrokenByARecordedRowInTheMiddle() {
    let m = BatchModel()
    let h = batchHarness(m, batching: true)
    let c = h.context
    m.versions[5] += 1
    m.runs = 0
    let copies = c.memoCopies, flushes = c.memoFlushes
    h.step()
    XCTAssertEqual(m.runs, 1)
    XCTAssertEqual(c.memoCopies - copies, 11)
    XCTAssertEqual(c.memoFlushes - flushes, 2, "rows 0-4 and rows 6-11")
    h.step()
    XCTAssertEqual(c.memoFlushes - flushes, 3, "a settled frame is one batch again")
  }

  func testABatchIsBrokenByAHoveredRow() {
    let m = BatchModel()
    let h = batchHarness(m, batching: true)
    let c = h.context
    guard let tap = h.rect("Tap 4") else { return XCTFail("no Tap 4") }
    h.move(to: float2(tap.x + tap.z / 2, tap.y + tap.w / 2))
    // Settled again under the pointer? The hovered row runs each frame: a break at it.
    let flushes = c.memoFlushes
    m.runs = 0
    h.step()
    XCTAssertGreaterThan(m.runs, 0, "the hovered row ran")
    XCTAssertEqual(c.memoFlushes - flushes, 2, "rows before it and rows after it")
    // The picture is the unbatched one.
    let plain = batchHarness(BatchModel(), batching: false)
    plain.move(to: float2(tap.x + tap.z / 2, tap.y + tap.w / 2))
    plain.step()
    XCTAssertEqual(dump(h), dump(plain))
  }

  func testABatchIsBrokenByADifferentParent() {
    let m = BatchModel()
    m.split = true
    let h = batchHarness(m, batching: true)
    let c = h.context
    let flushes = c.memoFlushes
    h.step()
    XCTAssertEqual(c.memoFlushes - flushes, 2, "one batch per container")
    let plain = batchHarness({ let p = BatchModel(); p.split = true; return p }(), batching: false)
    plain.step()
    XCTAssertEqual(dump(h), dump(plain))
  }

  func testMemosInAScrollViewBatchAndDrawAsUnbatched() {
    let on = BatchModel(), off = BatchModel()
    on.scrolled = true
    off.scrolled = true
    let a = batchHarness(on, batching: true), b = batchHarness(off, batching: false)
    let flushes = a.context.memoFlushes
    a.step()
    XCTAssertEqual(a.context.memoFlushes - flushes, 1, "the rows of the scroll view's one container")
    b.step()
    XCTAssertEqual(dump(a), dump(b))
    XCTAssertEqual(a.context.hashFrame(), b.context.hashFrame())
  }

  func testBatchingOnAndOffGiveTheSameFrames() {
    let on = BatchModel(), off = BatchModel()
    let a = batchHarness(on, batching: true), b = batchHarness(off, batching: false)
    XCTAssertGreaterThan(b.context.memoFlushes, 6 * 3, "off: a copy per row")
    for (round, rows) in [[], [0], [3, 4], [11], [0, 2, 4, 6, 8, 10]].enumerated() {
      for r in rows {
        on.versions[r] += 1
        off.versions[r] += 1
      }
      for frame in 0..<3 {
        a.context.invalidateRender()
        b.context.invalidateRender()
        a.step()
        b.step()
        XCTAssertEqual(dump(a), dump(b), "round \(round) frame \(frame)")
        XCTAssertEqual(a.context.hashFrame(), b.context.hashFrame())
        XCTAssertTrue(pixels(a) == pixels(b), "round \(round) frame \(frame) pixels")
      }
    }
    // Tab order and clicks go through the batched copies too.
    XCTAssertNotNil(a.rect("Tap 8"))
    XCTAssertEqual(a.context.focusOrder.count, b.context.focusOrder.count)
  }
}
