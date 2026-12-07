import simd

/// Whether what a `ReferenceChip` names is as it was.
public enum ReferenceChipState: Sendable, Equatable {
  case normal
  /// It has a new name; the chip shows that one and says the old one on hover.
  case renamed(previous: String)
  /// It is gone; the chip is struck through and says why on hover.
  case deleted(note: String)
}

/// A `ReferenceChip`'s sizes, type and colours.
public enum ReferenceChipMetrics {
  public static let height: Float = 18
  public static var radius: Float { Theme.current.radii.xs + 1 }
  public static let padding: Float = 5
  public static let tileSide: Float = 12
  public static var tileRadius: Float { Theme.current.radii.xs }
  public static let gap: Float = 4
  public static let removeSide: Float = 8
  public static let maxLabelWidth: Float = 180
  public static let letterFont = TextFont.system(size: 9, weight: .bold)
  public static var labelFont: TextFont { Theme.current.typography.callout }
  public static let tileAlpha: Float = 0.14
  public static let hoverAlpha: Float = 0.24

  /// The width a label takes: its text on one line, whole points, at most `maxLabelWidth`.
  static func labelWidth(_ label: String) -> Float {
    let layout = layoutText(
      runs: [TextRunInput(string: label, style: TextRunStyle(font: Self.labelFont))],
      paragraph: TextParagraph(), maxSize: nil, keepsFirstLine: true
    )
    return min(layout.size.x.rounded(.up), Self.maxLabelWidth)
  }
}

/// A small inline chip naming one thing: a coloured tile with its letter, and its name. It
/// tells when the thing was renamed or deleted, can be tapped, and can carry a \u{2715} to remove
/// it. Not in SwiftUI.
///
///     let chip = ReferenceChip(letter: "C", hue: .orange, label: "Cube")
///     chip.onTap = { select(cube) }
///
/// It lays out at `ReferenceChip.size(letter:label:removable:)` exactly, so a text editor can
/// reserve the room for it in a line.
public final class ReferenceChip : SingleChildElement {
  public private(set) var letter: String
  public let hue: ThemeHue
  public private(set) var label: String
  public private(set) var state: ReferenceChipState

  /// A tap on the chip. Setting it gives the chip a pointing hand.
  public var onTap: (() -> Void)? {
    didSet {
      let style: PointerStyle? = self.onTap != nil ? .link : nil
      if let context = self.context { self.hit.setPointerStyle(style, context) } else { self.hit.pointerStyle = style }
    }
  }
  /// The pointer entering and leaving the chip.
  public var onHoverChange: ((Bool) -> Void)?
  /// Setting it shows a \u{2715} at the trailing edge that calls it when tapped; nil removes the \u{2715}.
  public var onRemove: (() -> Void)? {
    didSet {
      guard (oldValue != nil) != (self.onRemove != nil) else { return }
      if let context = self.context {
        self.row.replaceChildren(self.rowContent(), context)
      } else {
        self.row.applyContent(self.rowContent())
      }
    }
  }

  public static let height: Float = ReferenceChipMetrics.height

  /// What a chip with this letter and label lays out at, in points.
  public static func size(letter: String, label: String, removable: Bool = false) -> float2 {
    var width = ReferenceChipMetrics.padding * 2 + ReferenceChipMetrics.tileSide + ReferenceChipMetrics.gap
      + ReferenceChipMetrics.labelWidth(label)
    if removable { width += ReferenceChipMetrics.gap + ReferenceChipMetrics.removeSide }
    return float2(width, ReferenceChipMetrics.height)
  }

  private let tile: UIElement
  private let letterText: Text
  private let labelText: Text
  private let labelFrame: Frame
  private let removeButton: UIElement
  private let row: HStack
  private let fill: Background
  private let hit: HittableView
  private let help: HelpElement
  private var isHovered = false
  private weak var context: UIContext?

