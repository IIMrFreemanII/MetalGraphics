import AppKit
import MetalGraphicsCore
import simd

/// A multi-line editor's model and caches, owned by the app: the core's `EditorState` (its
/// `TextDocument`, selection, undo, indentation, pairs), an optional styler (`SwiftStyler`), and
/// what the immediate view keeps between frames — each line's style state from the styler, the
/// spans of the line being drawn, the scroll, and the visual rows of every line (wrapping and
/// folding share one `VisualLineMap`). Draw it with `ui.textEditor(_:editor:)`.
///
///     let editor = ImmediateTextEditor(text: source, styler: SwiftStyler())
///     editor.softWrap = true
///     editor.foldRanges = [3...9, 12...20]
///     …
///     ui.textEditor("Source", editor: editor, .frame(height: 400))
///
/// Used on the thread of the window that draws it, like everything a frame touches; `Sendable`
/// only so a window's frame closure can hold it.
public final class ImmediateTextEditor: TextDocumentListener, @unchecked Sendable {
  public let state: EditorState
  public var document: TextDocument { self.state.document }
  public var styler: (any TextStyler)? { didSet { self.spansLine = -1 } }
  /// Shows line numbers in a gutter.
  public var showsLineNumbers = true
  /// Wraps long lines at the editor's width (no horizontal scrolling then): a line takes as many
  /// visual rows as its columns need. Arrows, Home/End, clicks and the selection follow rows.
  public var softWrap = false
  /// Whether the text can be changed. When false, typing, input-method text, paste, cut, delete,
  /// indent, comment toggling, undo and redo do nothing; selection, caret movement, copy, select
  /// all, scrolling, find and folding still work, and no caret blinks (the selection still draws).
  public var isEditable = true
  /// Highlights the bracket beside the caret and its partner, in the editor theme's bracket-match
  /// colour. The partner is looked for 20,000 units each way; strings and comments are not skipped.
  public var matchesBrackets = true
  /// Highlights every match of this text in the rows in view, in the editor theme's search-match
  /// colour. Found again only when the query, `searchCaseSensitive` or the document changes.
  public var searchQuery = "" { didSet { if self.searchQuery != oldValue { self.searchStale = true } } }
  /// Whether `searchQuery` matches letter case (ASCII folding otherwise).
  public var searchCaseSensitive = false { didSet { if self.searchCaseSensitive != oldValue { self.searchStale = true } } }
  /// How many matches of `searchQuery` the document has (at most 10,000), as of the last frame
  /// that drew the editor or the last `refreshSearch()`.
  public private(set) var searchMatchCount = 0
  /// Where each match starts, ascending, and the query's length in UTF-16 units.
  private var searchStarts: [Int32] = []
  private var searchLength = 0
  private var searchStale = true
  private var searchRevision: UInt64 = .max
  /// The caret the bracket pair is for (and the revision), and the pair: -1 for none.
  private var bracketCaret = -1
  private var bracketRevision: UInt64 = .max
  private var bracketPair = (-1, -1)
  /// Lines that can fold, set by the app (a styler may provide them later): each a range of
  /// logical line numbers, whose first line shows a chevron in the gutter.
  public var foldRanges: [ClosedRange<Int>] = [] { didSet { self.foldsDirty = true } }
  /// The first lines of the ranges that are folded: they show a "…" and hide the rest of their
  /// range. Changed by `toggleFold`, `fold`, `unfold`, the gutter chevrons and ⌥⌘← / ⌥⌘→.
  public private(set) var collapsed: Set<Int> = []

  /// Finds the matches of `searchQuery` when it, the case option or the document changed since
  /// last time: a linear scan into a reused column. Nothing in a steady frame.
  public func refreshSearch() {
    guard self.searchStale || self.searchRevision != self.revision else { return }
    self.searchStale = false
    self.searchRevision = self.revision
    self.searchStarts.removeAll(keepingCapacity: true)
    let query = self.searchQuery
    let cased = self.searchCaseSensitive
    self.searchLength = query.utf16.count
    let n = self.searchLength
    guard n > 0, n <= self.document.length else {
      self.searchMatchCount = 0
      return
    }
    @inline(__always) func fold(_ u: UInt16) -> UInt16 { !cased && u >= 0x41 && u <= 0x5A ? u + 0x20 : u }
    var needle = [UInt16]()
    needle.reserveCapacity(n)
    for u in query.utf16 { needle.append(fold(u)) }
    let first = needle[0]
    self.document.withUTF16(in: 0..<self.document.length) { units in
      var i = 0
      let last = units.count - n
      while i <= last, self.searchStarts.count < 10_000 {
        if fold(units[i]) == first {
          var k = 1
          while k < n, fold(units[i + k]) == needle[k] { k += 1 }
          if k == n {
            self.searchStarts.append(Int32(i))
            i += n
            continue
          }
        }
        i += 1
      }
    }
    self.searchMatchCount = self.searchStarts.count
  }

