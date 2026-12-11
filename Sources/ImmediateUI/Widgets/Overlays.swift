import AppKit
import MetalGraphicsCore
import simd

/// What shows over the rest: popovers, menus, context menus, sheets, alerts, tooltips, a find bar.
/// Each is an overlay subtree: left out of its parent's layout, placed against an anchor or the
/// window, drawn after everything else and hit first.
extension ImmediateContext {
  /// Opens an overlay root placed by `placement` against `anchor` (a node index, -1 for `point`),
  /// interactive so presses inside it stay in it, and returns its index.
  @discardableResult
  func openOverlay(_ id: UInt64, anchor: Int32, placement: OverlayPlacement, point: float2 = .zero, modal: Bool = false, _ style: Style) -> Int32 {
    let gap = self.theme.spacing.xs
    let payload = self.nodes.overlays.append(OverlayPayload(anchor: anchor, placement: placement, point: point, gap: gap))
    let slot = self.interactions.slot(for: id, frame: self.frame)
    var flags: NodeFlags = [.overlay, .interactive]
    if modal { flags.insert(.modal) }
    return self.open(.zstack, style, id: id, align: float2(0, 0), flags: flags, payload: payload, interact: slot)
  }

  /// Whether a press this frame landed outside the overlay with `id` (last frame's): what closes
  /// a popover or a menu.
  func pressedOutside(_ id: UInt64) -> Bool {
    (self.input.leftMouseDown || self.input.rightMouseDown) && self.hoverOverlayID != id
  }

  /// The last node recorded in the open container: what an overlay attaches to.
  var lastSibling: Int32 {
    self.flushMemoBatch()
    return self.nodes.lastChild[self.current]
  }

  // MARK: Popover

  /// While `isPresented`, `content` on popover glass beside the widget recorded just before
  /// (below it, or above when there is no room). A press outside it or Escape calls `onDismiss`.
  /// `.popover(isPresented:)` immediate. The state stays the app's: `content` may change it.
  ///
  ///     if ui.button("Info") { showing.toggle() }
  ///     ui.popover("info", isPresented: showing, onDismiss: { showing = false }) { ui.text("Details") }
  public func popover(
    _ id: ImText, isPresented: Bool, placement: OverlayPlacement = .below, _ style: Style = .none,
    onDismiss: () -> Void, content: () -> Void
  ) {
    guard isPresented else { return }
    let key = self.id(id)
    let anchor = self.lastSibling
    // A press on the anchor is its own (it toggles the popover); anywhere else outside closes it.
    if self.pressedOutside(key), self.hoverID != self.anchorID(anchor) {
      onDismiss()
      self.wantsFrame = true
      return
    }
    if self.takeKey(.escape) {
      onDismiss()
      return
    }
    self.openOverlay(key, anchor: anchor, placement: placement, Style())
    self.popoverCard(style, content: content)
    self.close()
  }

  private func anchorID(_ anchor: Int32) -> UInt64 { anchor >= 0 ? self.nodes.id[anchor] : 0 }


  // MARK: Menus

  /// A button titled `title` that opens a menu of the `menuItem`s `content` records, on menu
  /// glass. Choosing an item, a press outside or Escape closes it. `Menu` immediate.
  ///
  ///     ui.menu("Sort") {
  ///       if ui.menuItem("Name", checked: sort == .name) { sort = .name }
  ///     }
  public func menu(_ title: ImText, _ style: Style = .none, content: () -> Void) {
    let id = self.id(title)
    let slot = self.toggles.slot(for: id, frame: self.frame)
    if self.button(title, style) {
      self.toggles.values[slot].toggle()
    }
    var open = self.toggles.values[slot]
    if open {
      self.openMenu(IDHash.hash(1, seed: id), anchor: self.lastSibling, placement: .below, point: .zero, isOpen: &open, content: content)
    } else {
      // Closed, its items still read their shortcuts, and record nothing.
      self.menuClosedPass = true
      content()
      self.menuClosedPass = false
    }
    self.toggles.values[slot] = open
  }

