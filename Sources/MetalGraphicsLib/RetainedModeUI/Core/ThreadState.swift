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
  var layoutPass: LayoutPass? = nil
  /// See `LayoutPass.generation`. Per thread: an element is only ever laid out on its window's.
  var layoutGeneration: UInt32 = 0
  /// Starts again with every layout invalidation that does not name its element: what
  /// `UIElement.layoutSize` sized in an older epoch is sized again.
  var layoutEpoch: UInt32 = 0
  /// Above 0 inside `UIElement.relayoutSize`: nothing is skipped.
  var layoutForced = 0
  /// How many elements `layoutSize` sized, and how many it skipped as unchanged: for tests and
  /// the profile print.
  package var layoutSizings = 0
  package var layoutSkips = 0
  /// True while a layout pass sizes its tree: see `UIElement.markNeedsPosition`.
  var layoutSizingPhase = false
  /// Starts again with each pass's sizing; see `UIElement.markNeedsPosition`.
  var positionMarkEpoch: UInt32 = 0
  /// True while a layout pass without a layout animation positions its tree: only then does
  /// `UIElement.layoutPosition` skip.
  var positionSkipping = false
  /// How many elements `layoutPosition` positioned, and how many it skipped as unmoved: for
  /// tests and the profile print.
  package var positionRuns = 0
  package var positionSkips = 0

  // MARK: Text

  /// See `TextScope`.
  var textScope = TextEnvironment()
  /// `textScope` interned in `textStyles`; 0 is `TextEnvironment()`.
  var textScopeID: UInt32 = 0
  var textStyles = TextStyleTable()
  var textDepth = 0
  /// How many paragraphs this thread's texts shaped: for tests and the profile print.
  package var textShapings = 0
  /// Filled by each draw of a text whose runs differ in colour; never shrinks.
  var paintScratch: [TextRunPaint] = []

  // MARK: Scrolling

  /// See `LazyStackViewport`.
  var lazyViewport: ClipRect? = nil
  var inScrollView = false

  // MARK: Theme

  /// The theme of the window this thread runs: see `CoreThreadState.theme`.
  public internal(set) var theme: Theme {
    get { self.core.theme }
    set { self.core.theme = newValue }
  }

  // MARK: Title bar

  /// See `TitleBarInsets.current`: the window being laid out's.
  var titleBar = TitleBarInsets.zero
  /// Filled during a layout pass by `TitleBarInsets.addDragRegion`.
  var titleBarDragRegions: [float4] = []

  // MARK: Transactions

  /// See `UITransaction`.
  var transactionAnimation: UIAnimation? = nil
  var transactionGroup: AnimationGroup? = nil
}