  /// Calls `body(start, end)` for each match overlapping `window`, in order.
  fileprivate func forEachMatch(in window: Range<Int>, _ body: (Int, Int) -> Void) {
    let n = self.searchLength
    guard n > 0, !self.searchStarts.isEmpty else { return }
    // The first match that ends after the window's start.
    var lo = 0, hi = self.searchStarts.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if Int(self.searchStarts[mid]) + n > window.lowerBound { hi = mid } else { lo = mid + 1 }
    }
    while lo < self.searchStarts.count, Int(self.searchStarts[lo]) < window.upperBound {
      let start = Int(self.searchStarts[lo])
      body(start, start + n)
      lo += 1
    }
  }

  /// The bracket pair beside the caret (-1, -1 for none), looked for again only when the caret or
  /// the text moved.
  fileprivate func bracketPair(caret: Int) -> (Int, Int) {
    guard self.matchesBrackets else { return (-1, -1) }
    if self.bracketCaret == caret, self.bracketRevision == self.revision { return self.bracketPair }
    self.bracketCaret = caret
    self.bracketRevision = self.revision
    self.bracketPair = (-1, -1)
    let document = self.document
    for candidate in [caret - 1, caret] where candidate >= 0 && candidate < document.length {
      let unit = document.unit(at: candidate)
      let forward: Bool
      let other: UInt16
      switch unit {
      case 0x28: (forward, other) = (true, 0x29)
      case 0x5B: (forward, other) = (true, 0x5D)
      case 0x7B: (forward, other) = (true, 0x7D)
      case 0x29: (forward, other) = (false, 0x28)
      case 0x5D: (forward, other) = (false, 0x5B)
      case 0x7D: (forward, other) = (false, 0x7B)
      default: continue
      }
      var depth = 0
      var position = candidate
      let limit = forward ? min(document.length, candidate + 20_000) : max(0, candidate - 20_000)
      while forward ? position < limit : position >= limit {
        let u = document.unit(at: position)
        if u == unit { depth += 1 } else if u == other { depth -= 1 }
        if depth == 0 {
          self.bracketPair = (candidate, position)
          return self.bracketPair
        }
        position += forward ? 1 : -1
      }
    }
    return self.bracketPair
  }

  /// What the editor knows about one logical line, in a flat column.
  struct LineInfo: BitwiseCopyable {
    /// The wrap width (columns, 0 for none) `wrapRows` was measured at; -1 for not at all.
    var measuredColumns: Int32 = 0
    var wrapRows: Int32 = 1
    /// How many collapsed folds hide it.
    var hidden: Int32 = 0
    /// The last line of the (widest) fold range starting here, -1 for none.
    var foldEnd: Int32 = -1
  }

  /// Visual rows per line: the wrapped height, 0 for a hidden line.
  private(set) var rowMap = VisualLineMap(lineCount: 0)
  private(set) var lineInfo: [LineInfo] = []
  /// The columns per row lines are wrapped at, 0 when not wrapping.
  private(set) var wrapColumns: Int32 = 0
  /// Lines from here on may need measuring; the lazy sweep after a width change or an edit.
  private var measureCursor = 0
  private var foldsDirty = false
  /// How many lines start a fold range.
  private(set) var foldStartCount = 0
  /// The lines an edit covers, in the text before it (set by `willApply`).
  private var editFirst = 0
  private var editLast = 0
  private var editLineCount = 0
  private var editPending = false

  /// The styler's state at the start of each line, valid up to `validStates` lines; an edit
  /// invalidates from its line on.
  private var lineStates: [StyleState] = []
  private var validStates = 0
  /// Reused for each line's spans, and which line (at which revision) they are for.
  fileprivate var spans: [TextSpan] = []
  private var spansLine = -1
  private var spansRevision: UInt64 = 0
  /// Edits since creation: what `textEditor` returns `true` for.
  public private(set) var revision: UInt64 = 0

  public init(text: String = "", styler: (any TextStyler)? = nil) {
    self.state = EditorState(document: TextDocument(text))
    self.styler = styler
    let count = self.state.document.lineCount
    self.lineInfo = [LineInfo](repeating: LineInfo(), count: count)
    self.rowMap = VisualLineMap(lineCount: count)
    self.measureCursor = count
    self.document.addListener(self)
  }

  public func document(_ document: TextDocument, willApply changes: ChangeSet, origin: EditOrigin) {
    self.editPending = false
    guard let first = changes.changes.first, let last = changes.changes.last, self.lineInfo.count == document.lineCount else { return }
    self.syncFolds()
    self.editFirst = document.line(containing: first.range.lowerBound)
    self.editLast = document.line(containing: last.range.upperBound)
    self.editLineCount = document.lineCount
    self.editPending = true
  }

  public func document(_ document: TextDocument, didApply changes: ChangeSet, origin: EditOrigin) {
    self.revision &+= 1
    // States stay valid above the first changed line.
    self.validStates = min(self.validStates, document.line(containing: max(0, changes.firstChangedOffset)))
    guard self.editPending else { return }
    self.editPending = false
    let delta = document.lineCount - self.editLineCount
    let newCount = self.editLast - self.editFirst + 1 + delta
    guard newCount >= 1, self.editLast < self.lineInfo.count else { return }  // `syncStructure` resyncs
    self.adjustFolds(delta: delta)
    if delta == 0 {
      for l in self.editFirst...self.editLast { self.lineInfo[l].measuredColumns = -1 }
    } else {
      self.lineInfo.replaceSubrange(self.editFirst...self.editLast, with: repeatElement(LineInfo(measuredColumns: -1), count: newCount))
      self.rowMap.replaceLines(self.editFirst..<self.editLast + 1, withCount: newCount)
    }
    self.measureCursor = min(self.measureCursor, self.editFirst)
  }

  /// The spans of `line` in `spans`, styling the lines above it first if they are not yet.
  fileprivate func style(line: Int) {
    if self.spansLine == line, self.spansRevision == self.revision { return }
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
    self.spansLine = line
    self.spansRevision = self.revision
  }

  // MARK: Rows

  /// Brings the rows back in step if the document changed some way the listener did not see,
  /// and applies fold changes.
  func syncStructure() {
    let n = self.document.lineCount
    if self.lineInfo.count != n {
      self.lineInfo = [LineInfo](repeating: LineInfo(measuredColumns: -1), count: n)
      self.rowMap = VisualLineMap(lineCount: n)
      self.measureCursor = 0
      self.foldsDirty = true
    }
    self.syncFolds()
  }

  /// Sets the columns per row (0: no wrapping); a change makes every line stale.
  func setWrapColumns(_ columns: Int) {
    let c = Int32(clamping: max(columns, 0))
    guard c != self.wrapColumns else { return }
    self.wrapColumns = c
    self.measureCursor = 0
  }

  private func measure(_ line: Int) {
    let c = Int(self.wrapColumns)
    let length = self.document.lineRange(line).count
    let rows = c <= 0 ? 1 : max(1, (length + c - 1) / c)
    self.lineInfo[line].measuredColumns = self.wrapColumns
    self.lineInfo[line].wrapRows = Int32(rows)
    if self.lineInfo[line].hidden == 0 { self.rowMap.setRows(rows, forLine: line) }
  }

  func ensureMeasured(_ line: Int) {
    if line < self.lineInfo.count, self.lineInfo[line].measuredColumns != self.wrapColumns { self.measure(line) }
  }

  /// Measures the lines from visual `row` on until `rows` rows are covered: what is in view.
  func measureAround(row: Int, rows: Int) {
    guard self.rowMap.totalRows > 0 else { return }
    var l = self.rowMap.line(atRow: row).line
    var covered = 0
    let n = self.lineInfo.count
    while l < n, covered < rows {
      self.ensureMeasured(l)
      if self.lineInfo[l].hidden == 0 { covered += Int(self.lineInfo[l].wrapRows) }
      l += 1
    }
  }

  /// A bounded batch of the lines still stale; true while more remain.
  func measureBackground(budget: Int = 2_000) -> Bool {
    var left = budget
    let n = self.lineInfo.count
    while self.measureCursor < n, left > 0 {
      self.ensureMeasured(self.measureCursor)
      self.measureCursor += 1
      left -= 1
    }
    return self.measureCursor < n
  }

  /// Where `offset` is drawn: its line, which row of the line, and the column in that row.
  func placement(of offset: Int, affinity: TextAffinity) -> (line: Int, row: Int, column: Int) {
    let (line, column) = self.document.position(of: offset)
    let c = Int(self.wrapColumns)
    guard c > 0, line < self.lineInfo.count else { return (line, 0, column) }
    let rows = max(1, Int(self.lineInfo[line].wrapRows))
    var row = min(column / c, rows - 1)
    // The end of a full row, with upstream affinity, is on that row rather than the next.
    if affinity == .upstream, column > 0, column % c == 0, row == column / c { row -= 1 }
    return (line, row, column - row * c)
  }

  // MARK: Folding

  /// The last line of the fold range starting at `line`, -1 for none.
  func foldEnd(ofLine line: Int) -> Int {
    line >= 0 && line < self.lineInfo.count ? Int(self.lineInfo[line].foldEnd) : -1
  }

  /// Rebuilds the fold starts and the hidden lines after `foldRanges` or `collapsed` changed.
  private func syncFolds() {
    guard self.foldsDirty else { return }
    self.foldsDirty = false
    let n = self.lineInfo.count
    for i in 0..<n { self.lineInfo[i].foldEnd = -1 }
    self.foldStartCount = 0
    for r in self.foldRanges {
      let lo = r.lowerBound, hi = r.upperBound
      guard lo >= 0, hi < n, hi > lo else { continue }
      if self.lineInfo[lo].foldEnd < 0 { self.foldStartCount += 1 }
      self.lineInfo[lo].foldEnd = max(self.lineInfo[lo].foldEnd, Int32(hi))
    }
    if !self.collapsed.isEmpty {
      self.collapsed = self.collapsed.filter { $0 < n && self.lineInfo[$0].foldEnd >= 0 }
    }
    self.applyHidden()
  }

  /// Hidden counts from `collapsed`, and the map's rows to match.
  private func applyHidden() {
    let n = self.lineInfo.count
    for i in 0..<n { self.lineInfo[i].hidden = 0 }
    for s in self.collapsed {
      let e = Int(self.lineInfo[s].foldEnd)
      if e > s { for l in s + 1...e { self.lineInfo[l].hidden += 1 } }
    }
    for l in 0..<n {
      let hidden = self.lineInfo[l].hidden > 0
      if hidden != (self.rowMap.rows(ofLine: l) == 0) {
        self.rowMap.setRows(hidden ? 0 : max(1, Int(self.lineInfo[l].wrapRows)), forLine: l)
      }
    }
  }

  /// After an edit that covered lines `editFirst...editLast` (before it) and changed the line
  /// count by `delta`: an edit inside a collapsed range unfolds it; fold ranges and collapsed
  /// starts below shift by `delta`, and a range holding the edit grows or shrinks.
  private func adjustFolds(delta: Int) {
    guard !self.foldRanges.isEmpty || !self.collapsed.isEmpty else { return }
    let first = self.editFirst, last = self.editLast
    var dirty = false
    if !self.collapsed.isEmpty {
      var kept = Set<Int>()
      for s in self.collapsed {
        let e = Int(self.lineInfo[s].foldEnd)
        let hiddenTouched = e >= 0 && max(s + 1, first) <= min(e, last)
        let structureTouched = delta != 0 && s <= last && e >= first
        if e < 0 || hiddenTouched || structureTouched {
          dirty = true
        } else if s > last {
          kept.insert(s + delta)
          if delta != 0 { dirty = true }
        } else {
          kept.insert(s)
        }
      }
      self.collapsed = kept
    }
    if delta != 0, !self.foldRanges.isEmpty {
      var out: [ClosedRange<Int>] = []
      out.reserveCapacity(self.foldRanges.count)
      for r in self.foldRanges {
        let lo = r.lowerBound, hi = r.upperBound
        if hi < first {
          out.append(r)
        } else if lo > last {
          out.append(lo + delta...hi + delta)
        } else if lo <= first, hi >= last {
          out.append(lo...max(lo, hi + delta))
        }
      }
      self.foldRanges = out
      dirty = true
    }
    if dirty { self.foldsDirty = true }
  }

  /// Folds the range starting at `line`: its first line stays, with a "…", the rest is hidden.
  /// A caret inside moves to the end of the first line. Nothing if no range starts there.
  public func fold(atLine line: Int) {
    self.syncStructure()
    guard self.foldEnd(ofLine: line) > line, !self.collapsed.contains(line) else { return }
    self.collapsed.insert(line)
    self.applyHidden()
    let caretLine = self.document.line(containing: self.state.selection.primary.head)
    if caretLine > line, caretLine <= self.foldEnd(ofLine: line) {
      self.state.setSelection(EditorSelection([.caret(self.document.lineRange(line).upperBound)]))
    }
  }

  /// Shows the lines of the folded range starting at `line`.
  public func unfold(atLine line: Int) {
    self.syncStructure()
    guard self.collapsed.remove(line) != nil else { return }
    self.applyHidden()
  }

  /// Folds the range starting at `line` if it is open, unfolds it if it is folded.
  public func toggleFold(atLine line: Int) {
    if self.collapsed.contains(line) { self.unfold(atLine: line) } else { self.fold(atLine: line) }
  }

  /// ⌥⌘←: folds the innermost open range around the caret.
  public func foldAtCaret() {
    self.syncStructure()
    let line = self.document.line(containing: self.state.selection.primary.head)
    var best = -1
    for r in self.foldRanges {
      let lo = r.lowerBound
      guard lo >= 0, lo <= line, line <= self.foldEnd(ofLine: lo), !self.collapsed.contains(lo) else { continue }
      best = max(best, lo)
    }
    if best >= 0 { self.fold(atLine: best) }
  }

  /// ⌥⌘→: unfolds the innermost folded range around the caret.
  public func unfoldAtCaret() {
    self.syncStructure()
    let line = self.document.line(containing: self.state.selection.primary.head)
    var best = -1
    for s in self.collapsed where s <= line && line <= self.foldEnd(ofLine: s) { best = max(best, s) }
    if best >= 0 { self.unfold(atLine: best) }
  }

  /// Unfolds what hides `line`, so a caret there is seen.
  func reveal(line: Int) {
    guard line < self.lineInfo.count, self.lineInfo[line].hidden > 0 else { return }
    self.collapsed = self.collapsed.filter { !($0 < line && line <= self.foldEnd(ofLine: $0)) }
    self.applyHidden()
  }
}

