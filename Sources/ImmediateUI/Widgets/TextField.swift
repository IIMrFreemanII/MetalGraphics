import AppKit
import MetalGraphicsCore
import simd

/// What a text field keeps across frames, by id: its caret and selection (UTF-16 offsets in the
/// app's text), the input method's marked range, and how far it has scrolled.
@usableFromInline
struct FieldState: BitwiseCopyable {
  @usableFromInline var caret: Int32 = 0
  @usableFromInline var anchor: Int32 = 0
  /// The marked (composing) range's start, -1 for none, and length.
  @usableFromInline var markedStart: Int32 = -1
  @usableFromInline var markedLength: Int32 = 0
  @usableFromInline var scroll: Float = 0
  /// When the caret last moved or the field took focus: the blink restarts from there.
  @usableFromInline var blinkStart: Double = 0
  @usableFromInline var revision: UInt64 = 0
  /// Whether it held focus last frame: focus gained (a click, Tab) selects all.
  @usableFromInline var hadFocus = false
  @inlinable init() {}
}

extension ImmediateContext {
  /// A single-line text field editing `text`, labelled `label` for automation, showing `prompt`
  /// when empty. Clicking focuses it; typing, input methods (marked text), arrows, Home/End,
  /// Delete, ⌘A/⌘C/⌘X/⌘V and selection with Shift work. Returns true on the frame the text
  /// changes. `TextField`'s immediate counterpart.
  ///
  /// `icon` is a glyph before the text inside the box, in the secondary label colour: a search
  /// field's magnifier.
  ///
  ///     ui.textField("Name", text: &name, prompt: "Your name")
  ///     ui.textField("Search", text: &query, prompt: "Search", icon: .search)
  @discardableResult
  public func textField(
    _ label: ImText, text: inout String, prompt: ImText = .empty, icon: ThemeIcon? = nil, _ style: Style = .none
  ) -> Bool {
    self.fieldBody(label, &text, prompt, icon, secure: false, style)
  }

  /// A text field that shows a bullet for each character, the retained `SecureField`: edited as
  /// `textField` is, but copy and cut do nothing, and automation's value for it is the bullets.
  ///
  ///     ui.secureField("Password", text: &password, prompt: "Password")
  @discardableResult
  public func secureField(_ label: ImText, text: inout String, prompt: ImText = .empty, _ style: Style = .none) -> Bool {
    self.fieldBody(label, &text, prompt, nil, secure: true, style)
  }

  /// One bullet per UTF-16 unit of a secret, so offsets in it are offsets in the text. Written
  /// into the frame's text arena: no allocation.
  private static func bullets(_ count: Int) -> ImText {
    var interpolation = ImText.StringInterpolation(literalCapacity: count * 3, interpolationCount: 0)
    for _ in 0..<count { interpolation.appendLiteral("\u{2022}") }
    return ImText(stringInterpolation: interpolation)
  }

  /// `offset` moved back to the start of the character it falls in, in `text`.
  private static func boundary(_ offset: Int32, in text: String) -> Int32 {
    let ns = text as NSString
    guard offset > 0, Int(offset) < ns.length else { return offset }
    return Int32(ns.rangeOfComposedCharacterSequence(at: Int(offset)).location)
  }

  private func fieldBody(
    _ label: ImText, _ text: inout String, _ prompt: ImText, _ icon: ThemeIcon?, secure: Bool, _ style: Style
  ) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    let state = self.interact(id, disabled: disabled)
    let slot = self.fields.slot(for: id, frame: self.frame)
    var field = self.fields.values[slot]
    let focused = !disabled && self.focusable(id, take: state.pressed)
    let wasFocused = field.hadFocus
    field.hadFocus = focused
    let theme = self.theme
    let role = TextRole.body
    let font = self.fonts.font(role)
    let padding = float2(theme.spacing.sm, theme.spacing.xxs)
    // With an icon: its width and the gap, before the text.
    var iconInset: Float = 0
    var iconSlot: Int32 = -1
    if let icon {
      iconSlot = self.images.slot(for: icon)
      if iconSlot >= 0 { iconInset = self.images.naturals[Int(iconSlot)].x + Self.fieldIconGap }
    }
    var changed = false

