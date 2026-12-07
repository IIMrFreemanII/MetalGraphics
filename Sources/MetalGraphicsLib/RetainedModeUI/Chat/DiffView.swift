import Foundation
import simd

/// One line of a unified diff.
public struct DiffLine: Equatable, Sendable {
  public enum Kind: Sendable {
    case context, added, removed, hunk
  }

  public var kind: Kind
  public var text: String
  public var oldLine: Int?
  public var newLine: Int?

  public init(kind: Kind, text: String, oldLine: Int? = nil, newLine: Int? = nil) {
    self.kind = kind
    self.text = text
    self.oldLine = oldLine
    self.newLine = newLine
  }
}

/// A `DiffView`'s sizes, type and colours.
public enum DiffViewMetrics {
  public static let headerHeight: Float = 28
  public static let headerInset: Float = 8
  public static let rowHeight: Float = 16
  public static let rowInset: Float = 8
  public static let borderWidth: Float = 0.5
  public static var radius: Float { Theme.current.radii.md }
  public static var titleFont: TextFont {
    .system(size: Theme.current.typography.callout.size, design: .monospaced)
  }
  public static var lineFont: TextFont { Theme.current.typography.monoSmall }
  public static let addedFill: float4 = .success.withAlpha(0.14)
  public static let removedFill: float4 = .destructive.withAlpha(0.14)
  public static let hunkFill: float4 = .fill
  public static let gutterColor: float4 = .tertiaryLabel
  public static let hunkColor: float4 = .secondaryLabel
  public static let fill: float4 = .card
  public static let borderColor: float4 = .border
  /// The least width of a gutter column, in digits.
  public static let minGutterDigits = 3
}

extension DiffLine {
  /// A unified diff of two texts, by lines: `@@ -a,b +c,d @@` headers, each followed by its
  /// changed lines and up to `context` unchanged lines either side. Changes nearer to one
  /// another than twice `context` share a hunk. Empty when the texts are the same.
  public static func lines(old: String, new: String, context: Int = 3) -> [DiffLine] {
    let oldLines = Self.split(old)
    let newLines = Self.split(new)
    let difference = newLines.difference(from: oldLines)
    var removed = Set<Int>()
    var inserted = Set<Int>()
    for change in difference {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }

    // Every line, in order, with the counts of old and new lines before it.
    var entries: [(line: DiffLine, oldBefore: Int, newBefore: Int)] = []
    var i = 0
    var j = 0
    while i < oldLines.count || j < newLines.count {
      if i < oldLines.count, removed.contains(i) {
        entries.append((DiffLine(kind: .removed, text: oldLines[i], oldLine: i + 1), i, j))
        i += 1
      } else if j < newLines.count, inserted.contains(j) {
        entries.append((DiffLine(kind: .added, text: newLines[j], newLine: j + 1), i, j))
        j += 1
      } else {
        entries.append((DiffLine(kind: .context, text: oldLines[i], oldLine: i + 1, newLine: j + 1), i, j))
        i += 1
        j += 1
      }
    }

    let context = max(context, 0)
    var visible = [Bool](repeating: false, count: entries.count)
    for (index, entry) in entries.enumerated() where entry.line.kind != .context {
      for near in max(index - context, 0)...min(index + context, entries.count - 1) {
        visible[near] = true
      }
    }

    var result: [DiffLine] = []
    var index = 0
    while index < entries.count {
      guard visible[index] else {
        index += 1
        continue
      }
      var end = index
      while end < entries.count, visible[end] { end += 1 }
      let hunk = entries[index..<end]
      let oldCount = hunk.filter { $0.line.kind != .added }.count
      let newCount = hunk.filter { $0.line.kind != .removed }.count
      let oldStart = oldCount == 0 ? entries[index].oldBefore : entries[index].oldBefore + 1
      let newStart = newCount == 0 ? entries[index].newBefore : entries[index].newBefore + 1
      result.append(DiffLine(kind: .hunk, text: "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"))
      result.append(contentsOf: hunk.map(\.line))
      index = end
    }
    return result
  }

  private static func split(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if text.hasSuffix("\n") { lines.removeLast() }
    return lines
  }
}

/// A unified diff as a card: a title with actions in its header, and a row per line with the old
/// and new line numbers, a marker, and the text on a green or red wash. Long diffs show their
/// first lines and a button for the rest. Not in SwiftUI.
///
///     DiffView(title: "Scene.metal", lines: DiffLine.lines(old: before, new: after))
public final class DiffView : SingleChildElement {
  public private(set) var title: String
  public private(set) var lines: [DiffLine]
  public let maxVisibleLines: Int
  /// Whether "Show N more lines" was pressed.
  public private(set) var isExpanded = false

  private let titleText: Text
  private let actions = HStack(spacing: 6)
  private let rows = VStack(alignment: .leading, spacing: 0)
  private var rowElements: [UIElement] = []
  private var rowLines: [DiffLine] = []
  private var rowDigits = 0
  private let column = VStack(alignment: .leading, spacing: 0)
  private var moreButton: Button?
  private weak var context: UIContext?