extension ChangeSet {
  /// The document offset the first change starts at.
  fileprivate var firstChangedOffset: Int { self.changes.first?.range.lowerBound ?? 0 }
}

/// Vertical moves for `EditorState.perform` in a monospaced editor, by visual row when wrapping
/// and over folded lines.
private final class MonospaceQueries: TextLayoutQueries {
  unowned let editor: ImmediateTextEditor
  let advance: Float
  let linesPerPage: Int

  init(editor: ImmediateTextEditor, advance: Float, linesPerPage: Int) {
    self.editor = editor
    self.advance = advance
    self.linesPerPage = linesPerPage
  }

  func verticalMove(from offset: Int, affinity: TextAffinity, goalX: Float?, lines: Int) -> (offset: Int, affinity: TextAffinity, goalX: Float) {
    let editor = self.editor, document = editor.document, map = editor.rowMap
    let c = Int(editor.wrapColumns)
    let place = editor.placement(of: offset, affinity: affinity)
    let x = goalX ?? Float(place.column) * self.advance
    let target = map.row(ofLine: place.line) + place.row + lines
    if target < 0 { return (0, .downstream, x) }
    if target >= map.totalRows {
      let last = map.line(atRow: max(map.totalRows - 1, 0)).line
      return (document.lineRange(last).upperBound, .downstream, x)
    }
    let (line, row) = map.line(atRow: target)
    let length = document.lineRange(line).count
    var column = max(Int((x / self.advance).rounded()), 0)
    var landing = TextAffinity.downstream
    if c > 0 {
      let base = row * c
      column = min(base + min(column, c), length)
      if row < max(1, Int(editor.lineInfo[line].wrapRows)) - 1, column == base + c { landing = .upstream }
    } else {
      column = min(column, length)
    }
    return (document.offset(line: line, column: column), landing, x)
  }

