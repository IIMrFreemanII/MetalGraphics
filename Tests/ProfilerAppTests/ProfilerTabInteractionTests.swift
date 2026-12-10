import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// What the tabs do by pointer beyond `DockTabsTests`: a click and a double click in the flame
/// graph, sorting both ways, a range in the tabs, the wireframe and a recording without a tree.
final class ProfilerTabInteractionTests: ProfilerWindowTestCase {
  /// The middle of flame row `index`, in window points: rows are 20 points apart, 18 tall.
  private func flamePoint(_ model: FlameModel, _ index: Int) throws -> float2 {
    let r = try XCTUnwrap(item("Flame graph"), "\(itemLabels())").bounds
    let x = (model.nodes.x0[index] + model.nodes.x1[index]) / 2
    return float2(r.x + x * r.z, r.y + Float(model.nodes.depth[index]) * 20 + 9)
  }

  /// The widest row named `name` at depth `depth`.
  private func row(_ model: FlameModel, named name: String, depth: Int) throws -> Int {
    let n = model.nodes
    let candidates = n.depth.indices.filter { Int(n.depth[$0]) == depth && n.names[Int(n.name[$0])] == name }
    return try XCTUnwrap(candidates.max { n.x1[$0] - n.x0[$0] < n.x1[$1] - n.x0[$1] }, "\(name) at depth \(depth)")
  }

