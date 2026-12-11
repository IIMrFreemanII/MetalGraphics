import XCTest
import ProfilerRuntime
@testable import ProfilerModel

/// The phase table (`FramePhase`, `PhaseTable`, `Capture.phaseBreakdown`): how a sample's stack
/// and the zones open at it decide its phase, in recordings of all three UIs.
final class PhaseTests: XCTestCase {
  /// One UI thread (id 1) with frames, zones and samples; addresses resolve through `names`.
  private struct Recording {
    var stream = StreamBuilder()
    var names: [UInt64: String] = [:]
    var strings: [String: UInt32] = [:]
    var events: [ProfilerEvent] = []
    var samples: [(time: UInt64, stack: [UInt64])] = []
    var waiting: Set<Int> = []
    var nextAddress: UInt64 = 0x1000

    init() {
      self.stream.hello()
      self.stream.thread(1, "Window")
    }

    mutating func id(_ text: String) -> UInt32 {
      if let known = self.strings[text] { return known }
      let id = UInt32(self.strings.count + 1)
      self.strings[text] = id
      self.stream.string(id, text)
      return id
    }

    mutating func frame(_ from: Double, _ to: Double) {
      self.events.append(ev(from, .frameBegin, value: 1))
      self.events.append(ev(to, .frameEnd, value: 1, flags: ProfilerFrameFlags.drawn.rawValue))
    }

    mutating func zone(_ name: String, _ from: Double, _ to: Double) {
      let n = self.id(name)
      self.events.append(ev(from, .zoneBegin, n))
      self.events.append(ev(to, .zoneEnd, n))
    }

    /// A sample at `time` of `stack`, symbols innermost first.
    mutating func sample(_ time: Double, _ stack: [String], waiting: Bool = false) {
      let addresses = stack.map { name -> UInt64 in
        self.nextAddress += 4
        self.names[self.nextAddress] = name
        return self.nextAddress
      }
      if waiting { self.waiting.insert(self.samples.count) }
      self.samples.append((ms(time), addresses))
    }

    mutating func capture() -> Capture {
      self.events.sort { $0.time < $1.time }
      self.stream.events(thread: 1, self.events)
      self.stream.samples(thread: 1, self.samples, waiting: self.waiting)
      self.stream.end()
      return Capture.decode(self.stream.data)
    }

    var symbols: StaticSymbols { StaticSymbols(self.names) }
  }

  /// The phase of a single sample of `stack`, inside zone `zone` when given.
  private func phase(_ stack: [String], zone: String? = nil) -> FramePhase {
    var r = Recording()
    r.frame(0, 10)
    if let zone { r.zone(zone, 1, 9) }
    r.sample(5, stack)
    let breakdown = r.capture().phaseBreakdown(symbols: r.symbols)
    return breakdown.rows.first { $0.samples > 0 }?.phase ?? .other
  }

  func testTheRecordedStacksOfAllThreeUIsKeepTheirPhases() throws {
    struct Fixture: Decodable { var app: String; var phase: String; var zone: String?; var stack: [String] }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phase-stacks.json")
    let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
    XCTAssertEqual(Set(fixtures.map(\.app)), ["swiftui", "metalgraphics", "immediate"])
    for f in fixtures {
      XCTAssertEqual(self.phase(f.stack, zone: f.zone).rawValue, f.phase, "\(f.app) \(f.phase) in \(f.zone ?? "no zone"): \(f.stack.prefix(6))")
    }
  }

  func testAPreciseZoneDecidesOverSymbols() {
    XCTAssertEqual(self.phase(["swift_retain", "Foo.bar()"], zone: "layout"), .layout)
    XCTAssertEqual(self.phase(["memmove", "Graphics2D.endFrame()"], zone: "encode"), .commit)
    XCTAssertEqual(self.phase(["x"], zone: "record"), .state)
    XCTAssertEqual(self.phase(["x"], zone: "driver"), .driver)
    XCTAssertEqual(self.phase(["x"], zone: "gpuWait"), .gpuWait)
  }

  func testCoreTextAnywhereIsTextEvenInALayoutZone() {
    XCTAssertEqual(self.phase(["memmove", "TTypesetter::FinishEncoding()", "CTLineCreateWithAttributedString", "Text.calcSize"], zone: "layout"), .text)
  }

  /// By zone alone, Core Text in a layout zone is layout: what the zones' exact times count.
  func testTheByZoneTimesFollowTheZonesOnly() {
    var r = Recording()
    r.frame(0, 10)
    r.zone("layout", 0, 10)
    r.sample(1, ["CTLineCreateWithAttributedString"]); r.sample(2, ["a"])
    let b = r.capture().phaseBreakdown(symbols: r.symbols)
    XCTAssertEqual(b.row(.text)?.samples, 1)
    XCTAssertEqual(b.row(.layout)?.samples, 1)
    XCTAssertEqual(b.byZoneMsPerFrame, ["layout": 2], "both samples by zone, one ms apart, over one frame")
    // A coarse zone (SwiftUI's commit) counts nothing by zone.
    var c = Recording()
    c.frame(0, 10)
    c.zone("commit", 0, 10)
    c.sample(1, ["a"]); c.sample(2, ["a"])
    XCTAssertEqual(c.capture().phaseBreakdown(symbols: c.symbols).byZoneMsPerFrame, [:])
  }

