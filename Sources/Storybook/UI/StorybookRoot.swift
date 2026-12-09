import MetalGraphicsAgentUI
import MetalGraphicsLib
import simd

/// The Storybook window: the stories in a sidebar, searchable; beside them the toolbar over a
/// dock area holding the canvas and the addon panels (Controls, Actions, Source, Inspector),
/// which can be tabbed, split, moved or torn out into windows of their own.
///
/// Built by hand rather than as a `@Component`: its parts are made from stories, which a body
/// cannot hold.
final class StorybookRoot : ModelWatcher {
  private let title: NavigationTitleElement

  override var watched: [String] { ["selection"] }

  init(scene: WindowScene) {
    let model = StorybookModel.shared
    model.restore(from: scene.storage, catalog: StoryRegistry.catalog())
    StoryPlayer.handle = scene.handle
    let search = TextField("", text: Binding(get: { model.search }, set: { model.search = $0 }), prompt: "Search")
      .leadingIcon(.magnifier)
    // The toolbar shares the detail column's bar, in the title bar's row, the story's name
    // between its items.
    let title = DockArea(StorybookDock.space, host: StorybookDock.host)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle(Self.title(model.selection))
    self.title = title
    super.init()
    self.child = NavigationSplitView {
      SidebarTitle("Storybook")
      search.padding(Inset(left: 4, top: 0, right: 4, bottom: 8))
      SidebarList()
    } detail: {
      title.toolbar {
        StorybookToolbarLeading()
      } trailing: {
        StorybookToolbarTrailing()
      }
    }
  }

  static func title(_ id: StoryID) -> String { "\(id.component) — \(id.story)" }

  override func mount(_ context: UIContext) {
    super.mount(context)
    StoryPlayer.windowContext = context
  }

  override func update(_ token: Int, _ context: UIContext) {
    self.title.setTitle(Self.title(self.model.selection), context)
  }
}

/// The canvas and the addon panels, docked beside the sidebar. The layout is saved; each panel
/// is made afresh in the window it moves to.
enum StorybookDock {
  static let host = "main"

  /// A `var` so a test starts from a fresh one (`StorybookScenes.resetForTesting`).
  nonisolated(unsafe) static var space = StorybookDock.makeSpace()

  static func makeSpace() -> DockSpace {
    DockSpace(
      name: "storybook",
      kinds: [
        DockPanelKind("canvas", title: "Canvas", tabStyle: .document, closable: false) { _ in CanvasPanel() },
        DockPanelKind("controls", title: "Controls", background: .groupedBackground) { _ in ControlsPanel() },
        DockPanelKind("actions", title: "Actions") { _ in ActionsPanel() },
        DockPanelKind("source", title: "Source") { _ in SourcePanel() },
        DockPanelKind("inspector", title: "Inspector") { _ in InspectorPanel() },
        DockPanelKind("interactions", title: "Interactions") { _ in InteractionsPanel() },
        DockPanelKind("chat", title: "Claude", background: .groupedBackground) { _ in ChatPanel(host: StorybookPanelHost.shared) },
      ]
    ) {
      var layout = DockLayout()
      let canvas = layout.addPanel(kind: "canvas", title: "Canvas")
      let controls = layout.addPanel(kind: "controls", title: "Controls")
      let actions = layout.addPanel(kind: "actions", title: "Actions")
      let source = layout.addPanel(kind: "source", title: "Source")
      let inspector = layout.addPanel(kind: "inspector", title: "Inspector")
      let interactions = layout.addPanel(kind: "interactions", title: "Interactions")
      layout.hosts = [
        DockHost(id: StorybookDock.host, root: .column([
          .group([canvas]),
          .group([controls, actions, source, inspector, interactions]),
        ], fractions: [0.64, 0.36])),
      ]
      return layout
    }
  }

  /// The addon panels' kinds, in the Panels menu's order.
  static let addonKinds = ["controls", "actions", "source", "inspector", "interactions"]
  /// The chat panel is not in the default layout: it is shown on demand (`showChat`), a group at the
  /// right of the canvas, and kept by the saved layout from then on.
  static let kindIDs = ["canvas"] + addonKinds + ["chat"]

  /// Shows the panel of `kind`: selects its tab, or, when it was closed, puts it back where the
  /// default layout has it (a tab beside the other addon panels, else a group along the bottom).
  static func show(kind: String) {
    if kind == "chat" { return showChat() }
    guard let title = space.kind(kind)?.title else { return }
    space.update { layout in
      if let id = layout.panels.first(where: { $0.value.kind == kind && layout.host(containing: $0.key) != nil })?.key {
        layout.select(panel: id)
        return
      }
      let id = layout.addPanel(kind: kind, title: title)
      let sibling = layout.panels.first { $0.key != id && addonKinds.contains($0.value.kind) && layout.tabs(holding: $0.key) != nil }
      if let tabs = sibling.flatMap({ layout.tabs(holding: $0.key) }) {
        _ = layout.place(.group([id]), at: .node(tabs.id, .center))
      } else {
        _ = layout.place(.group([id]), at: .hostEdge(host, .bottom))
      }
      layout.select(panel: id)
    }
  }

  static func resetLayout() { space.resetLayout() }

  /// Shows the chat panel: selects its tab, or docks a group of ~340 pt at the right edge of the main host.
  static func showChat() {
    if let panel = space.layout.panels.first(where: { $0.value.kind == "chat" && space.layout.host(containing: $0.key) != nil }) {
      space.select(panel: panel.key)
      return
    }
    space.update { layout in
      guard let host = layout.hosts.firstIndex(where: { $0.id == StorybookDock.host }) else { return }
      let id = layout.addPanel(kind: "chat", title: "Claude")
      let chat = DockNode.group([id])
      let share: Float = 0.27
      if case .split(var split)? = layout.hosts[host].root, split.axis == .horizontal {
        split.children.append(chat)
        split.fractions = split.fractions.map { $0 * (1 - share) } + [share]
        layout.hosts[host].root = .split(split)
      } else if let root = layout.hosts[host].root {
        layout.hosts[host].root = .row([root, chat], fractions: [1 - share, share])
      } else {
        layout.hosts[host].root = chat
      }
      layout.select(panel: id)
    }
  }

  static var isChatShown: Bool {
    let layout = space.layout
    return layout.panels.contains { $0.value.kind == "chat" && layout.host(containing: $0.key) != nil }
  }

  /// The kinds of the panels the layout places, in `kindIDs` order (`storybook.inspect`'s `panels`).
  static func openKinds() -> [String] {
    let layout = space.layout
    let open = Set(layout.panels.filter { layout.host(containing: $0.key) != nil }.map(\.value.kind))
    return kindIDs.filter(open.contains)
  }
}
