import MetalGraphicsCore
import simd

/// Sizes of the form controls, each the retained library's constant of the same name (the file
/// it comes from in `RetainedModeUI/Form`), so an immediate control is as big as the retained one.
enum ControlMetrics {
  /// retained `FormMetrics.labelSpacing`: between a control's label and the control.
  static let labelSpacing: Float = 12
  /// `ToggleSize.regular`'s track and `ToggleSwitch.knobInset`.
  static let switchSize = float2(38, 22)
  /// `ToggleSize.small`'s track.
  static let smallSwitchSize = float2(30, 18)
  static let switchInset: Float = 2
  /// `ToggleChipMetrics.inset` and `.shape`'s radius.
  static let chipPadding = float2(8, 3)
  static let chipRadius: Float = 5
  /// A checkbox's box: the macOS control's size (the retained library has no checkbox).
  static let checkboxSize: Float = 16
  /// `SliderTrack.height`, `.thickness`, `.knob`, `.minWidth`.
  static let sliderHeight: Float = 20
  static let sliderThickness: Float = 4
  static let sliderKnob: Float = 18
  static let sliderMinWidth: Float = 60
  /// `ProgressView.height`.
  static let progressHeight: Float = 6
  /// `StepperGlyph.size`, and the 6 point radius of the fill around the keys.
  static let stepperKey = float2(24, 22)
  static let stepperRadius: Float = 6
  static let stepperKeyRadius: Float = 5
  /// The segmented bar's radius, a segment's radius and padding (`Picker.swift`).
  static let segmentedRadius: Float = 7
  static let segmentRadius: Float = 5
  static let segmentPadding = float2(12, 3)
  /// `FormMetrics.disabledOpacity` is applied by drawing for a `.disabled()` node; a stepper key
  /// at the end of its range dims by the same amount.
  static let blockedOpacity: Float = 0.4
  /// A row's least height, `FormMetrics.rowMinHeight`.
  static let rowMinHeight: Float = 22
  /// The bar's travel for an indeterminate progress, as a share of its width.
  static let indeterminateShare: Float = 0.3
}

/// How a `toggle` looks.
public enum ToggleStyle: Sendable {
  /// A capsule track and a sliding knob: the retained `Toggle`.
  case `switch`
  /// The same at 30 × 18, for a dense row: the retained `Toggle(size: .small)`.
  case smallSwitch
  /// A box with a check mark, the label after it.
  case checkbox
}

