import Foundation
import ImmediateUI
import MetalGraphicsCore
import Synchronization

/// What the Storybook window shows: the story, its args, the canvas's settings and the logs. One
/// for the app, read and written by the window's frame (its thread) and by the commands (the main
/// thread), both under `Store.state`'s lock.
struct StorybookState {
  static let appearances = ["auto", "light", "dark", "both"]
  static let backgrounds = ["content", "grouped", "window", "card", "wallpaper"]
  static let widths = ["fit", "320", "480", "600", "800", "1024"]
  static let modes = ["canvas", "docs"]
  static let zooms: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]
  static let defaultStory = StoryID(component: "Button", story: "Styles")

  var selection: StoryID
  /// The shown story's component and story, as indices into the catalog.
  var component: Int
  var story: Int
  var args: StoryArgs
  /// The args as the last frame left them: a difference after the story ran is the story writing
  /// a value back.
  var previous: StoryArgs
  /// Moves on when the canvas must start the story afresh: another story, an arg edited in
  /// Controls, a reset. An arg the story wrote back, or a text edited in Controls, leaves it.
  var revision = 0
  /// Index into `appearances`, `backgrounds`, `widths`, `modes`.
  var appearance: UInt8 = 0
  var background: UInt8 = 0
  var width: UInt8 = 0
  var zoom: Double = 1
  var outline = false
  var mode: UInt8 = 0
  var search = ""
  /// Per component: whether the sidebar lists its stories.
  var expanded: [Bool]
  /// The Inspector's copy of the story's nodes, and the shown story's play function.
  let inspector = InspectorModel()
  var play = PlayState()
  /// The Inspector was drawn last frame (it sets this), and this frame's canvas takes the snapshot.
  var inspectorWanted = false
  var snapshotWanted = false
  /// Where the dock was laid out last frame, in window points (x, y, width, height): what tests
  /// and the Inspector's checks read; nothing lays out from it.
  var dockRoom: float4?
  /// The canvas panel's content as last laid out, in window points (x, y, width, height): what
  /// `storybook.canvasFrame` reports so a caller can crop a window capture to the canvas.
  var canvasArea: float4?
  /// The shown story itself as last laid out, in window points: the canvas's `story` capture,
  /// which `storybook.canvasFrame` reports as `story` so a capture can be cropped to it as the
  /// retained Storybook crops its own (`parity_compare`).
  var storyRect: float4?
  /// The dock layout as last written to storage.
  var savedDock = StoryDock.defaultLayout()
  var actions = ActionLog()
  /// How many times the shown Animation story was asked to play again; its canvas animates when
  /// it moves.
  let replayCounter = ReplayCounter()
  var replays: Int { self.replayCounter.value }
  /// The Source panel's editor, and what the Docs page keeps for its component.
  let source = SnippetEditor()
  let docs = DocsCache()

  init() {
    let catalog = Catalog.shared
    let id = catalog.find(Self.defaultStory) != nil ? Self.defaultStory : catalog.allStories[0]
    let (component, story) = catalog.find(id)!
    self.selection = id
    self.component = component
    self.story = story
    self.args = catalog.makeArgs(component: component, story: story)
    self.previous = self.args
    self.expanded = Array(repeating: false, count: catalog.components.count)
  }

  // MARK: Selection

  /// Shows `id`, with the args kept for it, or its defaults. False when there is no such story.
  @discardableResult
  mutating func select(_ id: StoryID) -> Bool {
    let catalog = Catalog.shared
    guard let (component, story) = catalog.find(id) else { return false }
    self.selection = id
    self.component = component
    self.story = story
    self.args = catalog.makeArgs(component: component, story: story, stored: Persistence.args(for: id))
    self.previous = self.args
    self.expanded[component] = true
    self.revision += 1
    self.play.running = false
    Persistence.set(Persistence.Keys.selection, id.rawValue)
    return true
  }

  /// The story `offset` places after the one shown, in sidebar order, wrapping round.
  mutating func selectNeighbour(_ offset: Int) {
    let all = Catalog.shared.allStories
    guard !all.isEmpty else { return }
    let index = all.firstIndex(of: self.selection) ?? 0
    self.select(all[(index + offset + all.count) % all.count])
  }

  /// Back to the story's own args.
  mutating func resetArgs() {
    Persistence.clearArgs(for: self.selection)
    self.args = Catalog.shared.makeArgs(component: self.component, story: self.story)
    self.previous = self.args
    self.revision += 1
  }

  // MARK: Args

  /// An arg set from outside the frame (a command, Controls): the story is started afresh, as
  /// it is after an edit in Controls, and the args kept.
  mutating func setArg(_ index: Int, _ value: ArgValue, text: String? = nil) {
    if let text { self.args[text: index] = text }
    self.args.values[index] = value
    self.previous = self.args
    self.revision += 1
    self.storeArgs()
  }

  /// Keeps this story's args as they are, by name.
  mutating func storeArgs() {
    let catalog = Catalog.shared
    var stored: [String: StoredValue] = [:]
    let first = Int(catalog.components[self.component].args.start)
    for i in 0 ..< self.args.values.count {
      stored[catalog.argNames[first + i]] = catalog.stored(self.args, component: self.component, index: i)
    }
    Persistence.setArgs(stored, for: self.selection)
  }

  /// After the story ran: every arg it changed is logged ("isOn changed") and kept. The Controls
  /// panel shows the same args, so it needs nothing more; the canvas shows them already.
  mutating func noteStoryWrites() {
    guard self.args != self.previous else { return }
    let catalog = Catalog.shared
    let first = Int(catalog.components[self.component].args.start)
    for i in 0 ..< self.args.values.count {
      let value = self.args.values[i]
      let changed = value != self.previous.values[i]
        || (value.kind == 0 && self.args[text: i] != self.previous[text: i])
      guard changed else { continue }
      self.actions.append("\(catalog.argNames[first + i]) changed", catalog.display(self.args, component: self.component, index: i))
    }
    self.previous = self.args
    self.storeArgs()
  }

  // MARK: Settings

  mutating func setAppearance(_ value: Int) {
    self.appearance = UInt8(min(max(value, 0), Self.appearances.count - 1))
    Persistence.set(Persistence.Keys.appearance, Self.appearances[Int(self.appearance)])
  }

  mutating func cycleAppearance() {
    self.setAppearance((Int(self.appearance) + 1) % Self.appearances.count)
  }

  mutating func setBackground(_ value: Int) {
    self.background = UInt8(min(max(value, 0), Self.backgrounds.count - 1))
    Persistence.set(Persistence.Keys.background, Self.backgrounds[Int(self.background)])
  }

  mutating func setWidth(_ value: Int) {
    self.width = UInt8(min(max(value, 0), Self.widths.count - 1))
    Persistence.set(Persistence.Keys.width, Self.widths[Int(self.width)])
  }

  mutating func setZoom(_ value: Double) {
    self.zoom = value
    Persistence.set(Persistence.Keys.zoom, "\(value)")
  }

  /// One zoom step in or out.
  mutating func stepZoom(_ direction: Int) {
    let index = Self.zooms.firstIndex { $0 >= self.zoom } ?? 2
    self.setZoom(Self.zooms[max(0, min(Self.zooms.count - 1, index + direction))])
  }

  mutating func setOutline(_ value: Bool) {
    self.outline = value
    Persistence.set(Persistence.Keys.outline, value ? "1" : "")
  }

  mutating func setMode(_ value: Int) {
    self.mode = UInt8(min(max(value, 0), Self.modes.count - 1))
    Persistence.set(Persistence.Keys.mode, Self.modes[Int(self.mode)])
  }

  /// Plays the shown Animation story again: what its Replay button and `storybook.replay` do.
  mutating func replay() {
    self.replayCounter.bump()
  }

  mutating func clearActions() {
    self.actions.clear()
  }

  /// Reads the window's settings back: at launch, and after a relaunch.
  mutating func restore() {
    func index(_ key: String, _ names: [String]) -> UInt8 {
      UInt8(names.firstIndex(of: Persistence.text(key)) ?? 0)
    }
    self.appearance = index(Persistence.Keys.appearance, Self.appearances)
    self.background = index(Persistence.Keys.background, Self.backgrounds)
    self.width = index(Persistence.Keys.width, Self.widths)
    self.mode = index(Persistence.Keys.mode, Self.modes)
    self.zoom = Double(Persistence.text(Persistence.Keys.zoom, default: "1")) ?? 1
    self.outline = !Persistence.text(Persistence.Keys.outline).isEmpty
    let raw = Persistence.text(Persistence.Keys.selection)
    self.select(StoryID(rawValue: raw) ?? self.selection)
  }
}

