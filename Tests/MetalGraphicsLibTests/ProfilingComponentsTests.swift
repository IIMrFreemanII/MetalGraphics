import XCTest
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import MetalGraphicsTesting

/// The retained profiler widgets: `FrameStrip`, `TimelineTrack` and `FlameGraph` read the pointer
/// against the geometry of their engine (hover, click, drag, wheel, Option-zoom), invalidate only
/// what changed, and have goldens in light and dark.
@MainActor
final class ProfilingComponentsTests: XCTestCase {
  final class Log {
    var hovers: [Int?] = []
    var selected: [Int] = []
    var doubles: [Int] = []
    var ranges: [Range<Int>] = []
    var scrolls: [Int] = []
    var pans: [Double] = []
    var zooms: [(Double, Double)] = []
  }

  private func harness(_ element: @autoclosure () -> UIElement, size: float2 = float2(600, 180)) -> UIHarness {
    let h = UIHarness(size: size) { element().padding(16) }
    h.input.isWindowKey = true
    h.step(frames: 2)
    return h
  }

  private func strip(_ log: Log) -> FrameStrip {
    let data = ProfilingSampleData.frames
    return FrameStrip(phases: data.phases, phaseCount: 7, kinds: data.kinds, hues: ProfilingSampleData.phaseHues, label: "Frames")
      .onHoverFrame { log.hovers.append($0) }
      .onSelectFrame { log.selected.append($0) }
      .onSelectRange { log.ranges.append($0) }
      .onScrollFrames { log.scrolls.append($0) }
  }

  private func track(_ log: Log) -> TimelineTrack {
    TimelineTrack(zones: ProfilingSampleData.track, label: "Main thread")
      .visible(start: 0, end: 24)
      .onHoverZone { log.hovers.append($0) }
      .onSelectZone { log.selected.append($0) }
      .onDoubleClickZone { log.doubles.append($0) }
      .onPan { log.pans.append($0) }
      .onZoom { log.zooms.append(($0, $1)) }
  }

  private func setOption(_ held: Bool, _ h: UIHarness) {
    h.input.apply(.flagsChanged(keyCode: 58, flags: held ? .option : []))
  }

  // MARK: Frame strip

  func testFrameStripHoverReportsTheBarAndClickSelectsIt() {
    let log = Log()
    let element = self.strip(log).frame(width: 520)
    let h = self.harness(element)
    let strip = try! XCTUnwrap(h.first(FrameStrip.self))
    // The fourth bar: past the 40 point gutter, 7 points a bar.
    let point = strip.hitPosition + float2(ProfilingMetrics.gutter + 7 * 3 + 2, strip.hitSize.y * 0.5)
    h.move(to: point)
    XCTAssertEqual(strip.engine.hovered, 3)
    XCTAssertEqual(log.hovers.last ?? nil, 3)
    h.click(at: point)
    XCTAssertEqual(log.selected, [3])
    // Over the gutter there is no bar.
    h.move(to: strip.hitPosition + float2(10, strip.hitSize.y * 0.5))
    XCTAssertEqual(strip.engine.hovered, -1)
    XCTAssertEqual(log.hovers.count, 2, "once on the bar, once off it")
    XCTAssertNil(log.hovers[1])
  }

  func testFrameStripDragSelectsARangeAndTheWheelScrolls() {
    let log = Log()
    let h = self.harness(self.strip(log).frame(width: 520))
    let strip = try! XCTUnwrap(h.first(FrameStrip.self))
    let y = strip.hitPosition.y + strip.hitSize.y * 0.5
    let bar = { (i: Int) in strip.hitPosition.x + ProfilingMetrics.gutter + Float(i) * 7 + 2 }
    h.mouseDown(at: float2(bar(10), y))
    h.mouseDrag(to: float2(bar(14), y))
    XCTAssertEqual(strip.engine.dragRange, 10..<15, "the drag in progress is shaded")
    h.mouseUp(at: float2(bar(14), y))
    XCTAssertEqual(log.ranges, [10..<15])
    XCTAssertNil(strip.engine.dragRange)
    XCTAssertEqual(log.selected, [], "a drag is not a click")

    h.scroll(by: float2(0, 14), at: float2(bar(5), y))
    XCTAssertEqual(log.scrolls, [-2], "content moving down shows earlier frames")
  }

