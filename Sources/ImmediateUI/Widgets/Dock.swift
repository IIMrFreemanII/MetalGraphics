import MetalGraphicsCore
import simd

/// Sizes of the dock area, each the retained library's constant of the same name (the file it
/// comes from is in `RetainedModeUI/Docking`), so an immediate dock is as big as the retained one.
enum ImmediateDockMetrics {
  /// `DockTabMetrics.panel`: the bar's height, a tab pill's height and radius, the bar's inset,
  /// the space between pills, and a pill's padding.
  static let barHeight: Float = 30
  static let pillHeight: Float = 22
  static let pillRadius: Float = 6
  static let barInset: Float = 10
  static let tabSpacing: Float = 2
  static let tabPadding: Float = 10
  /// `DockTabMetrics.gap`: between a pill's title and its close button.
  static let tabGap: Float = 7
  /// `DockMetrics.closeSize`, `.tabMinWidth`, `.tabMaxWidth`.
  static let closeSize: Float = 14
  static let closeRadius: Float = 4
  static let tabMinWidth: Float = 48
  static let tabMaxWidth: Float = 220
  /// `DockMetrics.gap`: the tint showing between groups. `.sashHit`: the grab area of a divider.
  static let gap: Float = 1
  static let sashHit: Float = 6
  /// `DockMetrics.minPane`: the least a group keeps when a divider is dragged.
  static let minPane: Float = 60
  /// `DockMetrics.dragThreshold`: how far a pressed tab moves before it is picked up.
  static let dragThreshold: Float = 4
  /// How much of a group each edge zone takes, and the divider line shown while it is grabbed.
  static let edgeZone: Float = 0.25
  static let sashLine: Float = 2
  /// `DockViews.drawPreview`: the drop tint's fill and edge alphas, and the edge's width.
  static let dropFill: Float = 0.18
  static let dropEdge: Float = 0.7
  static let dropEdgeWidth: Float = 2
  /// A dragged tab's own pill while its preview is out.
  static let draggedOpacity: Float = 0.4
}

/// What one pass over a host's tree carries: the drag as the frame began, what the walk found
/// (the group the pointer is over and the zone), and whether the layout changed. A value on the
/// stack: nothing here is allocated.
private struct DockWalk {
  /// Where the area's top left was last frame, in content coordinates.
  var areaOrigin = float2.zero
  /// The drag, in a `ScrollState`'s fields: `offset.x` the phase (0 none, 1 pressed, 2 dragging),
  /// `offset.y` the dragged panel's index in the host's panels in order, `origin` the press point.
  var drag = ScrollState()
  /// The dragged panel and its group, resolved when a drag is under way.
  var dragPanel: String?
  var dragGroup: String?
  var dragGroupCount = 0
  /// The panel's index among all the tabs recorded so far.
  var counter = 0
  var dropGroup: String?
  var dropZone = DockZone.center
  var changed = false

  var phase: Float {
    get { self.drag.offset.x }
    set { self.drag.offset.x = newValue }
  }
}

