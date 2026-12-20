import MetalGraphicsCore
import Foundation
import QuartzCore
import simd
import Synchronization

/// An immediate-mode window's content: runs `frame` every frame the window is woken, records its
/// widgets into an `ImmediateContext`, lays them out and draws them. What `AppScene(_:id:mode:frame:)`
/// and `ImmediateRegion` (embedded in a retained tree) put on screen.
public final class ImmediateContent: WindowContent {
  /// When frames run.
  public enum Mode: Sendable {
    /// On input, on `ImmediateContext.requestFrame()` or a post to the window, while something
    /// animates, on resize and theme change; otherwise the window sleeps, as a retained one does.
    case onDemand
    /// Every display refresh: for content driven by outside state that changes every frame (a
    /// simulation, a game, live metrics).
    case continuous
  }

  public let context = ImmediateContext()
  public var mode: Mode
  private let body: @Sendable (ImmediateContext) -> Void
  /// Runs once the window's renderer has started, on its thread: for a host that sets up the
  /// renderer (a benchmark turning partial rendering off).
  public var onMount: ((RootViewRenderer) -> Void)?
  private var hadInput = true
  private var forceFrame = true
  private unowned(unsafe) var renderer: RootViewRenderer?
  public var clock: () -> Double = CACurrentMediaTime
  private var start: Double?
  private var lastTime: Double = 0
  private var titleBar = TitleBarInsets.zero
  /// The window, told the title bar's empty parts when a frame changes them.
  private weak var handle: WindowHandle?

  public init(mode: Mode = .onDemand, frame: @escaping @Sendable (ImmediateContext) -> Void) {
    self.mode = mode
    self.body = frame
  }

  public func mount(in renderer: RootViewRenderer, handle: WindowHandle) {
    self.renderer = renderer
    self.handle = handle
    self.context.presenter = PresenterLink(content: self, handle: handle, storage: renderer.scene.storage)
    ImmediateThemeWaker.add(handle)
    self.onMount?(renderer)
  }

  public func unmount() {
    for window in self.context.windows { window.close() }
    self.context.windows.removeAll()
    self.context.presenter = nil
    self.renderer = nil
  }

  public func rebuild() {
    self.forceFrame = true
    self.context.invalidateRender()
  }

  public func resize(to size: float2) {
    self.forceFrame = true
  }

  public func setTitleBar(_ insets: TitleBarInsets) {
    self.titleBar = insets
    self.context.titleBar = insets
    self.forceFrame = true
  }

  public func update(size: float2, input: Input, graphics: Graphics2D) {
    let now = self.clock()
    if self.start == nil {
      self.start = now
      self.lastTime = now
    }
    let time = now - self.start!
    let delta = Float(now - self.lastTime)
    self.lastTime = now
    self.hadInput = Self.hasActivity(input)
    self.forceFrame = false
    graphics.size = size
    let theme = CoreThreadState.current.theme(ThemeStore.shared.theme)
    let profiler = graphics.profiler
    let recordStart = profiler.start()
    Profiler.begin("record")
    self.context.beginFrame(size: size, input: input, theme: theme, time: time, deltaTime: delta)
    self.body(self.context)
    Profiler.end("record")
    profiler.add(.immediateRecord, since: recordStart)
    let layoutStart = profiler.start()
    Profiler.begin("immediateLayout")
    self.context.endFrame()
    // Under a translucent window's title bar: where a press drags the window.
    let strip = self.titleBar.top > 0 ? max(self.titleBar.top, self.context.titleBarRow) : 0
    if self.context.updateTitleBarDragRegions(top: strip, width: size.x) {
      self.handle?.setTitleBarDragRegions(self.context.titleBarDragRegions)
    }
    Profiler.end("immediateLayout")
    profiler.add(.immediateLayout, since: layoutStart)
    // An immediate frame has no elements to blame: the frame is redrawn when its hash changed.
    if Profiler.isRecording, self.context.needsRender {
      Profiler.redraw(element: 0, type: ImmediateContent.self, flags: [], cause: "frame hash")
    }
  }

  public var needsRender: Bool { self.context.needsRender }

  public func render(_ graphics: Graphics2D) {
    Profiler.begin("draw")
    self.context.render(graphics)
    Profiler.end("draw")
    self.context.didRender()
  }

  // `profilerTree()` is the protocol's default, an empty tree: an immediate frame keeps no
  // element objects to list (its widgets are rows of flat columns that last one frame).

  public func invalidateRender() {
    self.context.invalidateRender()
    self.forceFrame = true
  }

  public var isIdle: Bool {
    switch self.mode {
    case .continuous: return false
    case .onDemand: return !(self.context.wantsFrame || self.hadInput || self.forceFrame)
    }
  }

  /// A widget's wake (a caret's blink), on the content's clock.
  public var nextWakeTime: Double? {
    guard self.mode == .onDemand, let wake = self.context.nextWake, let start = self.start else { return nil }
    return start + wake
  }
  public var pointerStyle: PointerStyle { self.context.pointerStyle }
  public func textInputSnapshot() -> TextInputSnapshot { self.context.textInput }