  func testFrameStripHoverRedrawsWithoutLayout() {
    let log = Log()
    let h = self.harness(self.strip(log).frame(width: 520))
    let strip = try! XCTUnwrap(h.first(FrameStrip.self))
    let y = strip.hitPosition.y + strip.hitSize.y * 0.5
    h.move(to: float2(strip.hitPosition.x + 60, y))
    let passes = h.context.layoutPasses, renders = h.renders
    h.move(to: float2(strip.hitPosition.x + 70, y))
    XCTAssertGreaterThan(h.renders, renders, "a hover redraws")
    XCTAssertEqual(h.context.layoutPasses, passes, "and lays nothing out")
  }

  func testFrameStripLiveDataRedrawsOnlyWhenItChanges() {
    let log = Log()
    let strip = self.strip(log)
    let h = self.harness(strip.frame(width: 520))
    _ = h.settle()
    let renders = h.renders, passes = h.context.layoutPasses
    let data = ProfilingSampleData.frames
    strip.update(phases: data.phases, kinds: data.kinds)
    h.step(frames: 2)
    XCTAssertEqual(h.renders, renders, "the same frames draw nothing")
    var changed = data.phases
    changed[0] += 3
    strip.update(phases: changed, kinds: data.kinds)
    h.step(frames: 2)
    XCTAssertGreaterThan(h.renders, renders)
    XCTAssertEqual(h.context.layoutPasses, passes, "new data changes no size")
  }

  // MARK: Timeline track

  func testTimelineTrackSelectsTheZoneUnderAClick() {
    let log = Log()
    let h = self.harness(self.track(log).frame(width: 560))
    let track = try! XCTUnwrap(h.first(TimelineTrack.self))
    XCTAssertEqual(track.hitSize.y, track.engine.contentHeight)
    // Row 0, 20 points in: the first root zone.
    let point = track.hitPosition + float2(20, ProfilingMetrics.rowHeight * 0.5)
    h.move(to: point)
    XCTAssertEqual(track.engine.hovered, 0)
    XCTAssertEqual(log.hovers.last ?? nil, 0)
    h.click(at: point)
    XCTAssertEqual(log.selected, [0])
    h.click(at: point, count: 2)
    XCTAssertEqual(log.doubles, [0])
    // Between two rows (the 2 point gap) nothing is there.
    h.move(to: track.hitPosition + float2(20, ProfilingMetrics.rowHeight + 1))
    XCTAssertEqual(track.engine.hovered, -1)
  }

  func testTimelineTrackPansOnDragAndZoomsOnOptionScroll() {
    let log = Log()
    let h = self.harness(self.track(log).frame(width: 560))
    let track = try! XCTUnwrap(h.first(TimelineTrack.self))
    let pxPerMs = 560.0 / 24
    let y = track.hitPosition.y + 5
    h.drag(from: float2(track.hitPosition.x + 300, y), to: float2(track.hitPosition.x + 250, y))
    XCTAssertEqual(log.pans.reduce(0, +), 50 / pxPerMs, accuracy: 0.01, "dragging left moves the range later")
    XCTAssertEqual(log.selected, [], "a drag is not a click")

    let before = log.pans.count
    h.scroll(by: float2(-28, 0), at: float2(track.hitPosition.x + 100, y))
    XCTAssertEqual(log.pans.count, before + 1)
    XCTAssertEqual(log.pans.last ?? 0, 28 / pxPerMs, accuracy: 0.01)

    self.setOption(true, h)
    h.scroll(by: float2(0, 20), at: float2(track.hitPosition.x + 280, y))
    self.setOption(false, h)
    let zoom = try! XCTUnwrap(log.zooms.last)
    XCTAssertEqual(zoom.0, exp(0.2), accuracy: 1e-6)
    XCTAssertEqual(zoom.1, 280 / pxPerMs, accuracy: 0.01, "about the time under the pointer")
  }

  func testTimelineTrackLaysOutOnlyWhenItsRowsChange() {
    let log = Log()
    let track = self.track(log)
    let h = self.harness(track.frame(width: 560))
    _ = h.settle()
    let tall = track.hitSize.y
    var roots = TimelineZones(names: ProfilingSampleData.track.names)
    let all = ProfilingSampleData.track
    for i in 0..<all.count where all.depth[i] == 0 {
      roots.start.append(all.start[i]); roots.end.append(all.end[i]); roots.depth.append(0)
      roots.hue.append(all.hue[i]); roots.name.append(all.name[i])
    }
    let passes = h.context.layoutPasses
    track.update(zones: roots)
    h.step(frames: 2)
    XCTAssertGreaterThan(h.context.layoutPasses, passes, "fewer rows is a new height")
    XCTAssertEqual(track.hitSize.y, ProfilingMetrics.rowHeight)
    XCTAssertLessThan(track.hitSize.y, tall)
    let again = h.context.layoutPasses, renders = h.renders
    track.update(zones: roots)
    h.step(frames: 2)
    XCTAssertEqual(h.context.layoutPasses, again)
    XCTAssertEqual(h.renders, renders, "the same zones draw nothing")
  }

