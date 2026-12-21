import AppKit

/// Where a native view goes in one frame, in window points from the top left, as the UI drew it.
public struct NativeViewPlacement: Equatable, Sendable {
  /// The whole view, where layout put it, with the effects above it (offset, scale) applied.
  public var frame: CGRect
  /// The part of `frame` that shows: inside the UI's clip there (a scroll view's bounds) and the
  /// window. The view is cut to it.
  public var clip: CGRect
  public var opacity: Float
  /// A scroll over the view goes past it to the UI: its host scrolls `.ui`, or `.automatic` in a
  /// list that scrolls.
  public var passesScroll: Bool

  public init(frame: CGRect, clip: CGRect, opacity: Float, passesScroll: Bool = false) {
    self.frame = frame
    self.clip = clip
    self.opacity = opacity
    self.passesScroll = passesScroll
  }
}

/// An AppKit view shown inside a window's UI: a web view, a PDF view, a terminal, a video player.
/// The retained `NativeView(host)` and the immediate `ui.nativeView(host)` lay it out like any
/// element; the view itself lives on the main thread, over the window's Metal layer.
///
/// Each frame that draws, the UI says where the view goes and how much of it shows
/// (`NativeViewPlacement`). After the frame the window posts what changed to the main thread
/// once, which moves the view into a clipping container in the window's `MetalWindowView`. A view
/// the frame did not draw (scrolled out of its scroll view, its element unmounted, the window
/// closed) is hidden.
///
/// What it cannot do: the view always draws above the UI, so an overlay drawn in the tree (a
/// toast, a drag preview) is hidden under it; menus, popovers and sheets are windows of their own
/// and show above it. It follows the UI one main-queue hop late (`lag`). One window at a time.
/// Automation sees its element (label, placement), not what is inside the view.
public final class NativeViewHost: @unchecked Sendable {
  /// Where a scroll over the view goes.
  public enum Scrolling: Sendable {
    /// To the view, as AppKit sends it. A view that does not scroll passes it on to the UI under
    /// it; one that does (a web view, a scroll view) keeps it, at its edges too.
    case view
    /// Past the view to the UI, always: for a view that does not need to scroll, inside a list
    /// that does.
    case ui
    /// `.ui` while the view sits in rows that scroll (a `LazyVStack`, a `ChatTranscript`, the
    /// immediate `chatTranscript` or `scroll`), so a web widget in a chat does not trap the wheel;
    /// `.view` anywhere else. The default.
    case automatic

    /// Whether a scroll over the view goes to the UI, for a view placed in scrolling rows or not.
    public func passesScroll(inScrollingRows: Bool) -> Bool {
      switch self {
      case .view: false
      case .ui: true
      case .automatic: inScrollingRows
      }
    }
  }

  /// How far the view followed the UI: the time from a frame placing it to the main thread
  /// moving it, over the placements applied so far.
  public struct Lag: Equatable, Sendable {
    public var placements = 0
    public var lastMilliseconds: Double = 0
    public var maxMilliseconds: Double = 0
    public var meanMilliseconds: Double { self.placements > 0 ? self.totalMilliseconds / Double(self.placements) : 0 }
    var totalMilliseconds: Double = 0
  }

  /// What automation calls the view (`inspect`, `act` by label); nil leaves it unlabelled.
  public let label: String?
  public let scrolling: Scrolling
  /// The size the element takes when its layout offers none.
  public let idealSize: CGSize

  private let make: @MainActor @Sendable () -> NSView
  private let lock = NSLock()
  private var requested: NativeViewPlacement?
  private var requestedAt: UInt64 = 0
  private var generation: UInt64 = 0
  private var measured = Lag()

  /// The size its content asked for (`setContentSize`), and who is told when it changes.
  private var reportedSize: CGSize?
  private var sizeObservers: [ObjectIdentifier: (executor: ThreadExecutor, body: @Sendable () -> Void)] = [:]

  // The main thread's alone.
  nonisolated(unsafe) private var madeView: NSView?
  /// Whether the placement applied last lets a scroll past the view.
  nonisolated(unsafe) fileprivate var passesScroll = false
  nonisolated(unsafe) private var container: NativeClipView?
  nonisolated(unsafe) private var applied: UInt64 = 0