  func visualLineBoundary(of offset: Int, affinity: TextAffinity, forward: Bool) -> (offset: Int, affinity: TextAffinity) {
    let editor = self.editor, document = editor.document
    let place = editor.placement(of: offset, affinity: affinity)
    let range = document.lineRange(place.line)
    let c = Int(editor.wrapColumns)
    guard c > 0 else { return (forward ? range.upperBound : range.lowerBound, .downstream) }
    let rows = max(1, Int(editor.lineInfo[place.line].wrapRows))
    if !forward { return (range.lowerBound + place.row * c, .downstream) }
    if place.row >= rows - 1 { return (range.upperBound, .downstream) }
    return (range.lowerBound + (place.row + 1) * c, .upstream)
  }
}

extension ImmediateContext {
  /// A multi-line code editor over `editor`'s `EditorState`: only the lines in view are recorded,
  /// in the theme's mono type with the editor theme's colours (and the styler's, if any), a line
  /// number gutter, the selection, a blinking caret. Typing, input methods, arrows (with ⌥/⌘ and
  /// Shift), Return, Tab, Delete, ⌘A/C/X/V/Z/⇧Z and clicks and drags work, through the editor
  /// state's commands. With `editor.softWrap` long lines wrap at the width; with
  /// `editor.foldRanges` the gutter shows a chevron (labelled "Fold N", N the 1-based line) at
  /// each range's first line, and ⌥⌘← / ⌥⌘→ fold and unfold around the caret. Returns true on
  /// the frame the text changed. `TextEditor` immediate.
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
    editor.syncStructure()

