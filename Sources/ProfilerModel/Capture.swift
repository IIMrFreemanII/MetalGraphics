import Foundation
import ProfilerRuntime

public enum CaptureError: Error { case notATrace }

/// One thread's zones and samples.
public final class CaptureThread {
  /// The global thread id: `(sessionIndex << 16) | local id`.
  public let id: UInt32
  public internal(set) var name: String
  public internal(set) var zones = ZoneTable()
  public internal(set) var samples = SampleTable()
  /// Indices of the zones open right now (decoder state).
  var open: [Int32] = []

  init(id: UInt32, name: String) {
    self.id = id
    self.name = name
  }
}

/// A thread's zones as a struct of arrays, ordered by start time (a zone is appended at its begin).
public struct ZoneTable {
  public internal(set) var start: [UInt64] = []
  /// `UInt64.max` while the zone is open.
  public internal(set) var end: [UInt64] = []
  public internal(set) var name: [UInt32] = []
  public internal(set) var depth: [UInt16] = []
  /// Index of the enclosing zone, -1 at depth 0.
  public internal(set) var parent: [Int32] = []
  public var count: Int { self.start.count }
  public init() {}
}

public struct SampleTable {
  public internal(set) var time: [UInt64] = []
  /// Index into `addresses`.
  public internal(set) var first: [Int32] = []
  public internal(set) var depth: [UInt16] = []
  /// Return addresses, innermost first, as recorded.
  public internal(set) var addresses: [UInt64] = []
  /// Whether the thread was waiting (off CPU) when sampled; false in recordings older than the
  /// flag (`ProfilerSampleFlags.waiting`).
  public internal(set) var waiting: [Bool] = []
  public var count: Int { self.time.count }
  public init() {}
}

public struct CaptureFrame: Equatable {
  public var index: Int
  public var window: UInt32
  public var thread: UInt32
  public var start: UInt64
  public var end: UInt64
  public var drawn: Bool
  public var waking: Bool
  public init(index: Int, window: UInt32, thread: UInt32, start: UInt64, end: UInt64, drawn: Bool, waking: Bool) {
    self.index = index
    self.window = window
    self.thread = thread
    self.start = start
    self.end = end
    self.drawn = drawn
    self.waking = waking
  }
}

public struct CounterSeries {
  public var name: String
  public internal(set) var time: [UInt64]
  public internal(set) var value: [Int64]
  public init(name: String, time: [UInt64] = [], value: [Int64] = []) {
    self.name = name
    self.time = time
    self.value = value
  }
}

public struct GPUPass: Equatable {
  public var name: UInt32
  public var start: UInt64
  public var end: UInt64
  public var window: UInt32
  public init(name: UInt32, start: UInt64, end: UInt64, window: UInt32) {
    self.name = name
    self.start = start
    self.end = end
    self.window = window
  }
}

public struct RedrawRecord: Equatable {
  public var time: UInt64
  public var thread: UInt32
  public var element: UInt64
  public var type: UInt32
  public var cause: UInt32
  public var flags: ProfilerRedrawFlags
  public init(time: UInt64, thread: UInt32, element: UInt64, type: UInt32, cause: UInt32, flags: ProfilerRedrawFlags) {
    self.time = time
    self.thread = thread
    self.element = element
    self.type = type
    self.cause = cause
    self.flags = flags
  }
}

public struct Mark: Equatable {
  public var time: UInt64
  public var name: UInt32
  public init(time: UInt64, name: UInt32) {
    self.time = time
    self.name = name
  }
}

