import MetalGraphicsCore
import simd

/// What a menu picker keeps across frames, by id: whether its menu is open and the row the arrow
/// keys (or the pointer) are on.
struct PickerState: BitwiseCopyable {
  var open = false
  var highlight: Int32 = -1
}

/// Sizes of the pop-up button and the menu, the retained `PopupFace`'s and `PickerMark`'s.
enum PickerMetrics {
  /// `PopupFace`: the inset around the title, the accent tile at the trailing edge and its radius.
  static let faceInset = float4(3, 10, 3, 3)  // top, leading, bottom, trailing
  /// `PopupFace` without the arrows: a plain pill.
  static let pillInset = float4(3, 8, 3, 8)
  static let faceRadius: Float = 6
  static let tile: Float = 16
  static let tileRadius: Float = 4
  static let tileGap: Float = 10
  /// A menu row's check column (`PickerMark.checkWidth`) and the menu's least width.
  static let checkWidth: Float = 14
  static let menuMinWidth: Float = 160
}

extension ImmediateContext {
  /// How a `picker` shows its options. `Picker`'s `PickerStyle`, immediate.
  public enum PickerStyle: Sendable {
    /// A button showing the selected option, which opens a menu of them all. The default.
    case menu
    /// Side by side in a segmented bar at the row's trailing edge: `segmented`.
    case segmented
    /// One row each under the label, the selected one checked.
    case inline
  }

  /// One option out of `count`, titled by `title(i)`: `selection` is the index picked. In the
  /// menu style a pop-up button shows the selected title and opens a menu with a check mark on
  /// it (↑ ↓ move, Return picks, Escape closes; Return, Space or an arrow opens it while the
  /// button is focused); `.segmented` is `segmented`, `.inline` a list of rows under the label.
  /// True on the frame the selection changes. `indicator: false` draws the menu style as a plain
  /// pill without the up-down arrows (the retained `.menuIndicator(.hidden)`); an empty `label`
  /// draws no leading text. `Picker`'s immediate counterpart.
  ///
  ///     ui.picker("Level", selection: &level, count: 3) { i in names[i] }
  @discardableResult
  public func picker(
    _ label: ImText, selection: inout Int, count: Int, style pickerStyle: PickerStyle = .menu, indicator: Bool = true,
    _ style: Style = .none, title: (Int) -> ImText
  ) -> Bool {
    switch pickerStyle {
    case .segmented: return self.segmented(label, selection: &selection, count: count, style, title: title)
    case .inline: return self.inlinePicker(label, selection: &selection, count: count, style, title: title)
    case .menu: return self.menuPicker(label, selection: &selection, count: count, indicator, style, title: title)
    }
  }

  // MARK: Menu

