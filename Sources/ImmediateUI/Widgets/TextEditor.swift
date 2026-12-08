import AppKit
import MetalGraphicsCore
import simd

/// A multi-line editor's model and caches, owned by the app: the core's `EditorState` (its
/// `TextDocument`, selection, undo, indentation, pairs), an optional styler (`SwiftStyler`), and
/// what the immediate view keeps between frames — each line's style state from the styler, the
/// spans of the line being drawn, the scroll. Draw it with `ui.textEditor(_:editor:)`.
///
///     let editor = ImmediateTextEditor(text: source, styler: SwiftStyler())
///     …
///     ui.textEditor("Source", editor: editor, .frame(height: 400))
///
/// Used on the thread of the window that draws it, like everything a frame touches; `Sendable`
/// only so a window's frame closure can hold it.
public final class ImmediateTextEditor: TextDocumentListener, @unchecked Sendable {
  public let state: EditorState
  public var document: TextDocument { self.state.document }
  public var styler: (any TextStyler)?
  /// Shows line numbers in a gutter.
  public var showsLineNumbers = true

  /// The styler's state at the start of each line, valid up to `validStates` lines; an edit
  /// invalidates from its line on.
  private var lineStates: [StyleState] = []
  private var validStates = 0
  /// Reused for each line's spans.
  fileprivate var spans: [TextSpan] = []
  /// Edits since creation: what `textEditor` returns `true` for.
  public private(set) var revision: UInt64 = 0

  public init(text: String = "", styler: (any TextStyler)? = nil) {
    self.state = EditorState(document: TextDocument(text))
    self.styler = styler
    self.document.addListener(self)
  }

  public func document(_ document: TextDocument, willApply changes: ChangeSet, origin: EditOrigin) {}

  public func document(_ document: TextDocument, didApply changes: ChangeSet, origin: EditOrigin) {
    self.revision &+= 1
    // States stay valid above the first changed line.
    self.validStates = min(self.validStates, document.line(containing: max(0, changes.firstChangedOffset)))
  }

  /// The spans of `line` in `spans`, styling the lines above it first if they are not yet.
  fileprivate func style(line: Int) {
    self.spans.removeAll(keepingCapacity: true)
    guard let styler = self.styler else { return }
    let document = self.document
    if self.lineStates.count < document.lineCount + 1 {
      self.lineStates.append(contentsOf: repeatElement(StyleState(), count: document.lineCount + 1 - self.lineStates.count))
    }
    while self.validStates < line {
      let l = self.validStates
      let range = document.lineRange(l)
      var scratch = self.spans
      let next = document.withUTF16(in: range) { styler.styleLine($0, state: self.lineStates[l], into: &scratch) }
      self.lineStates[l + 1] = next
      self.validStates += 1
    }
    self.spans.removeAll(keepingCapacity: true)
    let range = document.lineRange(line)
    _ = document.withUTF16(in: range) { styler.styleLine($0, state: self.lineStates[line], into: &self.spans) }
  }
}

extension ChangeSet {
  /// The document offset the first change starts at.
  fileprivate var firstChangedOffset: Int { self.changes.first?.range.lowerBound ?? 0 }
}

/// Vertical moves for `EditorState.perform` in a monospaced, unwrapped editor.
private final class MonospaceQueries: TextLayoutQueries {
  let document: TextDocument
  let advance: Float
  let linesPerPage: Int

  init(document: TextDocument, advance: Float, linesPerPage: Int) {
    self.document = document
    self.advance = advance
    self.linesPerPage = linesPerPage
  }

  func verticalMove(from offset: Int, affinity: TextAffinity, goalX: Float?, lines: Int) -> (offset: Int, affinity: TextAffinity, goalX: Float) {
    let (line, column) = self.document.position(of: offset)
    let x = goalX ?? Float(column) * self.advance
    let target = line + lines
    if target < 0 { return (0, .downstream, x) }
    if target >= self.document.lineCount { return (self.document.length, .downstream, x) }
    let length = self.document.lineRange(target).count
    let col = min(Int((x / self.advance).rounded()), length)
    return (self.document.offset(line: target, column: col), .downstream, x)
  }

