import XCTest
import ProfilerRuntime
@testable import ProfilerModel

/// Builds a chunk stream by hand, with the format's own helpers.
struct StreamBuilder {
  var bytes: [UInt8] = []

  var data: Data { Data(self.bytes) }

  mutating func hello(app: String = "Test", start: UInt64 = 0, numer: UInt32 = 1, denom: UInt32 = 1) {
    ProfilerFormat.appendJSON(
      .hello, ProfilerChunk.Hello(app: app, pid: 1, configuration: "debug", numer: numer, denom: denom, start: start, sampler: false, allocations: false),
      to: &self.bytes)
  }

  mutating func thread(_ id: UInt32, _ name: String) { ProfilerFormat.appendNamed(.thread, id: id, name, to: &self.bytes) }
  mutating func string(_ id: UInt32, _ text: String) { ProfilerFormat.appendNamed(.string, id: id, text, to: &self.bytes) }

  mutating func events(thread: UInt32, _ events: [ProfilerEvent]) {
    events.withUnsafeBufferPointer { ProfilerFormat.appendEvents(thread: thread, $0, to: &self.bytes) }
  }

  /// `waiting`: the indices of the samples taken while the thread waited.
  mutating func samples(thread: UInt32, _ samples: [(time: UInt64, stack: [UInt64])], waiting: Set<Int> = []) {
    var payload: [UInt8] = []
    ProfilerFormat.appendUInt32(thread, to: &payload)
    ProfilerFormat.appendUInt32(UInt32(samples.count), to: &payload)
    for (i, s) in samples.enumerated() {
      ProfilerFormat.appendUInt64(s.time, to: &payload)
      ProfilerFormat.appendUInt32(UInt32(s.stack.count), to: &payload)
      ProfilerFormat.appendUInt32(waiting.contains(i) ? ProfilerSampleFlags.waiting.rawValue : 0, to: &payload)
      for a in s.stack { ProfilerFormat.appendUInt64(a, to: &payload) }
    }
    ProfilerFormat.appendChunk(.samples, payload: payload, to: &self.bytes)
  }

  mutating func dropped(thread: UInt32, _ total: UInt64) {
    var payload: [UInt8] = []
    ProfilerFormat.appendUInt32(thread, to: &payload)
    ProfilerFormat.appendUInt32(0, to: &payload)
    ProfilerFormat.appendUInt64(total, to: &payload)
    ProfilerFormat.appendChunk(.dropped, payload: payload, to: &self.bytes)
  }

  mutating func end() { ProfilerFormat.appendChunk(.end, payload: [], to: &self.bytes) }
}

/// Milliseconds as ticks (the tests use a 1:1 timebase, so ticks are nanoseconds).
func ms(_ x: Double) -> UInt64 { UInt64(x * 1_000_000) }

func ev(_ time: Double, _ kind: ProfilerEventKind, _ name: UInt32 = 0, value: Int64 = 0, flags: UInt8 = 0, aux: UInt16 = 0) -> ProfilerEvent {
  ProfilerEvent(time: ms(time), kind: kind, name: name, value: value, flags: flags, aux: aux)
}

/// Everything observable about a capture, to compare two decodes.
func fingerprint(_ c: Capture) -> [String] {
  var out: [String] = []
  out.append("sessions \(c.sessions.count) ended \(c.isEnded) start \(c.startTicks) end \(c.endTicks) dropped \(c.dropped)")
  out.append("frames \(c.frames)")
  for t in c.threads {
    out.append("thread \(t.id) \(t.name) zones \(t.zones.count) \(t.zones.start.hashValue) \(t.zones.end.hashValue) \(t.zones.name.hashValue) samples \(t.samples.count) \(t.samples.addresses.hashValue)")
  }
  for key in c.counters.keys.sorted() { out.append("counter \(key) \(c.counters[key]!.time.hashValue) \(c.counters[key]!.value.hashValue)") }
  out.append("gpu \(c.gpuPasses)")
  out.append("redraws \(c.redraws)")
  out.append("windows \(c.windows.sorted { $0.key < $1.key })")
  out.append("trees \(c.trees.count) marks \(c.marks)")
  return out
}

final class CaptureTests: XCTestCase {
  func testZonesNestWithDepthAndParentAndAnUnmatchedEndIsIgnored() {
    var s = StreamBuilder()
    s.hello()
    s.thread(1, "Window")
    s.string(1, "a")
    s.string(2, "b")
    s.events(thread: 1, [
      ev(0, .zoneBegin, 1), ev(1, .zoneBegin, 2), ev(2, .zoneEnd, 2), ev(5, .zoneEnd, 1),
      ev(6, .zoneEnd, 1),
      ev(7, .zoneBegin, 2), ev(8, .zoneEnd, 2),
    ])
    s.end()
    let c = Capture.decode(s.data)
    let z = c.thread(id: 1)!.zones
    XCTAssertEqual(c.thread(id: 1)?.name, "Window")
    XCTAssertEqual(z.count, 3)
    XCTAssertEqual(z.depth, [0, 1, 0])
    XCTAssertEqual(z.parent, [-1, 0, -1])
    XCTAssertEqual(z.end, [ms(5), ms(2), ms(8)])
    XCTAssertEqual(z.name.map { c.name($0) }, ["a", "b", "b"])
    XCTAssertTrue(c.isEnded)
  }

