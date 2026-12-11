import Foundation

// The profiler's wire and file format, shared by the app being profiled (`ProfilerRecorder`
// writes it) and the Profiler (`ProfilerModel` reads it). docs/Profiler.md ▸ Format.
//
// A stream is a sequence of chunks: an 8-byte header (kind, payload length, both UInt32
// little-endian) and the payload. A `.mgtrace` file is `ProfilerFormat.fileMagic` followed by
// the data chunks exactly as they arrived. Over the profiler socket, control requests and their
// replies travel as chunks too (`control`, `reply`), so one connection carries both.

/// One recorded event: 24 bytes, written into a thread's ring without allocating.
///
/// What `value`, `name`, `flags` and `aux` hold depends on `kind`; see `ProfilerEventKind`.
@frozen
public struct ProfilerEvent: BitwiseCopyable, Equatable, Sendable {
  /// `mach_absolute_time` ticks (`ProfilerChunk.Hello.numer/denom` convert them to nanoseconds).
  public var time: UInt64
  public var value: Int64
  /// A string id (`ProfilerChunkKind.string`), or 0.
  public var name: UInt32
  public var kind: UInt8
  public var flags: UInt8
  public var aux: UInt16

  @inlinable
  public init(time: UInt64, kind: ProfilerEventKind, name: UInt32 = 0, value: Int64 = 0, flags: UInt8 = 0, aux: UInt16 = 0) {
    self.time = time
    self.value = value
    self.name = name
    self.kind = kind.rawValue
    self.flags = flags
    self.aux = aux
  }

  public var eventKind: ProfilerEventKind? { ProfilerEventKind(rawValue: self.kind) }
}

/// What an event means.
public enum ProfilerEventKind: UInt8, Sendable, CaseIterable {
  /// A zone opens on the event's thread: `name` is its name. Zones nest; the model matches each
  /// end with the innermost open begin of the same thread.
  case zoneBegin = 1
  /// The innermost open zone of the thread closes. `name` repeats the begin's name.
  case zoneEnd = 2
  /// A window's frame starts on this thread: `value` is the window id.
  case frameBegin = 3
  /// The window's frame ends: `value` is the window id; `flags` holds `FrameFlags`.
  case frameEnd = 4
  /// A counter's value at `time`: `name` names it, `value` is the value.
  case counter = 5
  /// An element was invalidated: `value` is the element's id, `name` its type's name, `flags`
  /// holds `RedrawFlags`, `aux` the cause's string id (0: unknown).
  case redraw = 6
  /// A GPU pass ran from `time` to `value` (both host ticks): `name` names it, `aux` is the
  /// window id (its low 16 bits).
  case gpuPass = 7
  /// Names a window: `value` is its id, `name` its title.
  case windowName = 8
  /// A point in time worth showing (a relaunch, a benchmark phase): `name` says what.
  case mark = 9
}

/// `ProfilerEventKind.frameEnd` flags.
public struct ProfilerFrameFlags: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  /// The frame was encoded and presented (not only updated).
  public static let drawn = ProfilerFrameFlags(rawValue: 1)
  /// The first drawn frame after the window was idle: the GPU clocks up again, so it is slow
  /// whatever it draws. Kept out of frame statistics.
  public static let waking = ProfilerFrameFlags(rawValue: 2)
}

/// `ProfilerEventKind.redraw` flags.
public struct ProfilerRedrawFlags: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  /// A layout invalidation (otherwise a render one).
  public static let layout = ProfilerRedrawFlags(rawValue: 1)
  /// Propagated from a child's layout.
  public static let fromChild = ProfilerRedrawFlags(rawValue: 2)
  /// From an animation tick.
  public static let animation = ProfilerRedrawFlags(rawValue: 4)
  /// From a state or model write.
  public static let state = ProfilerRedrawFlags(rawValue: 8)
}

