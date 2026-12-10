import Foundation
import MetalGraphicsAgentUI
import MetalGraphicsLib

/// The tabs under the timeline. The tabs are the dock tab bar; what each shows is `content(for:)`:
/// the flame graph, stats, redraws, allocations, compare and Claude panels.
final class BottomDock: SessionObserver {
  static let height: Float = 240

  private let bar: DockTabBar
  private let slot: SessionSlot<BottomTab>

  override init() {
    let tabs = BottomTab.allCases
    let session = ProfilerSession.shared
    bar = DockTabBar(
      tabs: tabs.map { DockTabBar.Tab($0.title) }, selection: tabs.firstIndex(of: session.bottomTab) ?? 0,
      onSelect: { session.setTab(tabs[$0]) })
    slot = SessionSlot(key: { ProfilerSession.shared.bottomTab }, build: { Self.content(for: ProfilerSession.shared.bottomTab) })
    super.init()
    self.child = VStack(spacing: 0) {
      bar
      slot.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.sessionDidChange(context)
  }

  override func sessionDidChange(_ context: UIContext) {
    bar.setSelection(BottomTab.allCases.firstIndex(of: ProfilerSession.shared.bottomTab) ?? 0, context)
  }

  /// The content of one tab: the single place the panels plug in.
  static func content(for tab: BottomTab) -> UIElement {
    switch tab {
    case .flame: FlameTab()
    case .stats: StatsTab()
    case .redraws: RedrawsTab()
    case .allocations: AllocationsTab()
    case .compare: CompareTab()
    case .claude: ChatPanel(host: ProfilerPanelHost.shared)
    }
  }
}

/// A tab's content that is made again when `key` changes (the capture, the selected frames, a sort)
/// and otherwise only told to `update` itself, so a click that selects something does not rebuild
/// the row it came from. Built on the window's thread.
final class DockSlot<Key: Equatable>: SessionObserver {
  private let key: () -> Key
  private let build: () -> UIElement
  private let update: ((UIContext) -> Void)?
  private var shown: Key

  init(key: @escaping () -> Key, build: @escaping () -> UIElement, update: ((UIContext) -> Void)? = nil) {
    self.key = key
    self.build = build
    self.update = update
    self.shown = key()
    super.init()
    self.child = build()
  }

  override func sessionDidChange(_ context: UIContext) {
    let key = self.key()
    if key != self.shown {
      self.shown = key
      self.setChild(self.build(), context)
    } else {
      self.update?(context)
    }
  }
}

/// Runs `body` on the main queue's next turn: a click that changes what rebuilds its own row
/// (a selection, a sort) hands the change over so the row is not replaced while it handles the click.
func deferred(_ body: @escaping @Sendable () -> Void) {
  MainQueue.post(body)
}

/// What a tab says when the capture has nothing for it: a line, and a hint under it.
func emptyTab(_ title: String, _ hint: String) -> UIElement {
  VStack(alignment: .center, spacing: 4) {
    Text(title).font(.callout).foregroundColor(.secondaryLabel)
    Text(hint).font(.footnote).foregroundColor(.tertiaryLabel).lineLimit(2)
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
}

/// "1.86 ms"; milliseconds with the digits their size needs.
func formatMs(_ value: Double) -> String {
  value >= 100 ? String(format: "%.0f ms", value) : value >= 1 ? String(format: "%.2f ms", value) : String(format: "%.3f ms", value)
}
