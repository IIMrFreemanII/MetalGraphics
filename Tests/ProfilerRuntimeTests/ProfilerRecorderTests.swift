import XCTest
@testable import ProfilerRuntime

/// Reads a recording back: every chunk's kind and payload, decoded enough to check.
struct Decoded {
  var hellos: [ProfilerChunk.Hello] = []
  var threads: [UInt32: String] = [:]
  var strings: [UInt32: String] = [:]
  var events: [(thread: UInt32, event: ProfilerEvent)] = []
  var dropped: [UInt32: UInt64] = [:]
  var trees: [ProfilerChunk.Tree] = []
  var ended = false

  init(_ data: Data) {
    data.withUnsafeBytes { raw in
      ProfilerFormat.forEachChunk(in: raw) { kind, _, payload in
        switch kind {
        case .hello: if let h = try? JSONDecoder().decode(ProfilerChunk.Hello.self, from: Data(payload)) { hellos.append(h) }
        case .thread: let n = ProfilerFormat.named(payload); threads[n.id] = n.text
        case .string: let n = ProfilerFormat.named(payload); strings[n.id] = n.text
        case .events:
          let e = ProfilerFormat.events(in: payload)
          events += e.events.map { (e.thread, $0) }
        case .dropped: dropped[ProfilerFormat.readUInt32(payload, 0)] = ProfilerFormat.readUInt64(payload, 8)
        case .tree: if let t = try? JSONDecoder().decode(ProfilerChunk.Tree.self, from: Data(payload)) { trees.append(t) }
        case .end: ended = true
        default: break
        }
      }
    }
  }

  func names(_ kind: ProfilerEventKind) -> [String] {
    events.filter { $0.event.kind == kind.rawValue }.map { strings[$0.event.name] ?? "?" }
  }
}

final class ProfilerRecorderTests: XCTestCase {
  func testEventIs24Bytes() {
    XCTAssertEqual(MemoryLayout<ProfilerEvent>.stride, 24)
  }

  func testRecordsZonesInOrderWithTheirNamesAndThread() {
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    recorder.start(sink: sink)
    let buffer = recorder.registerCurrentThread(name: "Test thread", sampled: false)
    recorder.emit(.zoneBegin, "outer")
    recorder.emit(.zoneBegin, "inner")
    recorder.emit(.zoneEnd, "inner")
    recorder.emit(.zoneEnd, "outer")
    recorder.stop()

    let d = Decoded(sink.bytes)
    XCTAssertEqual(d.hellos.count, 1)
    XCTAssertTrue(d.ended)
    XCTAssertTrue(sink.isClosed)
    XCTAssertEqual(d.threads[buffer.id], "Test thread")
    XCTAssertEqual(d.names(.zoneBegin), ["outer", "inner"])
    XCTAssertEqual(d.names(.zoneEnd), ["inner", "outer"])
    let times = d.events.map(\.event.time)
    XCTAssertEqual(times, times.sorted())
    XCTAssertTrue(d.events.allSatisfy { $0.thread == buffer.id })
  }

  func testTheSameLiteralGetsOneIDAndStringsAreSentOnce() {
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    recorder.start(sink: sink)
    for _ in 0..<100 { recorder.emit(.counter, "shapes", value: 7) }
    recorder.stop()
    let d = Decoded(sink.bytes)
    let ids = Set(d.events.map(\.event.name))
    XCTAssertEqual(ids.count, 1)
    XCTAssertEqual(d.strings.values.filter { $0 == "shapes" }.count, 1)
    XCTAssertEqual(d.events.count, 100)
    XCTAssertTrue(d.events.allSatisfy { $0.event.value == 7 })
  }

  func testAFullRingDropsAndReportsTheDrops() {
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    recorder.start(sink: sink)
    let buffer = recorder.registerCurrentThread(name: "Busy", sampled: false)
    let extra = 100
    for _ in 0..<(ProfilerRecorder.ringCapacity + extra) {
      buffer.push(ProfilerEvent(time: 1, kind: .counter))
    }
    // The collector may have drained part of the ring meanwhile; then fewer are dropped.
    XCTAssertLessThanOrEqual(buffer.dropped, extra)
    recorder.stop()
    let d = Decoded(sink.bytes)
    XCTAssertEqual(d.events.count + buffer.dropped, ProfilerRecorder.ringCapacity + extra)
    if buffer.dropped > 0 { XCTAssertEqual(d.dropped[buffer.id], UInt64(buffer.dropped)) }
  }

  func testThreadsRecordIntoTheirOwnRings() {
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    recorder.start(sink: sink)
    let group = DispatchGroup()
    for i in 0..<4 {
      group.enter()
      let t = Thread {
        recorder.registerCurrentThread(name: "Worker \(i)", sampled: false)
        for _ in 0..<1000 { recorder.emit(.zoneBegin, "work"); recorder.emit(.zoneEnd, "work") }
        group.leave()
      }
      t.start()
    }
    group.wait()
    recorder.stop()
    let d = Decoded(sink.bytes)
    XCTAssertEqual(d.events.count, 8000)
    let perThread = Dictionary(grouping: d.events, by: \.thread)
    XCTAssertEqual(perThread.count, 4)
    for (_, events) in perThread {
      XCTAssertEqual(events.count, 2000)
      // Within a thread, begins and ends alternate.
      for (k, e) in events.enumerated() {
        XCTAssertEqual(e.event.kind, k % 2 == 0 ? ProfilerEventKind.zoneBegin.rawValue : ProfilerEventKind.zoneEnd.rawValue)
      }
    }
    XCTAssertEqual(Set(d.threads.values), ["Worker 0", "Worker 1", "Worker 2", "Worker 3"])
  }