/// The kinds of chunk.
public enum ProfilerChunkKind: UInt32, Sendable {
  /// JSON `ProfilerChunk.Hello`: who is talking and how to read its clock. Starts a session; a
  /// stream may hold several (one per launch when the app relaunches).
  case hello = 1
  /// A thread: UInt32 thread id, then its name in UTF-8.
  case thread = 2
  /// A string: UInt32 id, then UTF-8.
  case string = 3
  /// UInt32 thread id, UInt32 0, then packed `ProfilerEvent`s.
  case events = 4
  /// UInt32 thread id, UInt32 count, then per sample: UInt64 time, UInt32 depth, UInt32
  /// `ProfilerSampleFlags`, and `depth` UInt64 return addresses, the innermost first.
  case samples = 5
  /// JSON `[ProfilerChunk.Image]`: the images loaded in the process, for symbolication.
  case images = 6
  /// JSON `ProfilerChunk.Tree`: one window's element tree.
  case tree = 7
  /// A control request (JSON object with "op"), Profiler → app.
  case control = 8
  /// A control reply (JSON object), app → Profiler.
  case reply = 9
  /// UInt32 thread id, UInt32 0, UInt64 events dropped so far on that thread (ring full).
  case dropped = 10
  /// End of a recording.
  case end = 12
}

public enum ProfilerChunk {
  public static let headerSize = 8

  public struct Hello: Codable, Equatable, Sendable {
    public var version: Int
    public var app: String
    public var pid: Int32
    /// "debug" or "release".
    public var configuration: String
    /// `mach_timebase_info`: nanoseconds = ticks × numer / denom.
    public var numer: UInt32
    public var denom: UInt32
    /// Ticks when recording started.
    public var start: UInt64
    public var sampler: Bool
    public var allocations: Bool

    public init(version: Int = 1, app: String, pid: Int32, configuration: String, numer: UInt32, denom: UInt32, start: UInt64, sampler: Bool, allocations: Bool) {
      self.version = version
      self.app = app
      self.pid = pid
      self.configuration = configuration
      self.numer = numer
      self.denom = denom
      self.start = start
      self.sampler = sampler
      self.allocations = allocations
    }
  }

  public struct Image: Codable, Equatable, Sendable {
    public var path: String
    public var uuid: String
    /// Where its Mach-O header is loaded.
    public var address: UInt64
    /// Its size in memory (its __TEXT segment).
    public var size: UInt64
    public init(path: String, uuid: String, address: UInt64, size: UInt64) {
      self.path = path
      self.uuid = uuid
      self.address = address
      self.size = size
    }
  }

  public struct TreeNode: Codable, Equatable, Sendable {
    public var id: UInt64
    /// 0 for a root.
    public var parent: UInt64
    public var type: String
    public var label: String
    public var x: Float
    public var y: Float
    public var w: Float
    public var h: Float
    public init(id: UInt64, parent: UInt64, type: String, label: String, x: Float, y: Float, w: Float, h: Float) {
      self.id = id
      self.parent = parent
      self.type = type
      self.label = label
      self.x = x
      self.y = y
      self.w = w
      self.h = h
    }
  }

  public struct Tree: Codable, Equatable, Sendable {
    public var window: UInt32
    public var time: UInt64
    public var nodes: [TreeNode]
    public init(window: UInt32, time: UInt64, nodes: [TreeNode]) {
      self.window = window
      self.time = time
      self.nodes = nodes
    }
  }
}

public enum ProfilerFormat {
  /// The first 8 bytes of a `.mgtrace` file.
  public static let fileMagic: [UInt8] = Array("MGTRACE1".utf8)
  public static let fileExtension = "mgtrace"

  /// Appends one chunk (header and payload) to `out`.
  public static func appendChunk(_ kind: ProfilerChunkKind, payload: UnsafeRawBufferPointer, to out: inout [UInt8]) {
    appendUInt32(kind.rawValue, to: &out)
    appendUInt32(UInt32(payload.count), to: &out)
    out.append(contentsOf: payload)
  }

  public static func appendChunk(_ kind: ProfilerChunkKind, payload: [UInt8], to out: inout [UInt8]) {
    payload.withUnsafeBytes { appendChunk(kind, payload: $0, to: &out) }
  }

