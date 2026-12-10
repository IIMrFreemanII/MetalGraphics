import Darwin
import Foundation
import Synchronization

/// Where a recording's chunks go: the Profiler's socket, a `.mgtrace` file, memory (tests).
/// `write` is called on the collector thread only, `close` once after the last write.
public protocol ProfilerSink: AnyObject, Sendable {
  func write(_ bytes: UnsafeRawBufferPointer)
  func close()
}

/// Collects a recording in memory: the chunks, without the file magic.
public final class ProfilerMemorySink: ProfilerSink, @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  private var closed = false

  public init() {}

  public func write(_ bytes: UnsafeRawBufferPointer) {
    self.lock.withLock { self.data.append(contentsOf: bytes) }
  }

  public func close() {
    self.lock.withLock { self.closed = true }
  }

  /// What was written so far.
  public var bytes: Data { self.lock.withLock { self.data } }
  public var isClosed: Bool { self.lock.withLock { self.closed } }
}

/// Writes a `.mgtrace` file: the magic, then every chunk as it comes.
public final class ProfilerFileSink: ProfilerSink, @unchecked Sendable {
  private let handle: FileHandle

  public init(url: URL) throws {
    FileManager.default.createFile(atPath: url.path, contents: Data(ProfilerFormat.fileMagic))
    self.handle = try FileHandle(forWritingTo: url)
    try self.handle.seekToEnd()
  }

  public func write(_ bytes: UnsafeRawBufferPointer) {
    try? self.handle.write(contentsOf: Data(bytes))
  }

  public func close() {
    try? self.handle.close()
  }
}

/// One thread's events: a single-producer ring the thread writes and the collector drains.
/// Created when a thread first records (or registers), never freed: a thread's buffer outlives it
/// so the collector can still drain what it wrote.
public final class ProfilerThreadBuffer: @unchecked Sendable {
  public let id: UInt32
  public let name: String
  /// Whether the stack sampler samples this thread (window threads, the main thread).
  public let sampled: Bool
  /// The thread's Mach port, for the sampler.
  public let machThread: mach_port_t
  /// The thread's stack, for the sampler's frame-pointer walk (lowest and highest address).
  public let stackLow: UInt
  public let stackHigh: UInt

  @usableFromInline let capacity: Int
  @usableFromInline let mask: Int
  @usableFromInline let storage: UnsafeMutablePointer<ProfilerEvent>
  @usableFromInline let head = Atomic<Int>(0)
  @usableFromInline let tail = Atomic<Int>(0)
  @usableFromInline let droppedCount = Atomic<Int>(0)

  // A per-thread cache from a string's (or a type's) address to its id, so a zone's name is
  // looked up without a lock. Open addressing, `cacheSize` slots; a full cache falls back to the
  // recorder's locked table.
  @usableFromInline static let cacheSize = 1024
  @usableFromInline let cacheKeys: UnsafeMutablePointer<UInt>
  @usableFromInline let cacheValues: UnsafeMutablePointer<UInt32>

  /// Allocations counted on this thread since it was created (the allocation hook writes them).
  public let mallocs = Atomic<Int>(0)
  public let frees = Atomic<Int>(0)
  public let mallocBytes = Atomic<Int>(0)
  /// What the last frame report sent (`ProfilerAllocations.reportFrame`); touched only by the
  /// owning thread at frame end.
  public var reportedMallocs = 0
  public var reportedFrees = 0
  public var reportedBytes = 0

  init(id: UInt32, name: String, sampled: Bool, capacity: Int) {
    self.id = id
    self.name = name
    self.sampled = sampled
    self.machThread = mach_thread_self()
    let me = pthread_self()
    let top = UInt(bitPattern: pthread_get_stackaddr_np(me))
    let size = UInt(pthread_get_stacksize_np(me))
    self.stackHigh = top
    self.stackLow = top &- size
    var c = 1
    while c < capacity { c <<= 1 }
    self.capacity = c
    self.mask = c - 1
    self.storage = .allocate(capacity: c)
    self.cacheKeys = .allocate(capacity: Self.cacheSize)
    self.cacheKeys.initialize(repeating: 0, count: Self.cacheSize)
    self.cacheValues = .allocate(capacity: Self.cacheSize)
    self.cacheValues.initialize(repeating: 0, count: Self.cacheSize)
  }