  /// A host whose view `make` builds on the main thread the first time it is shown. Can be made
  /// on any thread: inside a tree, or by the app on main.
  public init(
    label: String? = nil, scrolling: Scrolling = .automatic, idealSize: CGSize = CGSize(width: 320, height: 240),
    _ make: @escaping @MainActor @Sendable () -> NSView
  ) {
    self.label = label
    self.scrolling = scrolling
    self.idealSize = idealSize
    self.make = make
  }

  /// A host for a view the app already made, on the main thread.
  @MainActor
  public convenience init(
    _ view: NSView, label: String? = nil, scrolling: Scrolling = .automatic,
    idealSize: CGSize = CGSize(width: 320, height: 240)
  ) {
    nonisolated(unsafe) let made = view
    self.init(label: label, scrolling: scrolling, idealSize: idealSize) { made }
    self.madeView = view
  }

  /// Its container would stay in the window's view after it, and the app's view with it: both
  /// leave the window on main.
  deinit {
    guard let container = self.container else { return }
    nonisolated(unsafe) let orphan = container
    if Thread.isMainThread {
      MainActor.assumeIsolated { orphan.removeFromSuperview() }
    } else {
      DispatchQueue.main.async { MainActor.assumeIsolated { orphan.removeFromSuperview() } }
    }
  }

  /// The view, made now if it was not yet.
  @MainActor public var view: NSView {
    if let view = self.madeView { return view }
    let view = self.make()
    self.madeView = view
    return view
  }

  /// Where the UI last asked for the view to be, or nil while it is hidden. Any thread.
  public var placement: NativeViewPlacement? {
    self.lock.withLock { self.requested }
  }

  /// The size the view's content asked for, nil before it said: what a `NativeView` sized to its
  /// content (`sizing: .content`) takes its height from. Any thread.
  public var contentSize: CGSize? {
    self.lock.withLock { self.reportedSize }
  }

  /// Says how big the view's content is: a web widget reporting its page's height, from its
  /// script message on main. The elements showing it with `sizing: .content` are laid out again
  /// on their windows' threads. Any thread; an unchanged size tells no one.
  public func setContentSize(_ size: CGSize?) {
    let observers = self.lock.withLock { () -> [(executor: ThreadExecutor, body: @Sendable () -> Void)] in
      guard size != self.reportedSize else { return [] }
      self.reportedSize = size
      return Array(self.sizeObservers.values)
    }
    let here = CoreThreadState.current.executor
    for observer in observers {
      if observer.executor === here { observer.body() } else { observer.executor.post(observer.body) }
    }
  }

  /// `body` runs on `executor`'s thread when the content's size changes, until removed by `key`.
  package func observeContentSize(_ key: ObjectIdentifier, executor: ThreadExecutor, _ body: @escaping @Sendable () -> Void) {
    self.lock.withLock { self.sizeObservers[key] = (executor, body) }
  }

  package func stopObservingContentSize(_ key: ObjectIdentifier) {
    _ = self.lock.withLock { self.sizeObservers.removeValue(forKey: key) }
  }

  /// How far the view has followed the UI so far. Any thread.
  public var lag: Lag {
    self.lock.withLock { self.measured }
  }

  /// Whether the view is on screen now: placed, in a window, not hidden.
  @MainActor public var isShown: Bool {
    guard let container = self.container else { return false }
    return container.superview != nil && !container.isHidden
  }

  /// From the window's thread, after a frame: records where the view goes. True when it moved.
  package func request(_ placement: NativeViewPlacement?) -> Bool {
    self.lock.withLock {
      guard placement != self.requested else { return false }
      self.requested = placement
      self.requestedAt = mach_absolute_time()
      self.generation &+= 1
      return true
    }
  }

