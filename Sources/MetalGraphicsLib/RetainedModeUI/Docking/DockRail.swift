import simd

// The `.rail` tab style: a group's tabs as a column of icon tiles on its left, the shown panel
// beside it. A press on a tile hands itself to the area (`DockArea.pickUp(.railTab)`), which
// takes a drag past the threshold as a pill tab's pick-up, and a release without one as a click.
// Hover and press only redraw; nothing here runs per frame.

/// The rail's numbers: a 40 pt column, 28 pt tiles from y 8, 4 pt apart, a hairline on its edge.
enum RailMetrics {
  static let width: Float = 40
  static let tile: Float = 28
  static let top: Float = 8
  static let spacing: Float = 4
  static let hairline: Float = 0.5

  /// Between two tiles' tops.
  static var pitch: Float { tile + spacing }
  /// Where the shown panel starts: after the column and its hairline.
  static var contentX: Float { width + hairline }
  /// A tile's left, in the column.
  static var tileX: Float { ((width - tile) * 0.5).rounded() }

  /// Where tile `index` starts, from its group's top left.
  static func tileOrigin(_ index: Int) -> float2 {
    float2(tileX, top + Float(index) * pitch)
  }
}

/// One tab of a rail group: a 28 pt tile with the panel's icon, or the first letter of its title
/// when it has none, and the title as a tooltip on its right, clear of the tiles below.
final class DockRailItem : SingleChildElement {
  let panel: String
  /// A press on the tile: its group picks the panel up, or takes the release as a click.
  var onPickUp: ((Input) -> Void)? {
    didSet { self.tile.onPickUp = self.onPickUp }
  }
  private let tile = DockRailTile()
  private let help: HelpElement

  var isSelected: Bool { self.tile.isSelected }
  private(set) var position: float2 = .zero

  init(panel: String) {
    self.panel = panel
    let tile = self.tile
    self.help = HelpElement("", edge: .trailing) { tile }
    super.init()
    self.applyContent([self.help])
  }

  /// Brings the tile up to the panel's title, icon and whether it is the shown one.
  func update(title: String, icon: ThemeIcon?, selected: Bool, _ context: UIContext) {
    self.help.setText(title, context)
    self.tile.setLetter(String(title.first.map { Character($0.uppercased()) } ?? "?"), context)
    self.tile.setIcon(icon, context)
    self.tile.setSelected(selected, context)
  }

  func clearPress(_ context: UIContext) {
    self.tile.setPressed(false, context)
  }

  override func calcPosition(_ position: float2) {
    self.position = position
    super.calcPosition(position)
  }
}

/// The tile itself: its fill, the glyph or the letter, and what takes the press.
final class DockRailTile : MultiChildElement {
  var onPickUp: ((Input) -> Void)?
  private let fill = DockRailFill()
  private let image = Image(svg: ThemeIcon.layers.svg).foregroundColor(.secondaryLabel)
  private let letter: Text
  private let press = HittableView {}
  private var iconKind: ThemeIcon?
  private weak var context: UIContext?
  private(set) var isSelected = false
  private var size: float2 = .zero

  override init() {
    var font = Theme.current.typography.callout
    font.weight = .semibold
    self.letter = Text("").font(font).foregroundColor(.secondaryLabel).lineLimit(1)
    super.init()
    self.image.isHidden = true
    self.fill.tile = self
    self.press.onPress = { [unowned self] down, input in
      guard down else { return }
      self.setPressed(true, self.context)
      self.onPickUp?(input)
    }
    self.press.onHover = { [unowned self] hovered, _ in
      self.fill.isHovered = hovered
      self.context?.invalidate(.render)
    }
    self.applyContent([self.fill, self.image, self.letter, self.press])
  }

  override func mount(_ context: UIContext) {
    self.context = context
  }

  override func unmount(_ context: UIContext) {
    self.context = nil
    self.fill.isHovered = false
    self.fill.isPressed = false
  }

  func setPressed(_ value: Bool, _ context: UIContext?) {
    guard value != self.fill.isPressed else { return }
    self.fill.isPressed = value
    context?.invalidate(.render)
  }

  func setLetter(_ value: String, _ context: UIContext) {
    guard value != self.letter.text else { return }
    self.letter.setText(value, context)
  }

  func setIcon(_ icon: ThemeIcon?, _ context: UIContext) {
    guard icon != self.iconKind else { return }
    self.iconKind = icon
    if let icon { self.image.setIcon(icon, context) }
    // The glyph or the letter, whichever the tile has.
    self.image.isHidden = icon == nil
    self.letter.isHidden = icon != nil
    context.invalidate([.layout, .treeOrder])
  }

  func setSelected(_ value: Bool, _ context: UIContext) {
    guard value != self.isSelected else { return }
    self.isSelected = value
    self.fill.isSelected = value
    let color: float4 = value ? .accent : .secondaryLabel
    self.image.setForegroundColor(color, context)
    self.letter.setForegroundColor(color, context)
    context.invalidate(.render)
  }

  override func getSize() -> float2 { self.size }

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    float2(repeating: RailMetrics.tile)
  }

  override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = float2(repeating: RailMetrics.tile)
    _ = self.fill.layoutSize(ProposedSize(self.size))
    _ = self.image.layoutSize(.unspecified)
    _ = self.letter.layoutSize(.unspecified)
    _ = self.press.layoutSize(ProposedSize(self.size))
    return self.size
  }

  override func calcPosition(_ position: float2) {
    self.fill.layoutPosition(position)
    self.press.layoutPosition(position)
    for glyph in [self.image, self.letter] as [UIElement] {
      let size = glyph.getSize()
      glyph.layoutPosition(position + ((self.size - size) * 0.5).rounded(.toNearestOrAwayFromZero))
    }
  }
}

/// A tile's rounded fill: the selection, else pressed, else hover, else none.
final class DockRailFill : FormGraphic {
  weak var tile: DockRailTile?
  var isSelected = false
  var isHovered = false
  var isPressed = false

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    proposal.replacingUnspecified(with: .zero)
  }

  override func draw(_ renderer: Graphics2D, origin: float2, size: float2, scale: Float, opacity: Float) {
    let color: float4
    if self.isSelected {
      color = .selection
    } else if self.isPressed {
      color = .pressed
    } else if self.isHovered {
      color = .hover
    } else {
      return
    }
    renderer.draw(
      roundedRect: origin, size: size, radii: float4(repeating: renderer.theme.radii.md * scale),
      color: color.withAlpha(opacity)
    )
  }
}