  private func menuPicker(
    _ label: ImText, selection: inout Int, count: Int, _ indicator: Bool, _ style: Style, title: (Int) -> ImText
  ) -> Bool {
    let id = self.id(label)
    let faceID = self.id(id &+ 0x4D45)
    let disabled = style.flags.contains(.disabled)
    let face = self.interact(faceID, disabled: disabled)
    let focused = !disabled && self.focusable(faceID, take: face.pressed)
    let slot = self.pickers.slot(for: faceID, frame: self.frame)
    var state = self.pickers.values[slot]
    var chosen = selection
    if face.clicked {
      state.open.toggle()
      state.highlight = Int32(selection)
      self.wantsFrame = true
    } else if focused, !state.open {
      var open = self.takeKey(.return)
      if self.takeKey(.space) { open = true }
      if self.takeKey(.downArrow) { open = true }
      if self.takeKey(.upArrow) { open = true }
      if open {
        state.open = true
        state.highlight = Int32(selection)
      }
    }

    let current = count > 0 ? min(max(selection, 0), count - 1) : -1
    let currentTitle = current >= 0 ? title(current) : ImText.empty
    self.open(.hstack, Self.fillWidth(style), spacing: ControlMetrics.labelSpacing)
    if !label.isEmpty {
      self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style())
      self.spacer()
    }
    // The pop-up button: the title, and the up-down arrows on an accent tile.
    let inset = indicator ? PickerMetrics.faceInset : PickerMetrics.pillInset
    var button = Style()
      .padding(top: inset.x, leading: inset.y, bottom: inset.z, trailing: inset.w)
      .background(face.pressed ? .selection : .controlButton)
      .border(focused ? .focusRing : .border, width: focused ? 2 : 0.5)
      .cornerRadius(PickerMetrics.faceRadius)
    button.spec.offset = style.spec.offset
    button.flags = style.flags
    var buttonMeta = NodeMeta(label: self.automationLabel(label, style), role: .button, value: Float(selection), text: currentTitle)
    buttonMeta.tooltip = !style.help.isEmpty
    let meta = self.nodes.metas.append(buttonMeta)
    self.open(.hstack, button.spacing(PickerMetrics.tileGap), id: faceID, flags: .interactive, interact: face.slot, meta: meta)
    self.appendText(currentTitle, role: .body, color: .label, lineLimit: 1, style: Style())
    if indicator {
      self.open(.zstack, Style().frame(width: PickerMetrics.tile, height: PickerMetrics.tile).background(.accent).cornerRadius(PickerMetrics.tileRadius))
      self.icon(.upDown, size: 10, color: .accentForeground)
      self.close()
    }
    self.close()
    let anchor = self.lastSibling
    if state.open {
      self.pickerMenu(faceID, anchor: anchor, state: &state, selection: selection, count: count, chosen: &chosen, title: title)
    }
    self.close()
    self.pickers.values[slot] = state
    let changed = chosen != selection
    if changed { selection = chosen }
    return changed
  }

  /// The open menu under `anchor`: a row per option, the check on the selection, the highlight on
  /// the row the keys or the pointer are on.
  private func pickerMenu(
    _ faceID: UInt64, anchor: Int32, state: inout PickerState, selection: Int, count: Int, chosen: inout Int, title: (Int) -> ImText
  ) {
    let panelID = IDHash.hash(1, seed: faceID)
    if self.pressedOutside(panelID), self.hoverID != faceID {
      state.open = false
      self.wantsFrame = true
      return
    }
    if self.takeKey(.escape) {
      state.open = false
      return
    }
    guard count > 0 else {
      state.open = false
      return
    }
    var highlight = Int(state.highlight)
    while self.takeKey(.downArrow) { highlight = highlight >= count - 1 ? 0 : highlight + 1 }
    while self.takeKey(.upArrow) { highlight = highlight <= 0 ? count - 1 : highlight - 1 }
    var picked = -1
    var confirm = self.takeKey(.return)
    if self.takeKey(.space) { confirm = true }
    if confirm {
      if highlight >= 0, highlight < count { picked = highlight } else { state.open = false }
    }
    let theme = self.theme
    let surface = Style().glass(.menu).border(.separator).cornerRadius(theme.radii.lg).padding(theme.spacing.xxs)
    self.openOverlay(panelID, anchor: anchor, placement: .below, surface)
    self.open(.vstack, Style().alignment(.leading).frame(minWidth: PickerMetrics.menuMinWidth), align: float2(0, 0))
    let moved = self.input.mouseDelta != .zero
    var i = 0
    while i < count {
      let rowID = self.id(faceID &+ 0x100 &+ UInt64(i))
      let row = self.interact(rowID)
      if row.hovered, moved { highlight = i }
      if row.clicked { picked = i }
      let lit = highlight == i
      var style = Style().padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xxs).cornerRadius(theme.radii.sm)
      style.spec.x.mode = .grow
      style.spec.x.max = .infinity
      if lit { style = style.background(.accent) }
      let text = title(i)
      let meta = self.nodes.metas.append(NodeMeta(label: text, role: .menuItem, value: i == selection ? 1 : 0))
      self.open(.hstack, style.spacing(theme.spacing.sm), id: rowID, align: float2(0, 0.5), flags: .interactive, interact: row.slot, meta: meta)
      let ink: float4 = lit ? .accentForeground : .label
      if i == selection {
        self.icon(.checkmark, size: 12, color: ink, .frame(width: PickerMetrics.checkWidth))
      } else {
        self.append(.shape, Style().frame(width: PickerMetrics.checkWidth, height: 1))
      }
      self.appendText(text, role: .body, color: ink, lineLimit: 1, style: Style())
      self.close()
      i += 1
    }
    self.close()
    self.close()
    state.highlight = Int32(highlight)
    if picked >= 0 {
      chosen = picked
      state.open = false
      self.wantsFrame = true
    }
  }

  // MARK: Inline

  private func inlinePicker(_ label: ImText, selection: inout Int, count: Int, _ style: Style, title: (Int) -> ImText) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    let group = self.interact(id, disabled: disabled)
    var pressedAny = group.pressed
    var chosen = selection
    var i = 0
    while i < count {
      let row = self.interact(self.id(id &+ 1 &+ UInt64(i)), disabled: disabled)
      if row.pressed { pressedAny = true }
      if row.clicked { chosen = i }
      i += 1
    }
    let focused = !disabled && self.focusable(id, take: pressedAny)
    if focused, count > 0 {
      while self.takeKey(.upArrow) { chosen = max(chosen - 1, 0) }
      while self.takeKey(.downArrow) { chosen = min(chosen + 1, count - 1) }
    }
    let changed = chosen != selection
    if changed { selection = chosen }

    let theme = self.theme
    let meta = self.nodes.metas.append(
      NodeMeta(label: self.automationLabel(label, style), role: .group, value: Float(selection))
    )
    var column = Self.fillWidth(style).spacing(theme.spacing.xs)
    if focused { column = column.border(.accent, width: 1.5).cornerRadius(ControlMetrics.segmentRadius) }
    self.open(.vstack, column, id: id, spacing: theme.spacing.xs, align: float2(0, 0), flags: .interactive, interact: group.slot, meta: meta)
    if !label.isEmpty { self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style()) }
    i = 0
    while i < count {
      let rowID = self.id(id &+ 1 &+ UInt64(i))
      let slot = self.interactions.slot(for: rowID, frame: self.frame)
      let selected = i == selection
      let text = title(i)
      let rowMeta = self.nodes.metas.append(NodeMeta(label: text, role: .row))
      var row = Style().padding(horizontal: 0, vertical: 5).spacing(8)
      row.spec.x.mode = .grow
      row.spec.x.max = .infinity
      if disabled { row.flags.insert(.disabled) }
      self.open(.hstack, row, id: rowID, align: float2(0, 0.5), flags: selected ? [.interactive, .selected] : .interactive, interact: slot, meta: rowMeta)
      self.appendText(text, role: .body, color: .label, lineLimit: 1, style: Style())
      self.spacer(minLength: PickerMetrics.checkWidth)
      if selected {
        self.icon(.checkmark, size: 12, color: .accent, .frame(width: PickerMetrics.checkWidth))
      } else {
        self.append(.shape, Style().frame(width: PickerMetrics.checkWidth, height: 1))
      }
      self.close()
      i += 1
    }
    self.close()
    return changed
  }
}
