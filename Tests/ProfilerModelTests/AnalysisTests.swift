import XCTest
import ProfilerRuntime
@testable import ProfilerModel

final class AnalysisTests: XCTestCase {
  /// Four frames on one thread with known numbers (ticks are nanoseconds):
  ///   0: 0-10 ms drawn   update 0.5-6.5 (layout 1-4), render 7-9
  ///   1: 16-20 ms drawn  update 16.5-19.5 (layout 17-18)
  ///   2: 32-40 ms drawn, waking
  ///   3: 48-49 ms not drawn
  private func tiny() -> Capture {
    var s = StreamBuilder()
    s.hello()
    s.thread(1, "Window")
    s.string(1, "update")
    s.string(2, "layout")
    s.string(3, "render")
    s.events(thread: 1, [
      ev(0, .frameBegin, value: 1),
      ev(0.5, .zoneBegin, 1), ev(1, .zoneBegin, 2), ev(4, .zoneEnd, 2), ev(6.5, .zoneEnd, 1),
      ev(7, .zoneBegin, 3), ev(9, .zoneEnd, 3),
      ev(10, .frameEnd, value: 1, flags: 1),
      ev(16, .frameBegin, value: 1),
      ev(16.5, .zoneBegin, 1), ev(17, .zoneBegin, 2), ev(18, .zoneEnd, 2), ev(19.5, .zoneEnd, 1),
      ev(20, .frameEnd, value: 1, flags: 1),
      ev(32, .frameBegin, value: 1), ev(40, .frameEnd, value: 1, flags: 3),
      ev(48, .frameBegin, value: 1), ev(49, .frameEnd, value: 1, flags: 0),
    ])
    s.end()
    return Capture.decode(s.data)
  }

  func testFrameStatsExactValues() {
    let stats = tiny().frameStats()
    XCTAssertEqual(stats.frames, 4)
    XCTAssertEqual(stats.drawn, 3)
    XCTAssertEqual(stats.wakes, 1)
    XCTAssertEqual(stats.meanMs, 7, accuracy: 1e-9)
    XCTAssertEqual(stats.p50Ms, 4, accuracy: 1e-9)
    XCTAssertEqual(stats.p95Ms, 10, accuracy: 1e-9)
    XCTAssertEqual(stats.maxMs, 10, accuracy: 1e-9)
    XCTAssertEqual(stats.slow, 0)
    XCTAssertEqual(stats.histogram.count, 32)
    XCTAssertEqual(stats.histogram[4], 1)
    XCTAssertEqual(stats.histogram[10], 1)
    XCTAssertEqual(stats.histogram.reduce(0, +), 2)
    XCTAssertEqual(tiny().frameStats(1..<2).meanMs, 4, accuracy: 1e-9)
  }

  func testSlowFramesAndTheOverflowBin() {
    var s = StreamBuilder()
    s.hello()
    s.events(thread: 1, [
      ev(0, .frameBegin, value: 1), ev(50, .frameEnd, value: 1, flags: 1),
      ev(60, .frameBegin, value: 1), ev(70, .frameEnd, value: 1, flags: 1),
    ])
    let stats = Capture.decode(s.data).frameStats()
    XCTAssertEqual(stats.slow, 1)
    XCTAssertEqual(stats.histogram[31], 1)
    XCTAssertEqual(stats.histogram[10], 1)
  }