  func testAnUnclosedZoneIsClosedAtTheSessionsLastEvent() {
    var s = StreamBuilder()
    s.hello()
    s.string(1, "a")
    s.string(2, "n")
    s.events(thread: 1, [ev(0, .zoneBegin, 1), ev(3, .counter, 2, value: 1)])
    var live = s
    let c = Capture.decode(live.data)
    XCTAssertEqual(c.thread(id: 1)!.zones.end, [.max], "open while the session runs")
    live.end()
    XCTAssertEqual(Capture.decode(live.data).thread(id: 1)!.zones.end, [ms(3)])
  }

  func testFramesPairPerThreadAndWindow() {
    var s = StreamBuilder()
    s.hello()
    s.events(thread: 1, [
      ev(1, .frameEnd, value: 1, flags: 1),
      ev(2, .frameBegin, value: 1), ev(6, .frameEnd, value: 1, flags: 3),
      ev(10, .frameBegin, value: 1), ev(12, .frameEnd, value: 1),
    ])
    let c = Capture.decode(s.data)
    XCTAssertEqual(c.frames.count, 2)
    XCTAssertEqual(c.frames[0], CaptureFrame(index: 0, window: 1, thread: 1, start: ms(2), end: ms(6), drawn: true, waking: true))
    XCTAssertFalse(c.frames[1].drawn)
    XCTAssertEqual(c.frames[1].index, 1)
  }

  func testRedrawCauseAndTypeAreRemapped() {
    var s = StreamBuilder()
    s.hello()
    s.string(3, "Button")
    s.string(9, "isHovered")
    s.events(thread: 1, [ev(1, .redraw, 3, value: 77, flags: 1, aux: 9)])
    let c = Capture.decode(s.data)
    let r = c.redraws[0]
    XCTAssertEqual(c.name(r.type), "Button")
    XCTAssertEqual(c.name(r.cause), "isHovered")
    XCTAssertEqual(r.element, 77)
    XCTAssertTrue(r.flags.contains(.layout))
  }

  func testTwoSessionsKeepTheirIdsApartAndShareStrings() {
    var s = StreamBuilder()
    s.hello(app: "One")
    s.thread(1, "Window A")
    s.string(1, "x")
    s.events(thread: 1, [ev(0, .zoneBegin, 1), ev(1, .zoneEnd, 1), ev(1, .windowName, 1, value: 1)])
    s.hello(app: "Two")
    s.thread(1, "Window B")
    s.string(1, "y")
    s.string(2, "x")
    s.events(thread: 1, [ev(0, .zoneBegin, 1), ev(1, .zoneEnd, 1), ev(2, .zoneBegin, 2), ev(3, .zoneEnd, 2), ev(3, .windowName, 1, value: 1)])
    s.end()
    let c = Capture.decode(s.data)
    XCTAssertEqual(c.sessions.map(\.app), ["One", "Two"])
    XCTAssertEqual(c.app, "Two")
    XCTAssertEqual(c.threads.count, 2)
    XCTAssertNotEqual(c.threads[0].id, c.threads[1].id)
    XCTAssertEqual(c.threads.map(\.name), ["Window A", "Window B"])
    XCTAssertEqual(c.threads[0].zones.name.map { c.name($0) }, ["x"])
    XCTAssertEqual(c.threads[1].zones.name.map { c.name($0) }, ["y", "x"])
    XCTAssertEqual(c.threads[0].zones.name[0], c.threads[1].zones.name[1], "the same text is one string")
    XCTAssertEqual(c.nameID("x"), c.threads[0].zones.name[0])
    XCTAssertEqual(Set(c.windows.values), ["x", "y"])
    XCTAssertEqual(c.windows.count, 2)
  }

  func testDroppedSumsTheLatestPerThread() {
    var s = StreamBuilder()
    s.hello()
    s.dropped(thread: 1, 5)
    s.dropped(thread: 1, 8)
    s.dropped(thread: 2, 3)
    XCTAssertEqual(Capture.decode(s.data).dropped, 11)
  }

  func testAppendOneByteAtATimeAndInRandomSplitsMatchesOneAppend() {
    let data = SyntheticCapture.data(frames: 40)
    let whole = Capture.decode(data)

    let bytewise = Capture()
    for i in 0..<data.count { bytewise.append(data.subdata(in: i..<(i + 1))) }
    XCTAssertEqual(fingerprint(bytewise), fingerprint(whole))

    var rng = SystemRandomNumberGenerator()
    let split = Capture()
    var offset = 0
    while offset < data.count {
      let n = min(Int.random(in: 1...3000, using: &rng), data.count - offset)
      split.append(data.subdata(in: offset..<(offset + n)))
      offset += n
    }
    XCTAssertEqual(fingerprint(split), fingerprint(whole))
    XCTAssertGreaterThan(whole.revision, 0)
  }

