import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

private final class State: @unchecked Sendable {
  var width: Float = 200
  var seen = float2.zero
  var frames = 0
  var early: float4?
  var late: float4?
  var gos = 0
  var shorts = 0
  var culled = false
  var last: float4? = nil
}

/// `geometry`, `measured`, `lastRect`, `scrollViewport` and `firstThatFits`.
@MainActor
final class ImmediateGeometryTests: XCTestCase {
  func testGeometryHandsLastFramesSizeAndSettlesInOneExtraFrame() {
    let state = State()
    let h = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading)) {
        ui.geometry("g", .frame(width: state.width, height: 50)) { size in
          state.seen = size
          state.frames += 1
        }
      }
    }
    XCTAssertEqual(state.seen, .zero, "zero on the first frame")
    XCTAssertTrue(h.context.wantsMoreFrames, "it laid out at a size it did not hand out")
    h.step()
    XCTAssertEqual(state.seen, float2(200, 50))
    XCTAssertFalse(h.context.wantsMoreFrames, "settled")
    h.step()
    XCTAssertEqual(state.seen, float2(200, 50))

    // A resize: the content sees the old size this frame, the new one the next, then rests.
    state.width = 120
    h.step()
    XCTAssertEqual(state.seen, float2(200, 50))
    XCTAssertTrue(h.context.wantsMoreFrames)
    h.step()
    XCTAssertEqual(state.seen, float2(120, 50))
    XCTAssertFalse(h.context.wantsMoreFrames)
    XCTAssertTrue(h.isIdle)
  }

  func testGeometryTakesAllTheRoomItIsOffered() throws {
    let h = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading).fill()) {
        ui.geometry("fill") { _ in }
      }
    }
    h.step()
    let r = try XCTUnwrap(h.context.lastRect("fill"))
    XCTAssertEqual(r.z, 320, accuracy: 0.01)
    XCTAssertEqual(r.w, 240, accuracy: 0.01)
  }

  func testLastRectIsWhereTheWidgetWasLaidOutLastFrame() throws {
    let state = State()
    let h = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading).padding(10)) {
        ui.text("Above")
        _ = ui.button("Target", .frame(width: 100, height: 30))
        let r = ui.lastRect("Target")
        if state.frames == 0 { state.early = r } else { state.late = r }
        state.frames += 1
      }
    }
    XCTAssertNil(state.early, "nothing before the first layout")
    XCTAssertNil(h.context.lastRect("Nowhere"))
    h.step()
    let laid = try XCTUnwrap(h.rect("Target"))
    XCTAssertEqual(try XCTUnwrap(state.late), laid)
    XCTAssertEqual(try XCTUnwrap(h.context.lastRect("Target")), laid)
    XCTAssertEqual(laid.z, 100, accuracy: 0.01)
  }

  // MARK: measured

  func testMeasuredRemembersItsRectWithoutGrowingOrAskingForFrames() throws {
    let h = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading)) {
        ui.measured("block") { ui.text("One"); ui.text("Two") }
      }
    }
    XCTAssertFalse(h.context.wantsMoreFrames, "a measured block never asks for a frame")
    h.step()
    let r = try XCTUnwrap(h.context.lastRect("block"))
    XCTAssertLessThan(r.z, 320, "it fits its content, it does not grow")
    XCTAssertGreaterThan(r.w, 0)
  }

  func testAPlaceholderKeepsTheBlocksHeightAndAScrollViewReportsItsViewport() throws {
    let state = State()
    let h = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.scroll("list", .frame(width: 320, height: 200)) {
        ui.vstack(.alignment(.topLeading)) {
          let viewport = ui.scrollViewport("list")  // in the scope the scroll view was named in
          for i in 0 ..< 20 {
            ui.id(index: i) {
              if state.culled, let r = ui.lastRect("row"), let v = viewport, r.y > v.y + v.w {
                ui.measuredPlaceholder("row", height: r.w)
                state.shorts += 1
              } else {
                ui.measured("row") { ui.text("Row"); ui.text("of two lines") }
              }
              if i == 19 { state.last = ui.lastRect("row") }
            }
          }
        }
      }
    }
    h.step()
    let viewport = try XCTUnwrap(h.context.scrollViewport("list"))
    XCTAssertEqual(viewport.z, 320, accuracy: 0.01)
    XCTAssertEqual(viewport.w, 200, accuracy: 0.01)
    let before = try XCTUnwrap(state.last)
    state.culled = true
    h.step()
    h.step()
    XCTAssertGreaterThan(state.shorts, 0, "rows below the view are placeholders")
    let after = try XCTUnwrap(state.last)
    XCTAssertEqual(after.w, before.w, accuracy: 0.01, "the last row's placeholder has its height")
    XCTAssertEqual(after.y, before.y, accuracy: 0.01, "and its place")
  }

  // MARK: firstThatFits

  private func fitsHarness(_ state: State, axes: Style.Axes = .horizontal) -> ImmediateHarness {
    ImmediateHarness(size: float2(400, 240)) { ui in
      ui.vstack(.alignment(.topLeading)) {
        ui.hstack(.frame(width: state.width)) {
          ui.firstThatFits(axes, count: 2) { i in
            if i == 0 {
              ui.hstack(.spacing(8)) {
                ui.text("A rather long label", lineLimit: 1)
                if ui.button("Wide Go") { state.gos += 1 }
              }
            } else {
              if ui.button("Short Go") { state.shorts += 1 }
            }
          }
        }
      }
    }
  }

  func testFirstThatFitsPicksByWidth() {
    let state = State()
    state.width = 360
    let h = fitsHarness(state)
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Wide Go"))
    XCTAssertNil(h.context.node(labelled: "Short Go"))
    XCTAssertTrue(h.context.automationNodes().allSatisfy { $0.label != "Short Go" }, "not an automation item at all")

    state.width = 100
    h.step()
    XCTAssertNil(h.context.node(labelled: "Wide Go"))
    XCTAssertNotNil(h.context.node(labelled: "Short Go"))
    XCTAssertTrue(h.context.automationNodes().allSatisfy { $0.label != "Wide Go" && $0.label != "A rather long label" })

    state.width = 360
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Wide Go"))
    XCTAssertNil(h.context.node(labelled: "Short Go"))
  }

  func testTheLastCandidateShowsWhenNoneFits() {
    let state = State()
    state.width = 20
    let h = fitsHarness(state)
    h.step()
    XCTAssertNil(h.context.node(labelled: "Wide Go"))
    XCTAssertNotNil(h.context.node(labelled: "Short Go"))
  }

  func testAHiddenCandidateIsNeitherDrawnNorHitButKeepsItsState() throws {
    let state = State()
    state.width = 100
    let h = fitsHarness(state)
    h.step()
    var hidden = 0
    for i in 0..<h.context.nodes.count where h.context.nodes.flags[i].contains(.hidden) {
      hidden += 1
      XCTAssertEqual(h.context.nodes.rect[i], .zero, "no room, no place")
      XCTAssertFalse(h.context.nodes.flags[i].contains(.interactive))
    }
    XCTAssertEqual(hidden, 1)
    // Hit-testing: the pointer over where the wide one would be reaches only what shows.
    let shown = try XCTUnwrap(h.context.node(labelled: "Short Go"))
    h.tap("Short Go")
    XCTAssertEqual(state.shorts, 1)
    XCTAssertEqual(state.gos, 0)
    XCTAssertEqual(h.context.hoverID, shown.id)
    // Drawing skips it: a frame renders (the harness draws on change) without it.
    state.width = 101
    h.step()
    XCTAssertGreaterThan(h.renders, 0)
    // Its state is still in the pools.
    var kept = 0
    for i in 0..<h.context.nodes.count where h.context.nodes.flags[i].contains(.hidden) {
      for j in i..<Int(h.context.nodes.end[i]) where h.context.nodes.interact[j] >= 0 {
        if h.context.interactions.existing(h.context.nodes.id[j]) >= 0 { kept += 1 }
      }
    }
    XCTAssertGreaterThan(kept, 0, "recorded every frame, so it keeps its state")
  }

  func testFirstThatFitsByBothAxes() {
    let state = State()
    state.width = 360
    let h = ImmediateHarness(size: float2(400, 240)) { ui in
      ui.vstack(.alignment(.topLeading)) {
        ui.vstack(.frame(width: state.width, height: 40)) {
          ui.firstThatFits(.both, count: 2) { i in
            if i == 0 { _ = ui.button("Tall", .frame(width: 100, height: 80)) } else { _ = ui.button("Small", .frame(width: 100, height: 20)) }
          }
        }
      }
    }
    h.step()
    XCTAssertNil(h.context.node(labelled: "Tall"), "wide enough, but too tall")
    XCTAssertNotNil(h.context.node(labelled: "Small"))
  }

  func testFirstThatFitsRestsIdle() throws {
    let state = State()
    state.width = 360
    let h = fitsHarness(state)
    h.step(frames: 5)
    XCTAssertTrue(h.isIdle)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