  /// Appends an event; drops it (and counts the drop) when the ring is full. Producer side only.
  @inlinable
  public func push(_ event: ProfilerEvent) {
    let h = self.head.load(ordering: .relaxed)
    let t = self.tail.load(ordering: .acquiring)
    if h - t >= self.capacity {
      self.droppedCount.wrappingAdd(1, ordering: .relaxed)
      return
    }
    self.storage[h & self.mask] = event
    self.head.store(h + 1, ordering: .releasing)
  }

  /// Events dropped so far because the ring was full.
  public var dropped: Int { self.droppedCount.load(ordering: .relaxed) }

  /// Hands every event written since the last drain to `body` (in at most two runs, the ring
  /// wrapping), then frees their slots. Consumer side only.
  func drain(_ body: (UnsafeBufferPointer<ProfilerEvent>) -> Void) {
    let t = self.tail.load(ordering: .relaxed)
    let h = self.head.load(ordering: .acquiring)
    guard h > t else { return }
    let start = t & self.mask
    let count = h - t
    let first = min(count, self.capacity - start)
    body(UnsafeBufferPointer(start: self.storage + start, count: first))
    if first < count {
      body(UnsafeBufferPointer(start: self.storage, count: count - first))
    }
    self.tail.store(h, ordering: .releasing)
  }

  /// Discards what is in the ring (a recording starting afresh).
  func reset() {
    self.tail.store(self.head.load(ordering: .acquiring), ordering: .releasing)
  }

  @inlinable
  func cachedID(_ key: UInt) -> UInt32? {
    var slot = Int(truncatingIfNeeded: (key >> 3) &* 0x9E37_79B9) & (Self.cacheSize - 1)
    for _ in 0..<8 {
      let k = self.cacheKeys[slot]
      if k == key { return self.cacheValues[slot] }
      if k == 0 { return nil }
      slot = (slot + 1) & (Self.cacheSize - 1)
    }
    return nil
  }

  @usableFromInline
  func cache(_ key: UInt, _ id: UInt32) {
    var slot = Int(truncatingIfNeeded: (key >> 3) &* 0x9E37_79B9) & (Self.cacheSize - 1)
    for _ in 0..<8 {
      if self.cacheKeys[slot] == 0 || self.cacheKeys[slot] == key {
        self.cacheKeys[slot] = key
        self.cacheValues[slot] = id
        return
      }
      slot = (slot + 1) & (Self.cacheSize - 1)
    }
  }
}

/// The recording machinery: per-thread rings, the string table, and the collector thread that
/// drains the rings into a sink every 10 ms. Always compiled, so it is testable in every build;
/// the call sites in the frame passes (`Profiler.zone`, …) exist only in builds made with
/// `MG_PROFILER=1`. docs/Profiler.md.
public final class ProfilerRecorder: @unchecked Sendable {
  public static let shared = ProfilerRecorder()

  public struct Options: Sendable, Equatable {
    /// Sample the registered window threads' stacks.
    public var sampler: Bool
    /// Samples per second per thread.
    public var samplerHz: Int
    /// Count allocations per thread (`malloc_logger`).
    public var allocations: Bool
    /// Send each window's element tree when it changes (the Redraws tab's). Building and
    /// encoding a tree costs its window's thread a frame's worth while rows scroll in, so a
    /// recording that only times frames (the benchmarks') turns it off.
    public var trees: Bool
    public init(sampler: Bool = false, samplerHz: Int = 1000, allocations: Bool = false, trees: Bool = true) {
      self.sampler = sampler
      self.samplerHz = samplerHz
      self.allocations = allocations
      self.trees = trees
    }
  }

  /// Events each thread can hold between two drains (10 ms apart): 32k events, 768 KB a thread.
  public static let ringCapacity = 32_768

  @usableFromInline let recording = Atomic<Bool>(false)

  private let lock = NSLock()
  private let drainLock = NSLock()
  private let lifecycle = NSLock()
  private var buffers: [ProfilerThreadBuffer] = []
  private var nextThreadID: UInt32 = 1
  private var stringIDs: [String: UInt32] = [:]
  private var addressIDs: [UInt: UInt32] = [:]
  private var strings: [String] = [""]
  private var pendingStrings: [UInt32] = []
  private var pendingThreads: [ProfilerThreadBuffer] = []
  private var sink: ProfilerSink?
  private var options = Options()
  private var collector: Thread?
  private var extraChunks: [UInt8] = []
  private var reportedDrops: [UInt32: Int] = [:]
  @usableFromInline let key: pthread_key_t
  private let windowIDs = Atomic<UInt32>(0)