  func testRevisionCountsAppendsThatDecodedAChunk() {
    var s = StreamBuilder()
    s.hello()
    let c = Capture()
    c.append(Data(s.bytes.prefix(5)))
    XCTAssertEqual(c.revision, 0)
    c.append(Data(s.bytes.dropFirst(5)))
    XCTAssertEqual(c.revision, 1)
  }

  func testSaveAndLoadRoundTrip() throws {
    let original = SyntheticCapture.make(frames: 60)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString).mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    try original.save(to: url)
    let loaded = try Capture.load(url)
    XCTAssertEqual(loaded.frames, original.frames)
    XCTAssertEqual(loaded.threads.map { $0.zones.count }, original.threads.map { $0.zones.count })
    XCTAssertEqual(loaded.counters["shapes"]?.value, original.counters["shapes"]?.value)
    XCTAssertEqual(fingerprint(loaded), fingerprint(original))
    // The file is the magic and the chunks, byte for byte.
    let bytes = try Data(contentsOf: url)
    XCTAssertEqual(bytes, Data(ProfilerFormat.fileMagic) + SyntheticCapture.data(frames: 60))
  }

  func testLoadRejectsAFileWithoutTheMagic() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("not a trace at all".utf8).write(to: url)
    XCTAssertThrowsError(try Capture.load(url)) { XCTAssertEqual($0 as? CaptureError, .notATrace) }
  }

  func testControlChunksAreNotSaved() throws {
    var s = StreamBuilder()
    s.hello()
    ProfilerFormat.appendChunk(.control, payload: Array("{\"op\":\"x\"}".utf8), to: &s.bytes)
    ProfilerFormat.appendChunk(.reply, payload: Array("{}".utf8), to: &s.bytes)
    let c = Capture.decode(s.data)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString).mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    try c.save(to: url)
    var only = StreamBuilder()
    only.hello()
    XCTAssertEqual(try Data(contentsOf: url), Data(ProfilerFormat.fileMagic) + only.data)
  }

  func testTimebaseConvertsTicksWithTheFirstSession() {
    var s = StreamBuilder()
    s.hello(start: 100, numer: 125, denom: 3)
    let c = Capture.decode(s.data)
    XCTAssertEqual(c.milliseconds(24_000_000), 1000.0, accuracy: 1e-9)
    XCTAssertEqual(c.startTicks, 100)
    XCTAssertEqual(Capture().milliseconds(2_000_000), 2.0, accuracy: 1e-12)
  }

  func testSamplesAreDecodedInnermostFirst() {
    var s = StreamBuilder()
    s.hello()
    s.samples(thread: 1, [(ms(1), [10, 20, 30]), (ms(2), [11])])
    let t = Capture.decode(s.data).thread(id: 1)!.samples
    XCTAssertEqual(t.count, 2)
    XCTAssertEqual(t.depth, [3, 1])
    XCTAssertEqual(t.first, [0, 3])
    XCTAssertEqual(t.addresses, [10, 20, 30, 11])
    XCTAssertEqual(t.waiting, [false, false], "a recording without flags reads as running")
  }

  func testTheWaitingFlagIsDecoded() {
    var s = StreamBuilder()
    s.hello()
    s.samples(thread: 1, [(ms(1), [10]), (ms(2), [11]), (ms(3), [12])], waiting: [1])
    XCTAssertEqual(Capture.decode(s.data).thread(id: 1)!.samples.waiting, [false, true, false])
  }

  func testDecodingAMillionEventsIsFast() {
    var s = StreamBuilder()
    s.hello()
    s.thread(1, "Window")
    s.string(1, "zone")
    var time = 0.0
    var batch: [ProfilerEvent] = []
    batch.reserveCapacity(4096)
    for i in 0..<500_000 {
      batch.append(ProfilerEvent(time: UInt64(i) * 2_000, kind: .zoneBegin, name: 1))
      batch.append(ProfilerEvent(time: UInt64(i) * 2_000 + 1_000, kind: .zoneEnd, name: 1))
      if batch.count >= 4096 {
        s.events(thread: 1, batch)
        batch.removeAll(keepingCapacity: true)
      }
      time += 1
    }
    s.events(thread: 1, batch)
    let data = s.data
    let started = Date()
    let c = Capture.decode(data)
    let elapsed = Date().timeIntervalSince(started)
    XCTAssertEqual(c.thread(id: 1)!.zones.count, 500_000)
    #if DEBUG
    XCTAssertLessThan(elapsed, 6)
    #else
    XCTAssertLessThan(elapsed, 1)
    #endif
  }
}