  /// Whether this frame's input could change what a frame records: the pointer moved or pressed,
  /// the wheel turned, a key or text arrived.
  private static func hasActivity(_ input: Input) -> Bool {
    input.mouseDelta != .zero || input.leftMouseDown || input.leftMouseUp || input.leftMousePressed
      || input.rightMouseDown || input.rightMouseUp || input.scrollDelta != .zero
      || !input.keyPresses.isEmpty || !input.textInputs.isEmpty || !input.keysDown.isEmpty
  }
}

extension CoreThreadState {
  /// The theme to draw with on this thread: the store's, kept here for `Theme.current`.
  fileprivate func theme(_ store: Theme) -> Theme {
    if self.theme !== store { self.theme = store }
    return store
  }
}

/// Wakes every immediate window when the theme changes, so an idle one draws in the new
/// appearance. One listener on the store for all of them; windows are held weakly.
enum ImmediateThemeWaker {
  private struct Entry: @unchecked Sendable { weak var handle: WindowHandle? }
  private static let entries = Mutex<[Entry]>([])
  private static let installed = Atomic<Bool>(false)

  static func add(_ handle: WindowHandle) {
    entries.withLock { list in
      list.removeAll { $0.handle == nil }
      list.append(Entry(handle: handle))
    }
    guard !installed.exchange(true, ordering: .relaxed) else { return }
    ThemeStore.shared.addListener {
      let handles = entries.withLock { $0.compactMap(\.handle) }
      for handle in handles {
        handle.post { renderer in renderer.content.invalidateRender() }
      }
    }
  }
}

extension AppScene {
  /// A scene whose windows run `frame` every frame they are woken: an immediate-mode window.
  ///
  ///     static let hud = AppScene("HUD", id: "hud", mode: .continuous) { ui in
  ///       ui.text("Frame \(ui.frame)")
  ///     }
  public init(
    _ title: String, id: String, kind: Kind = .group, defaultSize: CGSize = AppScene.standardSize,
    chrome: WindowChrome = .standard, mode: ImmediateContent.Mode, frame: @escaping @Sendable (ImmediateContext) -> Void
  ) {
    self.init(
      title, id: id, kind: kind, defaultSize: defaultSize, chrome: chrome,
      content: { _ in ImmediateContent(mode: mode, frame: frame) }
    )
  }
}

extension ImmediateContent: AutomationItemSource {
  public func automationItems() -> [AutomationItem] {
    Self.items(of: self.context, offset: .zero)
  }

  /// The automation items of `context`'s last frame, moved by `offset` (an embedded region's
  /// position in its window).
  public static func items(of context: ImmediateContext, offset: float2) -> [AutomationItem] {
    let nodes = context.automationNodes()
    var keyOf: [Int: String] = [:]
    var depthOf: [Int: Int] = [:]
    var result: [AutomationItem] = []
    result.reserveCapacity(nodes.count)
    for node in nodes {
      let key = node.id != 0 ? String(node.id, radix: 36) : "n\(node.index)"
      keyOf[node.index] = key
      // The nearest labelled ancestor: walk up the columns' parents until one has a key.
      var parent = node.parent
      while parent >= 0, keyOf[parent] == nil { parent = context.parentIndex(parent) }
      let depth = parent >= 0 ? (depthOf[parent] ?? 0) + 1 : 0
      depthOf[node.index] = depth
      var value: AutomationItem.Value?
      switch node.role {
      case .text: value = .string(node.label)
      case .toggle: value = node.value.map { .bool($0 != 0) }
      case .slider: value = node.value.map { .number(Double($0)) }
      case .textField: value = .string(node.text ?? "")
      default: value = node.text.map { .string($0) } ?? node.value.map { .number(Double($0)) }
      }
      var actions: [String] = []
      switch node.role {
      case .button, .toggle, .slider, .row, .menuItem, .tab: actions = ["click", "drag"]
      case .textField: actions = ["click", "type"]
      case .list: actions = ["scroll"]
      default: break
      }
      result.append(AutomationItem(
        key: key, type: node.role.typeName, label: node.label, value: value,
        bounds: node.visibleRect + float4(offset.x, offset.y, 0, 0),
        visible: node.isVisible, enabled: node.enabled, selected: node.role == .row || node.role == .tab ? node.selected : nil,
        focused: node.id != 0 && node.id == context.focusID, depth: depth,
        parent: parent >= 0 ? keyOf[parent] : nil, actions: actions
      ))
    }
    return result
  }
}

extension AutomationRole {
  /// The type name automation reports, as the retained elements' names read.
  public var typeName: String {
    switch self {
    case .group: "Group"
    case .text: "Text"
    case .button: "Button"
    case .toggle: "Toggle"
    case .slider: "Slider"
    case .textField: "TextField"
    case .image: "Image"
    case .list: "List"
    case .row: "ListRow"
    case .menu: "Menu"
    case .menuItem: "MenuItem"
    case .tab: "Tab"
    case .other: "Other"
    case .nativeView: "NativeView"
    }
  }
}