  public init(letter: String, hue: ThemeHue, label: String, state: ReferenceChipState = .normal) {
    self.letter = letter
    self.hue = hue
    self.label = label
    self.state = state
    let letterText = Text(letter).font(ReferenceChipMetrics.letterFont).foregroundColor(.accentForeground).lineLimit(1)
    self.letterText = letterText
    self.tile = letterText
      .frame(width: ReferenceChipMetrics.tileSide, height: ReferenceChipMetrics.tileSide)
      .background(.hue(hue), in: .rect(cornerRadius: ReferenceChipMetrics.tileRadius))
    let labelText = Text(label).font(ReferenceChipMetrics.labelFont).lineLimit(1)
    self.labelText = labelText
    let labelFrame = Frame(width: ReferenceChipMetrics.labelWidth(label), alignment: .leading) { labelText }
    self.labelFrame = labelFrame
    self.removeButton = Image(icon: .xmark).foregroundColor(.secondaryLabel).onTap { _ in }
    self.row = HStack(spacing: ReferenceChipMetrics.gap)
    let fill = self.row
      .padding(Inset(left: ReferenceChipMetrics.padding, right: ReferenceChipMetrics.padding))
      .frame(height: ReferenceChipMetrics.height)
      .background(Self.fillColor(hue, state, hovered: false), in: .rect(cornerRadius: ReferenceChipMetrics.radius))
    self.fill = fill
    let hit = fill.onHover { _, _ in }
    self.hit = hit
    self.help = HelpElement(Self.tooltip(state)) { hit }
    super.init()
    self.row.applyContent(self.rowContent())
    self.applyContent([self.help])
    self.applyState(state, nil)
    hit.onHover = { [unowned self] hovered, _ in self.setHovered(hovered) }
    hit.onTap = { [unowned self] _ in self.onTap?() }
    (self.removeButton as? HittableView)?.onTap = { [unowned self] _ in self.onRemove?() }
  }

  private func rowContent() -> [UIElement] {
    var children: [UIElement] = [self.tile, self.labelFrame]
    if self.onRemove != nil { children.append(self.removeButton) }
    return children
  }

  private static func fillColor(_ hue: ThemeHue, _ state: ReferenceChipState, hovered: Bool) -> float4 {
    if case .deleted = state { return hovered ? .fillHover : .fill }
    return .hue(hue).withAlpha(hovered ? ReferenceChipMetrics.hoverAlpha : ReferenceChipMetrics.tileAlpha)
  }

  private static func tooltip(_ state: ReferenceChipState) -> String {
    switch state {
    case .normal: ""
    case .renamed(let previous): "Was \u{201C}\(previous)\u{201D}"
    case .deleted(let note): note
    }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
    self.isHovered = false
  }

  private func setHovered(_ hovered: Bool) {
    guard hovered != self.isHovered else { return }
    self.isHovered = hovered
    if let context = self.context {
      self.fill.setColor(Self.fillColor(self.hue, self.state, hovered: hovered), context)
    } else {
      self.fill.color = Self.fillColor(self.hue, self.state, hovered: hovered)
    }
    self.onHoverChange?(hovered)
  }

  /// Applies `state` to the label's look and the tooltip. `context` is nil before mounting.
  private func applyState(_ state: ReferenceChipState, _ context: UIContext?) {
    var struck = false
    if case .deleted = state { struck = true }
    let color: float4 = struck ? .secondaryLabel : .label
    let decoration: TextDecorationStyle? = struck ? TextDecorationStyle() : nil
    if let context {
      self.labelText.setForegroundColor(color, context)
      self.labelText.restyleLayout(\.strikethrough, decoration, context, nil)
      self.fill.setColor(Self.fillColor(self.hue, state, hovered: self.isHovered), context)
      self.help.setText(Self.tooltip(state), context)
    } else {
      _ = self.labelText.foregroundColor(color)
      if struck { _ = self.labelText.strikethrough() }
    }
  }

  public func setLabel(_ label: String, _ context: UIContext) {
    guard label != self.label else { return }
    self.label = label
    self.labelText.setText(label, context)
    self.labelFrame.setWidth(ReferenceChipMetrics.labelWidth(label), context)
  }

  public func setState(_ state: ReferenceChipState, _ context: UIContext) {
    guard state != self.state else { return }
    self.state = state
    self.applyState(state, context)
  }
}