  func testZoneStatsAndSelfTime() {
    let c = tiny()
    let stats = c.zoneStats()
    XCTAssertEqual(stats.map(\.name), ["update", "layout", "render"])
    let update = stats[0]
    XCTAssertEqual(update.count, 2)
    XCTAssertEqual(update.totalMs, 9, accuracy: 1e-9)
    XCTAssertEqual(update.selfMs, 5, accuracy: 1e-9)
    XCTAssertEqual(update.meanMs, 4.5, accuracy: 1e-9)
    XCTAssertEqual(update.p50Ms, 3, accuracy: 1e-9)
    XCTAssertEqual(update.p95Ms, 6, accuracy: 1e-9)
    XCTAssertEqual(update.maxMs, 6, accuracy: 1e-9)
    XCTAssertEqual(stats[1].totalMs, 4, accuracy: 1e-9)
    XCTAssertEqual(stats[1].selfMs, 4, accuracy: 1e-9)
    let first = c.zoneStat("update", frames: 0..<1)
    XCTAssertEqual(first?.totalMs ?? 0, 6, accuracy: 1e-9)
    XCTAssertEqual(first?.selfMs ?? 0, 3, accuracy: 1e-9)
    XCTAssertEqual(c.zoneStat("layout")?.count, 2)
    XCTAssertNil(c.zoneStat("nothing"))
  }

  func testZoneIndicesIncludeRunningAncestors() {
    let c = tiny()
    let thread = c.thread(id: 1)!
    // Zones: 0 update, 1 layout, 2 render, 3 update, 4 layout.
    XCTAssertEqual(c.zoneIndices(thread: thread, from: ms(3), to: ms(8)), [0, 1, 2])
    XCTAssertEqual(c.zoneIndices(thread: thread, from: ms(5), to: ms(6)), [0])
    XCTAssertEqual(c.zoneIndices(thread: thread, from: ms(30), to: ms(31)), [])
    XCTAssertEqual(c.zoneIndices(thread: thread, from: 0, to: ms(100)), [0, 1, 2, 3, 4])
  }

  func testFlameRowsOnKnownNumbers() {
    let rows = tiny().flameRows()
    XCTAssertEqual(rows.map(\.name), ["frame", "update", "layout", "render"], "same-name siblings merge")
    XCTAssertEqual(rows.map(\.depth), [0, 1, 2, 1])
    XCTAssertEqual(rows[0].totalMs, 23, accuracy: 1e-9)
    XCTAssertEqual(rows[1].totalMs, 9, accuracy: 1e-9)
    XCTAssertEqual(rows[1].x1, 9.0 / 23.0, accuracy: 1e-9)
    XCTAssertEqual(rows[3].x0, rows[1].x1, accuracy: 1e-9)
    XCTAssertEqual(rows[2].path, ["update", "layout"])
  }

  func testFlameRowsOnTheSyntheticCaptureAreNestedAndDisjoint() {
    let c = SyntheticCapture.make()
    let rows = c.flameRows()
    let expected = c.frames.reduce(0.0) { $0 + c.milliseconds(from: $1.start, to: $1.end) }
    XCTAssertEqual(rows[0].totalMs, expected, accuracy: 1e-6)
    XCTAssertEqual(rows[0].x0, 0)
    XCTAssertEqual(rows[0].x1, 1)
    XCTAssertEqual(rows.filter { $0.path == ["update"] }.count, 1)
    for (i, row) in rows.enumerated() where row.depth > 0 {
      let parent = rows[..<i].last { $0.depth == row.depth - 1 }!
      XCTAssertGreaterThanOrEqual(row.x0, parent.x0 - 1e-12)
      XCTAssertLessThanOrEqual(row.x1, parent.x1 + 1e-12)
    }
    // Siblings under one parent do not overlap.
    for (i, parent) in rows.enumerated() {
      var cursor = parent.x0
      var k = i + 1
      while k < rows.count, rows[k].depth > parent.depth {
        if rows[k].depth == parent.depth + 1 {
          XCTAssertGreaterThanOrEqual(rows[k].x0, cursor - 1e-12)
          cursor = rows[k].x1
        }
        k += 1
      }
    }
  }