  func visualLineBoundary(of offset: Int, affinity: TextAffinity, forward: Bool) -> (offset: Int, affinity: TextAffinity) {
    let line = self.document.line(containing: offset)
    let range = self.document.lineRange(line)
    return (forward ? range.upperBound : range.lowerBound, .downstream)
  }
}

extension ImmediateContext {
  /// A multi-line code editor over `editor`'s `EditorState`: only the lines in view are recorded,
  /// in the theme's mono type with the editor theme's colours (and the styler's, if any), a line
  /// number gutter, the selection, a blinking caret. Typing, input methods, arrows (with ⌥/⌘ and
  /// Shift), Return, Tab, Delete, ⌘A/C/X/V/Z/⇧Z and clicks and drags work, through the editor
  /// state's commands. Returns true on the frame the text changed. `TextEditor` immediate.
  @discardableResult
  public func textEditor(_ label: ImText, editor: ImmediateTextEditor, _ style: Style = .none) -> Bool {
    let id = self.id(label)
    let theme = self.theme
    let colors = theme.editor
    let role = TextRole.mono
    let font = self.fonts.font(role)
    let advance = self.monospaceAdvance(role)
    let lineHeight = (font.lineHeightApprox).rounded(.up)
    let document = editor.document
    let state = editor.state
    let interaction = self.interact(id)
    let focused = self.focusable(id, take: interaction.pressed)
    let revision = editor.revision

    // The gutter fits last frame's line count (as many digits as it has, at least two).
    let digits = Float(max(2, String(document.lineCount).count))
    let gutter = editor.showsLineNumbers ? (digits * advance + 2 * theme.spacing.sm).rounded(.up) : 0
    let inset = float2(theme.spacing.sm, theme.spacing.xxs)

    // The scroll view this editor is, by id: its offset and viewport, as last frame left them.
    let scrollSlot = self.scrolls.slot(for: id, frame: self.frame)
    self.applyScroll(scrollSlot, axis: .vertical)
    let scroll = self.scrolls.values[scrollSlot]
    let viewport = scroll.viewport.y > 0 ? scroll.viewport.y : self.size.y
    let rect = self.interactions.values[interaction.slot].rect

    if focused, self.keysAllowed {
      self.editorKeys(editor, advance: advance, linesPerPage: max(1, Int(viewport / lineHeight) - 1))
      for action in self.input.textInputs { Self.applyEditor(action, state) }
    }
    // A press places the caret; a drag extends the selection; a double click selects a word.
    if interaction.pressed, self.input.leftMouseDown || self.input.drag || self.input.leftMousePressed {
      let p = self.pointer - float2(rect.x + gutter + inset.x, rect.y + inset.y) + float2(0, scroll.offset.y)
      let line = min(max(Int(p.y / lineHeight), 0), max(document.lineCount - 1, 0))
      let column = min(max(Int((p.x / advance).rounded()), 0), document.lineRange(line).count)
      let offset = document.offset(line: line, column: column)
      if self.input.leftMouseDown {
        if self.input.clickCount >= 2 {
          state.setSelection(EditorSelection([.caret(offset)]))
          _ = state.perform(.selectWord, layout: nil)
        } else {
          let anchor = self.input.shiftPressed ? state.selection.primary.anchor : offset
          state.setSelection(EditorSelection([SelectionRange(anchor: anchor, head: offset)]))
        }
      } else if self.input.drag {
        state.setSelection(EditorSelection([SelectionRange(anchor: state.selection.primary.anchor, head: offset)]))
      }
    }

    // After this frame's edits: what the lines are now.
    let lineCount = document.lineCount
    // Keeps the caret in view after it moved by keys.
    let caret = state.selection.primary.head
    let caretLine = document.line(containing: caret)
    if focused, revision != editor.revision || self.takenKeys != 0 {
      let y = Float(caretLine) * lineHeight
      var offset = scroll.offset
      if y < offset.y { offset.y = y }
      if y + lineHeight > offset.y + viewport - 2 * inset.y { offset.y = y + lineHeight - viewport + 2 * inset.y }
      self.scrolls.values[scrollSlot].offset = offset
    }

    let firstLine = max(0, Int(scroll.offset.y / lineHeight) - 1)
    let lastLine = min(lineCount, Int(((scroll.offset.y + viewport) / lineHeight).rounded(.up)) + 1)

    // The box: a clipped scroll view of all lines' height, only the visible ones recorded.
    var box = style.background(colors.background).border(focused ? .accent : .separator, width: focused ? 2 : 1).cornerRadius(theme.radii.md)
    if box.spec.x.mode == .fit, box.spec.x.max == .infinity { box.spec.x.mode = .grow }
    if box.spec.y.mode == .fit, box.spec.y.max == .infinity { box.spec.y.mode = .grow }
    let meta = self.nodes.metas.append(NodeMeta(label: label, role: .textField, text: document.length <= 4096 ? self.arenaText(document, 0..<document.length) : .empty))
    self.open(.scroll, box, id: id, align: float2(0, 0), flags: [.clips, .interactive], payload: scrollSlot, interact: interaction.slot, meta: meta)
    var content = Style().padding(top: inset.y, leading: 0, bottom: inset.y, trailing: inset.x)
    content.spec.x.mode = .grow
    content.spec.x.max = .infinity
    self.open(.vstack, content, align: float2(0, 0))
    if firstLine > 0 { self.append(.spacer, Style().frame(height: Float(firstLine) * lineHeight)) }
    let selection = state.selection.primary
    for line in firstLine..<lastLine {
      let range = document.lineRange(line)
      self.open(.zstack, Style().frame(height: lineHeight).fill(.horizontal), align: float2(0, 0))
      // The current line's band, the selection over this line.
      if focused, line == caretLine, selection.isEmpty, let band = colors.currentLine {
        self.append(.shape, Style().background(band).fill())
      }
      let lo = max(selection.lowerBound, range.lowerBound), hi = min(selection.upperBound, range.upperBound + 1)
      if !selection.isEmpty, lo < hi || (selection.lowerBound <= range.upperBound && selection.upperBound > range.upperBound) {
        let x0 = gutter + inset.x + Float(lo - range.lowerBound) * advance
        let x1 = gutter + inset.x + Float(min(hi, range.upperBound) - range.lowerBound) * advance + (selection.upperBound > range.upperBound ? advance * 0.5 : 0)
        self.append(.shape, Style().frame(width: max(x1 - x0, 1), height: lineHeight).offset(x: x0).background(focused ? colors.selection : colors.inactiveSelection))
      }
      self.open(.hstack, Style().fill(.horizontal), align: float2(0, 0.5))
      if gutter > 0 {
        self.appendText("\(line + 1)", role: role, color: line == caretLine ? colors.gutterCurrentLine : colors.gutterForeground, lineLimit: 1,
                        style: Style().frame(width: gutter, alignment: .trailing).padding(trailing: theme.spacing.sm))
      }
      // A fixed gap (a spacer would take the rest of the line).
      self.append(.shape, Style().frame(width: inset.x, height: 1))
      self.recordLine(editor, line: line, range: range, role: role, colors: colors)
      self.close()
      if focused, line == caretLine, selection.isEmpty {
        let phase = (self.time - self.caretBlinkStart(id, caret)).truncatingRemainder(dividingBy: 1)
        if phase < 0.5 {
          let x = gutter + inset.x + Float(caret - range.lowerBound) * advance
          self.append(.shape, Style().frame(width: 2, height: lineHeight).offset(x: x).background(colors.caret))
        }
        self.wake(at: self.time + 0.5 - phase.truncatingRemainder(dividingBy: 0.5))
      }
      self.close()
    }
    if lastLine < lineCount { self.append(.spacer, Style().frame(height: Float(lineCount - lastLine) * lineHeight)) }
    self.close()
    self.close()

    if focused {
      let range = document.lineRange(caretLine)
      var snapshot = TextInputSnapshot()
      snapshot.isActive = true
      snapshot.text = document.substring(range)
      snapshot.textStart = range.lowerBound
      snapshot.length = document.length
      snapshot.selection = NSRange(location: selection.lowerBound, length: selection.upperBound - selection.lowerBound)
      snapshot.caretRect = CGRect(
        x: CGFloat(rect.x + gutter + inset.x + Float(caret - range.lowerBound) * advance),
        y: CGFloat(rect.y + inset.y + Float(caretLine) * lineHeight - scroll.offset.y), width: 1, height: CGFloat(lineHeight))
      snapshot.revision = editor.revision
      self.textInput = snapshot
    }
    return revision != editor.revision
  }

