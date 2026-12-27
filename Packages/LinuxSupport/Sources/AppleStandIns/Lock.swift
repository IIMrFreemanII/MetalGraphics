#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `os`'s lock on a pthread mutex. The mutex stands in memory of its own, for it must never move.
public struct OSAllocatedUnfairLock<State>: @unchecked Sendable {
  @safe private final class Storage {
    let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    var state: State

    init(_ state: State) {
      self.state = state
      unsafe pthread_mutex_init(mutex, nil)
    }
    deinit {
      unsafe pthread_mutex_destroy(mutex)
      unsafe mutex.deallocate()
    }
  }
  private let storage: Storage

  public init(uncheckedState: State) { storage = Storage(uncheckedState) }
  public init(initialState: State) where State: Sendable { storage = Storage(initialState) }

  public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R {
    unsafe pthread_mutex_lock(storage.mutex)
    defer { unsafe pthread_mutex_unlock(storage.mutex) }
    return try body(&storage.state)
  }
  public func withLock<R: Sendable>(_ body: @Sendable (inout State) throws -> R) rethrows -> R { try withLockUnchecked(body) }
}

extension OSAllocatedUnfairLock where State == Void {
  public init() { self.init(uncheckedState: ()) }
  public func withLockUnchecked<R>(_ body: () throws -> R) rethrows -> R { try withLockUnchecked { (_: inout Void) in try body() } }
  public func withLock<R: Sendable>(_ body: @Sendable () throws -> R) rethrows -> R { try withLockUnchecked(body) }
}