  /// On main: puts the view where it was last asked to be, in `windowView`. Posts that arrive
  /// together apply the latest placement once.
  @MainActor package func apply(in windowView: MetalWindowView?) {
    let (placement, at, generation) = self.lock.withLock { (self.requested, self.requestedAt, self.generation) }
    guard generation != self.applied else { return }
    self.applied = generation
    guard let placement, let windowView else {
      self.container?.isHidden = true
      return
    }
    let container = self.container ?? NativeClipView(host: self)
    self.container = container
    let view = self.view
    if view.superview !== container { container.addSubview(view) }
    if container.superview !== windowView { windowView.addSubview(container) }
    container.frame = placement.clip
    view.frame = placement.frame.offsetBy(dx: -placement.clip.minX, dy: -placement.clip.minY)
    container.alphaValue = CGFloat(placement.opacity)
    self.passesScroll = placement.passesScroll
    container.isHidden = placement.clip.isEmpty || placement.opacity <= 0
    let milliseconds = Double(Self.nanoseconds(mach_absolute_time() &- at)) / 1_000_000
    self.lock.withLock {
      self.measured.placements += 1
      self.measured.lastMilliseconds = milliseconds
      self.measured.maxMilliseconds = max(self.measured.maxMilliseconds, milliseconds)
      self.measured.totalMilliseconds += milliseconds
    }
  }

  private static let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
  }()

  private static func nanoseconds(_ ticks: UInt64) -> UInt64 {
    ticks * UInt64(self.timebase.numer) / UInt64(self.timebase.denom)
  }
}

/// What a native view sits in: cut to the part of it the UI shows, and see-through to clicks
/// outside the view. Holds its host weakly: one whose host is gone takes no events.
final class NativeClipView: NSView {
  private weak var host: NativeViewHost?

  init(host: NativeViewHost) {
    self.host = host
    super.init(frame: .zero)
    self.wantsLayer = true
    self.layer?.masksToBounds = true
    self.clipsToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // The UI's points: top left origin.
  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let host = self.host, !self.isHidden else { return nil }
    if host.passesScroll, NSApp.currentEvent?.type == .scrollWheel { return nil }
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }
}

/// The native views one window's frame placed, and those shown after the last: owned by its
/// `Graphics2D`, touched only on the window's thread.
package final class NativeViewFrame {
  private var drawn: [(host: NativeViewHost, placement: NativeViewPlacement)] = []
  private var shown: [NativeViewHost] = []
  private var changed: [NativeViewHost] = []

  package init() {}

  /// While drawing: `host` goes at `placement` in this frame. Drawn twice, the last wins.
  package func place(_ host: NativeViewHost, _ placement: NativeViewPlacement) {
    self.drawn.append((host, placement))
  }

  /// After a frame that drew: records where each view drawn goes, hides the ones shown before
  /// and not drawn now, and posts what changed to the main thread once. A headless window
  /// (no thread, or no handle) only records it: `NativeViewHost.placement`.
  package func commit(handle: WindowHandle?) {
    if self.drawn.isEmpty && self.shown.isEmpty { return }
    self.changed.removeAll(keepingCapacity: true)
    for (i, entry) in self.drawn.enumerated() {
      // The last placement of a host drawn twice.
      if self.drawn[(i + 1)...].contains(where: { $0.host === entry.host }) { continue }
      if entry.host.request(entry.placement) { self.changed.append(entry.host) }
    }
    for host in self.shown where !self.drawn.contains(where: { $0.host === host }) {
      if host.request(nil) { self.changed.append(host) }
    }
    self.shown.removeAll(keepingCapacity: true)
    for entry in self.drawn where !self.shown.contains(where: { $0 === entry.host }) {
      self.shown.append(entry.host)
    }
    self.drawn.removeAll(keepingCapacity: true)
    self.post(handle)
  }

  /// The window closed: every view it showed is hidden.
  package func removeAll(handle: WindowHandle?) {
    self.drawn.removeAll()
    self.changed.removeAll(keepingCapacity: true)
    for host in self.shown where host.request(nil) { self.changed.append(host) }
    self.shown.removeAll()
    self.post(handle)
  }

  private func post(_ handle: WindowHandle?) {
    guard !self.changed.isEmpty, let handle, handle.thread != nil else { return }
    let hosts = self.changed
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        let view = WindowRegistry.view(for: handle)
        for host in hosts { host.apply(in: view) }
      }
    }
  }
}