  public init(title: String, lines: [DiffLine], maxVisibleLines: Int = 40) {
    self.title = title
    self.lines = lines
    self.maxVisibleLines = max(maxVisibleLines, 1)
    let titleText = Text(title).font(DiffViewMetrics.titleFont).foregroundColor(.label).lineLimit(1)
    self.titleText = titleText
    super.init()
    let inset = DiffViewMetrics.headerInset
    let header = HStack(spacing: 6) {
      titleText
      Spacer()
      self.actions
    }
    .padding(Inset(left: inset, right: inset))
    .frame(height: DiffViewMetrics.headerHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    let rule = Rectangle(.separator).frame(height: DiffViewMetrics.borderWidth)
    self.column.applyContent([header, rule, self.rows])
    let shape = UIShape.rect(cornerRadius: DiffViewMetrics.radius)
    self.applyContent([
      self.column
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(shape)
        .background(DiffViewMetrics.fill, in: shape)
        .border(DiffViewMetrics.borderColor, width: DiffViewMetrics.borderWidth, in: shape)
    ])
    self.rows.applyContent(self.visibleRows())
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  private var shownLines: [DiffLine] {
    self.isExpanded || self.lines.count <= self.maxVisibleLines ? self.lines : Array(self.lines.prefix(self.maxVisibleLines))
  }

  private static func digits(_ lines: [DiffLine]) -> Int {
    let largest = lines.compactMap { max($0.oldLine ?? 0, $0.newLine ?? 0) }.max() ?? 0
    return max(String(largest).count, DiffViewMetrics.minGutterDigits)
  }

  private func row(_ line: DiffLine, digits: Int) -> UIElement {
    let runs: [TextRun]
    let fill: float4
    switch line.kind {
    case .hunk:
      runs = [TextRun(line.text, style: TextEnvironment().foregroundColor(DiffViewMetrics.hunkColor))]
      fill = DiffViewMetrics.hunkFill
    case .context, .added, .removed:
      let pad = { (number: Int?) -> String in
        let text = number.map(String.init) ?? ""
        return String(repeating: " ", count: max(digits - text.count, 0)) + text
      }
      let marker = line.kind == .added ? "+" : (line.kind == .removed ? "\u{2212}" : " ")
      runs = [
        TextRun(pad(line.oldLine) + " " + pad(line.newLine) + "  ", style: TextEnvironment().foregroundColor(DiffViewMetrics.gutterColor)),
        TextRun(marker + " " + line.text),
      ]
      fill = line.kind == .added ? DiffViewMetrics.addedFill : (line.kind == .removed ? DiffViewMetrics.removedFill : .clear)
    }
    return Text(runs: runs)
      .font(DiffViewMetrics.lineFont)
      .lineLimit(1)
      .padding(Inset(left: DiffViewMetrics.rowInset, right: DiffViewMetrics.rowInset))
      .frame(height: DiffViewMetrics.rowHeight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(fill)
  }

  /// The rows for the lines shown, and the button for the rest, reusing the rows already made
  /// where the line and the gutter's width are the same.
  private func visibleRows() -> [UIElement] {
    let shown = self.shownLines
    let digits = Self.digits(self.lines)
    var elements: [UIElement] = []
    elements.reserveCapacity(shown.count + 1)
    for (index, line) in shown.enumerated() {
      if digits == self.rowDigits, index < self.rowLines.count, self.rowLines[index] == line {
        elements.append(self.rowElements[index])
      } else {
        elements.append(self.row(line, digits: digits))
      }
    }
    self.rowElements = elements
    self.rowLines = shown
    self.rowDigits = digits
    let hidden = self.lines.count - shown.count
    if hidden > 0 {
      let button = self.moreButton ?? Button("", action: nil).buttonStyle(.borderless)
      button.action = { [unowned self] in
        guard let context = self.context else { return }
        self.isExpanded = true
        self.rows.replaceChildren(self.visibleRows(), context)
      }
      self.moreButton = button
      elements.append(
        button.padding(Inset(left: DiffViewMetrics.rowInset, top: 4, right: DiffViewMetrics.rowInset, bottom: 4))
          .frame(maxWidth: .infinity, alignment: .leading)
      )
      button.title?.text = "Show \(hidden) more lines"
    }
    return elements
  }

  public func setTitle(_ title: String, _ context: UIContext) {
    guard title != self.title else { return }
    self.title = title
    self.titleText.setText(title, context)
  }

  public func setLines(_ lines: [DiffLine], _ context: UIContext) {
    guard lines != self.lines else { return }
    self.lines = lines
    if lines.count <= self.maxVisibleLines { self.isExpanded = false }
    self.rows.replaceChildren(self.visibleRows(), context)
  }

  /// What sits at the header's trailing edge: a Revert button.
  public func setActions(_ elements: [UIElement], _ context: UIContext) {
    self.actions.replaceChildren(elements, context)
  }
}
