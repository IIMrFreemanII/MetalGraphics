import Foundation

/// The profiler's instrumentation: zones, frames, counters, redraws and GPU passes, recorded on
/// the calling thread. Every call here compiles to nothing unless the package is built with
/// `MG_PROFILER=1` (which defines `MG_PROFILER` for every target), so it costs a normal build
/// nothing, not even a check. Built with it, a call costs one atomic load while nothing is
/// recording, and some 20–40 ns while something is. docs/Profiler.md.
///
///     Profiler.zone("layout") { root.layoutSize(proposal) }
///     Profiler.begin("encode"); …; Profiler.end("encode")
///
/// Names are `StaticString`s: interned once per thread by address, so a zone stores a 4-byte id.
public enum Profiler {
  /// Whether this build records anything (`MG_PROFILER`).
  public static var isCompiledIn: Bool {
    #if MG_PROFILER
    return true
    #else
    return false
    #endif
  }

  /// Whether a recording is running (always false when not compiled in).
  @inlinable @inline(__always)
  public static var isRecording: Bool {
    #if MG_PROFILER
    return ProfilerRecorder.shared.isRecording
    #else
    return false
    #endif
  }

  /// Runs `body` inside a zone named `name`.
  @inlinable @inline(__always)
  public static func zone<R>(_ name: StaticString, _ body: () throws -> R) rethrows -> R {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    guard recorder.isRecording else { return try body() }
    recorder.emit(.zoneBegin, name)
    defer { recorder.emit(.zoneEnd, name) }
    return try body()
    #else
    return try body()
    #endif
  }

  /// Opens a zone, for a span that does not fit a closure. Close it with `end` on the same thread.
  @inlinable @inline(__always)
  public static func begin(_ name: StaticString) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording { recorder.emit(.zoneBegin, name) }
    #endif
  }

  /// Closes the innermost zone `begin` opened on this thread.
  @inlinable @inline(__always)
  public static func end(_ name: StaticString) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording { recorder.emit(.zoneEnd, name) }
    #endif
  }

  /// A window's frame starts on this thread.
  @inlinable @inline(__always)
  public static func frameBegin(window: UInt32) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording { recorder.emit(.frameBegin, nameID: 0, value: Int64(window)) }
    #endif
  }

  /// The window's frame ends: `drawn` when it was encoded and presented, `waking` when it was the
  /// first drawn after the window was idle.
  @inlinable @inline(__always)
  public static func frameEnd(window: UInt32, drawn: Bool, waking: Bool) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording {
      var flags: ProfilerFrameFlags = []
      if drawn { flags.insert(.drawn) }
      if waking { flags.insert(.waking) }
      recorder.emit(.frameEnd, nameID: 0, value: Int64(window), flags: flags.rawValue)
      ProfilerHooks.frameEnded?(recorder.currentBuffer())
    }
    #endif
  }

  /// A counter's current value (shapes this frame, dirty cells…).
  @inlinable @inline(__always)
  public static func counter(_ name: StaticString, _ value: Int) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording { recorder.emit(.counter, name, value: Int64(value)) }
    #endif
  }

  /// An element of type `type` (identified by `element`) was invalidated. `cause` names what did
  /// it (a property), or the cause `withCause` set on this thread.
  @inlinable @inline(__always)
  public static func redraw(element: UInt64, type: Any.Type, flags: ProfilerRedrawFlags, cause: StaticString? = nil) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording {
      let buffer = recorder.currentBuffer()
      var causeID: UInt32 = 0
      var f = flags
      if let cause {
        causeID = recorder.id(cause, in: buffer)
      } else if let current = ProfilerCause.current {
        causeID = recorder.id(current.name, in: buffer)
        f.formUnion(current.flags)
      }
      buffer.push(ProfilerEvent(
        time: mach_absolute_time(), kind: .redraw, name: recorder.id(of: type, in: buffer), value: Int64(bitPattern: element),
        flags: f.rawValue, aux: causeID <= UInt32(UInt16.max) ? UInt16(causeID) : 0))
    }
    #endif
  }

  /// Runs `body` with `cause` as this thread's redraw cause: invalidations inside it are
  /// attributed to it (a state property's write, an animation tick).
  @inlinable @inline(__always)
  public static func withCause<R>(_ cause: StaticString, flags: ProfilerRedrawFlags = .state, _ body: () throws -> R) rethrows -> R {
    #if MG_PROFILER
    guard ProfilerRecorder.shared.isRecording else { return try body() }
    let saved = ProfilerCause.current
    ProfilerCause.current = (cause, flags)
    defer { ProfilerCause.current = saved }
    return try body()
    #else
    return try body()
    #endif
  }

  /// A GPU pass that ran from `start` to `end` (host `mach_absolute_time` ticks) for `window`.
  @inlinable @inline(__always)
  public static func gpuPass(_ name: StaticString, start: UInt64, end: UInt64, window: UInt32) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording, end > start {
      let buffer = recorder.currentBuffer()
      buffer.push(ProfilerEvent(time: start, kind: .gpuPass, name: recorder.id(name, in: buffer), value: Int64(end), aux: UInt16(truncatingIfNeeded: window)))
    }
    #endif
  }

  /// A moment worth marking on the timeline.
  @inlinable @inline(__always)
  public static func mark(_ name: StaticString) {
    #if MG_PROFILER
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording { recorder.emit(.mark, name) }
    #endif
  }

  /// Gives the calling thread its name in recordings. Window threads pass `sampled: true` so the
  /// stack sampler samples them. Cheap; a no-op when not compiled in.
  @inlinable
  public static func registerThread(_ name: String, sampled: Bool) {
    #if MG_PROFILER
    ProfilerRecorder.shared.registerCurrentThread(name: name, sampled: sampled)
    #endif
  }

  /// A new window id, named `title` in recordings. Ids are always handed out (they are cheap), so
  /// a window has one whether or not profiling is compiled in.
  public static func newWindow(title: String) -> UInt32 {
    let id = ProfilerRecorder.shared.newWindowID()
    #if MG_PROFILER
    ProfilerWindows.name(id, title)
    #endif
    return id
  }
}

