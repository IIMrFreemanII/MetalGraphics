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
  /// The divider line shown while a divider is grabbed.
  static let sashLine: Float = 2
  /// `DockViews.drawPreview`: the drop tint's fill and edge alphas, and the edge's width.
  static let dropFill: Float = 0.18
  static let dropEdge: Float = 0.7
  static let dropEdgeWidth: Float = 2
  /// A dragged tab's own pill while its preview is out.
  static let draggedOpacity: Float = 0.4
  /// `DockMetrics.floatRadius`, `.gripHeight` (the strip on a float of several groups),
  /// `.minFloat` and `.floatKeptInView`: how much of a float's top left stays in the area.
  static let floatRadius: Float = 7
  static let gripHeight: Float = 12
  static let minFloat = float2(180, 110)
  static let floatKeptInView = float2(60, 30)
  /// `DockMetrics.markerSize`, `.markerSpacing`: a drop marker's side and its distance from the
  /// middle marker.
  static let markerSize: Float = 28
  static let markerSpacing: Float = 34
  /// What of a group a drop on a side zone takes.
  static let zoneFraction: Float = 0.5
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
  /// The pointer is on a marker whose drop changes nothing (the dragged panel's own group).
  var dropInert = false
  var changed = false
  /// The tree being walked is a float's: its groups are glass, not the content colour.
  var inFloat = false
  /// The dragged panel's group's size, for the float a drop in empty space makes of it.
  var dragGroupSize = float2.zero
  /// The topmost group the pointer is over (a float's before a docked one's): where the markers
  /// are shown. Its rect in the area's coordinates, and the height of its bar.
  var targetGroup: String?
  var targetOrigin = float2.zero
  var targetSize = float2.zero
  var targetBar: Float = 0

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
  /// middle joins that group, onto its edge splits it there. Escape cancels a drag. Returns true
  /// on the frame the layout changed.
  ///
  /// The host's floating trees are drawn over the docked content, each a card of floating glass
  /// at its `DockFloat.frame` (clipped to the area), with its tab bar (or, for a float of several
  /// groups, a grip strip) as its title bar: drag that to move it. The move is drawn by an offset
  /// and written to the layout once, on release. A float's tabs drag onto groups as docked ones
  /// do, and a tab dropped on no marker, inside the area, floats at the pointer.
  ///
  /// While a tab is dragged over a group, five markers (middle, left, right, top, bottom) show
  /// over it, as the retained `DropMarkers`: the one under the pointer is filled, and a tint
  /// shows where the tab would land. A drop onto a marker docks there; a group too small to
  /// split has its middle marker only.
  ///
  /// Not covered, as the retained dock does and this one does not yet: panels dragged out into
  /// windows of their own, resizing a float, collapsed rails, panel icons and badges.
  ///
  ///     if ui.dockArea("dock", layout: &layout, host: "main") { save(layout) }
  ///     panel: { id in ui.text(titles[id] ?? id) }
  ///
  /// Automation finds a tab by its title (role `.tab`, value 1 for the shown one), its close
  /// button by "Close <title>", a divider by "Divider", a float by "Floating <title of its shown
  /// panel>" and its title bar by "Move <title>", and, while a tab is dragged, the markers by
  /// "Dock here", "Dock left", "Dock right", "Dock top" and "Dock bottom".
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
    if walk.phase == 2 {
      if let dragged = Self.dockPanel(at: Int(walk.drag.offset.y), in: hostValue) {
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
    // The floats over it, bottom first, and over those the markers of the group a tab is over.
    for float in hostValue.floating {
      self.dockFloat(float, areaSize: size, layout: &layout, walk: &walk, panel: panel)
    }
    if walk.phase == 2 { self.dockDropMarkers(walk: &walk) }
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
      if walk.phase == 2, let dragged = walk.dragPanel {
        let rel = self.pointer - walk.areaOrigin
        if let group = walk.dropGroup {
          if layout.move(.panel(dragged), to: .node(group, walk.dropZone)) != nil {
            layout.normalize()
            walk.changed = true
          }
        } else if !walk.dropInert, rel.x >= 0, rel.y >= 0, rel.x < size.x, rel.y < size.y {
          // On no marker, in the area: the panel floats where it was dropped; a float's only
          // tab moves its float.
          let alone = hostValue.floating.first { $0.node.id == walk.dragGroup && $0.node.panels.count == 1 }
          if let alone {
            let origin = Self.clampedOrigin(
              alone.frame.origin + (self.pointer - walk.drag.origin), size: alone.frame.size, area: size)
            layout.setFrame(DockRect(origin: origin, size: alone.frame.size), ofFloat: alone.id)
            walk.changed = true
          } else {
            let floatSize = simd_clamp(
              walk.dragGroupSize, ImmediateDockMetrics.minFloat,
              simd_max(size * 0.7, ImmediateDockMetrics.minFloat))
            let grab = float2(min(40, floatSize.x * 0.5), ImmediateDockMetrics.barHeight * 0.5)
            let origin = Self.clampedOrigin(rel - grab, size: floatSize, area: size)
            if layout.move(.panel(dragged), to: .float(host, DockRect(origin: origin, size: floatSize))) != nil {
              layout.normalize()
              walk.changed = true
            }
          }
        } else if !walk.dropInert {
          // Out of the area: torn out into a detached host of its own, which `dockWindows`
          // shows in a window of its own (the retained `DockWindows`).
          var n = layout.hosts.count
          while layout.host("\(host)-window-\(n)") != nil { n += 1 }
          if layout.move(.panel(dragged), to: .newHost("\(host)-window-\(n)")) != nil {
            layout.normalize()
            walk.changed = true
          }
        }
      }
      walk.drag = ScrollState()
    }
    if walk.changed { self.wantsFrame = true }
    self.scrolls.values[dragSlot] = walk.drag
    return walk.changed
  }

  /// The panel at `index` among a host's panels in the order they are recorded: the docked tree's,
  /// then each float's.
  private static func dockPanel(at index: Int, in host: DockHost) -> String? {
    var counter = 0
    if let root = host.root, let found = dockPanel(at: index, in: root, &counter) { return found }
    for float in host.floating {
      if let found = dockPanel(at: index, in: float.node, &counter) { return found }
    }
    return nil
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
    var body = Style().frame(width: size.x, height: size.y)
    if !walk.inFloat { body = body.background(.contentBackground) }
    self.open(.vstack, body, align: float2(0, 0))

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

    if walk.phase == 2 { self.dockNoteTarget(tabs, origin: origin, size: size, bar: barHeight, walk: &walk) }
    self.close()
  }

  /// While a tab is dragged: notes this group as the one the pointer is over, if it is (later
  /// groups, a float's, are over earlier ones), for the markers drawn after everything.
  private func dockNoteTarget(_ tabs: DockTabs, origin: float2, size: float2, bar: Float, walk: inout DockWalk) {
    if tabs.id == walk.dragGroup { walk.dragGroupSize = size }
    let rel = self.pointer - walk.areaOrigin - origin
    guard rel.x >= 0, rel.y >= 0, rel.x < size.x, rel.y < size.y, size.x > 0, size.y > 0 else { return }
    walk.targetGroup = tabs.id
    walk.targetOrigin = origin
    walk.targetSize = size
    walk.targetBar = bar
  }

  /// Where marker `zone` is for a group at `origin` of `size`, its middle, in the area's
  /// coordinates; nil when the group is too small to split, for every zone but the middle.
  private static func markerCenter(_ zone: DockZone, origin: float2, size: float2) -> float2? {
    let metrics = ImmediateDockMetrics.self
    let room = min(size.x, size.y)
    let spacing = min(metrics.markerSpacing, max((room - metrics.markerSize) * 0.5, 0))
    let center = origin + size * 0.5
    if zone == .center { return center }
    if spacing < metrics.markerSize { return nil }
    switch zone {
    case .center: return center
    case .left: return center - float2(spacing, 0)
    case .right: return center + float2(spacing, 0)
    case .top: return center - float2(0, spacing)
    case .bottom: return center + float2(0, spacing)
    }
  }

  private static func markerLabel(_ zone: DockZone) -> ImText {
    switch zone {
    case .center: "Dock here"
    case .left: "Dock left"
    case .right: "Dock right"
    case .top: "Dock top"
    case .bottom: "Dock bottom"
    }
  }

  /// The retained `DropMarkers` over the group the pointer is over: five markers on drop marker
  /// glass, the hovered one filled with the accent, and the tint of where a drop lands. Notes the
  /// drop in `walk` (nothing when the pointer is on no marker).
  private func dockDropMarkers(walk: inout DockWalk) {
    guard let group = walk.targetGroup else { return }
    let metrics = ImmediateDockMetrics.self
    let rel = self.pointer - walk.areaOrigin
    let origin = walk.targetOrigin
    let size = walk.targetSize
    let half = metrics.markerSize * 0.5
    var hovered: DockZone?
    for zone in DockZone.allCases {
      guard let center = Self.markerCenter(zone, origin: origin, size: size) else { continue }
      let onMarker = abs(rel.x - center.x) <= half && abs(rel.y - center.y) <= half
      let onBar =
        zone == .center && rel.x >= origin.x && rel.x < origin.x + size.x && rel.y >= origin.y
        && rel.y < origin.y + walk.targetBar
      if onMarker || onBar { hovered = zone }
    }
    if let hovered {
      // Dropping a group's only panel on itself, or on its own middle, changes nothing.
      if group == walk.dragGroup, walk.dragGroupCount == 1 || hovered == .center {
        walk.dropInert = true
      } else {
        walk.dropGroup = group
        walk.dropZone = hovered
      }
    }

    if let hovered, !walk.dropInert {
      var from = origin
      var span = size
      let fraction = metrics.zoneFraction
      switch hovered {
      case .center: break
      case .left: span.x = size.x * fraction
      case .right: from.x = origin.x + size.x * (1 - fraction); span.x = size.x * fraction
      case .top: span.y = size.y * fraction
      case .bottom: from.y = origin.y + size.y * (1 - fraction); span.y = size.y * fraction
      }
      // `DockViews.drawPreview`: accent at 18 %, and a 2 point accent edge at 70 %.
      let accent = float4.accent
      self.append(
        .shape,
        Style().frame(width: span.x, height: span.y).offset(x: from.x, y: from.y)
          .background(accent.withAlpha(metrics.dropFill))
          .border(accent.withAlpha(metrics.dropEdge), width: metrics.dropEdgeWidth)
          .cornerRadius(self.theme.radii.md))
    }

    for zone in DockZone.allCases {
      guard let center = Self.markerCenter(zone, origin: origin, size: size) else { continue }
      let isHovered = zone == hovered
      var style = Style().frame(width: metrics.markerSize, height: metrics.markerSize)
        .offset(x: center.x - half, y: center.y - half)
        .cornerRadius(self.theme.radii.md).border(float4.accent.withAlpha(0.9), width: 1.5)
      style = isHovered ? style.background(.accent) : style.glass(.dropMarker)
      let meta = self.nodes.metas.append(NodeMeta(label: Self.markerLabel(zone), role: .button, value: isHovered ? 1 : 0))
      self.open(
        .zstack, style, id: self.id(0xD0D0_0000 &+ UInt64(zone.markerIndex)), align: float2(0.5, 0.5), meta: meta)
      let color: float4 = isHovered ? .accentForeground : .accent
      switch zone {
      case .center: self.animatedIcon(.dock, active: isHovered, size: 16, color: color)
      case .left: self.animatedIcon(.splitLeft, active: isHovered, size: 16, color: color)
      case .right: self.animatedIcon(.splitRight, active: isHovered, size: 16, color: color)
      case .top: self.animatedIcon(.splitTop, active: isHovered, size: 16, color: color)
      case .bottom: self.animatedIcon(.splitBottom, active: isHovered, size: 16, color: color)
      }
      self.close()
    }
  }

  // MARK: Floats

  /// `origin` moved the least that keeps a float of `size` in an area of `area`, as a window is
  /// kept on screen: its top not above the area's, and `floatKeptInView` of it inside.
  private static func clampedOrigin(_ origin: float2, size: float2, area: float2) -> float2 {
    let kept = simd_min(ImmediateDockMetrics.floatKeptInView, size)
    let lo = float2(kept.x - size.x, 0)
    let hi = simd_max(float2(area.x - kept.x, area.y - kept.y), lo)
    return simd_clamp(origin, lo, hi)
  }

  /// The title of the first group's shown panel in `node`: what a float is called.
  private static func shownTitle(in node: DockNode, _ layout: DockLayout) -> String {
    switch node {
    case .tabs(let tabs):
      guard let shown = tabs.shown else { return "" }
      return layout.panels[shown]?.title ?? shown
    case .split(let split):
      guard let first = split.children.first else { return "" }
      return shownTitle(in: first, layout)
    }
  }

  /// One float over the docked content: a card on floating glass at its frame, its tree inside,
  /// and under the tree's tabs a handle to drag it by. A drag is drawn by an offset; the layout is
  /// written once, on release.
  private func dockFloat(
    _ float: DockFloat, areaSize: float2, layout: inout DockLayout, walk: inout DockWalk, panel: (String) -> Void
  ) {
    let metrics = ImmediateDockMetrics.self
    let theme = self.theme
    let frame = float.frame
    let size = frame.size
    let floatKey = self.id(UInt64(truncatingIfNeeded: float.id.hashValue) &+ 0xF10A7)
    let handleID = IDHash.hash(0xF10, seed: floatKey)
    let move = self.interact(handleID)
    var delta = float2.zero
    if move.dragging {
      delta = move.dragTranslation
      self.wantsFrame = true
    }
    if move.dragEnded {
      let origin = Self.clampedOrigin(frame.origin + move.dragTranslation, size: size, area: areaSize)
      layout.setFrame(DockRect(origin: origin, size: size), ofFloat: float.id)
      walk.changed = true
      delta = origin - frame.origin
    }
    let position = frame.origin + delta

    // A float the pointer is over hides the docked groups under it from a dragged tab.
    if walk.phase == 2 {
      let rel = self.pointer - walk.areaOrigin - position
      if rel.x >= 0, rel.y >= 0, rel.x < size.x, rel.y < size.y { walk.targetGroup = nil }
    }

    let title = Self.shownTitle(in: float.node, layout)
    let shadow = theme.shadows.float
    let slot = self.interactions.slot(for: floatKey, frame: self.frame)
    let meta = self.nodes.metas.append(NodeMeta(label: "Floating \(title)", role: .group))
    self.open(
      .zstack, Style().frame(width: size.x, height: size.y).offset(x: position.x, y: position.y), id: floatKey,
      align: float2(0, 0), flags: .interactive, interact: slot, meta: meta)
    // The card alone casts the shadow: under the content it would be one for every glyph.
    self.append(
      .shape,
      Style().frame(width: size.x, height: size.y).glass(.floatingPanel).cornerRadius(metrics.floatRadius)
        .border(.separator, width: 0.5).shadow(color: .shadow, radius: shadow.radius, y: shadow.y))
    self.open(.zstack, Style().frame(width: size.x, height: size.y).clipped(), align: float2(0, 0))

    // Several groups: a grip strip on top to take hold of; one group: its tab bar is the handle.
    var grip: Float = 0
    if case .split = float.node { grip = min(metrics.gripHeight, size.y) }
    let handleHeight = grip > 0 ? grip : min(metrics.barHeight, size.y)
    let handleMeta = self.nodes.metas.append(NodeMeta(label: "Move \(title)", role: .button))
    self.open(
      .zstack, Style().frame(width: size.x, height: handleHeight), id: handleID, align: float2(0.5, 0.5),
      flags: .interactive, interact: move.slot, meta: handleMeta)
    if grip > 0 {
      // `DockFloatFill`: three dots in the middle of the strip.
      self.open(.hstack, Style().spacing(3), align: float2(0.5, 0.5))
      let dot = float4.secondaryLabel.withAlpha(0.7)
      for _ in 0..<3 { self.append(.shape, Style().frame(width: 3, height: 3).background(dot).cornerRadius(1.5)) }
      self.close()
    }
    self.close()

    self.open(.zstack, Style().frame(width: size.x, height: max(size.y - grip, 0)).offset(y: grip), align: float2(0, 0))
    walk.inFloat = true
    self.dockNode(
      float.node, origin: position + float2(0, grip), size: float2(size.x, max(size.y - grip, 0)),
      layout: &layout, walk: &walk, panel: panel)
    walk.inFloat = false
    self.close()
    self.close()
    self.close()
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
      self.icon(.xmark, size: 8, color: .secondaryLabel)
    }
    self.close()
    self.close()
  }
}