  /// The app's name and configuration, for the `hello` chunk.
  public var appName = ProcessInfo.processInfo.processName
  #if DEBUG
  public var configuration = "debug"
  #else
  public var configuration = "release"
  #endif

  /// Called on the collector thread when a recording starts and stops, for the sampler and the
  /// allocation hook (`ProfilerSampler`, `ProfilerAllocations`).
  public var onStart: [@Sendable (Options) -> Void] = []
  public var onStop: [@Sendable () -> Void] = []
  /// Asked to send each window's element tree (`emitTree`). Set by the window host.
  public var treeRequest: (@Sendable () -> Void)?

  init() {
    var k: pthread_key_t = 0
    pthread_key_create(&k, nil)
    self.key = k
  }

  // MARK: Recording

  /// Whether a recording is running. One atomic load.
  @inlinable
  public var isRecording: Bool { self.recording.load(ordering: .relaxed) }

  /// Starts recording into `sink`: writes the `hello`, every thread and string known so far, then
  /// what each thread records from now on, until `stop`. A recording already running is stopped.
  public func start(sink: ProfilerSink, options: Options = Options()) {
    // Starts and stops take turns: a stop that is still running its hooks must not end the
    // recording a start makes meanwhile.
    self.lifecycle.lock()
    defer { self.lifecycle.unlock() }
    if self.isRecording { self.stopLocked() }
    var head: [UInt8] = []
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    let hello = ProfilerChunk.Hello(
      app: self.appName, pid: getpid(), configuration: self.configuration, numer: tb.numer, denom: tb.denom,
      start: mach_absolute_time(), sampler: options.sampler, allocations: options.allocations)
    ProfilerFormat.appendJSON(.hello, hello, to: &head)
    self.lock.withLock {
      for buffer in self.buffers {
        buffer.reset()
        ProfilerFormat.appendNamed(.thread, id: buffer.id, buffer.name, to: &head)
      }
      for (id, text) in self.strings.enumerated() where id > 0 {
        ProfilerFormat.appendNamed(.string, id: UInt32(id), text, to: &head)
      }
      self.pendingStrings.removeAll()
      self.pendingThreads.removeAll()
      self.reportedDrops.removeAll()
      self.extraChunks.removeAll()
      self.sink = sink
      self.options = options
    }
    head.withUnsafeBytes { sink.write($0) }
    self.recording.store(true, ordering: .releasing)
    ProfilerWindows.announceAll()
    for hook in self.onStart { hook(options) }
    self.ensureCollector()
  }

  /// Stops recording: drains what the threads wrote, writes `end` and closes the sink. With
  /// `only`, only a recording into that sink: a client that went away stops its own recording,
  /// never the one another client started since.
  public func stop(only expected: ProfilerSink? = nil) {
    self.lifecycle.lock()
    defer { self.lifecycle.unlock() }
    if let expected, self.lock.withLock({ self.sink }) !== expected { return }
    self.stopLocked()
  }

  private func stopLocked() {
    guard self.isRecording else { return }
    // The hooks run while still recording, so what they flush on the way out (the sampler's last
    // samples) still goes in.
    for hook in self.onStop { hook() }
    guard self.recording.exchange(false, ordering: .acquiringAndReleasing) else { return }
    self.drain()
    var tail: [UInt8] = []
    ProfilerFormat.appendChunk(.end, payload: [], to: &tail)
    let sink = self.lock.withLock { () -> ProfilerSink? in
      let s = self.sink
      self.sink = nil
      return s
    }
    tail.withUnsafeBytes { sink?.write($0) }
    sink?.close()
  }

