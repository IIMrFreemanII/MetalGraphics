import GameController
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// The profiler's widgets: `ui.frameStrip`, `ui.timelineTrack` and `ui.flameGraph` read the
/// pointer against their own geometry (hover, click, drag, wheel, zoom), draw only the zones in
/// view, allocate nothing in a steady frame, and have goldens in light and dark.
@MainActor
final class ImmediateProfilingWidgetTests: XCTestCase {
  final class Model: @unchecked Sendable {
    // Frames: 60 of them, three phases each.
    var phases: [Float] = (0..<60).flatMap { f in [Float(1 + f % 5), 2, Float(f % 3)] }
    var kinds: [FrameKind] = (0..<60).map { $0 % 17 == 5 ? .idle : $0 % 19 == 7 ? .wake : .drawn }
    let hues: [ThemeHue] = [.blue, .orange, .gray]
    var first = 0
    var selected = -1
    var range: Range<Int>?
    var strip = FrameStripResult()

    // A track: A 0..10 > B 2..6; C 12..20.
    var zones = TimelineZones(
      start: [0, 2, 12], end: [10, 6, 20], depth: [0, 1, 0], hue: [.blue, .teal, .orange], name: [0, 1, 2],
      names: ["update", "layout", "encode"])
    var visibleStart = 0.0
    var visibleEnd = 20.0
    var timelineSelected = -1
    var track = TimelineResult()

    var nodes = FlameNodes(
      depth: [0, 1, 1, 2], x0: [0, 0, 0.5, 0.5], x1: [1, 0.5, 1, 0.7], hue: [.blue, .teal, .orange, .green],
      name: [0, 1, 2, 3], detail: [4, 4, 4, -1], names: ["frame", "update", "render", "glass", "1.86 ms"])
    var flame = FlameResult()
  }

  private func harness(_ model: Model, theme: Theme = .light, size: float2 = float2(480, 320)) -> ImmediateHarness {
    ImmediateHarness(size: size, theme: theme) { ui in
      ui.zstack(.fill().background(.windowBackground)) {
        ui.vstack(.padding(16).spacing(12).fill().alignment(.topLeading)) {
          model.strip = ui.frameStrip(
            "Frames", phases: model.phases, phaseCount: 3, kinds: model.kinds, hues: model.hues, first: model.first,
            selected: model.selected, range: model.range)
          model.track = ui.timelineTrack(
            "Main", zones: model.zones, visibleStart: model.visibleStart, visibleEnd: model.visibleEnd,
            selected: model.timelineSelected)
          model.flame = ui.flameGraph("Flame", nodes: model.nodes)
        }
      }
    }
  }

  /// Down on `a`, the pointer to `b` with the button held, up there: a drag, a frame each.
  private func drag(_ h: ImmediateHarness, from a: float2, to b: float2) {
    h.move(to: a)
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.input.clickCount = 1
    h.step()
    h.input.leftMouseDown = false
    h.move(to: b)
  }

  private func release(_ h: ImmediateHarness) {
    h.input.leftMousePressed = false
    h.input.leftMouseUp = true
    h.step()
  }

  private func rect(_ h: ImmediateHarness, _ label: String) throws -> float4 {
    try XCTUnwrap(h.rect(label), label)
  }

  // MARK: Frame strip