    let length = Int32(text.utf16.count)
    field.caret = min(max(field.caret, 0), length)
    field.anchor = min(max(field.anchor, 0), length)
    if focused, !wasFocused {
      // Focused by a click or Tab: everything selected, as a field does on Tab.
      field.anchor = 0
      field.caret = length
      field.blinkStart = self.time
    }

    // What is drawn and measured: the text, or its bullets (built only while focused).
    let shown = focused && secure ? String(repeating: "\u{2022}", count: Int(length)) : text
    if focused {
      // A click inside places the caret where it lands.
      if state.pressed, self.input.leftMouseDown {
        let rect = self.interactions.values[state.slot].rect
        let x = self.pointer.x - rect.x - padding.x - iconInset + field.scroll
        var offset = Self.offset(atX: x, in: shown, font: font)
        if secure { offset = Self.boundary(offset, in: text) }
        field.caret = offset
        if !self.input.shiftPressed { field.anchor = offset }
        field.blinkStart = self.time
      } else if state.pressed, self.input.drag {
        let rect = self.interactions.values[state.slot].rect
        let offset = Self.offset(atX: self.pointer.x - rect.x - padding.x - iconInset + field.scroll, in: shown, font: font)
        field.caret = secure ? Self.boundary(offset, in: text) : offset
      }
      if self.keysAllowed {
        changed = self.applyKeys(&field, &text, secure: secure)
        for action in self.input.textInputs {
          changed = Self.apply(action, &field, &text) || changed
        }
      }
      if changed { field.revision &+= 1 }
    } else if wasFocused {
      field.markedStart = -1
    }

    // Where the caret and selection fall, from the widths of the text before them (shaped only
    // while focused, and cached).
    // (An edit may have changed the text since `shown` was made: measure what is there now.)
    let measured = !secure ? text : (changed ? String(repeating: "\u{2022}", count: text.utf16.count) : shown)
    let caretX = focused ? Self.width(of: measured, upTo: field.caret, font: font) : 0
    let anchorX = focused && field.anchor != field.caret ? Self.width(of: measured, upTo: field.anchor, font: font) : caretX
    let previous = self.interactions.values[state.slot].rect
    let visible = max(previous.z - 2 * padding.x - iconInset, 1)
    if focused {
      if caretX - field.scroll > visible { field.scroll = caretX - visible }
      if caretX - field.scroll < 0 { field.scroll = caretX }
    } else {
      field.scroll = 0
    }
    self.fields.values[slot] = field