  /// Drains every thread's ring into the sink now. The collector does this every 10 ms; tests
  /// call it to see what was recorded without waiting.
  public func drain() {
    // One drainer at a time: each ring has a single consumer.
    self.drainLock.lock()
    defer { self.drainLock.unlock() }
    // The rings first, then the strings and threads: an event's name and thread are registered
    // before it is pushed, so whatever the rings held is named by what is pending now, and the
    // names can go out ahead of the events in the same write.
    let buffers = self.lock.withLock { self.buffers }
    var events: [UInt8] = []
    var drops: [(UInt32, Int)] = []
    for buffer in buffers {
      buffer.drain { run in ProfilerFormat.appendEvents(thread: buffer.id, run, to: &events) }
      let dropped = buffer.dropped
      if dropped > 0 { drops.append((buffer.id, dropped)) }
    }
    let (sink, strings, threads, extra) = self.lock.withLock { () -> (ProfilerSink?, [(UInt32, String)], [ProfilerThreadBuffer], [UInt8]) in
      let s = self.pendingStrings.map { ($0, self.strings[Int($0)]) }
      self.pendingStrings.removeAll(keepingCapacity: true)
      let t = self.pendingThreads
      self.pendingThreads.removeAll(keepingCapacity: true)
      let e = self.extraChunks
      self.extraChunks.removeAll(keepingCapacity: true)
      drops = drops.filter { self.reportedDrops[$0.0] != $0.1 }
      for (id, n) in drops { self.reportedDrops[id] = n }
      return (self.sink, s, t, e)
    }
    guard let sink else { return }
    var out: [UInt8] = []
    for t in threads { ProfilerFormat.appendNamed(.thread, id: t.id, t.name, to: &out) }
    for (id, text) in strings { ProfilerFormat.appendNamed(.string, id: id, text, to: &out) }
    out.append(contentsOf: events)
    out.append(contentsOf: extra)
    for (id, n) in drops {
      var payload: [UInt8] = []
      ProfilerFormat.appendUInt32(id, to: &payload)
      ProfilerFormat.appendUInt32(0, to: &payload)
      ProfilerFormat.appendUInt64(UInt64(n), to: &payload)
      ProfilerFormat.appendChunk(.dropped, payload: payload, to: &out)
    }
    if !out.isEmpty { out.withUnsafeBytes { sink.write($0) } }
  }

  /// Queues a whole chunk (samples, images, a tree) to go out with the next drain.
  public func enqueueChunk(_ bytes: [UInt8]) {
    guard self.isRecording else { return }
    self.lock.withLock { self.extraChunks.append(contentsOf: bytes) }
  }

  /// Whether the running recording wants element trees (`Options.trees`): ask before building one.
  public var sendsTrees: Bool { self.isRecording && self.lock.withLock { self.options.trees } }

  /// Sends a window's element tree (JSON) with the next drain.
  public func emitTree(_ tree: ProfilerChunk.Tree) {
    var out: [UInt8] = []
    ProfilerFormat.appendJSON(.tree, tree, to: &out)
    self.enqueueChunk(out)
  }

  /// The options of the running recording.
  public var currentOptions: Options { self.lock.withLock { self.options } }

  private func ensureCollector() {
    self.lock.lock()
    defer { self.lock.unlock() }
    guard self.collector == nil else { return }
    // Runs while recording; retires when the recording stops (a new one starts its own). Weak, so
    // a recorder that is let go (tests) does not stay alive in its collector.
    let thread = Thread(block: { [weak self] in
      while true {
        guard let me = self else { return }
        if me.isRecording {
          me.drain()
        } else if me.retireCollector() {
          return
        }
        usleep(10_000)
      }
    })
    thread.name = "Profiler collector"
    thread.qualityOfService = .utility
    self.collector = thread
    thread.start()
  }

  /// Forgets the collector unless a recording started meanwhile (then it keeps running).
  private func retireCollector() -> Bool {
    self.lock.withLock {
      if self.isRecording { return false }
      self.collector = nil
      return true
    }
  }

  // MARK: Threads

  /// This thread's buffer, made (and announced) on first use.
  @inlinable
  public func currentBuffer() -> ProfilerThreadBuffer {
    if let raw = pthread_getspecific(self.key) {
      return Unmanaged<ProfilerThreadBuffer>.fromOpaque(raw).takeUnretainedValue()
    }
    return self.registerCurrentThread(name: nil, sampled: false)
  }

  /// The buffer of this thread, if it has one; never creates one (the allocation hook uses it).
  @inlinable
  public func existingBuffer() -> ProfilerThreadBuffer? {
    guard let raw = pthread_getspecific(self.key) else { return nil }
    return Unmanaged<ProfilerThreadBuffer>.fromOpaque(raw).takeUnretainedValue()
  }