  func testNothingIsRecordedWhileStopped() {
    let recorder = ProfilerRecorder()
    let buffer = recorder.registerCurrentThread(name: "T", sampled: false)
    let sink = ProfilerMemorySink()
    // Pushed before start: discarded when the recording starts.
    buffer.push(ProfilerEvent(time: 1, kind: .counter))
    recorder.start(sink: sink)
    recorder.emit(.mark, "after")
    recorder.stop()
    let d = Decoded(sink.bytes)
    XCTAssertEqual(d.names(.mark), ["after"])
    XCTAssertEqual(d.events.count, 1)
  }

  func testASecondRecordingRepeatsTheThreadsAndStrings() {
    let recorder = ProfilerRecorder()
    recorder.registerCurrentThread(name: "Main", sampled: false)
    let first = ProfilerMemorySink()
    recorder.start(sink: first)
    recorder.emit(.mark, "one")
    recorder.stop()
    let second = ProfilerMemorySink()
    recorder.start(sink: second)
    recorder.emit(.mark, "one")
    recorder.stop()
    let d = Decoded(second.bytes)
    XCTAssertEqual(d.names(.mark), ["one"])
    XCTAssertTrue(d.threads.values.contains("Main"))
  }

  func testTypeNamesDropGenericArguments() {
    let recorder = ProfilerRecorder()
    let buffer = recorder.registerCurrentThread(name: "T", sampled: false)
    let id = recorder.id(of: Array<Int>.self, in: buffer)
    XCTAssertEqual(recorder.string(id), "Array")
    XCTAssertEqual(recorder.id(of: Array<Int>.self, in: buffer), id)
  }

  func testTreesAndChunksGoOutWithTheNextDrain() {
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    recorder.start(sink: sink)
    recorder.emitTree(.init(window: 3, time: 5, nodes: [.init(id: 1, parent: 0, type: "VStack", label: "", x: 0, y: 0, w: 10, h: 10)]))
    recorder.drain()
    XCTAssertEqual(Decoded(sink.bytes).trees.first?.nodes.first?.type, "VStack")
    recorder.stop()
  }

  func testFileSinkWritesTheMagicThenChunks() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID()).mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    let recorder = ProfilerRecorder()
    recorder.start(sink: try ProfilerFileSink(url: url))
    recorder.emit(.mark, "x")
    recorder.stop()
    let data = try Data(contentsOf: url)
    XCTAssertEqual(Array(data.prefix(8)), ProfilerFormat.fileMagic)
    XCTAssertEqual(Decoded(data.dropFirst(8)).names(.mark), ["x"])
  }

  func testTheCallSitesFollowTheFlag() {
    // In a normal build the API records nothing even while recording; with MG_PROFILER it does.
    let sink = ProfilerMemorySink()
    ProfilerRecorder.shared.start(sink: sink)
    Profiler.zone("flagged") {}
    Profiler.counter("flagCounter", 1)
    ProfilerRecorder.shared.stop()
    let d = Decoded(sink.bytes)
    XCTAssertEqual(d.names(.zoneBegin).contains("flagged"), Profiler.isCompiledIn)
    XCTAssertEqual(Profiler.isRecording, false)
  }

  func testWindowIDsAreUnique() {
    let a = Profiler.newWindow(title: "A")
    let b = Profiler.newWindow(title: "B")
    XCTAssertNotEqual(a, b)
  }

  func testAStopForAnotherSinkLeavesTheRecordingRunning() {
    let recorder = ProfilerRecorder()
    let old = ProfilerMemorySink()
    let current = ProfilerMemorySink()
    recorder.start(sink: old)
    recorder.start(sink: current)
    // The first owner going away late must not end the recording that replaced its own.
    recorder.stop(only: old)
    XCTAssertTrue(recorder.isRecording)
    recorder.stop(only: current)
    XCTAssertFalse(recorder.isRecording)
    XCTAssertTrue(old.isClosed && current.isClosed)
  }

  func testAStopRacingAStartNeverEndsTheNewRecording() {
    // A slow stop hook (the sampler's can wait for its thread) must not let a stop that began
    // before a start end the recording that start made.
    let recorder = ProfilerRecorder()
    recorder.onStop.append { usleep(50_000) }
    let first = ProfilerMemorySink()
    recorder.start(sink: first)
    let stopping = Thread { recorder.stop(only: first) }
    stopping.start()
    usleep(10_000)
    let second = ProfilerMemorySink()
    recorder.start(sink: second)
    usleep(100_000)
    XCTAssertTrue(recorder.isRecording)
    recorder.stop()
  }
}
