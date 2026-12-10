@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import XCTest

/// The profiler's call sites in the frame passes. In a normal build they compile to nothing and
/// a recording holds no zones; in a build made with `MG_PROFILER=1` they appear.
@MainActor
final class ProfilerInstrumentationTests: XCTestCase {
  private struct Decoded {
    var strings: [UInt32: String] = [:]
    var events: [ProfilerEvent] = []
    var trees: [ProfilerChunk.Tree] = []

    init(_ data: Data) {
      data.withUnsafeBytes { raw in
        ProfilerFormat.forEachChunk(in: raw) { kind, _, payload in
          switch kind {
          case .string: let n = ProfilerFormat.named(payload); strings[n.id] = n.text
          case .events: events += ProfilerFormat.events(in: payload).events
          case .tree: if let t = try? JSONDecoder().decode(ProfilerChunk.Tree.self, from: Data(payload)) { trees.append(t) }
          default: break
          }
        }
      }
    }

    func names(_ kind: ProfilerEventKind) -> Set<String> {
      Set(events.filter { $0.kind == kind.rawValue }.map { strings[$0.name] ?? "?" })
    }

    func count(_ kind: ProfilerEventKind) -> Int { events.filter { $0.kind == kind.rawValue }.count }
  }

  func testAFrameRecordsItsZonesFramesAndRedraws() throws {
    let scene = RetainedScene("Profiled", id: "profiled", defaultSize: CGSize(width: 320, height: 240)) { _ in
      VStack(spacing: 8) {
        Text("Hello")
        Text("World")
      }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    app.settle()

    let sink = ProfilerMemorySink()
    ProfilerRecorder.shared.start(sink: sink)
    window.context.invalidateLayout(of: window.root)
    // A new background shades the whole window, so the GPU runs a frame.
    window.renderer.setBackground(float4(0.1, 0.2, 0.3, 1))
    app.step(frames: 3)
    // A window's frame is waited for by the next one: wait here, so its GPU times are reported.
    window.renderer.graphics2D?.waitForGPU()
    window.renderer.emitProfilerTree()
    ProfilerRecorder.shared.stop()

    let d = Decoded(sink.bytes)
    if Profiler.isCompiledIn {
      let zones = d.names(.zoneBegin)
      for name in ["update", "layout", "render", "paintOrder", "encode"] {
        XCTAssertTrue(zones.contains(name), "missing zone \(name); got \(zones.sorted())")
      }
      XCTAssertGreaterThanOrEqual(d.count(.frameBegin), 1)
      XCTAssertEqual(d.count(.frameBegin), d.count(.frameEnd))
      let layoutRedraws = d.events.filter { $0.kind == ProfilerEventKind.redraw.rawValue && $0.flags & ProfilerRedrawFlags.layout.rawValue != 0 }
      XCTAssertFalse(layoutRedraws.isEmpty, "invalidateLayout records a layout redraw")
      XCTAssertTrue(d.names(.counter).contains("elements"))
      // The whole frame's GPU time always arrives; per-pass timestamps where the device samples them.
      let gpu = d.names(.gpuPass)
      XCTAssertTrue(gpu.contains("frame"), "got GPU passes \(gpu.sorted())")
      print("profiler GPU passes recorded: \(gpu.sorted())")
      for event in d.events where event.kind == ProfilerEventKind.gpuPass.rawValue {
        XCTAssertGreaterThan(UInt64(event.value), event.time)
      }
      // A pass lies inside (or within a millisecond of) its frame: the clocks were mapped right.
      var info = mach_timebase_info_data_t()
      mach_timebase_info(&info)
      let slack = UInt64(1_000_000 * Double(info.denom) / Double(info.numer))
      let passes = d.events.filter { $0.kind == ProfilerEventKind.gpuPass.rawValue }
      if let frame = passes.first(where: { d.strings[$0.name] == "frame" }) {
        for pass in passes where d.strings[pass.name] != "frame" {
          XCTAssertGreaterThanOrEqual(pass.time + slack, frame.time, "\(d.strings[pass.name] ?? "?") starts before its frame")
          XCTAssertLessThanOrEqual(UInt64(pass.value), UInt64(frame.value) + slack, "\(d.strings[pass.name] ?? "?") ends after its frame")
        }
      }
      let tree = try XCTUnwrap(d.trees.last)
      XCTAssertEqual(tree.window, window.renderer.profilerWindow)
      XCTAssertTrue(tree.nodes.contains { $0.type == "Text" && $0.label == "Hello" })
    } else {
      XCTAssertEqual(d.count(.zoneBegin), 0)
      XCTAssertEqual(d.count(.frameBegin), 0)
      XCTAssertEqual(d.count(.redraw), 0)
      XCTAssertTrue(d.trees.isEmpty)
    }
  }

  func testElementProfilerIDsAreStableAndDistinct() {
    let a = Text("a")
    let b = Text("b")
    XCTAssertEqual(a.profilerID, a.profilerID)
    XCTAssertNotEqual(a.profilerID, b.profilerID)
  }
}