    // The gutter fits last frame's line count (as many digits as it has, at least two), and a
    // column for the fold chevrons when any range can fold.
    let digits = Float(max(2, String(document.lineCount).count))
    let numbersWidth = editor.showsLineNumbers ? (digits * advance + 2 * theme.spacing.sm).rounded(.up) : 0
    let foldWidth: Float = editor.foldStartCount > 0 ? 16 : 0
    let gutter = numbersWidth + foldWidth
    let inset = float2(theme.spacing.sm, theme.spacing.xxs)

    // The scroll view this editor is, by id: its offset and viewport, as last frame left them.
    let scrollSlot = self.scrolls.slot(for: id, frame: self.frame)
    self.applyScroll(scrollSlot, axis: .vertical)
    let scroll = self.scrolls.values[scrollSlot]
    let viewport = scroll.viewport.y > 0 ? scroll.viewport.y : self.size.y
    let rect = self.interactions.values[interaction.slot].rect

    // Columns per row: the text area's width in characters.
    let textWidth = (rect.z > 0 ? rect.z : self.size.x) - gutter - 2 * inset.x
    editor.setWrapColumns(editor.softWrap ? max(1, Int(textWidth / advance)) : 0)
    let wrapColumns = Int(editor.wrapColumns)

    if focused, self.keysAllowed {
      self.editorKeys(editor, advance: advance, linesPerPage: max(1, Int(viewport / lineHeight) - 1))
      for action in self.input.textInputs { Self.applyEditor(action, editor) }
    }
    // A press places the caret; a drag extends the selection; a double click selects a word.
    if interaction.pressed, self.input.leftMouseDown || self.input.drag || self.input.leftMousePressed {
      editor.syncStructure()
      let map = editor.rowMap
      let p = self.pointer - float2(rect.x + gutter + inset.x, rect.y + inset.y) + float2(0, scroll.offset.y)
      let row = min(max(Int(p.y / lineHeight), 0), max(map.totalRows - 1, 0))
      let (line, rowInLine) = map.line(atRow: row)
      let length = document.lineRange(line).count
      var column = max(Int((p.x / advance).rounded()), 0)
      var affinity = TextAffinity.downstream
      if wrapColumns > 0 {
        let base = rowInLine * wrapColumns
        column = min(base + min(column, wrapColumns), length)
        if rowInLine < max(1, Int(editor.lineInfo[line].wrapRows)) - 1, column == base + wrapColumns { affinity = .upstream }
      } else {
        column = min(column, length)
      }
      let offset = document.offset(line: line, column: column)
      if self.input.leftMouseDown {
        if self.input.clickCount >= 2 {
          state.setSelection(EditorSelection([.caret(offset)]))
          _ = state.perform(.selectWord, layout: nil)
        } else {
          let anchor = self.input.shiftPressed ? state.selection.primary.anchor : offset
          state.setSelection(EditorSelection([SelectionRange(anchor: anchor, head: offset, affinity: affinity)]))
        }
      } else if self.input.drag {
        state.setSelection(EditorSelection([SelectionRange(anchor: state.selection.primary.anchor, head: offset, affinity: affinity)]))
      }
    }

