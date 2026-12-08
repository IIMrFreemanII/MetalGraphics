import Foundation

/// What the core keeps per thread: the thread's executor, the theme of the window it runs and
/// the glyphs it has laid out. A UI layer keeps its own per-pass state beside it (the retained
/// UI's `ThreadState`).
///
/// Every window runs its frames on a thread of its own (see `WindowThread`), so this can't be a
/// plain static: two windows would overwrite each other. Reaching it costs one
/// `pthread_getspecific`: code that touches several fields in a row reads `current` once.
public final class CoreThreadState {
  private static let key: pthread_key_t = {
    var key = pthread_key_t()
    let status = pthread_key_create(&key) { raw in
      Unmanaged<CoreThreadState>.fromOpaque(raw).release()
    }
    precondition(status == 0, "pthread_key_create failed: \(status)")
    return key
  }()

  /// This thread's state, made the first time a thread asks.
  public static var current: CoreThreadState {
    if let raw = pthread_getspecific(Self.key) {
      return Unmanaged<CoreThreadState>.fromOpaque(raw).takeUnretainedValue()
    }
    let state = CoreThreadState()
    pthread_setspecific(Self.key, Unmanaged.passRetained(state).toOpaque())
    return state
  }

  private init() {}

  /// Runs work on this thread: what another window posts to it, such as a shared model's write.
  /// A `WindowThread` sets its own; the main thread posts through the main queue.
  public package(set) lazy var executor: ThreadExecutor =
    Thread.isMainThread ? MainThreadExecutor() : ThreadExecutor()

  /// The theme of the window this thread runs: see `Theme.current`. A window's thread keeps it
  /// equal to the theme its content draws with.
  public package(set) lazy var theme: Theme = ThemeStore.shared.theme

  /// The glyphs this thread has laid out, copied from `FontManager`'s shared cache.
  package var glyphs: [GlyphKey: GlyphMetrics] = [:]
}

/// Where work for one thread is posted from others: the thread a window's elements live on,
/// which only that thread may touch. `CoreThreadState.current.executor` is the current thread's, and
/// two executors are the same thread when they are the same object.
open class ThreadExecutor: @unchecked Sendable {
  public init() {}

  /// Runs `work` on this executor's thread, after what it is running now; never before
  /// returning. A thread without a run loop to run it on drops it.
  open func post(_ work: @escaping @Sendable () -> Void) {
    assertionFailure("posted to a thread that runs no posted work")
  }
}

/// The main thread's: work runs from the main queue.
final class MainThreadExecutor: ThreadExecutor, @unchecked Sendable {
  override package func post(_ work: @escaping @Sendable () -> Void) {
    DispatchQueue.main.async(execute: work)
  }
}