/// A profiler recording read back into queryable tables. Built from a chunk stream (a `.mgtrace`
/// file, or bytes arriving live through `append`). Not thread-safe: one owner thread.
public final class Capture: @unchecked Sendable {
  public private(set) var revision = 0
  public private(set) var sessions: [ProfilerChunk.Hello] = []
  public var app: String? { self.sessions.last?.app }
  public private(set) var isEnded = false
  public private(set) var startTicks: UInt64 = 0
  public private(set) var endTicks: UInt64 = 0
  public private(set) var threads: [CaptureThread] = []
  public private(set) var frames: [CaptureFrame] = []
  public private(set) var windows: [UInt32: String] = [:]
  public private(set) var counters: [String: CounterSeries] = [:]
  public private(set) var gpuPasses: [GPUPass] = []
  public private(set) var redraws: [RedrawRecord] = []
  public private(set) var trees: [ProfilerChunk.Tree] = []
  public private(set) var images: [ProfilerChunk.Image] = []
  public private(set) var marks: [Mark] = []
  public private(set) var dropped = 0

  // Global string table.
  private var strings: [String] = [""]
  private var stringIDs: [String: UInt32] = [:]
  private var threadIndex: [UInt32: Int] = [:]
  private var droppedByThread: [UInt32: UInt64] = [:]
  private var sessionImages: [Int: [ProfilerChunk.Image]] = [:]

  // Bytes of every data chunk, for `save`.
  private var dataBytes = Data()
  // A partial chunk waiting for the rest of its bytes.
  private var pending = Data()

  // Decoder state of the session being read.
  private var sessionIndex = 0
  private var sessionUsed = false
  private var haveStart = false
  private var sessionLastTime: UInt64 = 0
  private var stringMap: [UInt32] = []
  private var threadMap: [UInt32: UInt32] = [:]
  private var sessionThreads: [UInt32] = []
  private var openFrames: [UInt64: UInt64] = [:]
  private var numer: Double = 1
  private var denom: Double = 1

  public init() {}

  // MARK: Loading and saving

  public static func load(_ url: URL) throws -> Capture {
    let data = try Data(contentsOf: url)
    let magic = ProfilerFormat.fileMagic
    guard data.count >= magic.count, Array(data.prefix(magic.count)) == magic else { throw CaptureError.notATrace }
    let capture = Capture()
    capture.append(data.dropFirst(magic.count))
    return capture
  }

  public static func decode(_ chunks: Data) -> Capture {
    let capture = Capture()
    capture.append(chunks)
    return capture
  }

  /// Writes the magic and every data chunk appended so far (control and reply chunks are not
  /// kept), byte for byte.
  public func save(to url: URL) throws {
    var out = Data(ProfilerFormat.fileMagic)
    out.append(self.dataBytes)
    try out.write(to: url, options: .atomic)
  }

  /// Adds the next bytes of the stream, split anywhere; a partial chunk waits for the next call.
  public func append(_ data: Data) {
    if data.isEmpty { return }
    if !self.pending.isEmpty {
      self.pending.append(data)
      // Wait until the chunk at the head is whole, without rescanning a big one every call.
      guard self.pending.count >= ProfilerChunk.headerSize else { return }
      let length = self.pending.withUnsafeBytes { Int(ProfilerFormat.readUInt32($0, 4)) }
      guard self.pending.count >= ProfilerChunk.headerSize + length else { return }
      let all = self.pending
      self.pending = Data()
      self.process(all)
    } else {
      self.process(data)
    }
  }

  private func process(_ data: Data) {
    let before = self.sessionChunkCount
    let consumed = data.withUnsafeBytes { raw -> Int in
      ProfilerFormat.forEachChunk(in: raw) { kind, rawKind, payload in
        self.decodeChunk(kind, rawKind, payload)
      }
    }
    if consumed < data.count { self.pending = Data(data.suffix(from: data.startIndex + consumed)) }
    if self.sessionChunkCount != before { self.revision += 1 }
  }

  private var sessionChunkCount = 0

  // MARK: Time

  /// A duration in milliseconds, with the first session's timebase (nanoseconds when there is no
  /// hello).
  public func milliseconds(_ ticks: UInt64) -> Double {
    let (n, d) = self.timebase
    return Double(ticks) * n / d / 1_000_000
  }

  public func milliseconds(from: UInt64, to: UInt64) -> Double {
    self.milliseconds(to >= from ? to - from : 0)
  }

