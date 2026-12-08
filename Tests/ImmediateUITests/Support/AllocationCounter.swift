import Darwin

/// Counts heap allocations made while `body` runs, through libmalloc's `malloc_logger` hook (what
/// malloc stack logging uses): every malloc, calloc, realloc and valloc calls it. For the
/// zero-allocation tests only. Returns nil when the hook is not there, and the caller skips.
enum AllocationCounter {
  nonisolated(unsafe) static var count = 0
  nonisolated(unsafe) static var counting = false

  /// `malloc_logger`'s type values: an allocation sets this bit.
  private static let allocBit: UInt32 = 2

  static func measure(_ body: () -> Void) -> Int? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    let slot = symbol.assumingMemoryBound(to: Optional<Logger>.self)
    let previous = slot.pointee
    let logger: Logger = { type, _, _, _, _, _ in
      if AllocationCounter.counting, type & AllocationCounter.allocBit != 0 { AllocationCounter.count += 1 }
    }
    count = 0
    slot.pointee = logger
    counting = true
    body()
    counting = false
    slot.pointee = previous
    return count
  }
}
