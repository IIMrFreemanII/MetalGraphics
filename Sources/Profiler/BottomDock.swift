import Foundation
import MetalGraphicsLib

/// The tabs under the timeline. The tabs are the dock tab bar; what each shows is `content(for:)`,
/// which the flame graph, stats, redraws, allocations, compare and Claude panels replace one by one.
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
    Text("…").font(.callout).foregroundColor(.tertiaryLabel)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