extension DockZone {
  /// A small number for an id.
  fileprivate var markerIndex: Int {
    switch self {
    case .center: 0
    case .left: 1
    case .right: 2
    case .top: 3
    case .bottom: 4
    }
  }
}

extension DockLayout {
  /// `count` equal fractions, for a split whose own are missing.
  fileprivate static func equalFractions(_ count: Int) -> [Float] {
    count == 0 ? [] : [Float](repeating: 1 / Float(count), count: count)
  }
}

/// A dock layout an app shares between its window and the windows its torn-out panels open in:
/// a reference, so a detached host's window (whose content runs later, in its own frames) reads
/// and writes the same layout.
public final class DockStore: @unchecked Sendable {
  public var layout: DockLayout
  public init(_ layout: DockLayout) { self.layout = layout }
}

extension ImmediateContext {
  /// Shows every detached host of `store.layout` (a panel dragged out of a `dockArea`) in a
  /// floating, resizable window of its own, running a `dockArea` for that host there with
  /// `panel`. Closing such a window docks its panels back along `home`'s trailing edge. Record it
  /// once per window that hosts the dock, after the `dockArea`.
  ///
  ///     ui.dockArea("dock", layout: &store.layout, host: "main") { panel(ui, $0) }
  ///     ui.dockWindows(store, home: "main", panel: { ui, id in panel(ui, id) })
  public func dockWindows(_ store: DockStore, home: String, panel: @escaping @Sendable (ImmediateContext, String) -> Void) {
    for h in store.layout.hosts where h.isDetached {
      let hostID = h.id
      self.id(hostID) {
        self.presentInWindow(
          "dock window", kind: .sheet, isPresented: true, style: PresentationWindowStyle.floating.resizable(),
          title: (h.root?.panels.first).flatMap { store.layout.panels[$0]?.title } ?? hostID,
          onDismiss: {
            if store.layout.move(.host(hostID), to: .hostEdge(home, .right)) != nil { store.layout.normalize() }
          },
          content: { ui in
            _ = ui.dockArea("detached", layout: &store.layout, host: hostID, .fill()) { panel(ui, $0) }
          }
        )
      }
    }
  }
}