extension ImmediateContext {
  /// A dock area: the panels of `layout`'s host `host` in tab groups and splits, laid out from
  /// the `DockLayout` the retained `DockArea` uses. It fills what it is offered.
  ///
  /// Each tab group is a bar of tabs over the shown panel, whose content `panel` records (called
  /// with the panel's id, once per frame per visible group, under an id scope of its own).
  /// Clicking a tab shows it, its cross closes it, a divider between groups drags to resize them
  /// (no group goes under 60 points), and a tab dragged more than 4 points onto another group's
  /// middle joins that group, onto the outer quarter of its edge splits it there. Escape cancels
  /// a drag. Returns true on the frame the layout changed.
  ///
  /// Not covered, as the retained dock does and this one does not yet: floating trees, panels
  /// dragged out into windows of their own, collapsed rails, panel icons and badges.
  ///
  ///     if ui.dockArea("dock", layout: &layout, host: "main") { save(layout) }
  ///     panel: { id in ui.text(titles[id] ?? id) }
  ///
  /// Automation finds a tab by its title (role `.tab`, value 1 for the shown one), its close
  /// button by "Close <title>", a divider by "Divider".
  @discardableResult
  public func dockArea(
    _ id: ImText, layout: inout DockLayout, host: String, _ style: Style = .none, panel: (_ panelID: String) -> Void
  ) -> Bool {
    guard let hostValue = layout.host(host) else { return false }
    let key = self.id(id)
    let slot = self.interactions.slot(for: key, frame: self.frame)
    let dragSlot = self.scrolls.slot(for: IDHash.hash(0xD0C, seed: key), frame: self.frame)

    // Last frame's rect is the size to lay out in; the window's, the first frame.
    let areaRect = self.interactions.values[slot].rect
    var size = float2(areaRect.z, areaRect.w)
    if size.x <= 0 || size.y <= 0 {
      size = self.size
      self.wantsFrame = true
    }
    var walk = DockWalk()
    walk.areaOrigin = float2(areaRect.x, areaRect.y)
    walk.drag = self.scrolls.values[dragSlot]

    // The drag's phase, before anything is recorded: a pressed tab becomes a drag past the
    // threshold, and the frame the button is up is the drop.
    let held = self.input.leftMousePressed
    var releasing = false
    if walk.phase >= 1 {
      if self.takeKey(.escape) {
        walk.drag = ScrollState()
      } else if !held {
        releasing = true
      } else if walk.phase == 1, simd_distance(self.pointer, walk.drag.origin) > ImmediateDockMetrics.dragThreshold {
        walk.phase = 2
      }
    }
    if walk.phase == 2, let root = hostValue.root {
      var counter = 0
      if let dragged = Self.dockPanel(at: Int(walk.drag.offset.y), in: root, &counter) {
        walk.dragPanel = dragged
        if let group = layout.tabs(holding: dragged) {
          walk.dragGroup = group.id
          walk.dragGroupCount = group.panels.count
        }
      }
    }
    if walk.phase == 2 { self.wantsFrame = true }

    var rootStyle = Self.flexible(style).background(.gapTint)
    rootStyle.flags.insert(.clips)
    let meta = self.nodes.metas.append(NodeMeta(label: id, role: .group))
    self.open(.zstack, rootStyle, id: key, align: float2(0, 0), flags: .interactive, interact: slot, meta: meta)
    self.idStack.append(key)
    if let root = hostValue.root {
      self.dockNode(root, origin: .zero, size: size, layout: &layout, walk: &walk, panel: panel)
    }
    self.idStack.count -= 1
    self.close()

    // The picked-up tab follows the pointer, as a small pill on popover glass.
    if walk.phase == 2, let dragged = walk.dragPanel, let title = layout.panels[dragged]?.title {
      let theme = self.theme
      self.openOverlay(
        IDHash.hash(0xD7A6, seed: key), anchor: -1, placement: .pointer, point: self.pointer + float2(12, 12),
        Style().glass(.popover).border(.separator).cornerRadius(theme.radii.sm)
          .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xxs))
      // Not hit: the pointer moves over it freely.
      self.nodes.flags[self.current].remove(.interactive)
      self.appendText(ImText(title), role: .callout, color: .label, lineLimit: 1, style: Style())
      self.close()
    }

