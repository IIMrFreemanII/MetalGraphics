import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import Profiler

@MainActor
final class ProfilerSessionTests: XCTestCase {
  private var session: ProfilerSession!

  override func setUp() {
    session = ProfilerSession()
  }

  private func temporaryFile(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
  }

  func testLoadSyntheticReplacesTheCaptureAndSelectsTheSlowestFrame() {
    session.loadSynthetic(frames: 240, seed: 1)
    XCTAssertEqual(session.capture.frames.count, 240)
    XCTAssertEqual(session.captureName, "Synthetic")
    XCTAssertEqual(session.phases.frameCount, 240)
    let selected = try! XCTUnwrap(session.selectedFrame)
    let f = session.capture.frames[selected]
    let ms = session.capture.milliseconds(from: f.start, to: f.end)
    let all = session.capture.frames.filter { $0.drawn && !$0.waking }.map { session.capture.milliseconds(from: $0.start, to: $0.end) }
    XCTAssertEqual(ms, all.max()!, accuracy: 1e-9)
  }

  func testSelectingAZoneByNameAndTheTimelineFollowingTheFrame() {
    session.loadSynthetic()
    session.selectFrame(120)
    XCTAssertEqual(session.selectedFrame, 120)
    let f = session.capture.frames[120]
    let start = session.ms(f.start), end = session.ms(f.end)
    XCTAssertLessThan(session.visibleStart, start)
    XCTAssertGreaterThan(session.visibleEnd, end)
    XCTAssertTrue(session.selectZone(named: "layout"))
    let ref = try! XCTUnwrap(session.selectedZone)
    let thread = session.capture.thread(id: ref.thread)!
    XCTAssertEqual(session.capture.name(thread.zones.name[ref.index]), "layout")
    XCTAssertGreaterThanOrEqual(thread.zones.start[ref.index], f.start)
    XCTAssertLessThanOrEqual(thread.zones.start[ref.index], f.end)
    XCTAssertFalse(session.selectZone(named: "noSuchZone"))
    let other = session.capture.frames.indices.first { $0 > 50 && session.capture.frames[$0].drawn && !session.capture.frames[$0].waking }!
    XCTAssertTrue(session.selectZone(named: "layout", in: other))
    XCTAssertEqual(session.selectedFrame, other)
    let model = try! XCTUnwrap(session.inspectorModel())
    XCTAssertEqual(model.name, "layout")
    XCTAssertEqual(model.path, "update › layout")
    XCTAssertEqual(model.frame, other)
    XCTAssertGreaterThan(model.count, 100)
    XCTAssertEqual(model.histogram.reduce(0, +), model.count)
    XCTAssertFalse(model.children.isEmpty)
    // Another frame drops the zone; the window moves to it again.
    session.selectFrame(10)
    XCTAssertNil(session.selectedZone)
  }

  func testZoomAndPanMath() {
    session.loadSynthetic()
    session.setTimeline(start: 10, end: 20)
    session.zoom(by: 2, around: 12)
    // The point under the pointer stays at the same fraction of the window.
    XCTAssertEqual(session.visibleStart, 12 - 0.2 * 5, accuracy: 1e-9)
    XCTAssertEqual(session.visibleEnd - session.visibleStart, 5, accuracy: 1e-9)
    session.pan(byMilliseconds: 3)
    XCTAssertEqual(session.visibleStart, 12 - 0.2 * 5 + 3, accuracy: 1e-9)
    session.zoom(by: 0.5, around: session.visibleStart)
    XCTAssertEqual(session.visibleEnd - session.visibleStart, 10, accuracy: 1e-9)
    // After a zoom, following frames leaves the window alone; selecting a frame frames it again.
    let before = (session.visibleStart, session.visibleEnd)
    session.selectFrame(5)
    XCTAssertNotEqual(session.visibleStart, before.0)
  }