  private var timebase: (Double, Double) {
    guard let first = self.sessions.first, first.denom != 0 else { return (1, 1) }
    return (Double(first.numer), Double(first.denom))
  }

  // MARK: Names

  public func name(_ id: UInt32) -> String {
    Int(id) < self.strings.count ? self.strings[Int(id)] : ""
  }

  public func nameID(_ text: String) -> UInt32? {
    text.isEmpty ? nil : self.stringIDs[text]
  }

  public func thread(id: UInt32) -> CaptureThread? {
    self.threadIndex[id].map { self.threads[$0] }
  }

  private func intern(_ text: String) -> UInt32 {
    if let id = self.stringIDs[text] { return id }
    let id = UInt32(self.strings.count)
    self.strings.append(text)
    self.stringIDs[text] = id
    return id
  }

  /// A session-local string id as a global one (0 stays 0).
  @inline(__always)
  private func global(string local: UInt32) -> UInt32 {
    Int(local) < self.stringMap.count ? self.stringMap[Int(local)] : 0
  }

  private func globalWindow(_ local: Int64) -> UInt32 {
    (UInt32(truncatingIfNeeded: self.sessionIndex) << 16) | (UInt32(truncatingIfNeeded: local) & 0xFFFF)
  }

  private func globalThreadID(_ local: UInt32) -> UInt32 {
    (UInt32(truncatingIfNeeded: self.sessionIndex) << 16) | (local & 0xFFFF)
  }

  private func thread(local: UInt32) -> CaptureThread {
    if let global = self.threadMap[local] { return self.threads[self.threadIndex[global]!] }
    let id = self.globalThreadID(local)
    let thread = CaptureThread(id: id, name: "Thread \(local)")
    self.threadIndex[id] = self.threads.count
    self.threads.append(thread)
    self.threadMap[local] = id
    self.sessionThreads.append(id)
    return thread
  }

  // MARK: Decoding

  private func decodeChunk(_ kind: ProfilerChunkKind?, _ rawKind: UInt32, _ payload: UnsafeRawBufferPointer) {
    if kind == .control || kind == .reply { return }
    // Keep the chunk's bytes for `save`.
    var header: [UInt8] = []
    ProfilerFormat.appendUInt32(rawKind, to: &header)
    ProfilerFormat.appendUInt32(UInt32(payload.count), to: &header)
    self.dataBytes.append(contentsOf: header)
    self.dataBytes.append(contentsOf: payload)
    self.sessionChunkCount += 1

    guard let kind else { return }
    switch kind {
    case .hello:
      guard let hello = try? JSONDecoder().decode(ProfilerChunk.Hello.self, from: Data(payload)) else { return }
      self.beginSession(hello)
    case .thread:
      self.sessionUsed = true
      let (id, text) = ProfilerFormat.named(payload)
      self.thread(local: id).name = text
    case .string:
      self.sessionUsed = true
      let (id, text) = ProfilerFormat.named(payload)
      let global = self.intern(text)
      let index = Int(id)
      if index < 1 << 24 {
        if self.stringMap.count <= index { self.stringMap.append(contentsOf: repeatElement(0, count: index + 1 - self.stringMap.count)) }
        self.stringMap[index] = global
      }
    case .events:
      self.sessionUsed = true
      self.decodeEvents(payload)
    case .samples:
      self.sessionUsed = true
      self.decodeSamples(payload)
    case .images:
      guard let images = try? JSONDecoder().decode([ProfilerChunk.Image].self, from: Data(payload)) else { return }
      self.sessionImages[self.sessionIndex] = images
      var seen = Set<String>()
      var all: [ProfilerChunk.Image] = []
      for key in self.sessionImages.keys.sorted() {
        for image in self.sessionImages[key] ?? [] where seen.insert("\(image.uuid)@\(image.address)").inserted {
          all.append(image)
        }
      }
      self.images = all
    case .tree:
      guard var tree = try? JSONDecoder().decode(ProfilerChunk.Tree.self, from: Data(payload)) else { return }
      tree.window = self.globalWindow(Int64(tree.window))
      self.trees.append(tree)
    case .dropped:
      guard payload.count >= 16 else { return }
      let thread = self.globalThreadID(ProfilerFormat.readUInt32(payload, 0))
      self.droppedByThread[thread] = ProfilerFormat.readUInt64(payload, 8)
      self.dropped = Int(self.droppedByThread.values.reduce(0, +))
    case .end:
      self.closeSession()
      self.isEnded = true
    case .control, .reply:
      break
    }
  }