  /// A menu at the pointer when the widget recorded just before is right-clicked (or
  /// Control-clicked): `.contextMenu` immediate. A widget that takes the pointer already (a
  /// button, a row) keeps it, so its own click still reports; any other becomes interactive for
  /// the menu.
  public func contextMenu(_ id: ImText, content: () -> Void) {
    let key = self.id(id)
    let anchor = self.lastSibling
    guard anchor >= 0 else { return }
    let anchorKey: UInt64
    if self.nodes.interact[anchor] >= 0, self.nodes.flags[anchor].contains(.interactive) {
      // Its own id and interaction stay: it reports its clicks as ever.
      anchorKey = self.nodes.id[anchor]
    } else {
      // The anchor takes the pointer: right presses on it open the menu.
      anchorKey = IDHash.hash(2, seed: key)
      let anchorSlot = self.interactions.slot(for: anchorKey, frame: self.frame)
      self.nodes.flags[anchor].insert(.interactive)
      self.nodes.id[anchor] = anchorKey
      self.nodes.interact[anchor] = anchorSlot
    }
    let state = self.toggles.slot(for: key, frame: self.frame)
    let point = self.scrolls.slot(for: key, frame: self.frame)  // the pointer where it opened, kept
    if self.hoverID == anchorKey, self.input.rightMouseDown || (self.input.leftMouseDown && self.input.modifierFlags?.contains(.control) == true) {
      self.toggles.values[state] = true
      self.scrolls.values[point].origin = self.pointer
      self.wantsFrame = true
      return
    }
    var open = self.toggles.values[state]
    if open {
      self.openMenu(IDHash.hash(3, seed: key), anchor: -1, placement: .pointer, point: self.scrolls.values[point].origin, isOpen: &open, content: content)
    }
    self.toggles.values[state] = open
  }

  private func openMenu(
    _ id: UInt64, anchor: Int32, placement: OverlayPlacement, point: float2, isOpen: inout Bool, content: () -> Void
  ) {
    if self.pressedOutside(id), self.hoverID != self.anchorID(anchor) || anchor < 0 {
      isOpen = false
      self.wantsFrame = true
      return
    }
    if self.takeKey(.escape) {
      isOpen = false
      return
    }
    self.openOverlay(id, anchor: anchor, placement: placement, point: point, Style())
    self.menuChosen = false
    self.openMenuCard(Style().frame(minWidth: 160), width: nil)
    content()
    self.closeCard()
    self.close()
    if self.menuChosen {
      isOpen = false
      self.menuChosen = false
      self.wantsFrame = true
    }
  }

