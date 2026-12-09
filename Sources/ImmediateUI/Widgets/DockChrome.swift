import MetalGraphicsCore
import simd

// The dock's chrome on its own: a tab, a bar of tabs, the drop markers and the tint, a floating
// card, the icon rail. `dockArea` records every one of these with the same builders, so what a
// story shows is what the area draws. Each is the retained component of the same name
// (`DockChrome.swift`, `DockRail.swift`, `DockViews.swift` in `RetainedModeUI/Docking`), in the
// same sizes, colours and radii, written as nodes of the frame: nothing here allocates once the
// frame's columns have grown.

/// How one of the two tab styles is laid out and drawn, the retained `DockTabMetrics`.
struct ImmediateTabMetrics {
  let barHeight: Float
  let pillHeight: Float
  let radius: Float
  let fontSize: Float
  /// Between the bar's ends and the tabs.
  let inset: Float
  let spacing: Float
  /// Inside a pill, before the title and (halved) after the close button.
  let padding: Float
  let closeSize: Float
  /// A hairline under the bar.
  let separator: Bool

  static let panel = ImmediateTabMetrics(
    barHeight: 30, pillHeight: 22, radius: 6, fontSize: 11.5, inset: 10, spacing: 2, padding: 10, closeSize: 14,
    separator: false)
  static let document = ImmediateTabMetrics(
    barHeight: 40, pillHeight: 28, radius: 7, fontSize: 12.5, inset: 10, spacing: 4, padding: 10, closeSize: 16,
    separator: true)

  static func of(_ style: ImmediateContext.DockTabStyle) -> ImmediateTabMetrics {
    style == .document ? .document : .panel
  }

  /// Between a pill's icon, title, marks and close button.
  static let gap: Float = 7
  static let iconSize = float2(12, 14)
  static let dotSize: Float = 7
  static let badgeHeight: Float = 16
  static let tabMinWidth: Float = 48
  static let tabMaxWidth: Float = 220
  static let closeRadius: Float = 4
}

/// The rail's numbers, the retained `RailMetrics`: a 40 pt column, 28 pt tiles from y 8, 4 pt
/// apart, a hairline on its edge.
enum ImmediateRailMetrics {
  static let width: Float = 40
  static let tile: Float = 28
  static let top: Float = 8
  static let spacing: Float = 4
  static let hairline: Float = 0.5
}

extension ImmediateContext {
  /// What one dock tab shows: its title, and (in the document style) its icon, an unsaved dot
  /// and a count. Valid for the frame it is made in, as its `ImText` is.
  public struct DockTabInfo: Sendable {
    public var title: ImText
    public var icon: ThemeIcon?
    /// The icon's colour; `.secondaryLabel` when nil.
    public var iconColor: float4?
    /// An unsaved dot after the title.
    public var isEdited: Bool
    /// A count capsule after the title; none for 0.
    public var badge: Int
    /// How the tab's group looks when this panel is its shown one (the retained dock's by-kind
    /// style): document tabs for an editor's files, panel tabs for a navigator. nil: the area's
    /// `tabStyle`. A group takes the style of the panel it shows.
    public var style: DockTabStyle?
    /// False: the tab has no cross ("Close <title>" is not there) and `dockArea` never closes the
    /// panel. For a panel the app cannot do without.
    public var closable: Bool

    public init(
      _ title: ImText, icon: ThemeIcon? = nil, iconColor: float4? = nil, isEdited: Bool = false, badge: Int = 0,
      style: DockTabStyle? = nil, closable: Bool = true
    ) {
      self.title = title
      self.icon = icon
      self.iconColor = iconColor
      self.isEdited = isEdited
      self.badge = badge
      self.style = style
      self.closable = closable
    }
  }

  /// How a group's tabs look: small pills on a 30 pt bar (a navigator, a console), or larger
  /// pills on a 40 pt bar with a hairline under it and each panel's icon (an editor's documents).
  public enum DockTabStyle: UInt8, Sendable, BitwiseCopyable {
    case panel, document
  }

