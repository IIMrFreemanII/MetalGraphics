import Foundation
import ProfilerRuntime

/// A recording made from scratch, shaped like what an Editor session records: for tests, demos
/// and the Profiler's own tests. Written with the format's helpers, so its bytes are what the
/// recorder would send.
public enum SyntheticCapture {
  /// A small deterministic generator (SplitMix64).
  private struct RNG {
    var state: UInt64
    mutating func next() -> UInt64 {
      self.state &+= 0x9E37_79B9_7F4A_7C15
      var z = self.state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
    /// 0 ..< 1.
    mutating func unit() -> Double { Double(self.next() >> 11) / Double(1 << 53) }
    mutating func pick(_ count: Int) -> Int { Int(self.next() % UInt64(count)) }
  }

  private static let stacks: [[UInt64]] = [
    [0x1000],
    [0x1010, 0x1000],
    [0x1010, 0x1000],
    [0x1020, 0x1010, 0x1000],
    [0x1030, 0x1010, 0x1000],
    [0x1040, 0x1010, 0x1000],
    [0x1050, 0x1010, 0x1000],
    [0x1060, 0x1000],
    [0x1070, 0x1010, 0x1000],
    [0x1010, 0x1010, 0x1000],
  ]

  /// Names for the fake sample addresses.
  public static var symbols: StaticSymbols {
    StaticSymbols([
      0x1000: "UIContext.update()",
      0x1010: "UIElement.layout(proposal:)",
      0x1020: "swift_retain",
      0x1030: "CTLineCreateWithAttributedString",
      0x1040: "malloc",
      0x1050: "swift_beginAccess",
      0x1060: "Dictionary.subscript.getter",
      0x1070: "swift_release",
    ])
  }

  public static func make(frames: Int = 240, seed: UInt64 = 1) -> Capture {
    Capture.decode(self.data(frames: frames, seed: seed))
  }