/// The redraw cause set by `Profiler.withCause` on this thread.
public enum ProfilerCause {
  @usableFromInline nonisolated(unsafe) static var key: pthread_key_t = {
    var k: pthread_key_t = 0
    pthread_key_create(&k, nil)
    return k
  }()

  /// The current cause's name and flags (stored as a boxed pair: causes are set per interaction,
  /// not per frame).
  public static var current: (name: StaticString, flags: ProfilerRedrawFlags)? {
    get {
      guard let raw = pthread_getspecific(key) else { return nil }
      let box = Unmanaged<CauseBox>.fromOpaque(raw).takeUnretainedValue()
      return (box.name, box.flags)
    }
    set {
      if let old = pthread_getspecific(key) { Unmanaged<CauseBox>.fromOpaque(old).release() }
      if let newValue {
        pthread_setspecific(key, Unmanaged.passRetained(CauseBox(newValue.name, newValue.flags)).toOpaque())
      } else {
        pthread_setspecific(key, nil)
      }
    }
  }

  final class CauseBox {
    let name: StaticString
    let flags: ProfilerRedrawFlags
    init(_ name: StaticString, _ flags: ProfilerRedrawFlags) {
      self.name = name
      self.flags = flags
    }
  }
}

/// Hooks the runtime's optional parts install (the allocation counter reports per frame).
public enum ProfilerHooks {
  /// Called on a window's thread as each frame ends, while recording.
  nonisolated(unsafe) public static var frameEnded: ((ProfilerThreadBuffer) -> Void)?
}

/// Window titles, sent as `windowName` events when a recording starts and when a window opens.
public enum ProfilerWindows {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var titles: [UInt32: String] = [:]

  public static func name(_ id: UInt32, _ title: String) {
    lock.withLock { titles[id] = title }
    let recorder = ProfilerRecorder.shared
    if recorder.isRecording {
      recorder.emit(.windowName, nameID: recorder.intern(title), value: Int64(id))
    }
  }

  /// Every window named so far, re-announced when a recording starts.
  public static func announceAll() {
    let all = lock.withLock { titles }
    let recorder = ProfilerRecorder.shared
    for (id, title) in all.sorted(by: { $0.key < $1.key }) {
      recorder.emit(.windowName, nameID: recorder.intern(title), value: Int64(id))
    }
  }
}