  /// What a tab or a bar of tabs reports: a click on a tab, or on its cross. The index is the
  /// tab's in its bar (0 for a lone `dockTab`).
  public enum DockTabAction: Sendable, Equatable {
    case select(Int)
    case close(Int)
  }

  // MARK: Tabs

  /// One dock tab on its own: its icon (document style), title, unsaved dot or count, and a close
  /// cross while the pointer is over it. Returns `.select(0)` on the frame it is clicked and
  /// `.close(0)` on its cross. Automation finds it by its title (role `.tab`, value 1 when
  /// selected) and the cross by "Close <title>".
  ///
  ///     if case .close = ui.dockTab(.init("Greeter.swift", isEdited: true), selected: true, style: .document) { … }
  public func dockTab(
    _ info: DockTabInfo, selected: Bool, style tabStyle: DockTabStyle = .panel, closable: Bool = true, _ style: Style = .none
  ) -> DockTabAction? {
    let result = self.recordPressedTab(info, selected: selected, tabStyle: tabStyle, closable: closable, style)
    if result.close { return .close(0) }
    return result.select ? .select(0) : nil
  }

  /// A row of dock tabs on its bar: 30 tall with 22 pt pills in the panel style, 40 with 28 pt
  /// pills and a hairline under it in the document style; on the sidebar tint when `onSidebar`
  /// (panel style). `tab(i)` describes tab `i`, called while recording. Returns the click, with
  /// the tab's index.
  public func dockTabBar(
    _ id: ImText, count: Int, selection: Int, style tabStyle: DockTabStyle = .panel, onSidebar: Bool = false,
    _ style: Style = .none, tab: (Int) -> DockTabInfo
  ) -> DockTabAction? {
    let key = self.id(id)
    self.idStack.append(key)
    self.openDockTabBar(tabStyle, onSidebar: onSidebar, style, label: id)
    var action: DockTabAction?
    for i in 0..<count {
      let info = tab(i)
      self.idStack.append(self.id(UInt64(i)))
      let result = self.recordPressedTab(info, selected: i == selection, tabStyle: tabStyle, closable: true, .none)
      self.idStack.count -= 1
      if result.close {
        action = .close(i)
      } else if result.select, action == nil {
        action = .select(i)
      }
    }
    self.closeDockTabBar(tabStyle)
    self.idStack.count -= 1
    return action
  }

  /// A tab of a standalone `dockTab` or `dockTabBar`: its own interactions, a click selects.
  private func recordPressedTab(
    _ info: DockTabInfo, selected: Bool, tabStyle: DockTabStyle, closable closableArg: Bool, _ style: Style
  ) -> (select: Bool, close: Bool) {
    let closable = closableArg && info.closable
    let tabID = self.id(info.title)
    let closeID = IDHash.hash(0xC10, seed: tabID)
    let tab = self.interact(tabID)
    let close = closable ? self.interact(closeID) : Interaction(slot: -1, hovered: false, pressed: false, clicked: false)
    self.recordDockTab(
      info, selected: selected, tabStyle: tabStyle, closable: closable, dragged: false, tabID: tabID, closeID: closeID,
      tab: tab, close: close, style)
    return (tab.clicked, close.clicked)
  }