  /// One line's text: one text node per styled span (or one for the line), each in its colour.
  private func recordLine(_ editor: ImmediateTextEditor, line: Int, range: Range<Int>, role: TextRole, colors: EditorTheme) {
    guard !range.isEmpty else { return }
    editor.style(line: line)
    let spans = editor.spans
    if spans.isEmpty {
      self.appendText(self.arenaText(editor.document, range), role: role, color: colors.foreground, lineLimit: 1, style: Style())
      return
    }
    var cursor = range.lowerBound
    for span in spans {
      let start = range.lowerBound + Int(span.start), end = range.lowerBound + Int(span.end)
      if start > cursor {
        self.appendText(self.arenaText(editor.document, cursor..<start), role: role, color: colors.foreground, lineLimit: 1, style: Style())
      }
      if end > start {
        let color = colors[span.token]?.foreground ?? colors.foreground
        self.appendText(self.arenaText(editor.document, start..<end), role: role, color: color, lineLimit: 1, style: Style())
      }
      cursor = max(cursor, end)
    }
    if cursor < range.upperBound {
      self.appendText(self.arenaText(editor.document, cursor..<range.upperBound), role: role, color: colors.foreground, lineLimit: 1, style: Style())
    }
  }

  /// The UTF-16 text of `range` in `document`, transcoded into the frame's arena: no `String`.
  func arenaText(_ document: TextDocument, _ range: Range<Int>) -> ImText {
    let arena = self.arena
    let start = arena.pointee.count
    document.withUTF16(in: range) { units in
      arena.pointee.append(utf16: units)
    }
    return ImText(pointer: nil, offset: start, length: arena.pointee.count - start)
  }

