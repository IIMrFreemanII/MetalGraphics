import AppKit
import simd

/// Whether the text in a subtree can be selected: `.textSelection(.enabled)`, as SwiftUI's.
public enum TextSelectability: Sendable {
  case enabled, disabled
}

/// A place in a `TextSelectionScope`'s text: which of its texts, in tree order, and the UTF-16
/// offset into it.
public struct TextSelectionPoint: Comparable, Hashable, Sendable {
  public var text: Int
  public var offset: Int

  public init(text: Int, offset: Int) {
    self.text = text
    self.offset = offset
  }

  public static func < (a: Self, b: Self) -> Bool {
    a.text != b.text ? a.text < b.text : a.offset < b.offset
  }
}

/// The `Text`s under it can be selected as one run of text, as a page's can: drag across them,
/// double-click a word, triple-click a paragraph (one `Text`), ⌘A for all of them, ⌘C to copy
/// what is selected (texts joined by a newline). Made by `.textSelection(.enabled)` on any
/// element: a `Text`, a `MarkdownText`, a message, a whole transcript.
///
/// The selection is drawn by each `Text` behind its glyphs, in `.selection` while the scope has
/// the keys and `.selectionInactive` once it lost them. A click without a drag clears it and
/// gives the scope the keys. A press that starts on a link or a button inside is theirs until
/// the pointer moves, when it becomes a selection and the link's tap is not sent; a view with a
/// drag of its own (a slider, a draggable chip) keeps its press.
///
/// The texts are found when a press starts or ⌘A is pressed, in tree order: a lazy list's rows
/// that are not built hold no text, so a selection across a transcript reaches the rows built
/// at the time, and a row recycled away drops out of it. Nothing runs per frame; a drag works
/// out the point under the pointer once per move, a walk over one line.
public final class TextSelectionScope : SingleChildElement {
  /// The texts the selection runs over, as last gathered, in tree order.
  public private(set) var texts: [Text] = []
  /// Where the selection started and where it ends now, in either order; nil for none.
  public private(set) var anchor: TextSelectionPoint?
  public private(set) var focus: TextSelectionPoint?
  /// Whether the scope has the keys: the selection is drawn active.
  public private(set) var isActive = false

  private let hit: HittableView
  private let focusable: FocusableElement
  private var pressPoint: float2 = .zero
  private var pressCount = 1
  private var dragging = false
  /// Set while a press that started on a link or button has not moved yet.
  private var pressTaken = false
  /// The word a double click selected, which a drag after it extends from.
  private var wordAnchor: ClosedRange<TextSelectionPoint>?
  private weak var context: UIContext?
  /// How far the pointer moves with the button held before a press selects, in points.
  static let dragThreshold: Float = 3

