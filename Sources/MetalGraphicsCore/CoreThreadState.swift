import CoreGraphics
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

  /// The glyphs this thread has laid out, copied from `FontManager`'s shared cache: flat tables
  /// by face key and glyph id, so a lookup is loads, not a hash.
  package let glyphTables = GlyphTables()

  /// The shaped sources this thread's texts share (see `ShapingCache`).
  package var shapingCache = ShapingCache()

  /// The fast path past Core Text: its switch, faces and scratch (see `fastLayoutText`).
  package let fastShaping = FastShapingState()

  /// How many `ShapingSource`s this thread has made: each one an attributed string and a
  /// typesetter. Read by tests.
  package var shapingSourcesMade = 0

  deinit {
    self.glyphTables.deallocate()
  }
}

/// One thread's resolved glyph metrics, by face key (`FontManager.faceKey`) and glyph id: per
/// face a directory of 256 pages of 256 slots, a page made the first time a glyph in it is
/// resolved, so a face with a huge glyph count costs only the pages it uses. A slot not yet
/// resolved holds NaN in `uvMin.x`, which no baked glyph has. Only its thread touches it.
package final class GlyphTables {
  private typealias Page = UnsafeMutablePointer<GlyphMetrics>
  private typealias Directory = UnsafeMutablePointer<Page?>
  private static let pageSize = 256

  /// Directories by face key; nil for a face this thread has not met.
  private var faces: [Directory?] = []

  private static var unresolved: GlyphMetrics {
    var metrics = GlyphMetrics()
    metrics.uvMin.x = .nan
    return metrics
  }

  /// The metrics of `glyph` of `face` when this thread has them.
  @inline(__always)
  package func metrics(face: Int32, glyph: CGGlyph) -> GlyphMetrics? {
    let face = Int(face)
    guard face >= 0, face < self.faces.count, let directory = self.faces[face],
          let page = directory[Int(glyph) >> 8] else { return nil }
    let metrics = page[Int(glyph) & 0xFF]
    return metrics.uvMin.x.isNaN ? nil : metrics
  }

  package func store(_ metrics: GlyphMetrics, face: Int32, glyph: CGGlyph) {
    let face = Int(face)
    guard face >= 0 else { return }
    if face >= self.faces.count {
      self.faces.append(contentsOf: repeatElement(nil, count: face + 1 - self.faces.count))
    }
    let directory: Directory
    if let existing = self.faces[face] {
      directory = existing
    } else {
      directory = Directory.allocate(capacity: Self.pageSize)
      directory.initialize(repeating: nil, count: Self.pageSize)
      self.faces[face] = directory
    }
    let index = Int(glyph) >> 8
    let page: Page
    if let existing = directory[index] {
      page = existing
    } else {
      page = Page.allocate(capacity: Self.pageSize)
      page.initialize(repeating: Self.unresolved, count: Self.pageSize)
      directory[index] = page
    }
    page[Int(glyph) & 0xFF] = metrics
  }

  fileprivate func deallocate() {
    for case let directory? in self.faces {
      for index in 0..<Self.pageSize {
        directory[index]?.deallocate()
      }
      directory.deallocate()
    }
    self.faces.removeAll()
  }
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