  /// The width of one character in a monospaced role, measured once through the text cache.
  func monospaceAdvance(_ role: TextRole) -> Float {
    let key = TextCache.key(textHash: 0x30_30_30_30_30_30_30_30, fontKey: self.fonts.key(role), width: .infinity, lineLimit: 1)
    let font = self.fonts.font(role)
    let slot = self.textCache.slot(key, frame: self.frame) {
      layoutText(runs: [TextRunInput(string: "0000000000", style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: 1),
                 maxSize: nil, keepsFirstLine: true)
    }
    return self.textCache.size(slot).x / 10
  }

  /// When the caret last moved, for its blink: kept in an animation slot by editor id.
  private func caretBlinkStart(_ id: UInt64, _ caret: Int) -> Double {
    let slot = self.animations.slot(for: IDHash.hash(0xCA, seed: id), frame: self.frame)
    var s = self.animations.values[slot]
    if !s.started || s.to != Float(caret) {
      s.started = true
      s.to = Float(caret)
      s.start = self.time
    }
    self.animations.values[slot] = s
    return s.start
  }

  /// This frame's keys, as editor commands.
  private func editorKeys(_ editor: ImmediateTextEditor, advance: Float, linesPerPage: Int) {
    let state = editor.state
    let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    var queries: MonospaceQueries?
    func layout() -> MonospaceQueries {
      if let queries { return queries }
      let made = MonospaceQueries(document: editor.document, advance: advance, linesPerPage: linesPerPage)
      queries = made
      return made
    }
    for (i, press) in self.input.keyPresses.enumerated() where i < 64 {
      guard press.phase != .up, self.takenKeys & (1 << UInt64(i)) == 0 else { continue }
      let m = press.modifiers.intersection(relevant)
      let shift = m.contains(.shift)
      var command: EditorCommand?
      if m.contains(.command) {
        switch press.key {
        case "a": command = .selectAll
        case "c": Pasteboard.write(state.selectedText)
        case "x": Pasteboard.write(state.selectedText); command = .cut
        case "v": if let text = press.pasteboard { command = .paste(text) }
        case "z": command = shift ? .redo : .undo
        case .leftArrow: command = .move(.lineBoundary, forward: false, extend: shift)
        case .rightArrow: command = .move(.lineBoundary, forward: true, extend: shift)
        case .upArrow: command = .move(.document, forward: false, extend: shift)
        case .downArrow: command = .move(.document, forward: true, extend: shift)
        case "/": command = .toggleComment
        case "]": command = .indent
        case "[": command = .outdent
        default: continue
        }
      } else if let actions = press.textInput, !actions.isEmpty {
        for action in actions { Self.applyEditor(action, state) }
      } else {
        let word = m.contains(.option)
        switch press.key {
        case .leftArrow: command = .move(word ? .word : .character, forward: false, extend: shift)
        case .rightArrow: command = .move(word ? .word : .character, forward: true, extend: shift)
        case .upArrow: command = .move(.visualLine, forward: false, extend: shift)
        case .downArrow: command = .move(.visualLine, forward: true, extend: shift)
        case .home: command = .move(.lineBoundary, forward: false, extend: shift)
        case .end: command = .move(.lineBoundary, forward: true, extend: shift)
        case .pageUp: command = .move(.page, forward: false, extend: shift)
        case .pageDown: command = .move(.page, forward: true, extend: shift)
        case .return: command = .insertNewline
        case .tab: command = shift ? .insertBacktab : .insertTab
        case .delete: command = .delete(word ? .word : .character, forward: false)
        case .deleteForward: command = .delete(.character, forward: true)
        case .escape: continue
        default:
          let text = press.characters.filter { $0.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && ($0.value < 0xF700 || $0.value > 0xF8FF) } }
          guard !text.isEmpty, !m.contains(.control) else { continue }
          command = .insertText(String(text))
        }
      }
      if let command { _ = state.perform(command, layout: layout()) }
      self.takenKeys |= 1 << UInt64(i)
      self.wantsFrame = true
    }
  }