  /// The pill: its fill, icon, title, marks and cross, for the interactions its caller took.
  func recordDockTab(
    _ info: DockTabInfo, selected: Bool, tabStyle: DockTabStyle, closable: Bool, dragged: Bool, tabID: UInt64,
    closeID: UInt64, tab: Interaction, close: Interaction, _ style: Style
  ) {
    let m = ImmediateTabMetrics.of(tabStyle)
    let hovered = tab.hovered || close.hovered
    var pill = style.frame(height: m.pillHeight).frame(minWidth: ImmediateTabMetrics.tabMinWidth, maxWidth: ImmediateTabMetrics.tabMaxWidth)
      .padding(top: 0, leading: m.padding, bottom: 0, trailing: m.padding * 0.5)
      .spacing(ImmediateTabMetrics.gap).cornerRadius(m.radius)
    if selected {
      // `DockTabFill`: the selected tab's fill and a half point hairline.
      pill = pill.background(.selectedTab).border(.separator, width: 0.5)
    } else if hovered {
      pill = pill.background(.hover)
    }
    if dragged { pill = pill.opacity(0.4) }
    var flags: NodeFlags = .interactive
    if selected { flags.insert(.selected) }
    let meta = self.nodes.metas.append(NodeMeta(label: info.title, role: .tab, value: selected ? 1 : 0))
    // A raised pill: the control shadow's fill a point below, under the pill.
    if selected {
      let shadow = self.theme.shadows.control
      self.open(.zstack, Style(), align: float2(0, 0.5))
      self.append(
        .shape, Self.flexible(Style()).background(shadow.color.withAlpha(shadow.color.w * 0.6)).cornerRadius(m.radius).offset(y: shadow.y))
    }
    self.open(.hstack, pill, id: tabID, align: float2(0, 0.5), flags: flags, interact: tab.slot, meta: meta)

    if tabStyle == .document, let icon = info.icon, let glyph = Self.animatedGlyphs[icon] ?? nil {
      self.open(
        .zstack, Style().frame(width: ImmediateTabMetrics.iconSize.x, height: ImmediateTabMetrics.iconSize.y), align: float2(0.5, 0.5))
      self.animatedIcon(glyph, size: ImmediateTabMetrics.iconSize.y, color: info.iconColor ?? .secondaryLabel)
      self.close()
    }
    let font = self.font(.system(size: m.fontSize, weight: selected ? .medium : .regular))
    self.appendText(info.title, role: font, color: selected ? .label : .secondaryLabel, lineLimit: 1, style: Style())
    // After the title: the unsaved dot and the count's capsule.
    if info.isEdited {
      self.append(
        .shape,
        Style().frame(width: ImmediateTabMetrics.dotSize, height: ImmediateTabMetrics.dotSize).background(.secondaryLabel).capsule())
    }
    if info.badge > 0 {
      let badgeFont = self.font(.system(size: 10, weight: .bold))
      self.open(
        .zstack,
        Style().frame(minWidth: ImmediateTabMetrics.badgeHeight).frame(height: ImmediateTabMetrics.badgeHeight)
          .padding(horizontal: 4).background(.warning).capsule(),
        align: float2(0.5, 0.5))
      self.appendText("\(info.badge)", role: badgeFont, color: .accentForeground, lineLimit: 1, style: Style())
      self.close()
    }
    self.append(.spacer, Style())
    if closable {
      let closeMeta = self.nodes.metas.append(NodeMeta(label: "Close \(info.title)", role: .button))
      var box = Style().frame(width: m.closeSize, height: m.closeSize).cornerRadius(ImmediateTabMetrics.closeRadius)
      if close.hovered { box = box.background(.hover) }
      self.open(.zstack, box, id: closeID, flags: .interactive, interact: close.slot, meta: closeMeta)
      if hovered { self.icon(.xmark, size: 8, color: .secondaryLabel) }
      self.close()
    }
    self.close()
    if selected { self.close() }
  }

  /// Opens a tab bar: its tint (the sidebar's under a panel bar on a sidebar), and the row the
  /// tabs go in. Everything up to `closeDockTabBar` is a tab. `style` sizes it: full width and
  /// the style's height unless it says otherwise.
  func openDockTabBar(_ tabStyle: DockTabStyle, onSidebar: Bool, _ style: Style, label: ImText = .empty) {
    let m = ImmediateTabMetrics.of(tabStyle)
    var bar = style
    if bar.spec.x.mode == .fit, bar.spec.x.max == .infinity { bar.spec.x.mode = .grow }
    if bar.spec.y.mode == .fit { bar = bar.frame(height: m.barHeight) }
    bar = bar.background(onSidebar && tabStyle == .panel ? .sidebarTint : .barTint).clipped()
    let meta = label.isEmpty ? Int32(-1) : self.nodes.metas.append(NodeMeta(label: label, role: .group))
    self.open(.zstack, bar, align: float2(0.5, 0.5), meta: meta)
    self.open(
      .hstack,
      Style().frame(maxWidth: .infinity, maxHeight: .infinity).padding(horizontal: m.inset).spacing(m.spacing),
      align: float2(0, 0.5))
  }