  private func beginSession(_ hello: ProfilerChunk.Hello) {
    if !self.sessions.isEmpty || self.sessionUsed {
      self.closeSession()
      self.sessionIndex += 1
    }
    self.sessions.append(hello)
    self.sessionUsed = false
    self.isEnded = false
    self.stringMap = []
    self.threadMap = [:]
    self.sessionThreads = []
    self.openFrames = [:]
    self.sessionLastTime = hello.start
    if !self.haveStart {
      self.haveStart = true
      self.startTicks = hello.start
      if self.endTicks < hello.start { self.endTicks = hello.start }
    }
  }

  /// Closes the zones still open at the session's last event time and forgets its open frames.
  private func closeSession() {
    for id in self.sessionThreads {
      guard let index = self.threadIndex[id] else { continue }
      let thread = self.threads[index]
      for z in thread.open { thread.zones.end[Int(z)] = max(self.sessionLastTime, thread.zones.start[Int(z)]) }
      thread.open.removeAll()
    }
    self.openFrames.removeAll()
  }

  @inline(__always)
  private func touch(_ time: UInt64) {
    if !self.haveStart {
      self.haveStart = true
      self.startTicks = time
    } else if time < self.startTicks && self.sessions.isEmpty {
      self.startTicks = time
    }
    if time > self.endTicks { self.endTicks = time }
    if time > self.sessionLastTime { self.sessionLastTime = time }
  }

  private func decodeEvents(_ payload: UnsafeRawBufferPointer) {
    guard payload.count >= 8 else { return }
    let thread = self.thread(local: ProfilerFormat.readUInt32(payload, 0))
    let stride = MemoryLayout<ProfilerEvent>.stride
    let count = (payload.count - 8) / stride
    let localThread = thread.id
    var maxTime: UInt64 = 0
    for i in 0..<count {
      let e = payload.loadUnaligned(fromByteOffset: 8 + i * stride, as: ProfilerEvent.self)
      if e.time > maxTime { maxTime = e.time }
      guard let kind = e.eventKind else { continue }
      switch kind {
      case .zoneBegin:
        let index = thread.zones.count
        let parent = thread.open.last ?? -1
        thread.zones.start.append(e.time)
        thread.zones.end.append(.max)
        thread.zones.name.append(self.global(string: e.name))
        thread.zones.depth.append(UInt16(truncatingIfNeeded: thread.open.count))
        thread.zones.parent.append(parent)
        thread.open.append(Int32(truncatingIfNeeded: index))
      case .zoneEnd:
        if let z = thread.open.popLast() {
          thread.zones.end[Int(z)] = max(e.time, thread.zones.start[Int(z)])
        }
      case .frameBegin:
        self.openFrames[Self.frameKey(thread.id, self.globalWindow(e.value))] = e.time
      case .frameEnd:
        let window = self.globalWindow(e.value)
        let key = Self.frameKey(thread.id, window)
        guard let start = self.openFrames.removeValue(forKey: key) else { break }
        let flags = ProfilerFrameFlags(rawValue: e.flags)
        self.insertFrame(CaptureFrame(
          index: 0, window: window, thread: localThread, start: start, end: max(e.time, start),
          drawn: flags.contains(.drawn), waking: flags.contains(.waking)))
      case .counter:
        let name = self.name(self.global(string: e.name))
        self.addCounter(name, time: e.time, value: e.value)
      case .redraw:
        self.redraws.append(RedrawRecord(
          time: e.time, thread: localThread, element: UInt64(bitPattern: e.value), type: self.global(string: e.name),
          cause: self.global(string: UInt32(e.aux)), flags: ProfilerRedrawFlags(rawValue: e.flags)))
      case .gpuPass:
        self.insertPass(GPUPass(
          name: self.global(string: e.name), start: e.time, end: max(UInt64(bitPattern: e.value), e.time),
          window: self.globalWindow(Int64(e.aux))))
        maxTime = max(maxTime, UInt64(bitPattern: e.value))
      case .windowName:
        self.windows[self.globalWindow(e.value)] = self.name(self.global(string: e.name))
      case .mark:
        self.marks.append(Mark(time: e.time, name: self.global(string: e.name)))
      }
    }
    if count > 0 { self.touch(maxTime) }
  }