  /// One input-method action on the editor state.
  private static func applyEditor(_ action: TextInputAction, _ state: EditorState) {
    switch action {
    case let .insert(text, replacement):
      _ = state.commitText(text, replacement: replacement.map { $0.location ..< $0.location + $0.length })
    case let .setMarked(text, selected, replacement):
      _ = state.setMarkedText(text, selected: selected.location ..< selected.location + selected.length,
                              replacement: replacement.map { $0.location ..< $0.location + $0.length })
    case .unmark:
      state.unmarkText()
    case .command(let selector):
      if let command = EditorCommand(selector: selector) { _ = state.perform(command, layout: nil) }
    }
  }
}

extension TextArena {
  /// Appends UTF-16 `units`, transcoded to UTF-8.
  mutating func append(utf16 units: UnsafeBufferPointer<UInt16>) {
    self.bytes.reserve(units.count * 3)
    var iterator = units.makeIterator()
    var decoder = UTF16()
    loop: while true {
      switch decoder.decode(&iterator) {
      case .scalarValue(let scalar):
        let v = scalar.value
        if v < 0x80 {
          self.bytes.base[self.bytes.count] = UInt8(v); self.bytes.count += 1
        } else {
          self.bytes.reserve(4)
          for unit in UTF8.encode(scalar)! { self.bytes.base[self.bytes.count] = unit; self.bytes.count += 1 }
        }
      case .emptyInput: break loop
      case .error:
        // U+FFFD for a lone surrogate.
        self.bytes.reserve(3)
        for unit: UInt8 in [0xEF, 0xBF, 0xBD] { self.bytes.base[self.bytes.count] = unit; self.bytes.count += 1 }
      }
    }
  }
}
