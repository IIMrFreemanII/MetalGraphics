import XCTest
@testable import ProfilerRuntime

private final class Box {
  var value: Int
  init(_ value: Int) { self.value = value }
}

final class ProfilerAllocationsTests: XCTestCase {
  override func tearDown() {
    ProfilerRecorder.shared.stop()
    ProfilerAllocations.stopCounting()
    super.tearDown()
  }

  func testAFrameReportsTheAllocationsItMade() throws {
    try XCTSkipUnless(ProfilerAllocations.isAvailable, "no malloc_logger in this libmalloc")
    ProfilerAllocations.install()
    let recorder = ProfilerRecorder.shared
    let sink = ProfilerMemorySink()
    let buffer = recorder.registerCurrentThread(name: "Allocating thread", sampled: false)
    recorder.start(sink: sink, options: .init(sampler: false, allocations: true))

    var keep: [Box] = []
    for i in 0..<200 { keep.append(Box(i)) }
    var arrays: [[Int]] = []
    for i in 0..<20 { arrays.append(Array(repeating: i, count: 64)) }
    ProfilerAllocations.reportFrame(buffer)
    XCTAssertEqual(keep.count + arrays.count, 220)
    recorder.stop()

    let decoded = Decoded(sink.bytes)
    let counts = decoded.events.filter { $0.event.kind == ProfilerEventKind.counter.rawValue && decoded.strings[$0.event.name] == "malloc.count" }
    let bytes = decoded.events.filter { $0.event.kind == ProfilerEventKind.counter.rawValue && decoded.strings[$0.event.name] == "malloc.bytes" }
    let frees = decoded.events.filter { $0.event.kind == ProfilerEventKind.counter.rawValue && decoded.strings[$0.event.name] == "free.count" }
    XCTAssertEqual(counts.count, 1)
    XCTAssertEqual(bytes.count, 1)
    XCTAssertEqual(frees.count, 1)
    XCTAssertGreaterThanOrEqual(counts.first?.event.value ?? 0, 200)
    XCTAssertGreaterThanOrEqual(bytes.first?.event.value ?? 0, 200 * 16)
    XCTAssertEqual(counts.first?.thread, buffer.id)
  }

  func testTheHookComesOutWhenTheRecordingStops() throws {
    try XCTSkipUnless(ProfilerAllocations.isAvailable, "no malloc_logger in this libmalloc")
    ProfilerAllocations.install()
    let recorder = ProfilerRecorder.shared
    let buffer = recorder.registerCurrentThread(name: "Allocating thread", sampled: false)
    recorder.start(sink: ProfilerMemorySink(), options: .init(sampler: false, allocations: true))
    recorder.stop()
    let before = buffer.mallocs.load(ordering: .relaxed)
    var keep: [Box] = []
    for i in 0..<100 { keep.append(Box(i)) }
    XCTAssertEqual(keep.count, 100)
    XCTAssertEqual(buffer.mallocs.load(ordering: .relaxed), before)
  }

  func testNothingIsReportedWithoutTheOption() throws {
    try XCTSkipUnless(ProfilerAllocations.isAvailable, "no malloc_logger in this libmalloc")
    ProfilerAllocations.install()
    let recorder = ProfilerRecorder.shared
    let sink = ProfilerMemorySink()
    let buffer = recorder.registerCurrentThread(name: "Allocating thread", sampled: false)
    recorder.start(sink: sink, options: .init(sampler: false, allocations: false))
    ProfilerAllocations.reportFrame(buffer)
    recorder.stop()
    XCTAssertTrue(Decoded(sink.bytes).events.filter { $0.event.kind == ProfilerEventKind.counter.rawValue }.isEmpty)
  }
}
