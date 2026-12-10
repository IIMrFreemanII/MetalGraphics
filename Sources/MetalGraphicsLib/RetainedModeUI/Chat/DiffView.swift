import Foundation
import simd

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

/// A unified diff as a card: a title with actions in its header, and a row per line with the old
/// and new line numbers, a marker, and the text on a green or red wash. Long diffs show their
/// first lines and a button for the rest. A changed line pair also colours the words that
/// differ. Not in SwiftUI.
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
      ] + Self.textRuns(line, prefix: marker + " ")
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

  /// The line's text as runs: the words in `changes` in the line's hue and semibold, the rest plain.
  private static func textRuns(_ line: DiffLine, prefix: String) -> [TextRun] {
    guard !line.changes.isEmpty, line.kind == .added || line.kind == .removed else { return [TextRun(prefix + line.text)] }
    let changed = TextEnvironment()
      .foregroundColor(line.kind == .added ? .success : .destructive)
      .fontWeight(.semibold)
    let chars = Array(line.text)
    var runs: [TextRun] = []
    var lead = prefix
    var at = 0
    for range in line.changes {
      let lower = min(max(range.lowerBound, at), chars.count)
      let upper = min(max(range.upperBound, lower), chars.count)
      guard upper > lower else { continue }
      if lower > at || !lead.isEmpty {
        runs.append(TextRun(lead + String(chars[at..<lower])))
        lead = ""
      }
      runs.append(TextRun(String(chars[lower..<upper]), style: changed))
      at = upper
    }
    if at < chars.count || !lead.isEmpty { runs.append(TextRun(lead + String(chars[min(at, chars.count)...]))) }
    return runs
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