  /// Gives this thread a buffer named `name` (its pthread name when nil). A window thread
  /// registers with `sampled: true`. Calling it again returns the existing buffer.
  @discardableResult
  public func registerCurrentThread(name: String?, sampled: Bool) -> ProfilerThreadBuffer {
    if let existing = self.existingBuffer() { return existing }
    let label: String
    if let name {
      label = name
    } else if pthread_main_np() != 0 {
      label = "Main thread"
    } else {
      var chars = [CChar](repeating: 0, count: 64)
      pthread_getname_np(pthread_self(), &chars, chars.count)
      let n = String(cString: chars)
      label = n.isEmpty ? "Thread \(pthread_mach_thread_np(pthread_self()))" : n
    }
    let buffer = self.lock.withLock { () -> ProfilerThreadBuffer in
      let b = ProfilerThreadBuffer(id: self.nextThreadID, name: label, sampled: sampled || pthread_main_np() != 0, capacity: Self.ringCapacity)
      self.nextThreadID += 1
      self.buffers.append(b)
      self.pendingThreads.append(b)
      return b
    }
    pthread_setspecific(self.key, Unmanaged.passRetained(buffer).toOpaque())
    return buffer
  }

  /// Every thread that has recorded or registered.
  public var threadBuffers: [ProfilerThreadBuffer] { self.lock.withLock { self.buffers } }

  /// A new window id, for `frameBegin`/`frameEnd`.
  public func newWindowID() -> UInt32 { self.windowIDs.wrappingAdd(1, ordering: .relaxed).newValue }

  // MARK: Strings

  /// The id of a static string, through this thread's cache.
  @inlinable
  public func id(_ s: StaticString, in buffer: ProfilerThreadBuffer) -> UInt32 {
    let key = s.hasPointerRepresentation ? UInt(bitPattern: s.utf8Start) : UInt(s.unicodeScalar.value) | 1
    if let id = buffer.cachedID(key) { return id }
    let id = self.internAddress(key) { s.description }
    buffer.cache(key, id)
    return id
  }

  /// The id of a type's name, through this thread's cache (keyed by the metatype's address).
  @inlinable
  public func id(of type: Any.Type, in buffer: ProfilerThreadBuffer) -> UInt32 {
    let key = UInt(bitPattern: unsafeBitCast(type, to: Int.self))
    if let id = buffer.cachedID(key) { return id }
    let id = self.internAddress(key) {
      let full = String(describing: type)
      return full.firstIndex(of: "<").map { String(full[..<$0]) } ?? full
    }
    buffer.cache(key, id)
    return id
  }

  @usableFromInline
  func internAddress(_ key: UInt, _ text: () -> String) -> UInt32 {
    self.lock.lock()
    defer { self.lock.unlock() }
    if let id = self.addressIDs[key] { return id }
    let id = self.internLocked(text())
    self.addressIDs[key] = id
    return id
  }

  /// The id of any string (a window's title, a thread's name). Takes the lock; not for per-frame
  /// use.
  public func intern(_ text: String) -> UInt32 {
    self.lock.withLock { self.internLocked(text) }
  }

  private func internLocked(_ text: String) -> UInt32 {
    if let id = self.stringIDs[text] { return id }
    let id = UInt32(self.strings.count)
    self.strings.append(text)
    self.stringIDs[text] = id
    self.pendingStrings.append(id)
    return id
  }

  /// The text of a string id (tests).
  public func string(_ id: UInt32) -> String? {
    self.lock.withLock { Int(id) < self.strings.count ? self.strings[Int(id)] : nil }
  }

  // MARK: Emitting

  @inlinable
  public func emit(_ kind: ProfilerEventKind, _ name: StaticString, value: Int64 = 0, flags: UInt8 = 0, aux: UInt16 = 0) {
    let buffer = self.currentBuffer()
    buffer.push(ProfilerEvent(time: mach_absolute_time(), kind: kind, name: self.id(name, in: buffer), value: value, flags: flags, aux: aux))
  }

  @inlinable
  public func emit(_ kind: ProfilerEventKind, nameID: UInt32, value: Int64 = 0, flags: UInt8 = 0, aux: UInt16 = 0, time: UInt64 = 0) {
    let buffer = self.currentBuffer()
    buffer.push(ProfilerEvent(time: time == 0 ? mach_absolute_time() : time, kind: kind, name: nameID, value: value, flags: flags, aux: aux))
  }
}
