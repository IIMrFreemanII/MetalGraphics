import Foundation
import simd

/// What a layout or render pass keeps for its own duration, one per thread.
///
/// Every window runs its frame on a thread of its own (see `WindowThread`), so state that lives
/// for one pass — the text style pushed around a subtree, the viewport of the scroll views around
/// it, the animation of the writes being made — can't be a plain static: two windows would
/// overwrite each other's mid-pass. The statics that hold it (`TextScope.current`,
/// `LayoutPass.current`, `UITransaction.animation`, ...) read and write this instead.
///
/// Reaching it costs one `pthread_getspecific`: code that touches several fields in a row reads
/// `current` once.
public final class ThreadState {
  // One per thread by construction, so the pass state below that layout touches per element is
  // `@exclusivity(unchecked)` (see the top of `UIElement`).
  private static let key: pthread_key_t = {
    var key = pthread_key_t()
    let status = pthread_key_create(&key) { raw in
      Unmanaged<ThreadState>.fromOpaque(raw).release()
    }
    precondition(status == 0, "pthread_key_create failed: \(status)")
    return key
  }()

  /// This thread's state, made the first time a thread asks.
  public static var current: ThreadState {
    if let raw = pthread_getspecific(Self.key) {
      return Unmanaged<ThreadState>.fromOpaque(raw).takeUnretainedValue()
    }
    let state = ThreadState()
    pthread_setspecific(Self.key, Unmanaged.passRetained(state).toOpaque())
    return state
  }

  private init() {}

  /// This thread's core state, kept so reading through it costs no second thread lookup.
  private let core = CoreThreadState.current

  /// Runs work on this thread: see `CoreThreadState.executor`.
  public package(set) var executor: ThreadExecutor {
    get { self.core.executor }
    set { self.core.executor = newValue }
  }

  // MARK: Layout

  /// See `LayoutPass.current`.
  @exclusivity(unchecked) var layoutPass: LayoutPass? = nil
  /// Starts again with every layout invalidation that does not name its element: what
  /// `UIElement.layoutSize` sized in an older epoch is sized again.
  @exclusivity(unchecked) var layoutEpoch: UInt32 = 0
  /// Above 0 inside `UIElement.relayoutSize`: nothing is skipped.
  @exclusivity(unchecked) var layoutForced = 0
  /// How many elements `layoutSize` sized, and how many it skipped as unchanged: for tests and
  /// the profile print.
  @exclusivity(unchecked) package var layoutSizings = 0
  @exclusivity(unchecked) package var layoutSkips = 0
  /// How many times `measure` asked an element's `sizeThatFits`, its pass's cache missing: for
  /// tests.
  @exclusivity(unchecked) package var measurings = 0
  /// True while a layout pass sizes its tree: see `UIElement.markNeedsPosition`.
  @exclusivity(unchecked) var layoutSizingPhase = false
  /// Starts again with each pass's sizing; see `UIElement.markNeedsPosition`.
  @exclusivity(unchecked) var positionMarkEpoch: UInt32 = 0
  /// True while a layout pass without a layout animation positions its tree: only then does
  /// `UIElement.layoutPosition` skip.
  @exclusivity(unchecked) var positionSkipping = false
  /// How many elements `layoutPosition` positioned, and how many it skipped as unmoved: for
  /// tests and the profile print.
  @exclusivity(unchecked) package var positionRuns = 0
  @exclusivity(unchecked) package var positionSkips = 0

  // MARK: Text

  /// See `TextScope`.
  var textScope = TextEnvironment()
  /// `textScope` interned in `textStyles`; 0 is `TextEnvironment()`.
  @exclusivity(unchecked) var textScopeID: UInt32 = 0
  var textStyles = TextStyleTable()
  @exclusivity(unchecked) var textDepth = 0
  /// How many paragraphs this thread's texts shaped: for tests and the profile print.
  @exclusivity(unchecked) package var textShapings = 0
  /// How many times a text asked its source where lines break (`ShapingSource.lineBreaks`): for
  /// tests and the profile print.
  @exclusivity(unchecked) package var textLineBreakCalls = 0
  /// Filled by each draw of a text whose runs differ in colour; never shrinks.
  @exclusivity(unchecked) var paintScratch: [TextRunPaint] = []

  // MARK: Scrolling

  /// See `LazyStackViewport`.
  @exclusivity(unchecked) var lazyViewport: ClipRect? = nil
  @exclusivity(unchecked) var inScrollView = false

  // MARK: Theme

  /// The theme of the window this thread runs: see `CoreThreadState.theme`.
  public internal(set) var theme: Theme {
    get { self.core.theme }
    set { self.core.theme = newValue }
  }

  // MARK: Title bar

  /// See `TitleBarInsets.current`: the window being laid out's.
  @exclusivity(unchecked) var titleBar = TitleBarInsets.zero
  /// Filled during a layout pass by `TitleBarInsets.addDragRegion`.
  @exclusivity(unchecked) var titleBarDragRegions: [float4] = []

  // MARK: Transactions

  /// See `UITransaction`.
  var transactionAnimation: UIAnimation? = nil
  var transactionGroup: AnimationGroup? = nil
}


/// `LayoutPass.generation`'s storage: a slot of its own per thread, holding a pointer to a heap
/// `UInt32`, so `measure` (which reads it for every element) takes no `ThreadState` reference and
/// pays no retain or release. An element is only ever laid out on its window's thread.
enum LayoutGenerationSlot {
  private static let key: pthread_key_t = {
    var key = pthread_key_t()
    let status = pthread_key_create(&key) { raw in
      raw.deallocate()
    }
    precondition(status == 0, "pthread_key_create failed: \(status)")
    return key
  }()

  /// This thread's generation; 0 until a pass sets it.
  static var value: UInt32 {
    @inline(__always) get {
      guard let raw = pthread_getspecific(Self.key) else { return 0 }
      return raw.load(as: UInt32.self)
    }
    set {
      if let raw = pthread_getspecific(Self.key) {
        raw.storeBytes(of: newValue, as: UInt32.self)
        return
      }
      let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<UInt32>.size, alignment: MemoryLayout<UInt32>.alignment)
      raw.storeBytes(of: newValue, as: UInt32.self)
      pthread_setspecific(Self.key, raw)
    }
  }
}