  func testSampleFlameRowsAndCategories() {
    let c = SyntheticCapture.make()
    let symbols = SyntheticCapture.symbols
    let rows = c.sampleFlameRows(symbols: symbols)
    XCTAssertEqual(rows[0].name, "all samples")
    // Samples within the frames' spans: the sum of the frame durations, not the whole capture.
    XCTAssertEqual(rows[0].totalMs, c.frames.reduce(0.0) { $0 + c.milliseconds(from: $1.start, to: $1.end) }, accuracy: 1e-6)
    XCTAssertEqual(rows[1].name, "UIContext.update()", "every stack starts there, outermost first")
    XCTAssertEqual(rows[1].x0, 0)
    XCTAssertEqual(rows[1].x1, 1, accuracy: 1e-9)
    XCTAssertTrue(rows.contains { $0.name == "swift_retain" })

    let categories = c.sampleCategories(symbols: symbols)
    XCTAssertEqual(categories.count, SampleCategory.allCases.count)
    XCTAssertEqual(categories.map(\.fraction).reduce(0, +), 1, accuracy: 1e-9)
    XCTAssertEqual(categories.map(\.fraction), categories.map(\.fraction).sorted(by: >))
    XCTAssertEqual(categories[0].category, .ownCode)
    XCTAssertGreaterThan(categories.first { $0.category == .arc }!.fraction, 0)
    XCTAssertGreaterThan(categories.first { $0.category == .coreText }!.fraction, 0)

    let some = c.sampleFlameRows(0..<10, symbols: symbols)
    XCTAssertLessThan(some[0].totalMs, rows[0].totalMs)
  }

  func testCategoryOfSymbol() {
    XCTAssertEqual(Capture.category(of: "swift_retain"), .arc)
    XCTAssertEqual(Capture.category(of: "swift_beginAccess"), .exclusivity)
    XCTAssertEqual(Capture.category(of: "CTLineDraw"), .coreText)
    XCTAssertEqual(Capture.category(of: "UIContext.update"), .ownCode)
    XCTAssertEqual(Capture.category(of: "Dictionary.subscript.getter"), .hashing)
    XCTAssertEqual(Capture.category(of: "malloc"), .malloc)
    XCTAssertEqual(Capture.category(of: "swift_dynamicCast"), .castsGenerics)
    XCTAssertEqual(Capture.category(of: "outlined init with copy of Foo"), .structCopies)
  }

  func testRedrawSummaryAndTrail() {
    let c = SyntheticCapture.make()
    let all = c.redrawSummary()
    XCTAssertEqual(all.count, 4)
    XCTAssertEqual(Set(all.map(\.type)), ["Button", "TextEditor", "Gutter", "Toolbar"])
    XCTAssertEqual(all[0].type, "TextEditor")
    XCTAssertEqual(all[0].lastCause, "text")
    XCTAssertEqual(all[0].count, all[0].layouts + all[0].renders)
    XCTAssertGreaterThan(all[0].layouts, 0)
    XCTAssertEqual(all.map(\.count), all.map(\.count).sorted(by: >))
    let early = c.redrawSummary(0..<10)
    XCTAssertLessThan(early.reduce(0) { $0 + $1.count }, all.reduce(0) { $0 + $1.count })

    let trail = c.redrawTrail(element: all[0].element)
    XCTAssertEqual(trail.count, all[0].count)
    XCTAssertEqual(trail.map(\.time), trail.map(\.time).sorted(by: >))
    XCTAssertTrue(trail.allSatisfy { $0.frame != nil && ["layout", "render"].contains($0.kind) && $0.cause == "text" })
    XCTAssertEqual(c.redrawTrail(element: all[0].element, 0..<10).count, early.first { $0.element == all[0].element }?.count)
  }

  func testCountersAndGPUPasses() {
    let c = SyntheticCapture.make()
    let shapes = c.counterPerFrame("shapes")
    XCTAssertEqual(shapes.count, c.frames.count, "an idle frame carries the last value")
    XCTAssertTrue(shapes.allSatisfy { (180..<220).contains($0.value) })
    XCTAssertEqual(c.counterPerFrame("shapes", 0..<5).count, 5)
    XCTAssertTrue(c.counterPerFrame("nope").isEmpty)

    let drawn = c.frames.first { $0.drawn }!
    let passes = c.gpuPasses(frame: drawn.index)
    XCTAssertEqual(passes.map { c.name($0.name) }, ["shapes", "text", "glass"])
    XCTAssertTrue(passes.allSatisfy { $0.start >= drawn.start })
    let idle = c.frames.first { !$0.drawn }!
    XCTAssertTrue(c.gpuPasses(frame: idle.index).isEmpty)
    XCTAssertTrue(c.gpuPasses(frame: 10_000).isEmpty)
  }

