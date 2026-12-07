import Foundation
import simd

/// Where a tool call is.
public enum ToolCallStatus: Sendable, Equatable {
  case running, waiting, succeeded, failed, denied, cancelled
}

/// A `ToolCallCard`'s sizes, type and colours.
public enum ToolCallCardMetrics {
  public static let headerHeight: Float = 28
  public static let inset: Float = 8
  public static let headerSpacing: Float = 6
  /// The status glyph's square.
  public static let glyphSide: Float = 12
  public static let borderWidth: Float = 0.5
  public static var radius: Float { Theme.current.radii.md }
  public static var nameFont: TextFont {
    .system(size: Theme.current.typography.callout.size, weight: .medium, design: .monospaced)
  }
  public static var summaryFont: TextFont { Theme.current.typography.callout }
  public static var durationFont: TextFont { Theme.current.typography.subheadline }
  public static var captionFont: TextFont { Theme.current.typography.subheadline }
  /// Arguments and result.
  public static var detailFont: TextFont { Theme.current.typography.monoSmall }
  public static let detailPadding: Float = 6
  public static var detailRadius: Float { Theme.current.radii.sm }
  public static let detailSpacing: Float = 4
  public static let footerSpacing: Float = 4
  public static let fill: float4 = .card
  public static let borderColor: float4 = .border
  public static let detailFill: float4 = .fill

  /// "0.4 s" under ten seconds, "12 s" from there.
  public static func durationText(_ seconds: Double) -> String {
    seconds < 10 ? String(format: "%.1f s", max(seconds, 0)) : String(format: "%.0f s", seconds)
  }
}

/// One call to a tool, as a card: a status glyph, the tool's name, a one-line summary and how
/// long it took; under it, always, chips and an image; and, when opened, its arguments and
/// result. Not in SwiftUI.
///
///     let card = ToolCallCard(name: "update_objects", summary: "Cube \u{2192} red")
///     card.setStatus(.succeeded, context)
///     card.setDuration(0.4, context)
///
/// While `.running` its glyph is the animated spinner, which steps on timed wakes; in any other
/// status nothing on the card animates, and an idle card costs nothing.
public final class ToolCallCard : SingleChildElement {
  public private(set) var name: String
  public private(set) var summary: String
  public private(set) var status: ToolCallStatus
  public private(set) var duration: Double?
  public private(set) var arguments: String = ""
  public private(set) var result: String?
  public private(set) var isExpanded = false
  /// Called with the new value when a tap on the header opens or closes the card.
  public var onExpandedChange: ((Bool) -> Void)?

  private let glyphSlot: Frame
  private var glyphs: [ToolCallStatus: UIElement] = [:]
  private var spinner: AnimatedIcon?
  private let nameText: Text
  private let summaryText: Text
  private var durationText: Text?
  private let chevron: AnimatedIcon
  private let headerRow: HStack
  private let header: UIElement
  private let footerRow = HStack(spacing: ToolCallCardMetrics.footerSpacing)
  private var footer: UIElement?
  private var media: UIElement?
  private var mediaSource: UIElement?
  private let argumentsText: Text
  private let resultText: Text
  private var detail: UIElement!
  private let column = VStack(alignment: .leading, spacing: 0)
  private weak var context: UIContext?