  /// An item of a menu: true on the frame it is chosen, which closes the menu. `checked` shows a
  /// check mark; `shortcut` its key, as text ("⌘N"); a `.destructive` `role` draws it in the
  /// destructive colour. `.disabled()` dims it, gives it no hover highlight and never returns true.
  @discardableResult
  public func menuItem(_ title: ImText, checked: Bool = false, shortcut: ImText = .empty, role: ButtonRole? = nil, _ style: Style = .none) -> Bool {
    if self.menuClosedPass { return false }
    let id = self.id(title)
    let disabled = style.flags.contains(.disabled)
    let state = self.interact(id, disabled: disabled)
    let theme = self.theme
    var row = Style().padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xxs).cornerRadius(theme.radii.sm)
    row.spec.x.mode = .grow
    row.spec.x.max = .infinity
    if state.hovered { row = row.background(.accent) }
    row.flags.formUnion(style.flags)
    let meta = self.nodes.metas.append(NodeMeta(label: title, role: .menuItem, value: checked ? 1 : 0))
    self.open(.hstack, row.spacing(theme.spacing.sm), id: id, align: float2(0, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    let ink: float4 = state.hovered ? .accentForeground : (role == .destructive ? .destructive : .label)
    if checked {
      self.icon(.checkmark, size: 12, color: ink, .frame(width: 14))
    } else {
      self.append(.shape, Style().frame(width: 14, height: 1))
    }
    self.appendText(title, role: .body, color: ink, lineLimit: 1, style: Style())
    if !shortcut.isEmpty {
      self.append(.spacer, Style())
      self.appendText(shortcut, role: .body, color: state.hovered ? .accentForeground : .secondaryLabel, lineLimit: 1, style: Style())
    }
    self.close()
    if state.clicked { self.menuChosen = true }
    return state.clicked
  }

  /// An item of a menu with a `Shortcut`: drawn with its keys ("⌘S"), true on the frame it is
  /// chosen or the shortcut is pressed, which closes the menu. While the menu is closed `menu`
  /// still runs its content, and this records nothing and returns whether the shortcut was
  /// pressed: so a menu's shortcuts work with the menu closed. Keep a menu's content to its
  /// items and dividers, as anything else would be recorded when it is closed.
  ///
  ///     ui.menu("File") { if ui.menuItem("Save", shortcut: .init("s", .command)) { save() } }
  @discardableResult
  public func menuItem(_ title: ImText, checked: Bool = false, shortcut: Shortcut, role: ButtonRole? = nil, _ style: Style = .none) -> Bool {
    let disabled = style.flags.contains(.disabled)
    if self.menuClosedPass { return !disabled && self.shortcut(shortcut) }
    var chosen = self.menuItem(title, checked: checked, shortcut: self.shortcutText(shortcut), role: role, style)
    if !chosen, !disabled, self.shortcut(shortcut) {
      chosen = true
      self.menuChosen = true
    }
    return chosen
  }

  /// A line between groups of menu items.
  public func menuDivider() {
    if self.menuClosedPass { return }
    let theme = self.theme
    self.append(.divider, Style().frame(height: 1).frame(maxWidth: .infinity).background(.separator).padding(horizontal: theme.spacing.xs, vertical: theme.spacing.xxs))
  }

  // MARK: Sheets and alerts

  /// While `isPresented`, `content` on a sheet at the window's top over a scrim that blocks the
  /// rest of the window. Escape calls `onDismiss`. `.sheet(isPresented:)` immediate.
  public func sheet(_ id: ImText, isPresented: Bool, _ style: Style = .none, onDismiss: () -> Void, content: () -> Void) {
    guard isPresented else { return }
    if self.takeKey(.escape) {
      onDismiss()
      return
    }
    let key = self.id(id)
    let theme = self.theme
    var scrim = Style().background(.scrim)
    scrim.spec.align = float2(0.5, 0)
    self.openOverlay(key, anchor: -1, placement: .cover, modal: true, scrim.alignment(.top))
    self.openSheetCard(style.offset(y: theme.spacing.xl), padding: theme.spacing.xl, spacing: 10, align: float2(0, 0))
    content()
    self.closeCard()
    self.close()
  }

  /// While `isPresented`, an alert in the middle of the window: `title`, `message`, and the
  /// buttons `actions` records, over a scrim. Escape calls `onDismiss`; a button dismisses it
  /// by changing the app's state itself.
  public func alert(_ title: ImText, message: ImText = .empty, isPresented: Bool, onDismiss: () -> Void, actions: () -> Void) {
    guard isPresented else { return }
    if self.takeKey(.escape) {
      onDismiss()
      return
    }
    let key = self.id(title)
    self.openOverlay(key, anchor: -1, placement: .cover, modal: true, Style().background(.scrim).alignment(.center))
    self.alertCard(title, message: message, layout: .row, actionCount: 0, actions: actions)
    self.close()
  }

  // MARK: Find bar

  /// What a find bar asks for this frame.
  public enum FindAction: Sendable { case next, previous, close }

  /// A find bar: a field for `query`, the match count, previous/next buttons and a close button.
  /// Return finds the next match, ⇧Return the previous, Escape closes. `FindBar` immediate.
  public func findBar(query: inout String, matches: Int, current: Int, _ style: Style = .none) -> FindAction? {
    let theme = self.theme
    var action: FindAction?
    self.open(.hstack, style.padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xxs).spacing(theme.spacing.sm)
      .background(.barTint).border(.separator), align: float2(0, 0.5))
    let fieldID = self.id("Find")
    self.textField("Find", text: &query, prompt: "Find", .frame(width: 200))
    if self.isFocused(fieldID) {
      if self.takeKey(.return, modifiers: .shift) { action = .previous } else if self.takeKey(.return) { action = .next }
    }
    if self.takeKey(.escape) { action = .close }
    self.appendText(matches == 0 ? "No matches" : "\(current + 1) of \(matches)", role: .callout, color: .secondaryLabel, lineLimit: 1, style: Style())
    if self.button("Previous") { action = .previous }
    if self.button("Next") { action = .next }
    self.append(.spacer, Style())
    if self.button("Done") { action = .close }
    self.close()
    return action
  }

  /// The fixed width from which the full find bar keeps the replacement in its one row.
  public static var findBarInlineWidth: Float { 900 }

  /// What the full find bar asks for this frame.
  public enum FindBarAction: Sendable, Equatable { case next, previous, replace, replaceAll, done }