  func testSpikesFindTheInjectedFramesWithLayout() {
    let c = SyntheticCapture.make()
    let spikes = c.spikes(count: 2)
    XCTAssertEqual(spikes.count, 2)
    XCTAssertEqual(Set(spikes.map(\.frame)), [80, 160])
    XCTAssertGreaterThanOrEqual(spikes[0].ms, spikes[1].ms)
    for spike in spikes {
      XCTAssertTrue(spike.zones.contains { $0.name == "layout" })
      XCTAssertLessThanOrEqual(spike.zones.count, 5)
      XCTAssertTrue(spike.zones.allSatisfy { $0.ms > $0.medianMs })
    }
    XCTAssertEqual(c.spikes(count: 5).count, 5)
  }

  func testSummary() {
    let c = SyntheticCapture.make()
    let s = c.summary()
    XCTAssertEqual(s.app, "Editor")
    XCTAssertEqual(s.frames, 240)
    XCTAssertEqual(s.drawn, 238)
    XCTAssertEqual(s.wakes, 2)
    XCTAssertGreaterThan(s.durationMs, 1900)
    XCTAssertGreaterThan(s.meanMs, 2)
    XCTAssertLessThan(s.meanMs, 6)
    XCTAssertGreaterThanOrEqual(s.p95Ms, s.meanMs)
    XCTAssertEqual(s.topZones.count, 10)
    XCTAssertEqual(c.summary(top: 3).topZones.count, 3)
    XCTAssertEqual(s.gpuMeanMs, 1.2, accuracy: 0.15)
    XCTAssertTrue((1200...1400).contains(s.allocationsPerFrame) || s.allocationsPerFrame > 1000)
    XCTAssertEqual(s.dropped, 0)
    let data = try? JSONEncoder().encode(s)
    XCTAssertEqual(try? JSONDecoder().decode(CaptureSummary.self, from: data ?? Data()), s)
    XCTAssertEqual(c.summary(0..<10).frames, 10)
  }

  func testCompareShowsALongerLayout() {
    let a = SyntheticCapture.make(seed: 1)
    let b = SyntheticCapture.make(seed: 1)
    for thread in b.threads {
      for i in 0..<thread.zones.count where b.name(thread.zones.name[i]) == "layout" {
        let start = thread.zones.start[i]
        thread.zones.end[i] = start + (thread.zones.end[i] - start) * 2
      }
    }
    let result = Capture.compare(a, nil, b, nil)
    let layout = result.rows.first { $0.name == "layout" }!
    XCTAssertGreaterThan(layout.deltaPercent, 50)
    XCTAssertEqual(layout.aCount, layout.bCount)
    XCTAssertGreaterThan(layout.bMeanMs, layout.aMeanMs)
    let same = Capture.compare(a, nil, a, nil)
    XCTAssertTrue(same.rows.allSatisfy { $0.deltaPercent == 0 })
    XCTAssertEqual(result.a, a.frameStats())
  }

  func testCompareRowsForNamesOnOneSide() {
    let a = tiny()
    var s = StreamBuilder()
    s.hello()
    s.string(1, "brand new")
    s.events(thread: 1, [ev(0, .frameBegin, value: 1), ev(1, .zoneBegin, 1), ev(2, .zoneEnd, 1), ev(3, .frameEnd, value: 1, flags: 1)])
    let b = Capture.decode(s.data)
    let rows = Capture.compare(a, nil, b, nil).rows
    XCTAssertEqual(rows.first { $0.name == "brand new" }?.deltaPercent, 100)
    XCTAssertEqual(rows.first { $0.name == "update" }?.deltaPercent, -100)
  }
}