  func closeDockTabBar(_ tabStyle: DockTabStyle) {
    let m = ImmediateTabMetrics.of(tabStyle)
    self.close()
    if m.separator {
      self.append(
        .shape,
        Style().frame(maxWidth: .infinity).frame(height: 0.5).background(.separator).offset(y: m.barHeight * 0.5 - 0.25))
    }
    self.close()
  }

  // MARK: Drop markers and the tint

  /// Where a dragged panel can dock: a cross of five 28 pt markers on drop marker glass, the
  /// `hovered` zone's filled with the accent, each showing the side it docks to. 96 points
  /// square; automation finds the markers by "Dock here", "Dock left", "Dock right", "Dock top"
  /// and "Dock bottom". The retained `DropMarkers`.
  public func dropMarkers(hovered: DockZone?, _ style: Style = .none) {
    let side = ImmediateDockMetrics.markerSize + 2 * ImmediateDockMetrics.markerSpacing
    self.open(.zstack, style.frame(width: side, height: side), align: float2(0.5, 0.5))
    let spacing = ImmediateDockMetrics.markerSpacing
    for zone in DockZone.allCases {
      var offset = float2.zero
      switch zone {
      case .center: break
      case .left: offset.x = -spacing
      case .right: offset.x = spacing
      case .top: offset.y = -spacing
      case .bottom: offset.y = spacing
      }
      self.recordDropMarker(zone, hovered: zone == hovered, Style().offset(x: offset.x, y: offset.y))
    }
    self.close()
  }

  /// One marker: glass or, hovered, the accent, with a rect inside for where the panel goes (all
  /// of it for the middle, else one side).
  func recordDropMarker(_ zone: DockZone, hovered: Bool, _ style: Style) {
    let metrics = ImmediateDockMetrics.self
    var s = style.frame(width: metrics.markerSize, height: metrics.markerSize)
      .cornerRadius(self.theme.radii.md).border(float4.accent.withAlpha(0.9), width: 1.5)
    s = hovered ? s.background(.accent) : s.glass(.dropMarker)
    let meta = self.nodes.metas.append(NodeMeta(label: Self.markerLabel(zone), role: .button, value: hovered ? 1 : 0))
    self.open(.zstack, s, id: self.id(0xD0D0_0000 &+ UInt64(zone.markerIndex)), align: float2(0.5, 0.5), meta: meta)
    // Where the panels go: a 16 point square, inset 6, halved for a side.
    var size = float2(16, 16)
    var offset = float2.zero
    switch zone {
    case .center: break
    case .left: size.x = 8; offset.x = -4
    case .right: size.x = 8; offset.x = 4
    case .top: size.y = 8; offset.y = -4
    case .bottom: size.y = 8; offset.y = 4
    }
    let color: float4 = hovered ? float4.accentForeground.withAlpha(0.9) : float4.accent.withAlpha(0.55)
    self.append(
      .shape, Style().frame(width: size.x, height: size.y).offset(x: offset.x, y: offset.y).background(color).cornerRadius(2))
    self.close()
  }

  static func markerLabel(_ zone: DockZone) -> ImText {
    switch zone {
    case .center: "Dock here"
    case .left: "Dock left"
    case .right: "Dock right"
    case .top: "Dock top"
    case .bottom: "Dock bottom"
    }
  }