/// The app's one Storybook state, and how the main thread reaches the window.
enum Store {
  static let state = Mutex(StorybookState())
  /// The panels' layout, shared by the window and the windows its torn-out panels are in.
  static let dock = DockStore(StoryDock.defaultLayout())
  private static let handle = Mutex<WindowHandle?>(nil)

  /// A window's content was made: it keeps its settings in `storage`, and the window is woken
  /// through `handle` when a command changes the state.
  static func attach(handle: WindowHandle?, storage: UISceneStorage) {
    Persistence.attach(storage)
    self.handle.withLock { $0 = handle }
    var layout = Persistence.dock()
    if layout.map(StoryDock.isValid) != true { layout = nil }
    self.dock.layout = layout ?? StoryDock.defaultLayout()
    self.state.withLock {
      $0.restore()
      $0.savedDock = self.dock.layout
    }
  }

  /// What a new process starts from. For tests, before a `HeadlessApp` launches or relaunches.
  static func reset() {
    Persistence.attach(nil)
    self.handle.withLock { $0 = nil }
    self.dock.layout = StoryDock.defaultLayout()
    self.state.withLock { $0 = StorybookState() }
  }

  /// Runs `body` on the state, then wakes the window to draw it. What the commands and menu
  /// items do.
  @discardableResult
  static func edit<T>(_ body: (inout StorybookState) -> T) -> T {
    let result = self.state.withLock { body(&$0) }
    self.wake()
    return result
  }

  /// Reads the state.
  static func read<T>(_ body: (borrowing StorybookState) -> T) -> T {
    self.state.withLock { body($0) }
  }

  /// Sends the window an input event, as the system would: the player's clicks.
  static func send(_ event: InputEvent) {
    self.handle.withLock { $0 }?.send(event)
  }

  /// Has the window run a frame, though nothing in it asked for one.
  static func wake() {
    guard let handle = self.handle.withLock({ $0 }) else { return }
    // The torn-out panels' windows are woken by this window's frame.
    handle.post { renderer in renderer.content.invalidateRender() }
  }
}