    var box = Style()
      .padding(horizontal: padding.x, vertical: padding.y)
      .background(.controlBackground)
      .border(focused ? .accent : .separator, width: focused ? 2 : 1)
      .cornerRadius(theme.radii.md)
      .clipped()
    box.spacing = Self.fieldIconGap
    box.spec.x = style.spec.x.mode == .fit && style.spec.x.max == .infinity && style.spec.x.min == 0
      ? { var a = AxisSpec(); a.mode = .grow; a.min = 120; a.max = .infinity; return a }() : style.spec.x
    if style.spec.y.mode != .fit { box.spec.y = style.spec.y }
    box.spec.offset = style.spec.offset
    box.flags.formUnion(style.flags)
    let fieldText = secure ? Self.bullets(text.utf16.count) : ImText(text)
    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? label : style.help, role: .textField, text: fieldText))
    self.open(iconSlot >= 0 ? .hstack : .zstack, box, id: id, align: float2(0, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    if let icon, iconSlot >= 0 {
      self.icon(icon, color: .secondaryLabel)
      // The text, its selection and caret in a clipped box of their own beside the icon.
      var inner = Style().clipped()
      inner.spec.x.mode = .grow
      inner.spec.x.max = .infinity
      self.open(.zstack, inner, align: float2(0, 0.5))
    }
    if focused, field.anchor != field.caret {
      let lo = min(caretX, anchorX), hi = max(caretX, anchorX)
      // The selection and the caret take the line's height and ask for none: the text alone sets
      // the field's height, so a blink never changes it.
      self.append(.shape, Style().frame(width: hi - lo).fill(.vertical).offset(x: lo - field.scroll).background(.selection))
    }
    if text.isEmpty, !prompt.isEmpty, !focused {
      self.appendText(prompt, role: role, color: .tertiaryLabel, lineLimit: 1, style: Style())
    } else {
      self.appendText(fieldText, role: role, color: .label, lineLimit: 1, style: Style().offset(x: -field.scroll))
    }
    if focused, field.anchor == field.caret {
      // The caret blinks: on for half a second, off for half, from the last move.
      let phase = (self.time - field.blinkStart).truncatingRemainder(dividingBy: 1)
      if phase < 0.5 {
        self.append(.shape, Style().frame(width: 1.5).fill(.vertical).offset(x: caretX - field.scroll).background(.accent))
      }
      self.wake(at: field.blinkStart + ((self.time - field.blinkStart) / 0.5).rounded(.down) * 0.5 + 0.5)
    }
    if iconSlot >= 0 { self.close() }
    self.close()

    if focused {
      let rect = previous
      self.textInput = TextInputSnapshot.field(
        text: measured, caret: Int(field.caret), anchor: Int(field.anchor),
        marked: field.markedStart >= 0 ? NSRange(location: Int(field.markedStart), length: Int(field.markedLength)) : nil,
        caretRect: CGRect(x: CGFloat(rect.x + padding.x + iconInset + caretX - field.scroll), y: CGFloat(rect.y + padding.y), width: 1, height: CGFloat(font.lineHeightApprox)),
        revision: field.revision
      )
    }
    return changed
  }

  /// Applies this frame's key presses to a focused field: their input-method actions when the
  /// view sent some, else the key itself (headless typing, arrows, Delete, the ⌘ shortcuts).
  private func applyKeys(_ field: inout FieldState, _ text: inout String, secure: Bool) -> Bool {
    var changed = false
    let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    for (i, press) in self.input.keyPresses.enumerated() where i < 64 {
      guard press.phase != .up, self.takenKeys & (1 << UInt64(i)) == 0 else { continue }
      let modifiers = press.modifiers.intersection(relevant)
      let shift = modifiers.contains(.shift)
      var taken = true
      if modifiers.contains(.command) {
        switch press.key {
        case "a": field.anchor = 0; field.caret = Int32(text.utf16.count)
        case "c": if !secure { Pasteboard.write(Self.selected(field, text)) }
        case "x":
          // A secure field neither copies nor cuts.
          if !secure {
            Pasteboard.write(Self.selected(field, text))
            changed = Self.replaceSelection(&field, &text, with: "") || changed
          }
        case "v":
          if let paste = press.pasteboard { changed = Self.replaceSelection(&field, &text, with: paste) || changed }
        default: taken = false
        }
      } else if let actions = press.textInput, !actions.isEmpty {
        for action in actions { changed = Self.apply(action, &field, &text) || changed }
      } else {
        switch press.key {
        case .leftArrow: Self.move(&field, by: -1, in: text, extend: shift)
        case .rightArrow: Self.move(&field, by: 1, in: text, extend: shift)
        case .home, .upArrow: field.caret = 0; if !shift { field.anchor = 0 }
        case .end, .downArrow: field.caret = Int32(text.utf16.count); if !shift { field.anchor = field.caret }
        case .delete: changed = Self.delete(&field, &text, forward: false) || changed
        case .deleteForward: changed = Self.delete(&field, &text, forward: true) || changed
        // Left to the field's owner: Tab moves focus, Return submits, Escape cancels.
        case .tab, .escape, .return: taken = false
        default:
          let characters = press.characters.filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && ($0.value < 0xF700 || $0.value > 0xF8FF) } }
          if !characters.isEmpty, !modifiers.contains(.control) {
            changed = Self.replaceSelection(&field, &text, with: String(characters)) || changed
          } else {
            taken = false
          }
        }
      }
      if taken {
        self.takenKeys |= 1 << UInt64(i)
        field.blinkStart = self.time
        self.wantsFrame = true
      }
    }
    return changed
  }

  /// Applies one input-method action.
  private static func apply(_ action: TextInputAction, _ field: inout FieldState, _ text: inout String) -> Bool {
    switch action {
    case let .insert(string, replacement):
      let target = replacement ?? Self.markedOrSelection(field)
      Self.replace(target, with: string, &text)
      field.caret = Int32(target.location + string.utf16.count)
      field.anchor = field.caret
      field.markedStart = -1
      return true
    case let .setMarked(string, selected, replacement):
      let target = replacement ?? Self.markedOrSelection(field)
      Self.replace(target, with: string, &text)
      let count = Int32(string.utf16.count)
      if count == 0 {
        field.markedStart = -1
        field.caret = Int32(target.location)
      } else {
        field.markedStart = Int32(target.location)
        field.markedLength = count
        field.caret = Int32(target.location + min(selected.location + selected.length, Int(count)))
      }
      field.anchor = field.caret
      return true
    case .unmark:
      field.markedStart = -1
      return false
    case .command(let selector):
      switch selector {
      case "deleteBackward:": return Self.delete(&field, &text, forward: false)
      case "deleteForward:": return Self.delete(&field, &text, forward: true)
      case "moveLeft:": Self.move(&field, by: -1, in: text, extend: false)
      case "moveRight:": Self.move(&field, by: 1, in: text, extend: false)
      case "moveLeftAndModifySelection:": Self.move(&field, by: -1, in: text, extend: true)
      case "moveRightAndModifySelection:": Self.move(&field, by: 1, in: text, extend: true)
      case "moveToBeginningOfLine:", "moveToBeginningOfDocument:", "moveUp:": field.caret = 0; field.anchor = 0
      case "moveToEndOfLine:", "moveToEndOfDocument:", "moveDown:": field.caret = Int32(text.utf16.count); field.anchor = field.caret
      case "selectAll:": field.anchor = 0; field.caret = Int32(text.utf16.count)
      default: break
      }
      return false
    }
  }

  private static func markedOrSelection(_ field: FieldState) -> NSRange {
    if field.markedStart >= 0 { return NSRange(location: Int(field.markedStart), length: Int(field.markedLength)) }
    let lo = Int(min(field.caret, field.anchor)), hi = Int(max(field.caret, field.anchor))
    return NSRange(location: lo, length: hi - lo)
  }

  private static func replace(_ range: NSRange, with string: String, _ text: inout String) {
    let ns = text as NSString
    let clamped = NSRange(location: min(range.location, ns.length), length: min(range.length, max(0, ns.length - range.location)))
    text = ns.replacingCharacters(in: clamped, with: string)
  }

  private static func replaceSelection(_ field: inout FieldState, _ text: inout String, with string: String) -> Bool {
    let range = Self.markedOrSelection(field)
    guard range.length > 0 || !string.isEmpty else { return false }
    Self.replace(range, with: string, &text)
    field.caret = Int32(range.location + string.utf16.count)
    field.anchor = field.caret
    field.markedStart = -1
    return true
  }

  private static func delete(_ field: inout FieldState, _ text: inout String, forward: Bool) -> Bool {
    if field.caret != field.anchor { return Self.replaceSelection(&field, &text, with: "") }
    let ns = text as NSString
    let caret = Int(field.caret)
    let range = forward
      ? (caret < ns.length ? ns.rangeOfComposedCharacterSequence(at: caret) : NSRange(location: caret, length: 0))
      : (caret > 0 ? ns.rangeOfComposedCharacterSequence(at: caret - 1) : NSRange(location: 0, length: 0))
    guard range.length > 0 else { return false }
    text = ns.replacingCharacters(in: range, with: "")
    field.caret = Int32(range.location)
    field.anchor = field.caret
    return true
  }

  private static func move(_ field: inout FieldState, by step: Int, in text: String, extend: Bool) {
    let ns = text as NSString
    var caret = Int(field.caret)
    if !extend, field.caret != field.anchor {
      // Collapses the selection to the side moved towards.
      caret = step < 0 ? Int(min(field.caret, field.anchor)) : Int(max(field.caret, field.anchor))
    } else if step < 0, caret > 0 {
      caret = ns.rangeOfComposedCharacterSequence(at: caret - 1).location
    } else if step > 0, caret < ns.length {
      let r = ns.rangeOfComposedCharacterSequence(at: caret)
      caret = r.location + r.length
    }
    field.caret = Int32(caret)
    if !extend { field.anchor = field.caret }
  }

  private static func selected(_ field: FieldState, _ text: String) -> String {
    let lo = Int(min(field.caret, field.anchor)), hi = Int(max(field.caret, field.anchor))
    return (text as NSString).substring(with: NSRange(location: lo, length: hi - lo))
  }

  /// Where a caret after `text`'s first `offset` UTF-16 units goes in `font`. Trailing spaces
  /// count: a laid-out width leaves them out, so a typed space would not move the caret.
  private static func width(of text: String, upTo offset: Int32, font: TextFont) -> Float {
    caretOffset(text, utf16: Int(offset), font: font)
  }

  /// The UTF-16 offset nearest to `x` points into `text`, by bisection over prefix widths.
  private static func offset(atX x: Float, in text: String, font: TextFont) -> Int32 {
    let ns = text as NSString
    guard x > 0, ns.length > 0 else { return 0 }
    var lo = 0, hi = ns.length
    while lo < hi {
      let mid = (lo + hi) / 2
      if Self.width(of: text, upTo: Int32(mid), font: font) < x { lo = mid + 1 } else { hi = mid }
    }
    // The nearer boundary of the character the point is in.
    let after = lo
    let before = max(0, lo - 1)
    let wAfter = Self.width(of: text, upTo: Int32(after), font: font)
    let wBefore = Self.width(of: text, upTo: Int32(before), font: font)
    let chosen = abs(wAfter - x) < abs(x - wBefore) ? after : before
    return Int32(ns.rangeOfComposedCharacterSequence(at: min(chosen, ns.length - 1)).location == chosen || chosen == ns.length ? chosen : before)
  }

  /// Between a field's icon and its text, in points.
  private static var fieldIconGap: Float { 6 }

  /// Asks for a frame at `time` (on the frame clock): a caret's next blink.
  public func wake(at time: Double) {
    if self.nextWake == nil || time < self.nextWake! { self.nextWake = time }
  }
}

extension TextFont {
  /// About one line's height in this font: what a caret and a selection span.
  var lineHeightApprox: Float { self.size * 1.25 }
}

extension TextInputSnapshot {
  /// A single-line field's snapshot: all of its text (fields are short), its selection and
  /// marked range, the caret in the window.
  static func field(text: String, caret: Int, anchor: Int, marked: NSRange?, caretRect: CGRect, revision: UInt64) -> TextInputSnapshot {
    var s = TextInputSnapshot()
    s.isActive = true
    s.text = text
    s.textStart = 0
    s.length = text.utf16.count
    s.selection = NSRange(location: min(caret, anchor), length: abs(caret - anchor))
    s.marked = marked
    s.caretRect = caretRect
    s.revision = revision
    return s
  }
}
