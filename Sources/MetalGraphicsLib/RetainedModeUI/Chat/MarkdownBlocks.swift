import Foundation
import simd

/// A fenced code block as a `MarkdownText` shows it: what its action slot and `onCopyCode` are
/// told.
public struct MarkdownCodeBlock: Equatable, Sendable {
  /// Which code block of the text it is, from 0.
  public var index: Int
  /// The fence's language, "swift"; empty for none.
  public var language: String
  public var code: String

  public init(index: Int, language: String, code: String) {
    self.index = index
    self.language = language
    self.code = code
  }
}

/// A `MarkdownText`'s code blocks, tables, task boxes and images: their sizes.
public enum MarkdownBlockMetrics {
  /// The code block's bar: its language, the app's actions and Copy.
  public static let codeBarHeight: Float = 26
  public static let codeBarInset: Float = 8
  public static var codeBarFont: TextFont { Theme.current.typography.subheadline }
  public static let codeBarColor: float4 = .secondaryLabel
  /// How long Copy says "Copied" with a check.
  public static let copiedDuration: Double = 1.5
  public static let copyTitle = "Copy"
  public static let copiedTitle = "Copied"
  /// A table's cell padding and its outline.
  public static let cellPadding = Inset(vertical: 4, horizontal: 8)
  public static let tableBorder: Float = 0.5
  public static let tableHeaderFill: float4 = .fill
  /// A task's box.
  public static let checkboxSide: Float = 12
  public static let checkSide: Float = 8
  public static var checkboxRadius: Float { Theme.current.radii.xs }
  /// Down from the line's top to the box: centred on a body line.
  public static let checkboxTop: Float = 3
  /// Above and below a horizontal rule.
  public static let ruleInset: Float = 4
  /// What an image is shown at with no attachment provider to draw it.
  public static let missingImageColor: float4 = .tertiaryLabel
}

/// The look a token of a code block takes from an `EditorTheme`: its colour, weight and slant.
extension EditorTheme {
  func environment(for token: TextToken) -> TextEnvironment {
    var environment = TextEnvironment()
    guard let style = self[token] else { return environment }
    if let foreground = style.foreground { environment = environment.foregroundColor(foreground) }
    if let weight = style.weight { environment = environment.fontWeight(weight) }
    if let italic = style.italic { environment = environment.italic(italic) }
    if style.strikethrough { environment = environment.strikethrough(true) }
    return environment
  }
}

/// A fenced code block: a bar with the language, the app's actions and Copy, over the code in
/// the theme's mono type, highlighted by the styler its language picks. Its token colours are
/// the editor theme's, which differ by appearance, so it restyles its runs when the theme
/// changes (the only element of a `MarkdownText` that keeps more than roles).
final class MarkdownCodeView : SingleChildElement, ThemeObserving, WakeTarget {
  let block: MarkdownCodeBlock
  let text: Text
  private let tokens: [TextToken]
  private let copyIcon: AnimatedIcon
  private let copyLabel: Text
  private var copied = false
  private var editorTheme: EditorTheme?
  private weak var context: UIContext?
  var onCopy: ((MarkdownCodeBlock) -> Void)?

