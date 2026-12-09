import MetalGraphicsCore
import simd

/// A sidebar of links and a navigation bar, as the retained `Sidebar`, `SidebarLink` and
/// `NavigationBar` draw them.
extension ImmediateContext {
  // MARK: Sidebar

  /// The sidebar's surface around `content`: the theme's sidebar tint, 10 points of inset (8 above
  /// and below), 232 wide unless the style says otherwise, and as tall as it is offered. Links go
  /// in it 2 points apart. `Sidebar`'s immediate counterpart.
  ///
  ///     ui.sidebar {
  ///       ui.sidebarSection("Demos")
  ///       if ui.sidebarLink("Form", selected: page == .form) { page = .form }
  ///     }
  public func sidebar(_ style: Style = .none, content: () -> Void) {
    var s = Style()
      .padding(horizontal: ListMetrics.sidebarInset, vertical: ListMetrics.sidebarVerticalInset)
      .background(.sidebarTint)
    s.spec.x = style.spec.x.mode == .fit && style.spec.x.max == .infinity && style.spec.x.min == 0
      ? Style().frame(width: ListMetrics.sidebarWidth).spec.x : style.spec.x
    s.spec.y = style.spec.y.mode == .fit && style.spec.y.max == .infinity && style.spec.y.min == 0
      ? Style().frame(maxHeight: .infinity).spec.y : style.spec.y
    s.spec.offset = style.spec.offset
    s.paint.glass = style.paint.glass
    s.flags = style.flags
    s.help = style.help
    self.open(.vstack, s.spacing(self.theme.spacing.xxxs), align: float2(0, 0))
    content()
    self.close()
  }

  /// The small heading over a group of sidebar links, in the secondary label colour.
  /// `SidebarTitle`'s counterpart.
  public func sidebarSection(_ title: ImText) {
    // `SidebarMetrics.titleInset`.
    var s = Style().padding(top: 4, leading: 10, bottom: 6, trailing: 10)
    s.spec.x.mode = .grow
    s.spec.x.max = .infinity
    self.appendText(title, role: .footnote, color: .secondaryLabel, lineLimit: 1, style: s)
  }

  /// A link in a sidebar: 26 tall, the title in the body font, the selection's highlight while
  /// `selected`, a hover highlight otherwise. True on the frame it is clicked (or Space or Return
  /// while focused). Automation finds it by its title, as a row. `icon` is a glyph before the
  /// title, in the secondary label colour. `SidebarLink`'s counterpart.
  @discardableResult
  public func sidebarLink(_ title: ImText, icon: ThemeIcon? = nil, selected: Bool, _ style: Style = .none) -> Bool {
    let id = self.id(title)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) || self.takeKey(.return) { state.clicked = true }
    let theme = self.theme
    var s = Style().padding(horizontal: ListMetrics.rowPadding).cornerRadius(theme.radii.md)
    // Fills the sidebar's width unless the style gives it one.
    if style.spec.x.mode == .fit, style.spec.x.max == .infinity, style.spec.x.min == 0 {
      s.spec.x.mode = .grow
      s.spec.x.max = .infinity
    } else {
      s.spec.x = style.spec.x
    }
    s.spec.y.mode = .fixed
    s.spec.y.value = ListMetrics.sidebarRowHeight
    if selected {
      s = s.background(.selection)
    } else if state.hovered {
      s = s.background(.hover)
    }
    if focused { s = s.border(.accent, width: 1.5) }
    s.flags = style.flags
    if selected { s.flags.insert(.selected) }
    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? title : style.help, role: .row))
    self.open(.hstack, s.spacing(6), id: id, align: float2(0, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    if let icon { self.icon(icon, color: .secondaryLabel) }
    self.appendText(title, role: .body, color: .label, lineLimit: 1, style: Style())
    self.close()
    return state.clicked
  }

  // MARK: Navigation bar

  /// A bar `ListMetrics.barHeight` (38) tall on the theme's bar tint with a hairline under it:
  /// `title` centred in the headline font, `leading` items at the leading edge and `trailing`
  /// ones at the trailing edge. `NavigationBar`'s counterpart.
  ///
  ///     ui.navigationBar("Settings", leading: { if ui.button("‹ Back") { pop() } })
  public func navigationBar(
    _ title: ImText, _ style: Style = .none, leading: () -> Void = {}, trailing: () -> Void = {}
  ) {
    let theme = self.theme
    var outer = style
    if outer.spec.x.mode == .fit, outer.spec.x.max == .infinity { outer.spec.x.mode = .grow }
    self.open(.vstack, outer, align: float2(0, 0))
    var bar = Style().frame(minHeight: ListMetrics.barHeight).background(.barTint)
    bar.spec.x.mode = .grow
    bar.spec.x.max = .infinity
    self.open(.zstack, bar, align: float2(0.5, 0.5))
    var items = Style().padding(horizontal: ListMetrics.barInset).spacing(theme.spacing.sm)
    items.spec.x.mode = .grow
    items.spec.x.max = .infinity
    self.open(.hstack, items, align: float2(0, 0.5))
    leading()
    self.append(.spacer, Style())
    trailing()
    self.close()
    self.appendText(title, role: .headline, color: .label, lineLimit: 1, style: Style())
    self.close()
    self.append(.divider, Style().frame(height: 0.5).frame(maxWidth: .infinity).background(.separator))
    self.close()
  }
}