  public static func data(frames: Int = 240, seed: UInt64 = 1) -> Data {
    var rng = RNG(state: seed)
    var table: [String: UInt32] = [:]
    var names: [String] = []
    func id(_ text: String) -> UInt32 {
      if let known = table[text] { return known }
      names.append(text)
      let new = UInt32(names.count)
      table[text] = new
      return new
    }
    func ticks(_ ms: Double) -> UInt64 { UInt64(max(0, ms) * 1_000_000) }

    let base: UInt64 = 1_000_000_000
    let window: Int64 = 1
    var windowEvents: [ProfilerEvent] = []
    var mainEvents: [ProfilerEvent] = []
    var cursor = base
    func emit(_ kind: ProfilerEventKind, _ name: String = "", value: Int64 = 0, flags: UInt8 = 0, aux: UInt16 = 0) {
      windowEvents.append(ProfilerEvent(time: cursor, kind: kind, name: name.isEmpty ? 0 : id(name), value: value, flags: flags, aux: aux))
    }
    func advance(_ ms: Double) { cursor += ticks(ms) }
    func begin(_ name: String) { emit(.zoneBegin, name) }
    func end(_ name: String) { emit(.zoneEnd, name) }
    func leaf(_ name: String, _ ms: Double, _ scale: Double) {
      begin(name)
      advance(ms * scale * (0.85 + 0.3 * rng.unit()))
      end(name)
    }
    func gap(_ scale: Double) { advance(0.01 * scale) }

    // Which frames are special.
    let idle: Set<Int> = frames > 2 ? [max(1, frames / 4), max(max(1, frames / 4) + 2, frames * 3 / 4)] : []
    let waking = Set(idle.map { $0 + 1 })
    var spikeFrames = Set<Int>()
    for target in [frames / 3, frames * 2 / 3] {
      var k = max(0, target)
      while k < frames && (idle.contains(k) || waking.contains(k) || spikeFrames.contains(k)) { k += 1 }
      if k < frames { spikeFrames.insert(k) }
    }

    let elements: [(id: Int64, type: String, cause: String)] = [
      (101, "Button", "isHovered"), (102, "TextEditor", "text"), (103, "Gutter", "caretPhase"), (104, "Toolbar", "theme"),
    ]
    let passNames = ["shapes", "text", "glass"]
    let passMs = [0.3, 0.5, 0.4]

    mainEvents.append(ProfilerEvent(time: base, kind: .windowName, name: id("Editor"), value: window))
    mainEvents.append(ProfilerEvent(time: base, kind: .mark, name: id("capture start")))

    for i in 0..<frames {
      cursor = base + ticks(1) + UInt64(Double(i) * 8.3333 * 1_000_000)
      let isIdle = idle.contains(i)
      let isWaking = waking.contains(i)
      let scale = isWaking ? 1.8 : 1.0
      emit(.frameBegin, value: window)
      advance(0.02)
      if isIdle {
        begin("update")
        leaf("hitTest", 0.05, 1)
        leaf("animations", 0.05, 1)
        end("update")
      } else {
        let layoutScale = spikeFrames.contains(i) ? 3.0 : 1.0
        begin("update")
        gap(scale)
        leaf("hitTest", 0.1, scale)
        leaf("animations", 0.15, scale)
        begin("layout")
        let j = 0.85 + 0.3 * rng.unit()
        advance(0.1 * layoutScale * scale * j)
        leaf("DockArea.layout", 0.2, layoutScale * scale)
        begin("TextEditor.layout")
        advance(0.1 * layoutScale * scale * j)
        leaf("EditorLayout.shape", 0.25, layoutScale * scale)
        end("TextEditor.layout")
        advance(0.05 * layoutScale * scale * j)
        end("layout")
        end("update")
        begin("render")
        leaf("paintOrder", 0.3, scale)
        leaf("glass", 0.5, scale)
        end("render")
        leaf("gridMapping", 0.2, scale)
        leaf("gridBuffers", 0.2, scale)
        leaf("upload", 0.15, scale)
        leaf("encode", 0.4, scale)
        leaf("gpuWait", 0.3, scale)
        // Invalidations that led to this frame.
        for (k, element) in elements.enumerated() {
          let period = [6, 2, 4, 30][k]
          guard i % period == 0 else { continue }
          var flags: ProfilerRedrawFlags = k == 3 ? [.state] : []
          if (k == 1 && i % 4 == 0) || (k == 2 && i % 8 == 0) { flags.insert(.layout) }
          if k == 2 && i % 8 == 0 { flags.insert(.fromChild) }
          emit(.redraw, element.type, value: element.id, flags: flags.rawValue, aux: UInt16(id(element.cause)))
        }
        let heavy = spikeFrames.contains(i) ? 2.0 : 1.0
        emit(.counter, "shapes", value: Int64(180 + Double(rng.pick(40))))
        emit(.counter, "dirtyCells", value: Int64(50 + rng.pick(100)))
        emit(.counter, "malloc.count", value: Int64(heavy * Double(1200 + rng.pick(200))))
        emit(.counter, "malloc.bytes", value: Int64(heavy * Double(180_000 + rng.pick(20000))))
      }
      let drawnFlags: ProfilerFrameFlags = isIdle ? [] : (isWaking ? [.drawn, .waking] : [.drawn])
      advance(0.02)
      emit(.frameEnd, value: window, flags: drawnFlags.rawValue)
      if !isIdle {
        var t = cursor + ticks(0.1)
        for (n, name) in passNames.enumerated() {
          let end = t + ticks(passMs[n] * scale)
          mainEvents.append(ProfilerEvent(time: t, kind: .gpuPass, name: id(name), value: Int64(end), aux: UInt16(window)))
          t = end
        }
      }
    }
    let lastTime = cursor + ticks(2)

    // Samples, about one a millisecond on the window thread.
    var samples: [UInt8] = []
    var batch: [UInt8] = []
    var inBatch = 0
    func flushSamples() {
      guard inBatch > 0 else { return }
      var payload: [UInt8] = []
      ProfilerFormat.appendUInt32(1, to: &payload)
      ProfilerFormat.appendUInt32(UInt32(inBatch), to: &payload)
      payload.append(contentsOf: batch)
      ProfilerFormat.appendChunk(.samples, payload: payload, to: &samples)
      batch.removeAll()
      inBatch = 0
    }
    var t = base + ticks(1)
    while t < lastTime {
      let stack = Self.stacks[rng.pick(Self.stacks.count)]
      ProfilerFormat.appendUInt64(t, to: &batch)
      ProfilerFormat.appendUInt32(UInt32(stack.count), to: &batch)
      ProfilerFormat.appendUInt32(0, to: &batch)
      for a in stack { ProfilerFormat.appendUInt64(a, to: &batch) }
      inBatch += 1
      if inBatch == 1000 { flushSamples() }
      t += ticks(1)
    }
    flushSamples()

    // The window's element tree.
    let nodes: [ProfilerChunk.TreeNode] = [
      .init(id: 100, parent: 0, type: "Window", label: "Editor", x: 0, y: 0, w: 1200, h: 800),
      .init(id: 110, parent: 100, type: "VStack", label: "", x: 0, y: 0, w: 1200, h: 800),
      .init(id: 104, parent: 110, type: "Toolbar", label: "", x: 0, y: 0, w: 1200, h: 44),
      .init(id: 101, parent: 104, type: "Button", label: "Run", x: 12, y: 8, w: 60, h: 28),
      .init(id: 111, parent: 104, type: "Text", label: "Editor", x: 500, y: 12, w: 200, h: 20),
      .init(id: 120, parent: 110, type: "DockArea", label: "", x: 0, y: 44, w: 1200, h: 732),
      .init(id: 121, parent: 120, type: "Sidebar", label: "", x: 0, y: 44, w: 240, h: 732),
      .init(id: 122, parent: 121, type: "List", label: "Files", x: 0, y: 44, w: 240, h: 732),
      .init(id: 123, parent: 122, type: "ScrollView", label: "", x: 0, y: 44, w: 240, h: 732),
      .init(id: 102, parent: 120, type: "TextEditor", label: "main.swift", x: 280, y: 44, w: 920, h: 732),
      .init(id: 103, parent: 120, type: "Gutter", label: "", x: 240, y: 44, w: 40, h: 732),
      .init(id: 112, parent: 110, type: "StatusBar", label: "", x: 0, y: 776, w: 1200, h: 24),
    ]

    // Assemble the stream: strings and threads go ahead of the events that use them.
    var out: [UInt8] = []
    let hello = ProfilerChunk.Hello(
      app: "Editor", pid: 4242, configuration: "release", numer: 1, denom: 1, start: base, sampler: true, allocations: true)
    ProfilerFormat.appendJSON(.hello, hello, to: &out)
    ProfilerFormat.appendNamed(.thread, id: 1, "Window Editor", to: &out)
    ProfilerFormat.appendNamed(.thread, id: 2, "Main thread", to: &out)
    for (k, name) in names.enumerated() { ProfilerFormat.appendNamed(.string, id: UInt32(k + 1), name, to: &out) }
    func appendEvents(_ events: [ProfilerEvent], thread: UInt32) {
      var start = 0
      while start < events.count {
        let slice = Array(events[start..<min(start + 1024, events.count)])
        slice.withUnsafeBufferPointer { ProfilerFormat.appendEvents(thread: thread, $0, to: &out) }
        start += 1024
      }
    }
    appendEvents(mainEvents.filter { $0.eventKind != .gpuPass }, thread: 2)
    appendEvents(windowEvents, thread: 1)
    appendEvents(mainEvents.filter { $0.eventKind == .gpuPass }, thread: 2)
    out.append(contentsOf: samples)
    ProfilerFormat.appendJSON(.tree, ProfilerChunk.Tree(window: UInt32(window), time: base + ticks(2), nodes: nodes), to: &out)
    ProfilerFormat.appendChunk(.end, payload: [], to: &out)
    return Data(out)
  }
}
