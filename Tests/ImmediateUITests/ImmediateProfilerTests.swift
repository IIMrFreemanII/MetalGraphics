@testable import ImmediateUI
@testable import MetalGraphicsCore
import XCTest

/// The profiler's call sites in an immediate frame: nothing recorded in a normal build, the
/// frame's passes as zones in one made with `MG_PROFILER=1`.
@MainActor
final class ImmediateProfilerTests: XCTestCase {
  func testAnImmediateFrameRecordsItsPasses() {
    let h = ImmediateHarness { ui in ui.text("Hello") }
    let sink = ProfilerMemorySink()
    ProfilerRecorder.shared.start(sink: sink)
    h.context.invalidateRender()
    h.step(frames: 2)
    ProfilerRecorder.shared.stop()

    var strings: [UInt32: String] = [:]
    var events: [ProfilerEvent] = []
    sink.bytes.withUnsafeBytes { raw in
      ProfilerFormat.forEachChunk(in: raw) { kind, _, payload in
        switch kind {
        case .string: let n = ProfilerFormat.named(payload); strings[n.id] = n.text
        case .events: events += ProfilerFormat.events(in: payload).events
        default: break
        }
      }
    }
    let zones = Set(events.filter { $0.kind == ProfilerEventKind.zoneBegin.rawValue }.map { strings[$0.name] ?? "?" })
    let redraws = events.filter { $0.kind == ProfilerEventKind.redraw.rawValue }
    if Profiler.isCompiledIn {
      for name in ["record", "immediateLayout", "layout", "interaction", "hash", "draw"] {
        XCTAssertTrue(zones.contains(name), "missing zone \(name); got \(zones.sorted())")
      }
      XCTAssertFalse(redraws.isEmpty, "a changed frame hash records a redraw")
    } else {
      XCTAssertTrue(zones.isEmpty)
      XCTAssertTrue(redraws.isEmpty)
    }
  }
}