  /// A click on a flame row selects that zone in the frame; a double click focuses the graph on
  /// it, and Reset (enabled only then) goes back to the whole graph.
  func testAFlameRowSelectsOnAClickAndFocusesOnADoubleClick() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 120])
    try await run("profiler.tab", ["tab": "flame"])
    let model = session.flameModel()
    // Depth 0 is the frame, 1 its phases (`update`), 2 their zones.
    let layout = try row(model, named: "layout", depth: 2)
    window.click(at: try flamePoint(model, layout))
    app.settle()
    XCTAssertEqual(session.selectedZoneName, "layout")
    XCTAssertNil(session.flameFocus, "a single click does not focus")
    let reset = try XCTUnwrap(window.all(Button.self).first { $0.title?.text == "Reset" && $0.mounted })
    XCTAssertTrue(reset.isDisabled)

    window.doubleClick(at: try flamePoint(model, layout))
    app.settle()
    XCTAssertEqual(session.flameFocus, model.rows[layout].path)
    XCTAssertEqual(inspect["flameFocus"].array?.compactMap(\.string), model.rows[layout].path)
    XCTAssertFalse(reset.isDisabled)
    let focused = session.flameModel()
    XCTAssertEqual(focused.nodes.x0.first, 0)
    XCTAssertEqual(focused.nodes.x1.first, 1, "the focused row spans the width")
    XCTAssertEqual(focused.rows.first?.name, "layout")

    try window.tap("Reset")
    app.settle()
    XCTAssertNil(session.flameFocus)
  }

  /// A click on the Samples graph selects nothing: samples are not zones of the frame.
  func testASamplesRowClickSelectsNoZone() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 120])
    try await run("profiler.flameSource", ["source": "samples"])
    let model = session.flameModel()
    XCTAssertTrue(model.isSamples)
    XCTAssertFalse(model.rows.isEmpty)
    window.click(at: try flamePoint(model, 0))
    app.settle()
    XCTAssertNil(session.selectedZone)
  }

  /// A second click on the same header sorts the other way, and the header shows which.
  func testASecondClickOnAHeaderReversesTheSort() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.tab", ["tab": "stats"])
    try window.tap("Count")
    app.settle()
    XCTAssertEqual(session.statsSort, "count")
    let first = session.statsAscending
    // The sorted header carries its direction.
    try window.tap(first ? "Count ▲" : "Count ▼")
    app.settle()
    XCTAssertEqual(session.statsSort, "count")
    XCTAssertNotEqual(session.statsAscending, first)
  }

  /// A range of frames changes what Stats and the flame graph count.
  func testARangeChangesStatsAndTheFlameGraph() async throws {
    try await run("profiler.synthetic")
    let all = try XCTUnwrap(session.statsRows().first { $0.zone == "update" })
    XCTAssertEqual(all.count, frameCount)
    try await run("profiler.selectFrames", ["from": 10, "to": 19])
    let some = try XCTUnwrap(session.statsRows().first { $0.zone == "update" })
    XCTAssertEqual(some.count, 10)
    XCTAssertLessThan(some.total, all.total)
    XCTAssertTrue(session.flameModel().title.hasPrefix("10 frames"), session.flameModel().title)
  }

  /// The wireframe draws the window's elements; a click on one selects the innermost element under
  /// the pointer, and the trail says why it redrew.
  func testClickingTheWireframeSelectsTheElementUnderThePointer() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.tab", ["tab": "redraws"])
    let model = session.redrawModel()
    let canvas = try XCTUnwrap(item("Window wireframe"), "\(itemLabels())").bounds
    // The canvas fits the window's size in its bounds, centred.
    let scale = min(canvas.z / model.size.x, canvas.w / model.size.y)
    let offset = float2(canvas.x + (canvas.z - model.size.x * scale) / 2, canvas.y + (canvas.w - model.size.y * scale) / 2)
    // A small element: the last drawn under its middle is itself.
    let drawn = model.rows.filter { $0.frame.z > 0 && $0.frame.w > 0 }
    let target = try XCTUnwrap(drawn.min { $0.frame.z * $0.frame.w < $1.frame.z * $1.frame.w })
    let middle = float2(target.frame.x + target.frame.z / 2, target.frame.y + target.frame.w / 2)
    let expected = try XCTUnwrap(drawn.last {
      middle.x >= $0.frame.x && middle.x <= $0.frame.x + $0.frame.z && middle.y >= $0.frame.y && middle.y <= $0.frame.y + $0.frame.w
    })
    window.click(at: offset + middle * scale)
    app.settle()
    XCTAssertEqual(session.selectedElement, expected.element)
    XCTAssertEqual(inspect["selectedElement"].number.map { UInt64($0) }, expected.element)
    XCTAssertFalse(window.shows("Select an element to see what invalidated it"))
    XCTAssertTrue(window.shows(expected.type), "\(window.shownTexts)")
  }

  /// A recording with redraws but no element tree (an immediate window sends none): the tab lists
  /// them as not in the tree, and the wireframe says there is no tree.
  func testRedrawsWithoutATreeSayThereIsNoTree() throws {
    try startRecording()
    let thread = Thread {
      let recorder = ProfilerRecorder.shared
      _ = recorder.registerCurrentThread(name: "Immediate window", sampled: false)
      for _ in 0..<10 {
        recorder.emit(.frameBegin, nameID: 0, value: 1)
        recorder.emit(.redraw, "ImmediateScene", value: 7, flags: 0)
        recorder.emit(.frameEnd, nameID: 0, value: 1, flags: ProfilerFrameFlags.drawn.rawValue)
        Thread.sleep(forTimeInterval: 0.002)
      }
    }
    thread.start()
    XCTAssertTrue(waitFor(5) { self.frameCount >= 10 })
    try session.stop()
    session.setTab(.redraws)
    app.settle()
    let model = session.redrawModel()
    XCTAssertTrue(model.rows.isEmpty)
    XCTAssertFalse(model.extra.isEmpty)
    XCTAssertTrue(window.shows("Not in the tree"), "\(window.shownTexts)")
    XCTAssertTrue(itemLabels().contains("No element tree for this window"), "\(itemLabels())")
  }

  /// With nothing recorded the Redraws tab says how to get some.
  func testARecordingWithoutRedrawsSaysHowToRecordThem() throws {
    try startRecording()
    emitFrames(10)
    XCTAssertTrue(waitFor(5) { self.frameCount >= 10 })
    try session.stop()
    session.setTab(.redraws)
    app.settle()
    XCTAssertTrue(window.shows("No redraws recorded"), "\(window.shownTexts)")
  }
}
