import MetalGraphicsCore
import simd

extension ImmediateContext {
  /// A tree as a flat list of its visible rows: `count` rows, each with its `depth`, whether it
  /// `hasChildren` and `isExpanded`. The caller flattens its tree (skipping what a collapsed row
  /// hides) and keeps the expanded state; the outline indents by depth, draws a disclosure
  /// indicator on rows with children (a click calls `onToggle(row)`), selects a row on click or
  /// with Up and Down, and while focused Left collapses and Right expands the selected row
  /// through `onToggle`. Only the rows in view are recorded. True on the frame the selection
  /// changed. `OutlineGroup` in a `List`, immediate.
  ///
  ///     ui.outline("files", count: rows.count, depth: { rows[$0].depth }, hasChildren: { rows[$0].isFolder },
  ///                isExpanded: { open.contains(rows[$0].path) }, selection: &selected,
  ///                onToggle: { toggle(rows[$0]) }) { i in ui.text(rows[i].name, lineLimit: 1) }
  ///
  /// A row's automation label is "Row N" and its indicator's "Toggle N".
  @discardableResult
  public func outline(
    _ id: ImText, count: Int, depth: (Int) -> Int, hasChildren: (Int) -> Bool, isExpanded: (Int) -> Bool,
    selection: inout Int?, rowHeight: Float = ListMetrics.rowHeight, _ style: Style = .none,
    onToggle: (Int) -> Void, row: (Int) -> Void
  ) -> Bool {
    let key = self.id(id)
    let theme = self.theme
    var changed = false
    let outerMeta = self.nodes.metas.append(NodeMeta(label: id, role: .list))
    self.open(.vstack, Self.flexible(style), id: IDHash.hash(0x0A71, seed: key), align: float2(0, 0), meta: outerMeta)

    let focusKey = IDHash.hash(0x0A72, seed: key)
    let focused = self.focusable(focusKey)
    if focused, count > 0 {
      var next = selection
      if self.takeKey(.downArrow) { next = min(count - 1, (selection ?? -1) + 1) }
      if self.takeKey(.upArrow) { next = max(0, (selection ?? count) - 1) }
      if next != selection {
        selection = next
        changed = true
        self.reveal(key, row: next!, pitch: rowHeight)
      }
      if let current = selection, current < count, hasChildren(current) {
        let expanded = isExpanded(current)
        if expanded, self.takeKey(.leftArrow) { onToggle(current) }
        if !expanded, self.takeKey(.rightArrow) { onToggle(current) }
      }
    }

    self.list(id, count: count, rowHeight: rowHeight, padding: 0) { i in
      let rowID = self.id(0x0A73)
      let state = self.interact(rowID)
      if state.pressed || state.clicked { _ = self.focusable(focusKey, take: true) }
      if state.clicked, selection != i {
        selection = i
        changed = true
        self.wantsFrame = true
      }
      let selected = selection == i
      var rowStyle = Style().clipped().cornerRadius(theme.radii.md)
      rowStyle.spec.x.mode = .grow
      rowStyle.spec.x.max = .infinity
      rowStyle.spec.y.mode = .grow
      rowStyle.spec.y.max = .infinity
      rowStyle.spec.padding.y = ListMetrics.rowPadding + Float(depth(i)) * ListMetrics.indent
      rowStyle.spec.padding.w = ListMetrics.rowPadding
      if selected {
        rowStyle = rowStyle.background(.selection)
        rowStyle.flags.insert(.selected)
      } else if state.hovered {
        rowStyle = rowStyle.background(.hover)
      }
      let meta = self.nodes.metas.append(NodeMeta(label: "Row \(i)", role: .row))
      self.open(.hstack, rowStyle.spacing(theme.spacing.xxs), id: rowID, align: float2(0, 0.5), flags: .interactive, interact: state.slot, meta: meta)
      self.idStack.append(rowID)
      // The disclosure indicator, or room for one so labels line up.
      if hasChildren(i) {
        let toggleID = self.id(0x0A74)
        let toggle = self.interact(toggleID)
        if toggle.clicked {
          onToggle(i)
          self.wantsFrame = true
        }
        let toggleMeta = self.nodes.metas.append(NodeMeta(label: "Toggle \(i)", role: .button, value: isExpanded(i) ? 1 : 0))
        self.open(.zstack, Style().frame(width: ListMetrics.indicatorWidth, height: rowHeight), id: toggleID, align: float2(0.5, 0.5),
                  flags: .interactive, interact: toggle.slot, meta: toggleMeta)
        // The retained chevron turns from pointing right to down; drawn here as a glyph, as `disclosure` does.
        self.appendText(isExpanded(i) ? "▾" : "▸", role: .body, color: .secondaryLabel, lineLimit: 1, style: Style())
        self.close()
      } else {
        self.append(.zstack, Style().frame(width: ListMetrics.indicatorWidth, height: 1))
      }
      // Its own box, so the row's texts stay visible to automation beside the row's label.
      self.open(.zstack, Style().frame(maxWidth: .infinity), align: float2(0, 0.5))
      row(i)
      self.close()
      self.idStack.count -= 1
      self.close()
    }
    self.close()
    return changed
  }
}
