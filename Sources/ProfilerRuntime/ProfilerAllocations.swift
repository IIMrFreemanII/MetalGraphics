import Darwin
import Foundation
import Synchronization

/// Counts allocations per thread while a recording asks for it, through libmalloc's
/// `malloc_logger` hook (what malloc stack logging uses). It counts only: no stacks, no
/// allocation of its own.
public enum ProfilerAllocations {
  /// Allocations and frees made on threads that have no profiler buffer.
  public static let unattributedMallocs = Atomic<Int>(0)
  public static let unattributedFrees = Atomic<Int>(0)

  typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

  private static let lock = NSLock()
  nonisolated(unsafe) private static var installed = false
  nonisolated(unsafe) private static var hooked = false
  nonisolated(unsafe) private static var previous: Logger?
  /// Whether the hook is in (read per frame by `reportFrame`).
  private static let counting = Atomic<Bool>(false)

  /// `malloc_logger`'s type bits: an allocation, a deallocation (a realloc has both).
  private static let allocateBit: UInt32 = 2
  private static let deallocateBit: UInt32 = 4

  /// Hooks the counter into `ProfilerRecorder.shared` (idempotent): the hook goes in when a
  /// recording asks for allocations and comes out when it stops, and each frame end reports the
  /// thread's deltas as counters.
  public static func install() {
    let first = self.lock.withLock { () -> Bool in
      if self.installed { return false }
      self.installed = true
      return true
    }
    guard first else { return }
    ProfilerHooks.frameEnded = { buffer in ProfilerAllocations.reportFrame(buffer) }
    let recorder = ProfilerRecorder.shared
    recorder.onStart.append { options in
      if options.allocations { _ = ProfilerAllocations.startCounting() }
    }
    recorder.onStop.append { ProfilerAllocations.stopCounting() }
  }

  /// Whether libmalloc's hook exists on this system.
  static var isAvailable: Bool { self.slot() != nil }

  private static func slot() -> UnsafeMutablePointer<Logger?>? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    return symbol.assumingMemoryBound(to: Optional<Logger>.self)
  }

  /// Puts the counting hook in, chaining to whatever was there. False when the hook is missing.
  @discardableResult
  static func startCounting() -> Bool {
    guard let slot = self.slot() else { return false }
    // The hook reads the recorder's singleton and these counters: make sure they exist before any
    // allocation calls it, so no lazy initialisation runs inside malloc.
    _ = ProfilerRecorder.shared
    _ = self.unattributedMallocs.load(ordering: .relaxed)
    _ = self.unattributedFrees.load(ordering: .relaxed)
    // Each thread's first frame reports what it allocates from now on, not since it was created.
    // (Written from here rather than by the owning thread: an off-by-a-few first delta at worst.)
    for buffer in ProfilerRecorder.shared.threadBuffers {
      buffer.reportedMallocs = buffer.mallocs.load(ordering: .relaxed)
      buffer.reportedFrees = buffer.frees.load(ordering: .relaxed)
      buffer.reportedBytes = buffer.mallocBytes.load(ordering: .relaxed)
    }
    return self.lock.withLock {
      if self.hooked { return true }
      self.previous = slot.pointee
      self.hooked = true
      self.counting.store(true, ordering: .relaxed)
      slot.pointee = { type, arg1, arg2, arg3, result, skip in
        ProfilerAllocations.log(type, arg1, arg2, arg3, result, skip)
      }
      return true
    }
  }

  /// Takes the hook out, restoring the previous one.
  static func stopCounting() {
    guard let slot = self.slot() else { return }
    self.lock.withLock {
      guard self.hooked else { return }
      self.hooked = false
      self.counting.store(false, ordering: .relaxed)
      slot.pointee = self.previous
      self.previous = nil
    }
  }

  /// The hook. Runs inside every malloc, so it must not allocate, lock or log.
  private static func log(_ type: UInt32, _ arg1: UInt, _ arg2: UInt, _ arg3: UInt, _ result: UInt, _ skip: UInt32) {
    if let buffer = ProfilerRecorder.shared.existingBuffer() {
      if type & self.allocateBit != 0 {
        buffer.mallocs.wrappingAdd(1, ordering: .relaxed)
        // A plain allocation's size is arg2; a realloc (both bits) passes the new size as arg3.
        let size = type & self.deallocateBit != 0 ? arg3 : arg2
        buffer.mallocBytes.wrappingAdd(Int(truncatingIfNeeded: size), ordering: .relaxed)
      }
      if type & self.deallocateBit != 0 { buffer.frees.wrappingAdd(1, ordering: .relaxed) }
    } else {
      if type & self.allocateBit != 0 { self.unattributedMallocs.wrappingAdd(1, ordering: .relaxed) }
      if type & self.deallocateBit != 0 { self.unattributedFrees.wrappingAdd(1, ordering: .relaxed) }
    }
    // `previous` only changes under the lock, off the allocation path; a stale read is harmless
    // (a plain function pointer).
    self.previous?(type, arg1, arg2, arg3, result, skip)
  }

  /// Emits the calling thread's allocation deltas since its last report as counters
  /// (`malloc.count`, `malloc.bytes`, `free.count`). Called as each frame ends.
  public static func reportFrame(_ buffer: ProfilerThreadBuffer) {
    let recorder = ProfilerRecorder.shared
    guard recorder.isRecording, self.counting.load(ordering: .relaxed) else { return }
    let mallocs = buffer.mallocs.load(ordering: .relaxed)
    let frees = buffer.frees.load(ordering: .relaxed)
    let bytes = buffer.mallocBytes.load(ordering: .relaxed)
    recorder.emit(.counter, "malloc.count", value: Int64(mallocs - buffer.reportedMallocs))
    recorder.emit(.counter, "malloc.bytes", value: Int64(bytes - buffer.reportedBytes))
    recorder.emit(.counter, "free.count", value: Int64(frees - buffer.reportedFrees))
    buffer.reportedMallocs = mallocs
    buffer.reportedFrees = frees
    buffer.reportedBytes = bytes
  }
}