  func testTheMostSpecificTierWinsAndThenTheInnermost() {
    // Layout under the attribute graph: layout.
    XCTAssertEqual(self.phase(["AGGraphGetValue", "StackLayout.sizeThatFits(_:)", "AG::Graph::UpdateStack::update()"]), .layout)
    // The attribute graph alone under Core Animation's commit: state.
    XCTAssertEqual(self.phase(["AG::Subgraph::update(unsigned int)", "CA::Transaction::commit()"]), .state)
    // Only Core Animation's commit: commit.
    XCTAssertEqual(self.phase(["objc_msgSend", "CA::Transaction::commit()"]), .commit)
    // A display list built inside a layout pass: the innermost specific one.
    XCTAssertEqual(self.phase(["RB::DisplayList::draw()", "StackLayout.placeSubviews"]), .drawing)
  }

  func testACoarseZoneDecidesOnlyWhenNoSymbolDoes() {
    XCTAssertEqual(self.phase(["AG::Subgraph::update(unsigned int)"], zone: "commit"), .state)
    XCTAssertEqual(self.phase(["objc_msgSend"], zone: "commit"), .commit)
  }

  func testTheRunLoopCountsOnlyNearTheLeaf() {
    XCTAssertEqual(self.phase(["mach_msg2_trap", "__CFRunLoopServiceMachPort", "__CFRunLoopRun"]), .runLoop)
    // A wait as it is really stacked: the service call four frames above the trap.
    XCTAssertEqual(
      self.phase([Symbolicator.kernelTrap, "mach_msg2_internal", "mach_msg_overwrite", "mach_msg", "__CFRunLoopServiceMachPort", "__CFRunLoopRun"]),
      .runLoop)
    XCTAssertEqual(self.phase(["a", "b", "c", "d", "e", "f", "__CFRunLoopDoSources0", "__CFRunLoopRun"]), .other)
  }

  func testTheProfilersOwnWorkIsItsOwnPhase() {
    XCTAssertEqual(self.phase(["memmove", "ProfilerImages.snapshot()"], zone: "render"), .profiler)
  }

  func testWaitingSamplesAreLeftOutAndTimesArePerFrame() {
    var r = Recording()
    r.frame(0, 4)
    r.frame(5, 9)
    r.zone("layout", 0, 4)
    r.zone("render", 5, 9)
    // One sample a millisecond: three running in layout, one in render, two waiting.
    r.sample(1, ["a"]); r.sample(2, ["a"]); r.sample(3, ["a"])
    r.sample(6, ["b"]); r.sample(7, ["c"], waiting: true); r.sample(8, ["c"], waiting: true)
    let b = r.capture().phaseBreakdown(symbols: r.symbols)
    XCTAssertEqual(b.running, 4)
    XCTAssertEqual(b.waiting, 2)
    XCTAssertEqual(b.frames, 2)
    XCTAssertEqual(b.intervalMs, 1, accuracy: 1e-9)
    XCTAssertEqual(b.row(.layout)?.samples, 3)
    XCTAssertEqual(b.row(.layout)?.share ?? 0, 0.75, accuracy: 1e-9)
    XCTAssertEqual(b.row(.layout)?.msPerFrame ?? 0, 1.5, accuracy: 1e-9, "3 samples × 1 ms over 2 frames")
    XCTAssertEqual(b.row(.drawing)?.samples, 1)
    XCTAssertEqual(b.rows.map(\.phase), FramePhase.allCases)
  }

  func testUnmatchedSamplesAreListedBySymbol() {
    var r = Recording()
    r.frame(0, 10)
    r.sample(1, ["mystery()"]); r.sample(2, ["mystery()"]); r.sample(3, ["other()"])
    let b = r.capture().phaseBreakdown(symbols: r.symbols)
    XCTAssertEqual(b.row(.other)?.samples, 3)
    XCTAssertEqual(b.unmatched.first, PhaseBreakdown.Symbol(symbol: "mystery()", samples: 2))
  }

  func testAFrameRangeNarrowsTheSamplesAndZones() {
    var r = Recording()
    r.frame(0, 4)
    r.frame(5, 9)
    r.zone("layout", 0, 4)
    r.zone("render", 5, 9)
    r.sample(1, ["a"]); r.sample(6, ["b"]); r.sample(7, ["b"])
    let capture = r.capture()
    let b = capture.phaseBreakdown(1..<2, symbols: r.symbols)
    XCTAssertEqual(b.frames, 1)
    XCTAssertEqual(b.row(.layout)?.samples, 0)
    XCTAssertEqual(b.row(.drawing)?.samples, 2)
    XCTAssertEqual(capture.zonePhaseTimes(1..<2).msPerFrame, ["build drawing": 4])
  }

  func testZoneTimesGoToTheNearestMappedZoneLessTheirChildren() {
    var r = Recording()
    r.frame(0, 10)
    r.zone("update", 0, 6)      // state, less its layout child: 2 ms
    r.zone("layout", 1, 5)      // layout: 4 ms, less nothing mapped below
    r.zone("custom", 2, 3)      // unmapped: goes to layout
    r.zone("render", 6, 10)     // drawing: 4 ms
    let times = r.capture().zonePhaseTimes()
    XCTAssertEqual(times.frames, 1)
    XCTAssertEqual(times.msPerFrame["state, diffing"] ?? 0, 2, accuracy: 1e-9)
    XCTAssertEqual(times.msPerFrame["layout"] ?? 0, 4, accuracy: 1e-9)
    XCTAssertEqual(times.msPerFrame["build drawing"] ?? 0, 4, accuracy: 1e-9)
  }

  func testOnlyTheThreadsFramesRanOnCount() {
    var r = Recording()
    r.frame(0, 10)
    r.sample(5, ["a"])
    r.stream.thread(2, "Main thread")
    r.stream.samples(thread: 2, [(ms(5), [0x9999])])
    let b = r.capture().phaseBreakdown(symbols: r.symbols)
    XCTAssertEqual(b.threads, ["Window"])
    XCTAssertEqual(b.running, 1)
  }
}