  public init(name: String, summary: String, status: ToolCallStatus = .running) {
    self.name = name
    self.summary = summary
    self.status = status
    let nameText = Text(name).font(ToolCallCardMetrics.nameFont).foregroundColor(.label).lineLimit(1)
    self.nameText = nameText
    let summaryText = Text(summary)
      .font(ToolCallCardMetrics.summaryFont)
      .foregroundColor(.secondaryLabel)
      .lineLimit(1)
      .truncationMode(.tail)
    self.summaryText = summaryText
    let chevron = AnimatedIcon(.chevronRight, active: false).foregroundColor(.secondaryLabel)
    self.chevron = chevron
    self.glyphSlot = ChatChrome.glyphSlot(side: ToolCallCardMetrics.glyphSide, EmptyElement())
    self.argumentsText = Text("").font(ToolCallCardMetrics.detailFont)
    self.resultText = Text("").font(ToolCallCardMetrics.detailFont)
    let row = HStack(spacing: ToolCallCardMetrics.headerSpacing)
    self.headerRow = row
    let hit = row
      .padding(Inset(left: ToolCallCardMetrics.inset, right: ToolCallCardMetrics.inset))
      .frame(height: ToolCallCardMetrics.headerHeight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .onTap { _ in }
    hit.pointerStyle = .link
    self.header = hit
    super.init()
    self.glyphSlot.child = self.glyph(for: status)
    row.applyContent(self.headerContent())
    self.column.applyContent([hit])
    let shape = UIShape.rect(cornerRadius: ToolCallCardMetrics.radius)
    self.applyContent([
      self.column
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(shape)
        .background(ToolCallCardMetrics.fill, in: shape)
        .border(ToolCallCardMetrics.borderColor, width: ToolCallCardMetrics.borderWidth, in: shape)
    ])
    self.detail = self.makeDetail()
    hit.onTap = { [unowned self] _ in
      guard let context = self.context else { return }
      self.setIsExpanded(!self.isExpanded, context)
      self.onExpandedChange?(self.isExpanded)
    }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  // MARK: - Parts

  private func headerContent() -> [UIElement] {
    var children: [UIElement] = [self.glyphSlot, self.nameText, self.summaryText, Spacer(minLength: 4)]
    if let duration = self.duration {
      let text = self.durationText ?? Text(ToolCallCardMetrics.durationText(duration))
        .font(ToolCallCardMetrics.durationFont)
        .foregroundColor(.tertiaryLabel)
        .lineLimit(1)
      self.durationText = text
      children.append(text)
    }
    children.append(self.chevron)
    return children
  }

  /// The glyph of a status: made once, kept. The spinner is the only one that moves.
  private func glyph(for status: ToolCallStatus) -> UIElement {
    if let glyph = self.glyphs[status] { return glyph }
    let side = ToolCallCardMetrics.glyphSide
    let glyph: UIElement
    switch status {
    case .running:
      let spinner = AnimatedIcon(.spinner, trigger: .none, loop: true).foregroundColor(.accent).iconSize(side)
      self.spinner = spinner
      glyph = spinner
    case .waiting:
      glyph = ChatChrome.dot(side: 8, color: .warning)
    case .succeeded:
      glyph = Image(icon: .checkmark).foregroundColor(.success)
    case .failed:
      glyph = Image(icon: .xmark).foregroundColor(.destructive)
    case .denied:
      glyph = Image(icon: .xmark).foregroundColor(.secondaryLabel)
    case .cancelled:
      glyph = Rectangle(.tertiaryLabel).frame(width: 8, height: 1.5)
    }
    self.glyphs[status] = glyph
    return glyph
  }

  private func makeDetail() -> UIElement {
    let block = { (text: Text) -> UIElement in
      text
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ToolCallCardMetrics.detailPadding)
        .background(ToolCallCardMetrics.detailFill, in: .rect(cornerRadius: ToolCallCardMetrics.detailRadius))
    }
    var children: [UIElement] = [
      Text("Arguments").font(ToolCallCardMetrics.captionFont).foregroundColor(.secondaryLabel),
      block(self.argumentsText),
    ]
    if self.result != nil {
      children.append(Text("Result").font(ToolCallCardMetrics.captionFont).foregroundColor(.secondaryLabel))
      children.append(block(self.resultText))
    }
    let inset = ToolCallCardMetrics.inset
    return VStack(alignment: .leading, spacing: ToolCallCardMetrics.detailSpacing) { () -> [UIElement] in return children }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Inset(left: inset, top: 0, right: inset, bottom: inset))
  }

  private func columnContent() -> [UIElement] {
    var children: [UIElement] = [self.header]
    if let footer = self.footer { children.append(footer) }
    if let media = self.media { children.append(media) }
    if self.isExpanded { children.append(self.detail) }
    return children
  }

  private func rebuild(_ context: UIContext) {
    self.column.replaceChildren(self.columnContent(), context)
  }

  // MARK: - Setters

  public func setStatus(_ status: ToolCallStatus, _ context: UIContext) {
    guard status != self.status else { return }
    let wasRunning = self.status == .running
    self.status = status
    if wasRunning { self.spinner?.setLoop(false, context) }
    self.glyphSlot.setChild(self.glyph(for: status), context)
    if status == .running { self.spinner?.setLoop(true, context) }
  }

  public func setSummary(_ summary: String, _ context: UIContext) {
    guard summary != self.summary else { return }
    self.summary = summary
    self.summaryText.setText(summary, context)
  }

  /// How long the call took, in seconds; nil hides it.
  public func setDuration(_ seconds: Double?, _ context: UIContext) {
    guard seconds != self.duration else { return }
    let had = self.duration != nil
    self.duration = seconds
    if let seconds, had {
      self.durationText?.setText(ToolCallCardMetrics.durationText(seconds), context)
    } else {
      self.durationText?.setText(seconds.map(ToolCallCardMetrics.durationText) ?? "", context)
      self.headerRow.replaceChildren(self.headerContent(), context)
    }
  }

  /// What the call was given and what it returned; shown only while the card is open.
  public func setDetail(arguments: String, result: String?, _ context: UIContext) {
    guard arguments != self.arguments || result != self.result else { return }
    let hadResult = self.result != nil
    self.arguments = arguments
    self.result = result
    self.argumentsText.setText(arguments, context)
    self.resultText.setText(result ?? "", context)
    if hadResult != (result != nil) {
      self.detail = self.makeDetail()
      if self.isExpanded { self.rebuild(context) }
    }
  }

  /// A row under the header that is always shown: chips. Nothing hides the row.
  public func setFooter(_ elements: [UIElement], _ context: UIContext) {
    let shown = !elements.isEmpty
    self.footerRow.replaceChildren(elements, context)
    guard shown != (self.footer != nil) else { return }
    let inset = ToolCallCardMetrics.inset
    self.footer = shown ? self.footerRow.padding(Inset(left: inset, right: inset, bottom: inset - 2)) : nil
    self.rebuild(context)
  }

  /// An image under the footer, always shown; nil for none.
  public func setMedia(_ element: UIElement?, _ context: UIContext) {
    guard element !== self.mediaSource else { return }
    self.mediaSource = element
    let inset = ToolCallCardMetrics.inset
    self.media = element.map { $0.padding(Inset(left: inset, right: inset, bottom: inset)) }
    self.rebuild(context)
  }

  public func setIsExpanded(_ expanded: Bool, _ context: UIContext) {
    guard expanded != self.isExpanded else { return }
    self.isExpanded = expanded
    self.chevron.setActive(expanded, context)
    self.rebuild(context)
  }
}