    // After this frame's edits: what the lines are now.
    editor.syncStructure()
    editor.refreshSearch()
    let lineCount = document.lineCount
    let caret = state.selection.primary.head
    let brackets = editor.bracketPair(caret: caret)
    let caretLine = document.line(containing: caret)
    editor.reveal(line: caretLine)
    // What is in view, and the caret's line, measured; the rest a batch a frame.
    editor.measureAround(row: Int(scroll.offset.y / lineHeight), rows: Int(viewport / lineHeight) + 4)
    editor.ensureMeasured(caretLine)
    if editor.measureBackground() { self.wantsFrame = true }
    let map = editor.rowMap
    let placed = editor.placement(of: caret, affinity: state.selection.primary.affinity)
    let caretRow = map.row(ofLine: caretLine) + placed.row
    // Keeps the caret in view after it moved by keys.
    if focused, revision != editor.revision || self.takenKeys != 0 {
      let y = Float(caretRow) * lineHeight
      var offset = scroll.offset
      if y < offset.y { offset.y = y }
      if y + lineHeight > offset.y + viewport - 2 * inset.y { offset.y = y + lineHeight - viewport + 2 * inset.y }
      self.scrolls.values[scrollSlot].offset = offset
    }

    let totalRows = map.totalRows
    let firstRow = max(0, Int(scroll.offset.y / lineHeight) - 1)
    let lastRow = min(totalRows, Int(((scroll.offset.y + viewport) / lineHeight).rounded(.up)) + 1)