  /// A chunk whose payload is a UInt32 id followed by a string's UTF-8 (`thread`, `string`).
  public static func appendNamed(_ kind: ProfilerChunkKind, id: UInt32, _ text: String, to out: inout [UInt8]) {
    let utf8 = Array(text.utf8)
    appendUInt32(kind.rawValue, to: &out)
    appendUInt32(UInt32(4 + utf8.count), to: &out)
    appendUInt32(id, to: &out)
    out.append(contentsOf: utf8)
  }

  public static func appendJSON<T: Encodable>(_ kind: ProfilerChunkKind, _ value: T, to out: inout [UInt8]) {
    // Sorted keys: the same value always makes the same bytes (a recording is reproducible).
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
    appendChunk(kind, payload: Array(data), to: &out)
  }

  /// An `events` chunk holding `count` events from `events`.
  public static func appendEvents(thread: UInt32, _ events: UnsafeBufferPointer<ProfilerEvent>, to out: inout [UInt8]) {
    let bytes = events.count * MemoryLayout<ProfilerEvent>.stride
    appendUInt32(ProfilerChunkKind.events.rawValue, to: &out)
    appendUInt32(UInt32(8 + bytes), to: &out)
    appendUInt32(thread, to: &out)
    appendUInt32(0, to: &out)
    out.append(contentsOf: UnsafeRawBufferPointer(events))
  }

  @inlinable
  public static func appendUInt32(_ v: UInt32, to out: inout [UInt8]) {
    withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
  }

  @inlinable
  public static func appendUInt64(_ v: UInt64, to out: inout [UInt8]) {
    withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
  }

  @inlinable
  public static func readUInt32(_ p: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
    UInt32(littleEndian: p.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
  }

  @inlinable
  public static func readUInt64(_ p: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
    UInt64(littleEndian: p.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
  }

  /// Splits `bytes` into whole chunks, calling `body` with each one's kind and payload, and
  /// returns how many bytes it consumed (a partial chunk at the end is left for later). Unknown
  /// kinds are passed through as nil, so a newer writer does not break an older reader.
  @discardableResult
  public static func forEachChunk(in bytes: UnsafeRawBufferPointer, _ body: (ProfilerChunkKind?, UInt32, UnsafeRawBufferPointer) throws -> Void) rethrows -> Int {
    var offset = 0
    while bytes.count - offset >= ProfilerChunk.headerSize {
      let raw = readUInt32(bytes, offset)
      let length = Int(readUInt32(bytes, offset + 4))
      guard bytes.count - offset - ProfilerChunk.headerSize >= length else { break }
      let start = offset + ProfilerChunk.headerSize
      let payload = UnsafeRawBufferPointer(rebasing: bytes[start..<(start + length)])
      try body(ProfilerChunkKind(rawValue: raw), raw, payload)
      offset = start + length
    }
    return offset
  }

  /// Decodes the events of an `events` chunk's payload.
  public static func events(in payload: UnsafeRawBufferPointer) -> (thread: UInt32, events: [ProfilerEvent]) {
    guard payload.count >= 8 else { return (0, []) }
    let thread = readUInt32(payload, 0)
    let stride = MemoryLayout<ProfilerEvent>.stride
    let count = (payload.count - 8) / stride
    var events = [ProfilerEvent]()
    events.reserveCapacity(count)
    for i in 0..<count {
      events.append(payload.loadUnaligned(fromByteOffset: 8 + i * stride, as: ProfilerEvent.self))
    }
    return (thread, events)
  }

  /// The id and text of a `thread` or `string` chunk's payload.
  public static func named(_ payload: UnsafeRawBufferPointer) -> (id: UInt32, text: String) {
    guard payload.count >= 4 else { return (0, "") }
    let id = readUInt32(payload, 0)
    let text = String(decoding: UnsafeRawBufferPointer(rebasing: payload[4...]), as: UTF8.self)
    return (id, text)
  }
}

/// What a stack sample knows about its thread besides the stack. Recordings made before these
/// flags existed carry 0: running.
public struct ProfilerSampleFlags: OptionSet, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// The thread was not on a CPU when sampled (blocked in the kernel: sleeping in its run loop,
  /// waiting for the GPU or a lock). Its stack says where it waits, not where time is spent.
  public static let waiting = ProfilerSampleFlags(rawValue: 1)
}