  /// An editor's find bar: the `query` field, the match count ("2 of 8", "No results"), previous
  /// and next, the Aa, Word and .* options, and Done; with `showReplace` the `replacement`
  /// field and Replace / All: in the same row, after a hairline, when the style fixes a width of
  /// `findBarInlineWidth` or more (as the retained bar), else in a second row. Return in the query goes to the next match (⇧Return
  /// the previous), Return in the replacement replaces, Escape is Done. The state stays the
  /// app's: `matchCount` and `current` (0-based) are what it found. `FindBar` immediate.
  ///
  ///     if let action = ui.findBar(query: &q, replacement: &r, matchCount: 8, current: 1,
  ///                                caseSensitive: &c, wholeWord: &w, regex: &x, showReplace: true) { … }
  public func findBar(
    query: inout String, replacement: inout String, matchCount: Int, current: Int,
    caseSensitive: inout Bool, wholeWord: inout Bool, regex: inout Bool, showReplace: Bool, _ style: Style = .none
  ) -> FindBarAction? {
    let theme = self.theme
    var action: FindBarAction?
    // A bar given a width that holds them all has the replacement in its one row, as the retained
    // `FindBar` does: 36 tall at least, a hairline before the replacement and the bar's own under
    // it. Any other (what it is offered is not known here) stacks the replacement under the rest.
    let inline = showReplace && style.spec.x.mode == .fixed && style.spec.x.value >= Self.findBarInlineWidth
    var bar = inline
      ? style.background(.barOverContent)
      : style.padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs).spacing(theme.spacing.xs)
        .background(.barOverContent).border(.separator, width: 0.5)
    if bar.spec.x.mode == .fit, bar.spec.x.max == .infinity { bar.spec.x.mode = .grow }
    self.open(.vstack, bar, align: float2(0, 0))
    let row = Style().spacing(theme.spacing.sm).fill(.horizontal)
    self.open(.hstack, inline ? row.padding(horizontal: theme.spacing.md).frame(minHeight: 36) : row, align: float2(0, 0.5))
    let queryID = self.id("Find")
    self.textField("Find", text: &query, prompt: "Find", icon: inline ? .magnifier : nil, .frame(width: 220))
    if self.isFocused(queryID) {
      if self.takeKey(.return, modifiers: .shift) { action = .previous } else if self.takeKey(.return) { action = .next }
    }
    if matchCount == 0 {
      self.appendText(query.isEmpty ? "" : "No results", role: .footnote, color: .secondaryLabel, lineLimit: 1, style: Style().frame(width: 72, alignment: .leading))
    } else {
      self.appendText("\(current + 1) of \(matchCount)", role: .footnote, color: .secondaryLabel, lineLimit: 1, style: Style().frame(width: 72, alignment: .leading))
    }
    if self.button("‹", .help("Previous")) { action = .previous }
    if self.button("›", .help("Next")) { action = .next }
    self.toggleChip("Aa", isOn: &caseSensitive)
    self.toggleChip("Word", isOn: &wholeWord)
    self.toggleChip(".*", isOn: &regex)
    if inline {
      self.append(.divider, Style().frame(width: 0.5, height: 18).background(.separator))
      let replaceID = self.id("Replace field")
      self.textField("Replace field", text: &replacement, prompt: "Replace", .frame(width: 160))
      if self.isFocused(replaceID), self.takeKey(.return) { action = .replace }
      if self.button("Replace") { action = .replace }
      if self.button("All") { action = .replaceAll }
    }
    self.append(.spacer, Style())
    if self.button("Done") { action = .done }
    self.close()
    if showReplace, !inline {
      self.open(.hstack, Style().spacing(theme.spacing.sm).fill(.horizontal), align: float2(0, 0.5))
      let replaceID = self.id("Replace field")
      self.textField("Replace field", text: &replacement, prompt: "Replace", .frame(width: 220))
      if self.isFocused(replaceID), self.takeKey(.return) { action = .replace }
      if self.button("Replace") { action = .replace }
      if self.button("All") { action = .replaceAll }
      self.close()
    }
    if inline { self.append(.divider, Style().frame(height: 0.5).frame(maxWidth: .infinity).background(.separator)) }
    self.close()
    if self.takeKey(.escape) { action = .done }
    return action
  }

  // MARK: Tooltips

  /// The tooltip for the widget the pointer has rested on 0.6 s, if it has a `.help`: recorded at
  /// the end of the frame, beside the pointer, on tooltip glass.
  func recordTooltip() {
    guard let text = self.tooltipText else { return }
    let due = self.hoverStart + 0.6
    guard self.time >= due else {
      self.wake(at: due)
      return
    }
    self.openOverlay(IDHash.hash(4, seed: 0x7001), anchor: -1, placement: .pointer, point: self.pointer + float2(0, 12), Style())
    // Not hit: the pointer moves over it freely.
    self.nodes.flags[self.current].remove(.interactive)
    self.tooltipCard(ImText(text))
    self.close()
  }
}