  init(_ block: MarkdownCodeBlock, styler: TextStyler?, actions: [UIElement]) {
    self.block = block
    let runs = MarkdownCode.runs(block.code, styler: styler)
    self.tokens = runs.map(\.token)
    let editor = Theme.current.editor
    self.editorTheme = editor
    self.text = Text(runs: runs.map { TextRun($0.text, style: editor.environment(for: $0.token)) })
      .font(MarkdownTextMetrics.codeFont)
    let icon = AnimatedIcon(.copyCheck, active: false).foregroundColor(.accent)
    self.copyIcon = icon
    let label = Text(MarkdownBlockMetrics.copyTitle)
    self.copyLabel = label
    super.init()
    let copy = Button(action: nil) {
      icon
      label
    }
    .buttonStyle(.borderless)
    copy.action = { [unowned self] in self.copy() }
    var bar: [UIElement] = [
      Text(block.language.isEmpty ? "code" : block.language)
        .font(MarkdownBlockMetrics.codeBarFont).foregroundColor(MarkdownBlockMetrics.codeBarColor).lineLimit(1),
      Spacer(),
    ]
    bar.append(contentsOf: actions)
    bar.append(copy)
    let header = HStack(spacing: MarkdownTextMetrics.itemSpacing) { bar }
      .padding(Inset(left: MarkdownBlockMetrics.codeBarInset, right: MarkdownBlockMetrics.codeBarInset))
      .frame(height: MarkdownBlockMetrics.codeBarHeight)
    let card = VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      self.text
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MarkdownTextMetrics.codePadding)
    }
    .background(MarkdownTextMetrics.codeFill, in: .rect(cornerRadius: MarkdownTextMetrics.codeRadius))
    self.applyContent([card])
  }

  /// Writes the code to the pasteboard (on the main thread, `Pasteboard.write`) and shows
  /// "Copied" for a moment.
  func copy() {
    Pasteboard.write(self.block.code)
    self.onCopy?(self.block)
    guard let context = self.context else { return }
    self.setCopied(true, context)
    context.requestWake(at: context.clock() + MarkdownBlockMetrics.copiedDuration, for: self)
  }

  private func setCopied(_ copied: Bool, _ context: UIContext) {
    guard copied != self.copied else { return }
    self.copied = copied
    self.copyIcon.setActive(copied, context)
    self.copyLabel.setText(copied ? MarkdownBlockMetrics.copiedTitle : MarkdownBlockMetrics.copyTitle, context)
  }

  func wake(_ context: UIContext, now: Double) {
    self.setCopied(false, context)
  }

  override func mount(_ context: UIContext) {
    self.context = context
    context.addThemeObserver(self)
    self.themeDidChange(context.theme(for: self), context)
  }

  override func unmount(_ context: UIContext) {
    context.removeThemeObserver(self)
    context.cancelWake(for: self)
    self.setCopied(false, context)
    self.context = nil
  }

  func themeDidChange(_ theme: Theme, _ context: UIContext) {
    guard theme.editor != self.editorTheme else { return }
    self.editorTheme = theme.editor
    for (index, token) in self.tokens.enumerated() {
      self.text.setRunStyle(Text.RunStyle(index, theme.editor.environment(for: token)), context)
    }
  }
}

/// A task item's box: an outline, or the accent with a check. Read-only.
enum MarkdownCheckbox {
  static func make(checked: Bool) -> UIElement {
    let side = MarkdownBlockMetrics.checkboxSide
    let shape = UIShape.rect(cornerRadius: MarkdownBlockMetrics.checkboxRadius)
    if checked {
      return Image(icon: .checkmark).resizable().foregroundColor(.accentForeground)
        .frame(width: MarkdownBlockMetrics.checkSide, height: MarkdownBlockMetrics.checkSide)
        .frame(width: side, height: side)
        .background(.accent, in: shape)
    }
    return Rectangle(.clear).frame(width: side, height: side).border(.border, width: 1, in: shape)
  }
}

/// An image block, drawn by the app's attachment provider at the size it gives for the width
/// offered; its alt text in a quiet line when there is no provider.
final class MarkdownImageView : SingleChildElement {
  let id: TextAttachmentID
  let source: String
  private weak var provider: TextAttachmentProvider?
  private var size: float2 = .zero

  init(alt: String, source: String, provider: TextAttachmentProvider?) {
    self.source = source
    self.id = TextAttachmentID(Self.hash(source))
    self.provider = provider
    super.init()
    if let provider {
      self.applyContent([provider.makeElement(for: self.id, source: source)])
    } else {
      let label = alt.isEmpty ? source : alt
      self.applyContent([Text(label).font(MarkdownTextMetrics.bodyFont).italic().foregroundColor(MarkdownBlockMetrics.missingImageColor)])
    }
  }

  /// FNV-1a over the source's bytes: the same image, the same id, in every window.
  static func hash(_ source: String) -> Int {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in source.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x100_0000_01b3
    }
    return Int(truncatingIfNeeded: hash)
  }

  override func getSize() -> float2 { self.size }

  private func fitted(_ proposal: ProposedSize) -> float2? {
    guard let provider = self.provider else { return nil }
    return provider.size(for: self.id, source: self.source, maxWidth: proposal.width ?? .infinity)
  }

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    self.fitted(proposal) ?? self.child?.measure(proposal) ?? .zero
  }

  override func calcSize(_ proposal: ProposedSize) -> float2 {
    if let size = self.fitted(proposal) {
      _ = self.child?.layoutSize(ProposedSize(size))
      self.size = size
    } else {
      self.size = self.child?.layoutSize(proposal) ?? .zero
    }
    return self.size
  }

  override func calcPosition(_ position: float2) {
    if let child = self.child { self.place(child, at: position, in: position) }
  }
}
