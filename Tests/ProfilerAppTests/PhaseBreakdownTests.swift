import Foundation
import ImmediateUI
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import Profiler

final class PhaseBreakdownTests: XCTestCase {
  func testSyntheticPhasesAreSevenPerFrameAndNeverNegative() {
    let capture = SyntheticCapture.make(frames: 240, seed: 1)
    var cache = PhaseCache()
    cache.update(capture)
    XCTAssertEqual(cache.kinds.count, capture.frames.count)
    XCTAssertEqual(cache.phases.count, capture.frames.count * 7)
    XCTAssertTrue(cache.phases.allSatisfy { $0 >= 0 })
    for (i, frame) in capture.frames.enumerated() {
      let expected: FrameKind = !frame.drawn ? .idle : frame.waking ? .wake : .drawn
      XCTAssertEqual(cache.kinds[i], expected, "frame \(i)")
    }
    XCTAssertTrue(cache.kinds.contains(.idle))
    XCTAssertTrue(cache.kinds.contains(.wake))
    // A drawn synthetic frame has update, render and the sibling grid phases.
    let drawn = capture.frames.firstIndex { $0.drawn && !$0.waking }!
    for phase in Phase.allCases {
      XCTAssertGreaterThan(cache.phases[drawn * 7 + phase.rawValue], 0, phase.title)
    }
  }

  func testOnlyNewFramesAreComputedAndAnotherCaptureStartsOver() {
    var cache = PhaseCache()
    let first = SyntheticCapture.make(frames: 40, seed: 1)
    cache.update(first)
    let before = cache.phases
    cache.update(first)
    XCTAssertEqual(cache.phases, before)
    let second = SyntheticCapture.make(frames: 20, seed: 2)
    cache.update(second)
    XCTAssertEqual(cache.kinds.count, 20)
    XCTAssertEqual(cache.phases.count, 140)
  }

  /// Graphics2D's zones nest inside "render": the UI's render time is what is left of it.
  func testNestedPhasesAreTakenOutOfUIRender() {
    func ticks(_ ms: Double) -> UInt64 { UInt64(ms * 1_000_000) }
    let base: UInt64 = 1_000_000
    var names: [String] = []
    func id(_ text: String) -> UInt32 {
      if let i = names.firstIndex(of: text) { return UInt32(i + 1) }
      names.append(text)
      return UInt32(names.count)
    }
    var events: [ProfilerEvent] = []
    var t = base
    func emit(_ kind: ProfilerEventKind, _ name: String = "", value: Int64 = 0, flags: UInt8 = 0) {
      events.append(ProfilerEvent(time: t, kind: kind, name: name.isEmpty ? 0 : id(name), value: value, flags: flags))
    }
    func advance(_ ms: Double) { t += ticks(ms) }
    emit(.frameBegin, value: 1)
    emit(.zoneBegin, "update"); advance(1); emit(.zoneEnd, "update")
    emit(.zoneBegin, "render")
    advance(2)
    emit(.zoneBegin, "encode"); advance(0.5); emit(.zoneEnd, "encode")
    emit(.zoneBegin, "gridMapping"); advance(0.25); emit(.zoneEnd, "gridMapping")
    advance(1)
    emit(.zoneEnd, "render")
    emit(.zoneBegin, "gpuWait"); advance(0.5); emit(.zoneEnd, "gpuWait")
    emit(.frameEnd, value: 1, flags: ProfilerFrameFlags.drawn.rawValue)
    var out: [UInt8] = []
    ProfilerFormat.appendJSON(.hello, ProfilerChunk.Hello(app: "T", pid: 1, configuration: "debug", numer: 1, denom: 1, start: base, sampler: false, allocations: false), to: &out)
    ProfilerFormat.appendNamed(.thread, id: 1, "Window", to: &out)
    for (k, name) in names.enumerated() { ProfilerFormat.appendNamed(.string, id: UInt32(k + 1), name, to: &out) }
    events.withUnsafeBufferPointer { ProfilerFormat.appendEvents(thread: 1, $0, to: &out) }
    ProfilerFormat.appendChunk(.end, payload: [], to: &out)
    let capture = Capture.decode(Data(out))
    XCTAssertEqual(capture.frames.count, 1)
    var cache = PhaseCache()
    cache.update(capture)
    func phase(_ p: Phase) -> Double { Double(cache.phases[p.rawValue]) }
    XCTAssertEqual(phase(.update), 1, accuracy: 0.001)
    XCTAssertEqual(phase(.encode), 0.5, accuracy: 0.001)
    XCTAssertEqual(phase(.gridMapping), 0.25, accuracy: 0.001)
    XCTAssertEqual(phase(.gpuWait), 0.5, accuracy: 0.001)
    // render lasted 2 + 0.5 + 0.25 + 1 = 3.75 ms; 0.75 of it is the nested phases.
    XCTAssertEqual(phase(.uiRender), 3.0, accuracy: 0.001)
    XCTAssertEqual(cache.kinds, [.drawn])
  }
}