  /// The tint over where a dropped panel would go: the accent at 18 % with a 2 pt accent edge,
  /// filling the space it is given (120 by 80 when nothing sizes it). The retained `DropPreview`.
  public func dropPreview(_ style: Style = .none) {
    var s = style
    if s.spec.x.mode == .fit, s.spec.x.min == 0 { s.spec.x.min = 120 }
    if s.spec.y.mode == .fit, s.spec.y.min == 0 { s.spec.y.min = 80 }
    let metrics = ImmediateDockMetrics.self
    let accent = float4.accent
    self.append(
      .shape,
      Self.flexible(s).background(accent.withAlpha(metrics.dropFill))
        .border(accent.withAlpha(metrics.dropEdge), width: metrics.dropEdgeWidth).cornerRadius(self.theme.radii.md))
  }

  // MARK: Floating panels

  /// A card floating over docked content: floating panel glass, radius 7, a hairline and the
  /// float shadow, with a grip strip of three dots on top when `grip` (as a float of several
  /// groups has). `content` fills it, under the strip. Automation finds it as "Floating
  /// <title>". The retained `FloatingPanel`.
  ///
  ///     ui.floatingPanel(title: "Inspector", .frame(width: 220, height: 140)) { ui.text("Inspector") }
  public func floatingPanel(title: ImText, grip: Bool = true, _ style: Style = .none, content: () -> Void) {
    let meta = self.nodes.metas.append(NodeMeta(label: "Floating \(title)", role: .group))
    self.open(.zstack, style, align: float2(0, 0), meta: meta)
    self.recordFloatCard(Style())
    if grip { self.recordGrip(height: ImmediateDockMetrics.gripHeight, Style()) }
    self.open(
      .vstack,
      Style().padding(top: grip ? ImmediateDockMetrics.gripHeight : 0).frame(maxWidth: .infinity, maxHeight: .infinity).clipped(),
      align: float2(0, 0))
    content()
    self.close()
    self.close()
  }

  /// The card alone: floating glass, the radius, a hairline, and the shadow the float casts (the
  /// card alone casts it: under the content it would be one for every glyph).
  func recordFloatCard(_ style: Style) {
    let shadow = self.theme.shadows.float
    self.append(
      .shape,
      Self.flexible(style).glass(.floatingPanel).cornerRadius(ImmediateDockMetrics.floatRadius)
        .border(.separator, width: 0.5).shadow(color: .shadow, radius: shadow.radius, y: shadow.y))
  }

  /// `DockFloatFill`'s grip: three dots in the middle of a strip `height` tall at the card's top.
  func recordGrip(height: Float, _ style: Style) {
    self.open(
      .hstack, style.frame(maxWidth: .infinity).frame(height: height).spacing(3), align: float2(0.5, 0.5))
    self.recordGripDots()
    self.close()
  }

  func recordGripDots() {
    let dot = float4.secondaryLabel.withAlpha(0.7)
    for _ in 0..<3 { self.append(.shape, Style().frame(width: 3, height: 3).background(dot).cornerRadius(1.5)) }
  }

  // MARK: Rail