  private static func frameKey(_ thread: UInt32, _ window: UInt32) -> UInt64 {
    UInt64(thread) << 32 | UInt64(window)
  }

  /// Frames stay in order of their end: a frame from another thread's chunk is inserted by its end.
  private func insertFrame(_ frame: CaptureFrame) {
    var frame = frame
    if let last = self.frames.last, last.end > frame.end {
      var lo = 0
      var hi = self.frames.count
      while lo < hi {
        let mid = (lo + hi) / 2
        if self.frames[mid].end <= frame.end { lo = mid + 1 } else { hi = mid }
      }
      frame.index = lo
      self.frames.insert(frame, at: lo)
      for i in (lo + 1)..<self.frames.count { self.frames[i].index = i }
    } else {
      frame.index = self.frames.count
      self.frames.append(frame)
    }
  }

  private func insertPass(_ pass: GPUPass) {
    if let last = self.gpuPasses.last, last.start > pass.start {
      var lo = 0
      var hi = self.gpuPasses.count
      while lo < hi {
        let mid = (lo + hi) / 2
        if self.gpuPasses[mid].start <= pass.start { lo = mid + 1 } else { hi = mid }
      }
      self.gpuPasses.insert(pass, at: lo)
    } else {
      self.gpuPasses.append(pass)
    }
  }

  private func addCounter(_ name: String, time: UInt64, value: Int64) {
    var series = self.counters[name] ?? CounterSeries(name: name)
    self.counters[name] = nil
    if let last = series.time.last, last > time {
      var lo = 0
      var hi = series.time.count
      while lo < hi {
        let mid = (lo + hi) / 2
        if series.time[mid] <= time { lo = mid + 1 } else { hi = mid }
      }
      series.time.insert(time, at: lo)
      series.value.insert(value, at: lo)
    } else {
      series.time.append(time)
      series.value.append(value)
    }
    self.counters[name] = series
  }

  private func decodeSamples(_ payload: UnsafeRawBufferPointer) {
    guard payload.count >= 8 else { return }
    let thread = self.thread(local: ProfilerFormat.readUInt32(payload, 0))
    let count = Int(ProfilerFormat.readUInt32(payload, 4))
    var offset = 8
    var maxTime: UInt64 = 0
    for _ in 0..<count {
      guard payload.count - offset >= 16 else { break }
      let time = ProfilerFormat.readUInt64(payload, offset)
      let depth = Int(ProfilerFormat.readUInt32(payload, offset + 8))
      let flags = ProfilerSampleFlags(rawValue: ProfilerFormat.readUInt32(payload, offset + 12))
      offset += 16
      guard depth >= 0, payload.count - offset >= depth * 8 else { break }
      thread.samples.time.append(time)
      thread.samples.first.append(Int32(truncatingIfNeeded: thread.samples.addresses.count))
      thread.samples.depth.append(UInt16(truncatingIfNeeded: depth))
      thread.samples.waiting.append(flags.contains(.waiting))
      for k in 0..<depth { thread.samples.addresses.append(ProfilerFormat.readUInt64(payload, offset + k * 8)) }
      offset += depth * 8
      if time > maxTime { maxTime = time }
    }
    if maxTime > 0 { self.touch(maxTime) }
  }
}