    // The box: a clipped scroll view of all rows' height, only the visible ones recorded.
    var box = style.background(colors.background).border(focused ? .accent : .separator, width: focused ? 2 : 1).cornerRadius(theme.radii.md)
    if box.spec.x.mode == .fit, box.spec.x.max == .infinity { box.spec.x.mode = .grow }
    if box.spec.y.mode == .fit, box.spec.y.max == .infinity { box.spec.y.mode = .grow }
    let meta = self.nodes.metas.append(NodeMeta(label: label, role: .textField, text: document.length <= 4096 ? self.arenaText(document, 0..<document.length) : .empty))
    self.open(.scroll, box, id: id, align: float2(0, 0), flags: [.clips, .interactive], payload: scrollSlot, interact: interaction.slot, meta: meta)
    var content = Style().padding(top: inset.y, leading: 0, bottom: inset.y, trailing: inset.x)
    content.spec.x.mode = .grow
    content.spec.x.max = .infinity
    self.open(.vstack, content, align: float2(0, 0))
    if firstRow > 0 { self.append(.spacer, Style().frame(height: Float(firstRow) * lineHeight)) }
    let selection = state.selection.primary
    // The fold chevrons' ids are the editor's own, so two editors may share line numbers.
    self.idStack.append(id)
    var toggled = -1
    var row = firstRow
    var (line, rowInLine) = totalRows > 0 ? map.line(atRow: firstRow) : (0, 0)
    while row < lastRow, line < lineCount {
      let rows = map.rows(ofLine: line)
      if rows == 0 {
        line += 1
        rowInLine = 0
        continue
      }
      let range = document.lineRange(line)
      let isFirstRow = rowInLine == 0, isLastRow = rowInLine >= rows - 1
      // The part of the line this row shows.
      var window = range
      if wrapColumns > 0 {
        let start = min(range.lowerBound + rowInLine * wrapColumns, range.upperBound)
        window = start ..< (isLastRow ? range.upperBound : min(start + wrapColumns, range.upperBound))
      }
      self.open(.zstack, Style().frame(height: lineHeight).fill(.horizontal), align: float2(0, 0))
      // The current line's band, the selection over this row.
      if focused, line == caretLine, selection.isEmpty, let band = colors.currentLine {
        self.append(.shape, Style().background(band).fill())
      }
      let lo = max(selection.lowerBound, window.lowerBound), hi = min(selection.upperBound, isLastRow ? window.upperBound + 1 : window.upperBound)
      if !selection.isEmpty, lo < hi || (isLastRow && selection.lowerBound <= window.upperBound && selection.upperBound > window.upperBound) {
        let x0 = gutter + inset.x + Float(lo - window.lowerBound) * advance
        let x1 = gutter + inset.x + Float(min(hi, window.upperBound) - window.lowerBound) * advance
          + (isLastRow && selection.upperBound > window.upperBound ? advance * 0.5 : 0)
        self.append(.shape, Style().frame(width: max(x1 - x0, 1), height: lineHeight).offset(x: x0).background(focused ? colors.selection : colors.inactiveSelection))
      }
      // Search matches and the bracket pair, under the text.
      if editor.searchMatchCount > 0 {
        editor.forEachMatch(in: window) { start, end in
          let x0 = gutter + inset.x + Float(max(start, window.lowerBound) - window.lowerBound) * advance
          let x1 = gutter + inset.x + Float(min(end, window.upperBound) - window.lowerBound) * advance
          if x1 > x0 { self.append(.shape, Style().frame(width: x1 - x0, height: lineHeight).offset(x: x0).background(colors.searchMatch)) }
        }
      }
      for k in 0..<2 {
        let bracket = k == 0 ? brackets.0 : brackets.1
        guard bracket >= window.lowerBound, bracket < window.upperBound else { continue }
        let x0 = gutter + inset.x + Float(bracket - window.lowerBound) * advance
        self.append(.shape, Style().frame(width: advance, height: lineHeight).offset(x: x0).background(colors.bracketMatch))
      }
      self.open(.hstack, Style().fill(.horizontal), align: float2(0, 0.5))
      if numbersWidth > 0 {
        if isFirstRow {
          self.appendText("\(line + 1)", role: role, color: line == caretLine ? colors.gutterCurrentLine : colors.gutterForeground, lineLimit: 1,
                          style: Style().frame(width: numbersWidth, alignment: .trailing).padding(trailing: theme.spacing.sm))
        } else {
          self.append(.shape, Style().frame(width: numbersWidth, height: 1))
        }
      }
      if foldWidth > 0 {
        if isFirstRow, editor.foldEnd(ofLine: line) > line {
          if self.recordFoldCell(editor, line: line, width: foldWidth, height: lineHeight) { toggled = line }
        } else {
          self.append(.shape, Style().frame(width: foldWidth, height: 1))
        }
      }
      // A fixed gap (a spacer would take the rest of the line).
      self.append(.shape, Style().frame(width: inset.x, height: 1))
      self.recordLine(editor, line: line, range: range, window: window, role: role, colors: colors)
      if isLastRow, foldWidth > 0, editor.collapsed.contains(line) {
        self.appendText("…", role: role, color: .secondaryLabel, lineLimit: 1, style: Style().padding(leading: theme.spacing.xs))
      }
      self.close()
      if focused, editor.isEditable, line == caretLine, rowInLine == placed.row, selection.isEmpty {
        let phase = (self.time - self.caretBlinkStart(id, caret)).truncatingRemainder(dividingBy: 1)
        if phase < 0.5 {
          let x = gutter + inset.x + Float(placed.column) * advance
          self.append(.shape, Style().frame(width: 2, height: lineHeight).offset(x: x).background(colors.caret))
        }
        self.wake(at: self.time + 0.5 - phase.truncatingRemainder(dividingBy: 0.5))
      }
      self.close()
      row += 1
      rowInLine += 1
      if rowInLine >= rows {
        line += 1
        rowInLine = 0
      }
    }
    self.idStack.count -= 1
    if row < totalRows { self.append(.spacer, Style().frame(height: Float(totalRows - row) * lineHeight)) }
    self.close()
    self.close()
    // A chevron clicked: the rows change from the next frame on.
    if toggled >= 0 {
      editor.toggleFold(atLine: toggled)
      self.wantsFrame = true
    }