  func testFrameStripReportsTheBarUnderThePointer() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let r = try self.rect(h, "Frames")
    // The third column, past the 40 point gutter, 7 points a bar.
    h.move(to: float2(r.x + 40 + 3 * 7 + 2, r.y + r.w - 4))
    XCTAssertEqual(model.strip.hovered, 3)
    XCTAssertEqual(model.strip.clicked, -1)
    h.click(at: float2(r.x + 40 + 3 * 7 + 2, r.y + r.w - 4))
    XCTAssertEqual(model.strip.clicked, 3)
    // In the gutter, and off the widget, there is none.
    h.move(to: float2(r.x + 10, r.y + 20))
    XCTAssertEqual(model.strip.hovered, -1)
    h.move(to: float2(r.x + 5, r.y + r.w + 60))
    XCTAssertEqual(model.strip.hovered, -1)
    // `first` shifts the frames the columns are.
    model.first = 10
    h.step(frames: 2)
    h.move(to: float2(r.x + 40 + 2, r.y + 30))
    XCTAssertEqual(model.strip.hovered, 10)
  }

  func testFrameStripDragSelectsARange() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let r = try self.rect(h, "Frames")
    let y = r.y + 30
    self.drag(h, from: float2(r.x + 40 + 2 * 7 + 2, y), to: float2(r.x + 40 + 6 * 7 + 2, y))
    XCTAssertNil(model.strip.range, "not until the button comes up")
    self.release(h)
    XCTAssertEqual(model.strip.range, 2..<7)
    h.step()
    XCTAssertNil(model.strip.range)
  }

  func testFrameStripWheelScrollsWholeFrames() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let r = try self.rect(h, "Frames")
    let p = float2(r.x + 100, r.y + 30)
    // Content moving left by two bars: two frames later.
    h.scroll(by: float2(0, -14), at: p)
    XCTAssertEqual(model.strip.scroll, 2)
    h.scroll(by: float2(14, 0), at: p)
    XCTAssertEqual(model.strip.scroll, -2)
    h.step()
    XCTAssertEqual(model.strip.scroll, 0)
  }

  // MARK: Timeline track

  func testTimelineReportsTheZoneUnderThePointer() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let r = try self.rect(h, "Main")
    XCTAssertEqual(r.w, 2 * 20 - 2, "two rows: 20 a row less the gap")
    let ppm = r.z / 20
    // B: 2..6 ms on row 1.
    let inB = float2(r.x + 4 * ppm, r.y + 20 + 9)
    h.move(to: inB)
    XCTAssertEqual(model.track.hovered, 1)
    h.click(at: inB)
    XCTAssertEqual(model.track.clicked, 1)
    // A on row 0; the gap between rows; where B is not; past the end.
    h.move(to: float2(r.x + 8 * ppm, r.y + 9))
    XCTAssertEqual(model.track.hovered, 0)
    h.move(to: float2(r.x + 4 * ppm, r.y + 19))
    XCTAssertEqual(model.track.hovered, -1)
    h.move(to: float2(r.x + 8 * ppm, r.y + 29))
    XCTAssertEqual(model.track.hovered, -1)
    h.move(to: float2(r.x + 11 * ppm, r.y + 9))
    XCTAssertEqual(model.track.hovered, -1)
    h.move(to: float2(r.x + 15 * ppm, r.y + 9))
    XCTAssertEqual(model.track.hovered, 2)
  }

  func testTimelineDragAndSidewaysScrollPan() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let r = try self.rect(h, "Main")
    let ppm = Double(r.z) / 20
    self.drag(h, from: float2(r.x + 100, r.y + 9), to: float2(r.x + 150, r.y + 9))
    XCTAssertEqual(model.track.pan, -50 / ppm, accuracy: 1e-6, "the content follows the pointer")
    self.release(h)
    h.scroll(by: float2(30, 0), at: float2(r.x + 100, r.y + 9))
    XCTAssertEqual(model.track.pan, -30 / ppm, accuracy: 1e-6)
    XCTAssertEqual(model.track.zoom, 1)
  }

  func testTimelineOptionScrollZoomsAboutThePointer() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let r = try self.rect(h, "Main")
    let ppm = Double(r.z) / 20
    h.input.keysPressed.insert(.leftAlt)
    let x = r.x + 200
    h.scroll(by: float2(0, 50), at: float2(x, r.y + 9))
    h.input.keysPressed.remove(.leftAlt)
    XCTAssertEqual(model.track.zoom, exp(0.5), accuracy: 1e-9)
    XCTAssertEqual(model.track.zoomAnchor, 200 / ppm, accuracy: 1e-6)
    // Without Option the wheel does not zoom.
    h.scroll(by: float2(0, 50), at: float2(x, r.y + 9))
    XCTAssertEqual(model.track.zoom, 1)
  }

  /// The boxes the track and the flame graph draw (their engines'): the strip's bars are not boxes.
  private func boxes(_ h: ImmediateHarness) -> Int {
    var n = 0
    for case let engine? in h.context.profilingEngines {
      if let track = engine as? TimelineTrackEngine { n += track.boxCount }
      if let flame = engine as? FlameGraphEngine { n += flame.boxCount }
    }
    return n
  }

  func testOnlyZonesInViewAreDrawn() throws {
    let model = Model()
    // Roots 10 ms apart, 5 long, each with a child; and one root spanning everything first.
    var z = TimelineZones(start: [0], end: [1000], depth: [0], hue: [.gray], name: [0], names: ["long"])
    var t = 0.0
    for i in 0..<100 {
      z.start.append(t); z.end.append(t + 5); z.depth.append(1); z.hue.append(.blue); z.name.append(0)
      z.start.append(t + 1); z.end.append(t + 3); z.depth.append(2); z.hue.append(.teal); z.name.append(0)
      _ = i
      t += 10
    }
    model.zones = z
    let h = self.harness(model)
    // The flame graph and frame strip draw boxes too: count the track alone by its change.
    model.visibleStart = 0; model.visibleEnd = 400
    h.step(frames: 3)
    let all = self.boxes(h)
    model.visibleStart = 500; model.visibleEnd = 540
    h.step(frames: 3)
    let some = self.boxes(h)
    // 1 long + 4 roots + 4 children in the track; the rest are the flame graph's.
    XCTAssertEqual(all - some, (1 + 80) - (1 + 8), "zones outside the view add no boxes")
    model.visibleStart = 2000; model.visibleEnd = 2040
    h.step(frames: 3)
    XCTAssertEqual(self.boxes(h), some - 9, "nothing of the track is in view")
  }

  func testBoxesNarrowerThanAPointAreSkipped() throws {
    let model = Model()
    model.zones = TimelineZones(
      start: [0, 5], end: [0.01, 15], depth: [0, 0], hue: [.blue, .blue], name: [0, 0], names: ["a"])
    let h = self.harness(model)
    h.step(frames: 3)
    let before = self.boxes(h)
    model.zones.end[0] = 6
    h.step(frames: 3)
    XCTAssertEqual(self.boxes(h), before + 1)
  }

  // MARK: Flame graph

  func testFlameGraphHitTesting() throws {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    let r = try self.rect(h, "Flame")
    XCTAssertEqual(r.w, 3 * 20 - 2)
    h.move(to: float2(r.x + r.z * 0.25, r.y + 20 + 9))
    XCTAssertEqual(model.flame.hovered, 1)
    h.click(at: float2(r.x + r.z * 0.75, r.y + 20 + 9))
    XCTAssertEqual(model.flame.clicked, 2)
    h.move(to: float2(r.x + r.z * 0.6, r.y + 40 + 9))
    XCTAssertEqual(model.flame.hovered, 3)
    h.move(to: float2(r.x + r.z * 0.9, r.y + 40 + 9))
    XCTAssertEqual(model.flame.hovered, -1, "nothing at that depth there")
    h.move(to: float2(r.x + r.z * 0.25, r.y + 19))
    XCTAssertEqual(model.flame.hovered, -1, "the gap between rows")
  }

  func testEachWidgetIsOneAutomationItemByItsLabel() {
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 2)
    for label in ["Frames", "Main", "Flame"] {
      XCTAssertNotNil(h.context.node(labelled: label), label)
    }
  }

  // MARK: Allocation

  /// Release only: with the pointer on a zone, steady frames of all three allocate nothing.
  func testSteadyFramesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    let h = self.harness(model)
    h.step(frames: 3)
    let r = try self.rect(h, "Main")
    h.move(to: float2(r.x + 4 * r.z / 20, r.y + 29))
    h.step(frames: 10)
    let growths = ColumnStats.growths
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
    }) else {
      throw XCTSkip("the malloc zone can't be wrapped here")
    }
    let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
    XCTAssertEqual(count, 0, "a steady frame of the profiling widgets allocates nothing")
    XCTAssertEqual(ColumnStats.growths, growths)
  }

  // MARK: Goldens

  private func goldenModel() -> Model {
    let model = Model()
    var phases: [Float] = []
    for f in 0..<60 {
      phases.append(Float(2 + (f * 7) % 5))
      phases.append(Float(1 + (f * 3) % 4))
      phases.append(f == 30 ? 14 : Float((f * 5) % 3))
    }
    model.phases = phases
    model.selected = 12
    model.range = 20..<26
    model.visibleEnd = 20
    model.timelineSelected = 1
    return model
  }

  func testLight() {
    let h = self.harness(self.goldenModel(), theme: .light, size: float2(480, 330))
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: "profiling-light", testCase: self)
  }

  func testDark() {
    let h = self.harness(self.goldenModel(), theme: .dark, size: float2(480, 330))
    h.step(frames: 3)
    assertSnapshot(h.snapshot(), named: "profiling-dark", testCase: self)
  }
}