    if releasing {
      if walk.phase == 2, let dragged = walk.dragPanel, let group = walk.dropGroup,
         layout.move(.panel(dragged), to: .node(group, walk.dropZone)) != nil {
        layout.normalize()
        walk.changed = true
      }
      walk.drag = ScrollState()
    }
    if walk.changed { self.wantsFrame = true }
    self.scrolls.values[dragSlot] = walk.drag
    return walk.changed
  }

  /// The panel at `index` among a tree's panels in order, found in place.
  private static func dockPanel(at index: Int, in node: DockNode, _ counter: inout Int) -> String? {
    switch node {
    case .tabs(let tabs):
      for panel in tabs.panels {
        if counter == index { return panel }
        counter += 1
      }
      return nil
    case .split(let split):
      for child in split.children {
        if let found = dockPanel(at: index, in: child, &counter) { return found }
      }
      return nil
    }
  }

  private func dockNode(
    _ node: DockNode, origin: float2, size: float2, layout: inout DockLayout, walk: inout DockWalk, panel: (String) -> Void
  ) {
    switch node {
    case .tabs(let tabs):
      self.dockGroup(tabs, origin: origin, size: size, layout: &layout, walk: &walk, panel: panel)
    case .split(let split):
      self.dockSplit(split, origin: origin, size: size, layout: &layout, walk: &walk, panel: panel)
    }
  }

  // MARK: Splits

  private func dockSplit(
    _ split: DockSplit, origin: float2, size: float2, layout: inout DockLayout, walk: inout DockWalk, panel: (String) -> Void
  ) {
    let horizontal = split.axis == .horizontal
    let axis = horizontal ? 0 : 1
    let count = split.children.count
    let gap = ImmediateDockMetrics.gap
    let available = max(size[axis] - gap * Float(count - 1), 0)
    var fractions = split.fractions
    if fractions.count != count { fractions = DockLayout.equalFractions(count) }

    // Dividers first: a grabbed one moves the two groups beside it, and this frame already draws
    // them so.
    let splitKey = UInt64(truncatingIfNeeded: split.id.hashValue)
    var resized = false
    var start: Float = 0
    for i in 0..<max(count - 1, 0) {
      let sashID = self.id(splitKey &+ UInt64(i + 1) &* 0x9E37_79B9_7F4A_7C15)
      let grabSlot = self.scrolls.slot(for: IDHash.hash(0x5A5, seed: sashID), frame: self.frame)
      let along = (self.pointer - walk.areaOrigin - origin)[axis]
      let extent = available * fractions[i]
      let gapStart = start + extent
      if self.hoverID == sashID, self.input.leftMouseDown {
        self.scrolls.values[grabSlot].origin.x = along - gapStart
      }
      let state = self.interact(sashID)
      if state.pressed, available > 0 {
        let pair = extent + available * fractions[i + 1]
        let least = min(ImmediateDockMetrics.minPane, pair * 0.5)
        let wanted = along - self.scrolls.values[grabSlot].origin.x - start
        let first = min(max(wanted, least), pair - least)
        if abs(first - extent) > 0.01 {
          fractions[i] = first / available
          fractions[i + 1] = (pair - first) / available
          resized = true
        }
      }
      start = gapStart + gap
    }
    if resized {
      layout.setFractions(fractions, of: split.id)
      walk.changed = true
      self.wantsFrame = true
    }

    self.open(.zstack, Style().frame(width: size.x, height: size.y), align: float2(0, 0))
    self.open(horizontal ? .hstack : .vstack, Style().spacing(gap), align: float2(0, 0))
    var position: Float = 0
    for i in 0..<count {
      let extent = available * fractions[i]
      let childSize = horizontal ? float2(extent, size.y) : float2(size.x, extent)
      let childOrigin = origin + (horizontal ? float2(position, 0) : float2(0, position))
      self.dockNode(split.children[i], origin: childOrigin, size: childSize, layout: &layout, walk: &walk, panel: panel)
      position += extent + gap
    }
    self.close()

    // The grab areas, over the groups: recorded last, so hit first.
    position = 0
    for i in 0..<max(count - 1, 0) {
      position += available * fractions[i]
      let sashID = self.id(splitKey &+ UInt64(i + 1) &* 0x9E37_79B9_7F4A_7C15)
      let state = self.interact(sashID)
      let hit = ImmediateDockMetrics.sashHit
      let center = position + gap * 0.5 - hit * 0.5
      var sash = Style().frame(width: horizontal ? hit : size.x, height: horizontal ? size.y : hit)
      sash = sash.offset(x: horizontal ? center : 0, y: horizontal ? 0 : center)
      let meta = self.nodes.metas.append(NodeMeta(label: "Divider", role: .other, value: fractions[i]))
      self.open(.zstack, sash, id: sashID, flags: .interactive, interact: state.slot, meta: meta)
      if state.hovered || state.pressed {
        let line = ImmediateDockMetrics.sashLine
        self.append(.shape, Style().frame(width: horizontal ? line : size.x, height: horizontal ? size.y : line).background(.accent))
      }
      self.close()
      position += gap
    }
    self.close()
  }

  // MARK: Groups

  private func dockGroup(
    _ tabs: DockTabs, origin: float2, size: float2, layout: inout DockLayout, walk: inout DockWalk, panel: (String) -> Void
  ) {
    let metrics = ImmediateDockMetrics.self
    let barHeight = min(metrics.barHeight, size.y)
    self.open(.zstack, Style().frame(width: size.x, height: size.y).clipped(), align: float2(0, 0))
    self.open(.vstack, Style().frame(width: size.x, height: size.y).background(.contentBackground), align: float2(0, 0))

    self.open(
      .hstack,
      Style().frame(width: size.x, height: barHeight).padding(horizontal: metrics.barInset).spacing(metrics.tabSpacing).background(.barTint).clipped(),
      align: float2(0, 0.5))
    let shown = tabs.shown
    for panelID in tabs.panels {
      self.dockTab(panelID, selected: panelID == shown, layout: &layout, walk: &walk)
      walk.counter += 1
    }
    self.close()

    self.open(.zstack, Style().frame(width: size.x, height: max(size.y - barHeight, 0)).clipped(), align: float2(0, 0))
    if let shown {
      self.idStack.append(self.id(UInt64(truncatingIfNeeded: shown.hashValue)))
      panel(shown)
      self.idStack.count -= 1
    }
    self.close()
    self.close()

    if walk.phase == 2 { self.dockDropZone(tabs, origin: origin, size: size, walk: &walk) }
    self.close()
  }

  /// While a tab is dragged: the zone of this group the pointer is in, shown as a tint over where
  /// the tab would go, and noted for the drop.
  private func dockDropZone(_ tabs: DockTabs, origin: float2, size: float2, walk: inout DockWalk) {
    let rel = self.pointer - walk.areaOrigin - origin
    guard rel.x >= 0, rel.y >= 0, rel.x < size.x, rel.y < size.y, size.x > 0, size.y > 0 else { return }
    let u = rel / size
    // The nearest edge, when the pointer is within its zone.
    var zone = DockZone.center
    var nearest = ImmediateDockMetrics.edgeZone
    if u.x < nearest { nearest = u.x; zone = .left }
    if 1 - u.x < nearest { nearest = 1 - u.x; zone = .right }
    if u.y < nearest { nearest = u.y; zone = .top }
    if 1 - u.y < nearest { nearest = 1 - u.y; zone = .bottom }
    // Dropping a group's only panel on itself, or on its own middle, changes nothing.
    if tabs.id == walk.dragGroup, walk.dragGroupCount == 1 || zone == .center { return }
    walk.dropGroup = tabs.id
    walk.dropZone = zone

    var from = float2.zero
    var span = size
    switch zone {
    case .center: break
    case .left: span.x = size.x * 0.5
    case .right: from.x = size.x * 0.5; span.x = size.x * 0.5
    case .top: span.y = size.y * 0.5
    case .bottom: from.y = size.y * 0.5; span.y = size.y * 0.5
    }
    // `DockViews.drawPreview`: accent at 18 %, and a 2 point accent edge at 70 %.
    let accent = float4.accent
    self.append(
      .shape,
      Style().frame(width: span.x, height: span.y).offset(x: from.x, y: from.y)
        .background(accent.withAlpha(ImmediateDockMetrics.dropFill))
        .border(accent.withAlpha(ImmediateDockMetrics.dropEdge), width: ImmediateDockMetrics.dropEdgeWidth)
        .cornerRadius(self.theme.radii.md))
  }

  // MARK: Tabs

  private func dockTab(_ panelID: String, selected: Bool, layout: inout DockLayout, walk: inout DockWalk) {
    let metrics = ImmediateDockMetrics.self
    let tabID = self.id(UInt64(truncatingIfNeeded: panelID.hashValue))
    let closeID = IDHash.hash(0xC10, seed: tabID)
    let titleString = layout.panels[panelID]?.title ?? panelID
    let title = ImText(titleString)

    // A press shows the panel and may start a drag; the cross closes it.
    if self.hoverID == tabID, self.input.leftMouseDown {
      if !selected {
        layout.select(panel: panelID)
        walk.changed = true
      }
      if walk.phase == 0 {
        walk.phase = 1
        walk.drag.offset.y = Float(walk.counter)
        walk.drag.origin = self.pointer
      }
    }
    let state = self.interact(tabID)
    let close = self.interact(closeID)
    if close.clicked {
      layout.close(panel: panelID)
      walk.changed = true
    }
    let hovered = state.hovered || close.hovered
    let showsClose = hovered || selected
    let dragged = walk.phase == 2 && walk.drag.offset.y == Float(walk.counter)

    var pill = Style().frame(height: metrics.pillHeight).frame(minWidth: metrics.tabMinWidth, maxWidth: metrics.tabMaxWidth)
      .padding(horizontal: metrics.tabPadding).spacing(metrics.tabGap).cornerRadius(metrics.pillRadius)
    if selected {
      // `DockTabFill`: the selected tab's fill and a half point hairline.
      pill = pill.background(.selectedTab).border(.separator, width: 0.5)
    } else if hovered {
      pill = pill.background(.hover)
    }
    if dragged { pill = pill.opacity(metrics.draggedOpacity) }
    var flags: NodeFlags = .interactive
    if selected { flags.insert(.selected) }
    let meta = self.nodes.metas.append(NodeMeta(label: title, role: .tab, value: selected ? 1 : 0))
    self.open(.hstack, pill, id: tabID, align: float2(0, 0.5), flags: flags, interact: state.slot, meta: meta)
    self.appendText(title, role: .callout, color: selected ? .label : .secondaryLabel, lineLimit: 1, style: Style())
    self.append(.spacer, Style())
    let closeMeta = self.nodes.metas.append(NodeMeta(label: "Close \(titleString)", role: .button))
    var box = Style().frame(width: metrics.closeSize, height: metrics.closeSize).cornerRadius(metrics.closeRadius)
    if close.hovered { box = box.background(.hover) }
    self.open(.zstack, box, id: closeID, flags: .interactive, interact: close.slot, meta: closeMeta)
    if showsClose {
      self.appendText("×", role: .callout, color: .secondaryLabel, lineLimit: 1, style: Style())
    }
    self.close()
    self.close()
  }
}

extension DockLayout {
  /// `count` equal fractions, for a split whose own are missing.
  fileprivate static func equalFractions(_ count: Int) -> [Float] {
    count == 0 ? [] : [Float](repeating: 1 / Float(count), count: count)
  }
}