  // MARK: Flame graph

  func testFlameGraphSelectsTheNodeUnderAClick() {
    let log = Log()
    let nodes = ProfilingSampleData.flame
    let graph = FlameGraph(nodes: nodes, label: "Flame")
      .onHoverNode { log.hovers.append($0) }
      .onSelectNode { log.selected.append($0) }
    let h = self.harness(graph.frame(width: 560))
    let flame = try! XCTUnwrap(h.first(FlameGraph.self))
    XCTAssertEqual(flame.hitSize.y, flame.engine.contentHeight)
    // The deepest row's first box, a quarter of the way in at its depth.
    let deepest = nodes.depth.firstIndex(of: nodes.depth.max()!)!
    let x = (nodes.x0[deepest] + nodes.x1[deepest]) * 0.5 * 560
    let y = Float(nodes.depth[deepest]) * ProfilingMetrics.rowPitch + ProfilingMetrics.rowHeight * 0.5
    let point = flame.hitPosition + float2(x, y)
    h.move(to: point)
    XCTAssertEqual(flame.engine.hovered, deepest)
    h.click(at: point)
    XCTAssertEqual(log.selected, [deepest])
    let passes = h.context.layoutPasses, renders = h.renders
    h.move(to: flame.hitPosition + float2(x, ProfilingMetrics.rowPitch * 0.5))
    XCTAssertGreaterThan(h.renders, renders)
    XCTAssertEqual(h.context.layoutPasses, passes, "hover redraws only")
  }

  // MARK: Automation and size

  func testEachIsOneLabelledAutomationItemWithTightBounds() throws {
    let h = UIHarness(size: float2(600, 400)) {
      VStack(alignment: .leading, spacing: 8) {
        FrameStrip(phases: ProfilingSampleData.frames.phases, phaseCount: 7, kinds: ProfilingSampleData.frames.kinds, hues: ProfilingSampleData.phaseHues, label: "Frames").frame(width: 520)
        TimelineTrack(zones: ProfilingSampleData.track, label: "Main thread").visible(start: 0, end: 24).frame(width: 560)
        FlameGraph(nodes: ProfilingSampleData.flame, label: "Flame").frame(width: 560)
      }.padding(16)
    }
    h.step(frames: 2)
    for (type, label) in [(FrameStrip.self as ProfilingView.Type, "Frames"), (TimelineTrack.self, "Main thread"), (FlameGraph.self, "Flame")] {
      let view = try XCTUnwrap(h.all(ProfilingView.self).first { Swift.type(of: $0) == type })
      XCTAssertEqual(view.automationLabel, label)
      let bounds = try XCTUnwrap(view.paintBounds)
      XCTAssertEqual(bounds.min, view.hitPosition)
      XCTAssertEqual(bounds.max - bounds.min, view.hitSize)
    }
  }

  // MARK: Goldens

  func testGoldens() {
    for theme in [Theme.light, .dark] {
      let name = theme.appearance == .light ? "light" : "dark"
      let data = ProfilingSampleData.frames
      let elements: [(String, UIElement)] = [
        ("frame-strip", FrameStrip(phases: data.phases, phaseCount: 7, kinds: data.kinds, hues: ProfilingSampleData.phaseHues, selected: 20)
          .range(40..<46).frame(width: 520)),
        ("timeline-track", TimelineTrack(zones: ProfilingSampleData.track, selected: 4).visible(start: 0, end: 24).frame(width: 560)),
        ("flame-graph", FlameGraph(nodes: ProfilingSampleData.flame, selected: 5).frame(width: 560)),
      ]
      for (title, element) in elements {
        let h = UIHarness(size: float2(600, 120)) { element.padding(16).background(.contentBackground) }
        h.context.setTheme(theme)
        h.step(frames: 2)
        assertSnapshot(h.snapshot(), named: "\(title)-\(name)", testCase: self)
        // The theme is the thread's too: put it back, as the other golden tests do.
        h.context.setTheme(.light)
      }
    }
  }
}