  func testRangesAndTabsAndFollow() {
    session.loadSynthetic()
    session.selectRange(10..<20)
    XCTAssertEqual(session.frameRange, 10..<20)
    session.selectRange(nil)
    XCTAssertNil(session.frameRange)
    session.selectRange(230..<500)
    XCTAssertEqual(session.frameRange, 230..<240)
    session.setTab(.stats)
    XCTAssertEqual(session.bottomTab, .stats)
    session.setFollow(false)
    XCTAssertFalse(session.follow)
  }

  func testSaveAndOpenRoundTrip() throws {
    session.loadSynthetic(frames: 100, seed: 3)
    let url = temporaryFile("trace.mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    try session.save(to: url)
    XCTAssertEqual(session.captureURL, url)
    let other = ProfilerSession()
    try other.open(url)
    XCTAssertEqual(other.capture.frames.count, 100)
    XCTAssertEqual(other.captureName, url.lastPathComponent)
    XCTAssertNotNil(other.selectedFrame)
    XCTAssertGreaterThan(other.bytesReceived, 0)
    XCTAssertThrowsError(try other.open(temporaryFile("missing.mgtrace")))
  }

  func testTimelineTracksAndTracksOfTheWindow() {
    session.loadSynthetic()
    session.selectFrame(120)
    let tracks = session.timelineTracks()
    XCTAssertFalse(tracks.isEmpty)
    let main = tracks[0]
    XCTAssertTrue(main.zones.count > 5)
    XCTAssertEqual(main.indices.count, main.zones.count)
    XCTAssertTrue(main.zones.names.contains("layout"))
    // The same window again comes from the cache.
    XCTAssertEqual(session.timelineTracks().first?.zones.count, main.zones.count)
    XCTAssertGreaterThan(session.gpuTrack().count, 0)
    XCTAssertTrue(session.hasSamples)
    XCTAssertFalse(session.sampleLane().isEmpty)
    XCTAssertFalse(session.counterLane("malloc.count").points.isEmpty)
  }

  func testStateSaveAndRestoreThroughTheCommands() async throws {
    let shared = ProfilerSession.shared
    shared.reset()
    defer { shared.reset() }
    let commands = ProfilerAutomation.commands
    let url = temporaryFile("state.mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    _ = try await commands["profiler.synthetic"]!(["frames": 120])
    _ = try await commands["profiler.save"]!(["path": .string(url.path)])
    _ = try await commands["profiler.selectFrames"]!(["frame": 33])
    _ = try await commands["profiler.selectFrames"]!(["from": 10, "to": 19])
    _ = try await commands["profiler.tab"]!(["tab": "redraws"])
    _ = try await commands["profiler.follow"]!(["on": false])
    let saved = try await commands["state.save"]!(.null)
    XCTAssertEqual(saved["tab"].string, "redraws")
    shared.reset()
    XCTAssertEqual(shared.capture.frames.count, 0)
    let restored = try await commands["state.restore"]!(saved)
    XCTAssertEqual(restored["frameCount"].number, 120)
    XCTAssertEqual(restored["selectedFrame"].number, 33)
    XCTAssertEqual(restored["range"]["from"].number, 10)
    XCTAssertEqual(restored["range"]["to"].number, 19)
    XCTAssertEqual(restored["tab"].string, "redraws")
    XCTAssertEqual(restored["follow"].bool, false)
  }

  func testCommandsValidateTheirArguments() async throws {
    let shared = ProfilerSession.shared
    shared.reset()
    defer { shared.reset() }
    let commands = ProfilerAutomation.commands
    _ = try await commands["profiler.synthetic"]!(["frames": 50])
    let bad: [(String, AutomationValue)] = [
      ("profiler.selectFrames", ["frame": 99]), ("profiler.tab", ["tab": "nope"]), ("profiler.open", ["path": "relative"]),
      ("profiler.timeline", ["start": 5, "end": 1]), ("profiler.attach", ["pid": 1]), ("profiler.selectZone", ["name": "absent"]),
    ]
    for (name, arguments) in bad {
      do {
        _ = try await commands[name]!(arguments)
        XCTFail("\(name) accepted \(arguments)")
      } catch is AutomationError {}
    }
    let zones = try await commands["profiler.zones"]!(["top": 3])
    XCTAssertEqual(zones["zones"].array?.count, 3)
    let frames = try await commands["profiler.frames"]!(["from": 0, "to": 9])
    XCTAssertEqual(frames["count"].number, 10)
    let spikes = try await commands["profiler.spikes"]!(["count": 2])
    XCTAssertEqual(spikes["spikes"].array?.count, 2)
  }

  /// A `.mgtrace` of one thread's samples over one image, its addresses outside that image (so
  /// nothing runs `atos`: they resolve to their hex at once).
  private func sampledCapture(image path: String, samples: Int) throws -> URL {
    var bytes = ProfilerFormat.fileMagic
    ProfilerFormat.appendJSON(
      .hello, ProfilerChunk.Hello(app: "Test", pid: 1, configuration: "debug", numer: 1, denom: 1, start: 0, sampler: true, allocations: false),
      to: &bytes)
    ProfilerFormat.appendNamed(.thread, id: 1, "main", to: &bytes)
    ProfilerFormat.appendJSON(.images, [ProfilerChunk.Image(path: path, uuid: path, address: 0x1000, size: 0x1000)], to: &bytes)
    var payload: [UInt8] = []
    ProfilerFormat.appendUInt32(1, to: &payload)
    ProfilerFormat.appendUInt32(UInt32(samples), to: &payload)
    for i in 0..<samples {
      ProfilerFormat.appendUInt64(UInt64(i) * 1_000_000, to: &payload)
      ProfilerFormat.appendUInt32(2, to: &payload)
      ProfilerFormat.appendUInt32(0, to: &payload)
      ProfilerFormat.appendUInt64(0x90_0000 + UInt64(i % 7), to: &payload)
      ProfilerFormat.appendUInt64(0xA0_0000, to: &payload)
    }
    ProfilerFormat.appendChunk(.samples, payload: payload, to: &bytes)
    ProfilerFormat.appendChunk(.end, payload: [], to: &bytes)
    let url = temporaryFile("sampled.mgtrace")
    try Data(bytes).write(to: url)
    return url
  }

  private func waitForSymbols() {
    let deadline = Date().addingTimeInterval(5)
    while session.symbolsPending && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    XCTAssertFalse(session.symbolsPending)
  }

  /// Background symbolication takes only the samples that arrived since it last ran: asked again
  /// with nothing new (as a window or a polling command asks), it starts nothing, so it is never
  /// "symbolicating" forever under someone who keeps asking.
  func testSymbolsArePrefetchedOnceForSamplesThatDidNotChange() throws {
    try session.open(sampledCapture(image: "/nonexistent/A", samples: 50))
    session.prefetchSymbols()
    waitForSymbols()
    let names = Set(session.capture.sampleFlameRows(nil, symbols: session.displaySymbols).map(\.name))
    XCTAssertTrue(names.contains("0x900000"), "\(names)")
    session.prefetchSymbols()
    XCTAssertFalse(session.symbolsPending)
  }

  /// Each capture opened gets a symbolicator over its own images, even when the last one had as
  /// many: names never come from another capture's binaries.
  func testEachCaptureIsSymbolicatedAgainstItsOwnImages() throws {
    try session.open(sampledCapture(image: "/nonexistent/A", samples: 5))
    let first = try XCTUnwrap(session.symbols as? Symbolicator)
    try session.open(sampledCapture(image: "/nonexistent/B", samples: 5))
    let second = try XCTUnwrap(session.symbols as? Symbolicator)
    XCTAssertFalse(first === second)
    // And its samples are fetched afresh.
    session.prefetchSymbols()
    XCTAssertTrue(session.symbolsPending)
    waitForSymbols()
  }
}