extension ImmediateContext {
  /// `style` growing along x unless it sizes that axis: a row that fills what it is offered.
  @usableFromInline
  static func fillWidth(_ style: Style) -> Style {
    var s = style
    if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s.spec.x.mode = .grow }
    return s
  }

  /// The label a control is found by: its `.help` when it has one, else `label`.
  @inline(__always)
  func automationLabel(_ label: ImText, _ style: Style) -> ImText {
    style.help.isEmpty ? label : style.help
  }

  // MARK: Toggle

  /// A switch (or checkbox) with a label: clicking anywhere on the row, or Space while it is
  /// focused, flips `isOn`. True on the frame it changes. `Toggle`'s immediate counterpart.
  ///
  ///     ui.toggle("Wi-Fi", isOn: &settings.wifi)
  @discardableResult
  public func toggle(_ label: ImText, isOn: inout Bool, style toggleStyle: ToggleStyle = .switch, _ style: Style = .none) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) { state.clicked = true }
    var changed = false
    if state.clicked {
      isOn.toggle()
      changed = true
    }
    // The knob slides as the retained one does (`FormMetrics.interaction`, 0.18 s).
    let t = self.animated(label, to: isOn ? 1 : 0, duration: 0.18, curve: .easeOut)
    let meta = self.nodes.metas.append(NodeMeta(label: self.automationLabel(label, style), role: .toggle, value: isOn ? 1 : 0))
    self.open(.hstack, Self.fillWidth(style), id: id, spacing: ControlMetrics.labelSpacing, flags: .interactive, interact: state.slot, meta: meta)
    switch toggleStyle {
    case .switch, .smallSwitch:
      if !label.isEmpty {
        self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style())
        self.spacer()
      }
      self.drawSwitch(t, size: toggleStyle == .smallSwitch ? ControlMetrics.smallSwitchSize : ControlMetrics.switchSize, focused: focused)
    case .checkbox:
      self.drawCheckbox(isOn, hovered: state.hovered, focused: focused)
      if !label.isEmpty {
        self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style())
        self.spacer()
      }
    }
    self.close()
    return changed
  }

  /// A capsule track that fills with the accent as `t` goes 0 → 1, and a round knob that slides.
  private func drawSwitch(_ t: Float, size: float2, focused: Bool) {
    let inset = ControlMetrics.switchInset
    let diameter = size.y - inset * 2
    self.open(.zstack, Style().frame(width: size.x, height: size.y), align: float2(0, 0.5))
    var track = Self.flexible(Style()).background(.fill).capsule()
    if focused { track = track.border(.focusRing, width: 2) }
    self.append(.shape, track)
    // The accent fades in over the track (a role colour cannot be mixed, an opacity can).
    if t > 0.002 { self.append(.shape, Self.flexible(Style()).background(.accent).opacity(t).capsule()) }
    let x = inset + (size.x - diameter - inset * 2) * t
    // A soft rim under the knob, so it reads on the light track.
    self.append(.shape, Style().frame(width: diameter + 1, height: diameter + 1).offset(x: x - 0.5).background(float4.shadow.withAlpha(0.6)).capsule())
    self.append(.shape, Style().frame(width: diameter, height: diameter).offset(x: x).background(.controlKnob).capsule())
    self.close()
  }

  /// A rounded box: accent with a check mark when on.
  private func drawCheckbox(_ isOn: Bool, hovered: Bool, focused: Bool) {
    let side = ControlMetrics.checkboxSize
    var box = Style().frame(width: side, height: side).cornerRadius(4)
    if isOn {
      box = box.background(.accent).border(focused ? .focusRing : .accent, width: focused ? 2 : 1)
    } else {
      box = box.background(.controlBackground).border(focused ? .focusRing : (hovered ? .accent : .border), width: focused ? 2 : 1)
    }
    self.open(.zstack, box)
    if isOn { self.icon(.checkmark, size: side * 0.7, color: .accentForeground) }
    self.close()
  }

  // MARK: Toggle chip

  /// A small on/off chip, as a find bar's Aa, Word and .*: on, it sits on the selection colour.
  /// True on the frame it flips. `ToggleChip`'s immediate counterpart.
  ///
  ///     ui.toggleChip("Aa", isOn: &caseSensitive)
  @discardableResult
  public func toggleChip(_ title: ImText, isOn: inout Bool, _ style: Style = .none) -> Bool {
    let id = self.id(title)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) || self.takeKey(.return) { state.clicked = true }
    var changed = false
    if state.clicked {
      isOn.toggle()
      changed = true
    }
    var s = Style()
      .padding(horizontal: ControlMetrics.chipPadding.x, vertical: ControlMetrics.chipPadding.y)
      .cornerRadius(ControlMetrics.chipRadius)
    if isOn {
      s = s.background(.selection)
    } else if state.pressed {
      s = s.background(.fillPressed)
    } else if state.hovered {
      s = s.background(.fillHover)
    }
    if focused { s = s.border(.accent, width: 1.5) }
    s.spec.offset = style.spec.offset
    s.spec.x = style.spec.x
    s.spec.y = style.spec.y
    s.flags = style.flags
    let meta = self.nodes.metas.append(NodeMeta(label: self.automationLabel(title, style), role: .toggle, value: isOn ? 1 : 0))
    self.open(.zstack, s, id: id, flags: .interactive, interact: state.slot, meta: meta)
    self.appendText(title, role: .callout, color: .label, lineLimit: 1, style: Style())
    self.close()
    return changed
  }

  // MARK: Slider

  /// A value picked along a track: a press jumps the knob to the pointer, a drag follows it,
  /// and Left and Right step it while focused (`step`, or a hundredth of the range). Snaps to
  /// `step`. Fills the width it is offered unless the style gives one. True on the frame the
  /// value changes. `Slider`'s immediate counterpart.
  ///
  ///     ui.slider("Volume", value: &volume, in: 0...1)
  @discardableResult
  public func slider(_ label: ImText, value: inout Float, in range: ClosedRange<Float>, step: Float? = nil, _ style: Style = .none) -> Bool {
    let id = self.id(label)
    let trackID = self.id(id &+ 0x51D3)
    let disabled = style.flags.contains(.disabled)
    let row = self.interact(id, disabled: disabled)
    let track = self.interact(trackID, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: row.pressed || track.pressed)
    let lo = range.lowerBound, hi = range.upperBound
    let knob = ControlMetrics.sliderKnob
    let rect = self.interactions.values[track.slot].rect
    var new = value
    if track.pressed, hi > lo, rect.z > knob {
      let t = min(max((self.pointer.x - rect.x - knob * 0.5) / (rect.z - knob), 0), 1)
      new = Self.snap(lo + t * (hi - lo), lo: lo, hi: hi, step: step)
    }
    if focused {
      let delta = step ?? (hi - lo) / 100
      while self.takeKey(.leftArrow) { new = Self.snap(new - delta, lo: lo, hi: hi, step: step) }
      while self.takeKey(.rightArrow) { new = Self.snap(new + delta, lo: lo, hi: hi, step: step) }
    }
    let changed = new != value
    if changed { value = new }

    let span = hi - lo
    let t = span > 0 ? min(max((value - lo) / span, 0), 1) : 0
    // Where the knob goes depends on the track's width, known from last frame.
    if rect.z <= 0 { self.wantsFrame = true }
    let width = max(rect.z, ControlMetrics.sliderMinWidth)

    let meta = self.nodes.metas.append(NodeMeta(label: self.automationLabel(label, style), role: .slider, value: value))
    self.open(.hstack, Self.fillWidth(style), id: id, spacing: ControlMetrics.labelSpacing, flags: .interactive, interact: row.slot, meta: meta)
    if !label.isEmpty { self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style()) }
    var ts = Style().frame(height: ControlMetrics.sliderHeight)
    ts.spec.x.mode = .grow
    ts.spec.x.min = ControlMetrics.sliderMinWidth
    if disabled { ts.flags.insert(.disabled) }
    self.open(.zstack, ts, id: trackID, align: float2(0, 0.5), flags: .interactive, interact: track.slot)
    let thickness = ControlMetrics.sliderThickness
    self.append(.shape, Self.flexible(Style().frame(height: thickness)).background(.fill).capsule())
    let knobX = (width - knob) * t
    if knobX + knob * 0.5 > 0.5 {
      self.append(.shape, Style().frame(width: knobX + knob * 0.5, height: thickness).background(.accent).capsule())
    }
    self.append(.shape, Style().frame(width: knob + 1, height: knob + 1).offset(x: knobX - 0.5).background(float4.shadow.withAlpha(0.8)).capsule())
    var knobStyle = Style().frame(width: knob, height: knob).offset(x: knobX).background(.controlKnob).capsule()
    if focused { knobStyle = knobStyle.border(.accent, width: 1.5) }
    self.append(.shape, knobStyle)
    self.close()
    self.close()
    return changed
  }

  /// `value` snapped to `step` from `lo`, and kept in `lo...hi`.
  @usableFromInline
  static func snap(_ value: Float, lo: Float, hi: Float, step: Float?) -> Float {
    var v = value
    if let step, step > 0 { v = lo + ((v - lo) / step).rounded() * step }
    return min(max(v, lo), hi)
  }

  // MARK: Stepper

  /// A label, the value, and − and + keys that step it by `step` within `range`; Up and Down do
  /// the same while it is focused. A key dims at its end of the range. `showsValue: false` leaves
  /// the value text out, for a label that carries it ("Lives: 3"), as the retained `Stepper`
  /// does. True on the frame the value changes. `Stepper`'s immediate counterpart.
  ///
  ///     ui.stepper("Lives", value: &lives, in: 1...9)
  ///     ui.stepper("Lives: \(lives)", value: &lives, in: 1...9, showsValue: false, id: "Lives")
  ///
  /// `id` names it when the label changes with the value, so its focus and pressed state stay
  /// (by default the label is its id).
  @discardableResult
  public func stepper(
    _ label: ImText, value: inout Int, in range: ClosedRange<Int>, step: Int = 1, showsValue: Bool = true,
    id key: ImText? = nil, _ style: Style = .none
  ) -> Bool {
    let id = self.id(key ?? label)
    let disabled = style.flags.contains(.disabled)
    let row = self.interact(id, disabled: disabled)
    let decID = self.id(id &+ 1), incID = self.id(id &+ 2)
    let dec = self.interact(decID, disabled: disabled)
    let inc = self.interact(incID, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: row.pressed || dec.pressed || inc.pressed)
    var direction = 0
    if dec.clicked { direction -= 1 }
    if inc.clicked { direction += 1 }
    if focused {
      while self.takeKey(.downArrow) { direction -= 1 }
      while self.takeKey(.upArrow) { direction += 1 }
    }
    let new = min(max(value + direction * step, range.lowerBound), range.upperBound)
    let changed = direction != 0 && new != value
    if changed { value = new }

    let meta = self.nodes.metas.append(NodeMeta(label: self.automationLabel(label, style), role: .group, value: Float(value)))
    self.open(.hstack, Self.fillWidth(style), id: id, spacing: ControlMetrics.labelSpacing, flags: .interactive, interact: row.slot, meta: meta)
    if !label.isEmpty { self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style()) }
    self.spacer()
    if showsValue { self.appendText("\(value)", role: .body, color: .secondaryLabel, lineLimit: 1, style: Style()) }
    var keys = Style().padding(1).spacing(1).background(.fill).cornerRadius(ControlMetrics.stepperRadius)
    if focused { keys = keys.border(.accent, width: 1.5) }
    self.open(.hstack, keys)
    self.stepperKey(decID, dec, plus: false, blocked: value <= range.lowerBound, disabled: disabled, label: "Decrement")
    self.stepperKey(incID, inc, plus: true, blocked: value >= range.upperBound, disabled: disabled, label: "Increment")
    self.close()
    self.close()
    return changed
  }

  /// One key of a stepper: a button with a − or a + drawn from two bars.
  private func stepperKey(_ id: UInt64, _ state: Interaction, plus: Bool, blocked: Bool, disabled: Bool, label: ImText) {
    let r = ControlMetrics.stepperKeyRadius
    var s = Style()
      .frame(width: ControlMetrics.stepperKey.x, height: ControlMetrics.stepperKey.y)
      .background(state.pressed ? .fillPressed : .controlButton)
    // Rounded at the outside corners only (top left, top right, bottom right, bottom left).
    s.paint.radii = plus ? float4(0, r, r, 0) : float4(r, 0, 0, r)
    if disabled { s.flags.insert(.disabled) }
    let meta = self.nodes.metas.append(NodeMeta(label: label, role: .button))
    self.open(.zstack, s, id: id, flags: .interactive, interact: state.slot, meta: meta)
    let opacity: Float = blocked ? ControlMetrics.blockedOpacity : 1
    self.append(.shape, Style().frame(width: 8, height: 1.5).background(.label).cornerRadius(0.75).opacity(opacity))
    if plus { self.append(.shape, Style().frame(width: 1.5, height: 8).background(.label).cornerRadius(0.75).opacity(opacity)) }
    self.close()
  }

  // MARK: Segmented

  /// A bar of `count` segments, one selected, titled by `title(i)`: a click, or Left and Right
  /// while focused, moves `selection`. True on the frame it changes. A `Picker` in the segmented
  /// style, immediate.
  ///
  ///     ui.segmented("Mode", selection: &mode, count: 3) { $0 == 0 ? "Day" : $0 == 1 ? "Week" : "Month" }
  @discardableResult
  public func segmented(_ label: ImText, selection: inout Int, count: Int, _ style: Style = .none, title: (Int) -> ImText) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    let row = self.interact(id, disabled: disabled)
    var pressedAny = row.pressed
    var chosen = selection
    // The segments' interactions, from the pool: their ids are the row's plus the index.
    var i = 0
    while i < count {
      let segment = self.interact(self.id(id &+ 1 &+ UInt64(i)), disabled: disabled)
      if segment.pressed { pressedAny = true }
      if segment.clicked { chosen = i }
      i += 1
    }
    let focused = !disabled && self.focusable(id, take: pressedAny)
    if focused, count > 0 {
      while self.takeKey(.leftArrow) { chosen = max(chosen - 1, 0) }
      while self.takeKey(.rightArrow) { chosen = min(chosen + 1, count - 1) }
    }
    let changed = chosen != selection
    if changed { selection = chosen }

    let meta = self.nodes.metas.append(NodeMeta(label: self.automationLabel(label, style), role: .group, value: Float(selection)))
    self.open(.hstack, Self.fillWidth(style), id: id, spacing: ControlMetrics.labelSpacing, flags: .interactive, interact: row.slot, meta: meta)
    if !label.isEmpty { self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style()) }
    self.spacer()
    var bar = Style().padding(2).spacing(2).background(.fill).cornerRadius(ControlMetrics.segmentedRadius)
    if focused { bar = bar.border(.accent, width: 1.5) }
    self.open(.hstack, bar)
    i = 0
    while i < count {
      let segmentID = self.id(id &+ 1 &+ UInt64(i))
      let slot = self.interactions.slot(for: segmentID, frame: self.frame)
      let selected = i == selection
      var s = Style()
        .padding(horizontal: ControlMetrics.segmentPadding.x, vertical: ControlMetrics.segmentPadding.y)
        .cornerRadius(ControlMetrics.segmentRadius)
      if selected {
        // The retained segment has a soft rim under its white face.
        s = s.background(.segmentSelected).border(float4.shadow.withAlpha(0.5), width: 0.5)
      } else if self.activeID == segmentID, !disabled {
        s = s.background(.fillPressed)
      }
      if disabled { s.flags.insert(.disabled) }
      let text = title(i)
      let segmentMeta = self.nodes.metas.append(NodeMeta(label: text, role: .tab))
      self.open(.zstack, s, id: segmentID, flags: selected ? [.interactive, .selected] : .interactive, interact: slot, meta: segmentMeta)
      self.appendText(text, role: .body, color: .label, lineLimit: 1, style: Style())
      self.close()
      i += 1
    }
    self.close()
    self.close()
    return changed
  }

  // MARK: Progress

  /// A bar filled to `value` (0...1), or, with nil, a stretch sliding across it forever. Fills
  /// the width it is offered (at least `ControlMetrics.sliderMinWidth`) unless the style gives
  /// one. `ProgressView`'s immediate counterpart.
  ///
  ///     ui.progress(Float(done) / Float(total))
  public func progress(_ value: Float?, _ style: Style = .none) {
    // Not interactive, but it keeps its last rect in the interaction pool: the fill's width.
    self.flushMemoBatch()
    let id = self.id(UInt64(self.nodes.count) | 1 << 62)
    let slot = self.interactions.slot(for: id, frame: self.frame)
    let rect = self.interactions.values[slot].rect
    if rect.z <= 0 { self.wantsFrame = true }
    let width = max(rect.z, 1)
    var s = style.frame(height: ControlMetrics.progressHeight).background(.fill).cornerRadius(ControlMetrics.progressHeight * 0.5).clipped()
    s = Self.fillWidth(s)
    if s.spec.x.mode == .grow, s.spec.x.min == 0 { s.spec.x.min = ControlMetrics.sliderMinWidth }
    let meta = self.nodes.metas.append(NodeMeta(label: self.automationLabel("Progress", style), role: .other, value: value ?? .nan))
    self.open(.zstack, s, id: id, align: float2(0, 0.5), interact: slot, meta: meta)
    let radius = ControlMetrics.progressHeight * 0.5
    if let value {
      let w = width * min(max(value, 0), 1)
      if w > 0.5 { self.append(.shape, Style().frame(width: w, height: ControlMetrics.progressHeight).background(.accent).cornerRadius(radius)) }
    } else {
      let bar = width * ControlMetrics.indeterminateShare
      let t = self.repeating(period: 1.4, autoreverses: false, curve: .easeInOut)
      self.append(.shape, Style().frame(width: bar, height: ControlMetrics.progressHeight).offset(x: -bar + (width + bar) * t).background(.accent).cornerRadius(radius))
    }
    self.close()
  }

  // MARK: Disclosure

  /// A header that shows or hides what is under it: a click, Space or Return flips it, and the
  /// content is recorded only while expanded. The state is kept by the label. True while
  /// expanded. `DisclosureGroup`'s immediate counterpart.
  ///
  ///     if ui.disclosure("Advanced") { ui.toggle("Verbose", isOn: &verbose) }
  @discardableResult
  public func disclosure(_ label: ImText, _ style: Style = .none, content: () -> Void) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) || self.takeKey(.return) { state.clicked = true }
    let slot = self.toggles.slot(for: id, frame: self.frame)
    if state.clicked {
      self.toggles.values[slot].toggle()
      self.wantsFrame = true
    }
    let expanded = self.toggles.values[slot]
    self.disclosureView(label, id: id, state: state, focused: focused, expanded: expanded, style, content: content)
    return expanded
  }

  /// A disclosure group whose open state the caller owns: `isExpanded` is flipped on a click (or
  /// Space or Return while focused) and `content` is recorded only while it is true. True on the
  /// frame it was toggled, as a toggle reports a change.
  ///
  ///     if ui.disclosure("Advanced", isExpanded: &open) { save(open) } content: { … }
  @discardableResult
  public func disclosure(_ label: ImText, isExpanded: inout Bool, _ style: Style = .none, content: () -> Void) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) || self.takeKey(.return) { state.clicked = true }
    let toggled = state.clicked
    if toggled {
      isExpanded.toggle()
      self.wantsFrame = true
    }
    self.disclosureView(label, id: id, state: state, focused: focused, expanded: isExpanded, style, content: content)
    return toggled
  }

  /// The header and, while `expanded`, the content of a disclosure group.
  private func disclosureView(
    _ label: ImText, id: UInt64, state: Interaction, focused: Bool, expanded: Bool, _ style: Style, content: () -> Void
  ) {
    let disabled = style.flags.contains(.disabled)
    self.open(.vstack, Self.fillWidth(style), align: float2(0, 0))
    var header = Style().frame(minHeight: ControlMetrics.rowMinHeight).frame(maxWidth: .infinity)
    if focused { header = header.border(.accent, width: 1.5).cornerRadius(ControlMetrics.segmentRadius) }
    if disabled { header.flags.insert(.disabled) }
    let meta = self.nodes.metas.append(NodeMeta(label: self.automationLabel(label, style), role: .button, value: expanded ? 1 : 0))
    self.open(.hstack, header, id: id, spacing: ControlMetrics.labelSpacing, flags: .interactive, interact: state.slot, meta: meta)
    self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style())
    self.spacer()
    self.animatedIcon(.chevronRight, active: expanded, color: .secondaryLabel)
    self.close()
    if expanded {
      self.open(.vstack, Style().padding(top: self.theme.spacing.sm).frame(maxWidth: .infinity), align: float2(0, 0))
      content()
      self.close()
    }
    self.close()
  }

  // MARK: Labeled content

  /// A label at the leading edge and `content` at the trailing one: the row shape of every form
  /// control. `LabeledContent`'s immediate counterpart.
  ///
  ///     ui.labeled("Version") { ui.text("1.0", color: .secondaryLabel) }
  public func labeled(_ label: ImText, _ style: Style = .none, content: () -> Void) {
    self.open(.hstack, Self.fillWidth(style), spacing: ControlMetrics.labelSpacing)
    self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style())
    self.spacer()
    self.open(.hstack, Style(), spacing: self.theme.spacing.sm)
    content()
    self.close()
    self.close()
  }
}