  /// A group's tabs as a rail: a 40 pt column of 28 pt icon tiles on the bar tint with a hairline
  /// on its edge, the shown panel's tile on the selection (none while `collapsed`, the group
  /// folded to its column). A tile with no icon shows its title's first letter; a count shows as
  /// a capsule on its corner. Returns the index of the tile clicked. Fills the height it is
  /// given. The retained rail of `DockPanelKind(tabStyle: .rail)`.
  public func dockRail(
    _ id: ImText, count: Int, selection: Int?, collapsed: Bool, _ style: Style = .none, item: (Int) -> DockTabInfo
  ) -> Int? {
    let metrics = ImmediateRailMetrics.self
    let width = collapsed ? metrics.width : metrics.width + metrics.hairline
    let key = self.id(id)
    self.idStack.append(key)
    let meta = self.nodes.metas.append(NodeMeta(label: id, role: .group))
    var column = style.frame(width: width).background(.barTint)
    if column.spec.y.mode == .fit { column.spec.y.mode = .grow; column.spec.y.max = .infinity }
    self.open(.zstack, column, align: float2(0.5, 0.5), meta: meta)
    self.open(
      .vstack,
      Style().frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(top: metrics.top, leading: (metrics.width - metrics.tile) * 0.5).spacing(metrics.spacing),
      align: float2(0, 0))
    var clicked: Int?
    let theme = self.theme
    for i in 0..<count {
      let info = item(i)
      self.idStack.append(self.id(UInt64(i)))
      let tileID = self.id(info.title)
      let state = self.interact(tileID)
      let selected = !collapsed && selection == i
      var tile = Style().frame(width: metrics.tile, height: metrics.tile).cornerRadius(theme.radii.md)
      if selected {
        tile = tile.background(.selection)
      } else if state.pressed {
        tile = tile.background(.pressed)
      } else if state.hovered {
        tile = tile.background(.hover)
      }
      var tileMeta = NodeMeta(label: info.title, role: .button, value: selected ? 1 : 0)
      tileMeta.tooltip = true
      let tileMetaIndex = self.nodes.metas.append(tileMeta)
      var flags: NodeFlags = .interactive
      if selected { flags.insert(.selected) }
      self.open(.zstack, tile, id: tileID, align: float2(0.5, 0.5), flags: flags, interact: state.slot, meta: tileMetaIndex)
      let color: float4 = selected ? .accent : .secondaryLabel
      if let icon = info.icon {
        self.icon(icon, color: info.iconColor ?? color)
      } else {
        self.appendText(
          Self.firstLetter(of: info.title), role: self.font(.system(size: 12, weight: .semibold)), color: color, lineLimit: 1, style: Style())
      }
      if info.badge > 0 {
        self.open(
          .zstack,
          Style().frame(minWidth: 12).frame(height: 12).padding(horizontal: 3).background(.warning).capsule().offset(x: 10, y: -10),
          align: float2(0.5, 0.5))
        self.appendText(
          "\(info.badge)", role: self.font(.system(size: 9, weight: .bold)), color: .accentForeground, lineLimit: 1, style: Style())
        self.close()
      }
      self.close()
      self.idStack.count -= 1
      if state.clicked { clicked = i }
    }
    self.close()
    // The hairline on the column's edge.
    self.append(
      .shape,
      Style().frame(width: metrics.hairline).frame(maxHeight: .infinity).background(.separator)
        .offset(x: width * 0.5 - metrics.hairline * 0.5))
    self.close()
    self.idStack.count -= 1
    return clicked
  }

  /// The animated glyph of each icon that has one, found once: `AnimatedGlyph(matching:)` builds a
  /// string, which a frame must not.
  static let animatedGlyphs: [ThemeIcon: AnimatedGlyph?] = {
    var table: [ThemeIcon: AnimatedGlyph?] = [:]
    for icon in ThemeIcon.allCases { table[icon] = AnimatedGlyph(matching: icon) }
    return table
  }()

  /// The first character of `text`, upper-cased when it is ASCII, written into the frame's arena.
  static func firstLetter(of text: ImText) -> ImText {
    let arena = TextArena.current
    let raw = arena.pointee.buffer(text)
    guard let lead = raw.first else { return "?" }
    let length = min(lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4, raw.count)
    var bytes = SIMD4<UInt8>(repeating: 0)
    for i in 0..<length { bytes[i] = raw[i] }
    if length == 1, bytes[0] >= 0x61, bytes[0] <= 0x7A { bytes[0] -= 0x20 }
    let start = arena.pointee.count
    arena.pointee.bytes.reserve(length)
    for i in 0..<length { arena.pointee.append(byte: bytes[i]) }
    return ImText(pointer: nil, offset: start, length: Int32(length))
  }
}

extension DockZone {
  /// A small number for an id.
  var markerIndex: Int {
    switch self {
    case .center: 0
    case .left: 1
    case .right: 2
    case .top: 3
    case .bottom: 4
    }
  }
}