  public init(@UIElementBuilder content: () -> [UIElement]) {
    let hit = HittableView { content() }
    hit.pointerStyle = .horizontalText
    self.hit = hit
    // The keys around what takes focus: a press reaches a handler the focused element is in.
    let focusable = FocusableElement { hit }
    self.focusable = focusable
    let keys = KeyPressElement(phases: [.down, .repeat], action: nil) { focusable }
    super.init()
    self.applyContent([keys])
    hit.onObservedPress = { [unowned self] phase, input in self.observed(phase, input) }
    keys.action = { [unowned self] press in self.key(press) }
    self.focusable.onFocusChange = { [unowned self] focused in self.setActive(focused) }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  // MARK: - The selection

  /// The selected text: each text's selected part, joined by a newline. Empty for none.
  public var selectedText: String {
    guard let (start, end) = self.ordered, start != end else { return "" }
    var parts: [String] = []
    for index in start.text...end.text where index < self.texts.count {
      let units = Array(self.texts[index].text.utf16)
      let from = index == start.text ? min(start.offset, units.count) : 0
      let to = index == end.text ? min(end.offset, units.count) : units.count
      guard from < to || index != end.text else { continue }
      parts.append(String(decoding: units[from..<max(from, to)], as: UTF16.self))
    }
    return parts.joined(separator: "\n")
  }

  private var ordered: (TextSelectionPoint, TextSelectionPoint)? {
    guard let anchor = self.anchor, let focus = self.focus else { return nil }
    return anchor <= focus ? (anchor, focus) : (focus, anchor)
  }

  /// Selects from `anchor` to `focus` (in either order) over the texts gathered last; nil clears.
  public func select(from anchor: TextSelectionPoint?, to focus: TextSelectionPoint?, _ context: UIContext) {
    self.anchor = anchor
    self.focus = focus
    self.apply(context)
  }

  /// Selects every text under it.
  public func selectAll(_ context: UIContext) {
    self.gather()
    guard let last = self.texts.indices.last else { return }
    self.select(
      from: TextSelectionPoint(text: 0, offset: 0),
      to: TextSelectionPoint(text: last, offset: self.texts[last].text.utf16.count), context)
  }

  /// Puts the selected text on the pasteboard (`Pasteboard.write`). False when nothing is
  /// selected.
  @discardableResult
  public func copySelection() -> Bool {
    let text = self.selectedText
    guard !text.isEmpty else { return false }
    Pasteboard.write(text)
    return true
  }

  /// Gives every text its part of the selection.
  private func apply(_ context: UIContext) {
    let range = self.ordered
    for (index, text) in self.texts.enumerated() {
      guard text.mounted else { continue }
      var selected: Range<Int>? = nil
      if let (start, end) = range, index >= start.text, index <= end.text {
        let length = text.text.utf16.count
        let from = index == start.text ? start.offset : 0
        let to = index == end.text ? end.offset : length
        selected = from..<max(from, to)
      }
      text.setSelectedRange(selected, active: self.isActive, context)
    }
  }

  private func setActive(_ active: Bool) {
    guard active != self.isActive else { return }
    self.isActive = active
    if let context = self.context { self.apply(context) }
  }

  /// Collects the texts under it, in tree order. Texts that left (a recycled row) lose their
  /// part of the selection first.
  private func gather() {
    let old = self.texts
    var found: [Text] = []
    func visit(_ element: UIElement) {
      if let text = element as? Text, text.mounted { found.append(text) }
      element.forEachChild(visit)
    }
    if let child = self.hit.child { visit(child) }
    if let context = self.context {
      for text in old where text.selectedRange != nil && !found.contains(where: { $0 === text }) {
        text.setSelectedRange(nil, context)
      }
      // The selection's points move with their texts.
      if let anchor = self.anchor, let focus = self.focus {
        let remap = { (point: TextSelectionPoint) -> TextSelectionPoint? in
          guard point.text < old.count, let index = found.firstIndex(where: { $0 === old[point.text] }) else { return nil }
          return TextSelectionPoint(text: index, offset: point.offset)
        }
        self.anchor = remap(anchor)
        self.focus = remap(focus)
        if self.anchor == nil || self.focus == nil { self.anchor = nil; self.focus = nil }
      }
    }
    self.texts = found
  }

  /// The selection point under `point` (window coordinates): in the text it is over, else the
  /// nearest text above or below it, at the start or end of a line.
  public func point(at point: float2) -> TextSelectionPoint? {
    guard !self.texts.isEmpty else { return nil }
    var best: (index: Int, distance: Float)? = nil
    for (index, text) in self.texts.enumerated() where text.mounted {
      let top = text.position.y, bottom = text.position.y + text.size.y
      let left = text.position.x, right = text.position.x + text.size.x
      let dy: Float = point.y < top ? top - point.y : point.y > bottom ? point.y - bottom : 0
      let dx: Float = point.x < left ? left - point.x : point.x > right ? point.x - right : 0
      // Rows first: a text on the pointer's line beats one beside it.
      let distance = dy * 10_000 + dx
      if best == nil || distance < best!.distance { best = (index, distance) }
      if distance == 0 { break }
    }
    guard let (index, _) = best else { return nil }
    let text = self.texts[index]
    var local = point - text.position
    local.x = max(local.x, -1)
    return TextSelectionPoint(text: index, offset: text.characterIndex(atLocal: local))
  }

  // MARK: - Input

  private func observed(_ phase: ObservedPress, _ input: Input) {
    guard let context = self.context else { return }
    switch phase {
    case .began(let taken):
      self.pressPoint = input.mousePosition
      self.pressCount = max(input.clickCount, 1)
      self.dragging = false
      self.pressTaken = taken
      self.wordAnchor = nil
      self.gather()
      if !taken {
        context.hitGrid.takePress(self.hit)
        self.focusable.setFocused(true, context)
      }
      guard let at = self.point(at: input.mousePosition) else {
        self.select(from: nil, to: nil, context)
        return
      }
      if taken { return }
      switch self.pressCount {
      case 2: self.selectWord(at: at, context)
      case 3...: self.selectParagraph(at: at, context)
      default:
        if input.modifierFlags?.contains(.shift) == true, self.anchor != nil {
          self.select(from: self.anchor, to: at, context)
        } else {
          self.select(from: at, to: at, context)
        }
      }
    case .moved:
      if !self.dragging {
        guard simd_distance(input.mousePosition, self.pressPoint) >= Self.dragThreshold else { return }
        if self.pressTaken {
          // A press on a link or button that moved: a selection now, unless it drags itself.
          guard context.hitGrid.takePress(self.hit) else { return }
          self.pressTaken = false
          self.focusable.setFocused(true, context)
          if let at = self.point(at: self.pressPoint) { self.anchor = at }
        }
        self.dragging = true
      }
      guard let at = self.point(at: input.mousePosition) else { return }
      if let first = self.wordAnchor {
        // Dragging after a double click extends by words.
        let word = self.wordRange(at: at)
        if word.lowerBound < first.lowerBound {
          self.select(from: first.upperBound, to: word.lowerBound, context)
        } else {
          self.select(from: first.lowerBound, to: word.upperBound, context)
        }
      } else {
        self.select(from: self.anchor ?? at, to: at, context)
      }
    case .ended:
      self.dragging = false
      self.pressTaken = false
    }
  }

  private func key(_ press: KeyPress) -> KeyPress.Result {
    guard let context = self.context, press.modifiers.contains(.command) else { return .ignored }
    switch press.characters.lowercased() {
    case "a":
      self.selectAll(context)
      return .handled
    case "c":
      return self.copySelection() ? .handled : .ignored
    default:
      return .ignored
    }
  }

  // MARK: - Words and paragraphs

  /// The word around `point`: letters, digits and `_`, or a run of anything else but spaces.
  private func wordRange(at point: TextSelectionPoint) -> ClosedRange<TextSelectionPoint> {
    guard point.text < self.texts.count else { return point...point }
    let units = Array(self.texts[point.text].text.utf16)
    guard !units.isEmpty else { return point...point }
    func isWord(_ unit: UInt16) -> Bool {
      guard let scalar = Unicode.Scalar(unit) else { return true }
      return CharacterSet.alphanumerics.contains(scalar) || unit == 0x5F
    }
    func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x0A || unit == 0x09 }
    var at = min(point.offset, units.count - 1)
    // A click past a word's end, on its trailing edge, means that word.
    if at > 0, isSpace(units[at]) || at == units.count, !isSpace(units[at - 1]) { at -= 1 }
    let kind: (UInt16) -> Bool = isWord(units[at]) ? isWord : isSpace(units[at]) ? isSpace : { !isWord($0) && !isSpace($0) }
    var start = at, end = at + 1
    while start > 0, kind(units[start - 1]) { start -= 1 }
    while end < units.count, kind(units[end]) { end += 1 }
    return TextSelectionPoint(text: point.text, offset: start)...TextSelectionPoint(text: point.text, offset: end)
  }

  private func selectWord(at point: TextSelectionPoint, _ context: UIContext) {
    let word = self.wordRange(at: point)
    self.wordAnchor = word
    self.select(from: word.lowerBound, to: word.upperBound, context)
  }

  private func selectParagraph(at point: TextSelectionPoint, _ context: UIContext) {
    let length = self.texts[point.text].text.utf16.count
    self.select(
      from: TextSelectionPoint(text: point.text, offset: 0), to: TextSelectionPoint(text: point.text, offset: length), context)
  }
}

extension UIElementWrapping where Self: UIElement {
  /// Lets the text inside be selected and copied, as one run across every `Text` in it:
  /// SwiftUI's `.textSelection(.enabled)`. See `TextSelectionScope`.
  public func textSelection(_ selectability: TextSelectability) -> UIElement {
    guard selectability == .enabled else { return self }
    return TextSelectionScope { self }
  }
}