    if focused {
      let range = document.lineRange(caretLine)
      var snapshot = TextInputSnapshot()
      snapshot.isActive = true
      snapshot.text = document.substring(range)
      snapshot.textStart = range.lowerBound
      snapshot.length = document.length
      snapshot.selection = NSRange(location: selection.lowerBound, length: selection.upperBound - selection.lowerBound)
      snapshot.caretRect = CGRect(
        x: CGFloat(rect.x + gutter + inset.x + Float(placed.column) * advance),
        y: CGFloat(rect.y + inset.y + Float(caretRow) * lineHeight - scroll.offset.y), width: 1, height: CGFloat(lineHeight))
      snapshot.revision = editor.revision
      self.textInput = snapshot
    }
    return revision != editor.revision
  }

  /// A fold start's gutter cell: a chevron that is a button labelled "Fold N" (N the 1-based
  /// line), open when the range is not folded. True on the frame it is clicked.
  private func recordFoldCell(_ editor: ImmediateTextEditor, line: Int, width: Float, height: Float) -> Bool {
    let cellLabel: ImText = "Fold \(line + 1)"
    let cellID = self.id(cellLabel)
    let cell = self.interact(cellID)
    let meta = self.nodes.metas.append(NodeMeta(label: cellLabel, role: .button))
    self.open(.zstack, Style().frame(width: width, height: height), id: cellID, align: float2(0.5, 0.5), flags: .interactive, interact: cell.slot, meta: meta)
    self.animatedIcon(.chevronRight, active: !editor.collapsed.contains(line), size: 8, color: .secondaryLabel)
    self.close()
    return cell.clicked
  }

  /// One row's text: one text node per styled span (or one for the row), each in its colour.
  /// `window` is the part of the line (`range`) the row shows. A run of only spaces or tabs
  /// measures as no width as a text node, so it is a spacer of its columns' width instead: the
  /// columns stay on the monospace grid the caret and selection use.
  private func recordLine(_ editor: ImmediateTextEditor, line: Int, range: Range<Int>, window: Range<Int>, role: TextRole, colors: EditorTheme) {
    guard !window.isEmpty else { return }
    editor.style(line: line)
    let spans = editor.spans
    let advance = self.monospaceAdvance(role)
    func run(_ r: Range<Int>, _ color: float4) {
      guard !r.isEmpty else { return }
      var blank = true
      editor.document.withUTF16(in: r) { units in
        for u in units where u != 0x20 && u != 0x09 {
          blank = false
          break
        }
      }
      if blank {
        self.append(.shape, Style().frame(width: Float(r.count) * advance, height: 1))
      } else {
        self.appendText(self.arenaText(editor.document, r), role: role, color: color, lineLimit: 1, style: Style())
      }
    }
    if spans.isEmpty {
      run(window, colors.foreground)
      return
    }
    var cursor = window.lowerBound
    for span in spans {
      let start = min(max(range.lowerBound + Int(span.start), window.lowerBound), window.upperBound)
      let end = min(max(range.lowerBound + Int(span.end), window.lowerBound), window.upperBound)
      if start > cursor { run(cursor..<start, colors.foreground) }
      if end > start { run(start..<end, colors[span.token]?.foreground ?? colors.foreground) }
      cursor = max(cursor, end)
    }
    if cursor < window.upperBound { run(cursor..<window.upperBound, colors.foreground) }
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
      let made = MonospaceQueries(editor: editor, advance: advance, linesPerPage: linesPerPage)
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
        case .leftArrow where m.contains(.option) && !shift: editor.foldAtCaret()
        case .rightArrow where m.contains(.option) && !shift: editor.unfoldAtCaret()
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
        for action in actions { Self.applyEditor(action, editor) }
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
      if let command, editor.isEditable || !command.changesText { _ = state.perform(command, layout: layout()) }
      self.takenKeys |= 1 << UInt64(i)
      self.wantsFrame = true
    }
  }

  /// One input-method action on the editor state.
  private static func applyEditor(_ action: TextInputAction, _ editor: ImmediateTextEditor) {
    let state = editor.state
    switch action {
    case .insert, .setMarked, .unmark:
      guard editor.isEditable else { return }
    case .command(let selector):
      // A read-only editor still moves and selects; only commands that change text are dropped.
      if let command = EditorCommand(selector: selector), editor.isEditable || !command.changesText { _ = state.perform(command, layout: nil) }
      return
    }
    switch action {
    case let .insert(text, replacement):
      _ = state.commitText(text, replacement: replacement.map { $0.location ..< $0.location + $0.length })
    case let .setMarked(text, selected, replacement):
      _ = state.setMarkedText(text, selected: selected.location ..< selected.location + selected.length,
                              replacement: replacement.map { $0.location ..< $0.location + $0.length })
    case .unmark:
      state.unmarkText()
    case .command:
      break
    }
  }
}

extension EditorCommand {
  /// Whether performing it can change the document: what a read-only editor leaves out.
  fileprivate var changesText: Bool {
    switch self {
    case .delete, .deleteSelection, .insertText, .insertNewline, .insertLineBreak, .insertTab, .insertBacktab,
      .indent, .outdent, .toggleComment, .transpose, .yank, .undo, .redo, .cut, .paste:
      return true
    case .move, .selectAll, .selectWord, .selectLine, .copy, .cancel, .scrollToDocumentEdge, .scrollPage, .scrollLine,
      .centerSelection, .fold, .unfold:
      return false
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
