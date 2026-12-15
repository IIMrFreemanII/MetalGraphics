import simd

/// A colour, picked in a popover: `ColorPicker("Tint", selection: $tint, supportsOpacity: true)`.
///
/// The row shows a colour well; a click on it opens swatches to pick from, and hue, saturation
/// and brightness sliders — and opacity, when `supportsOpacity` — to fine-tune. The selection is
/// a `float4`, the library's colour.
public final class ColorPicker : FormControl {
  public private(set) var selection: float4
  public let supportsOpacity: Bool
  /// Where a pick reports the new colour. `@Component` arms it with the binding's write-back.
  public var onSelectionChange: ((float4) -> Void)?

  private let label: Text
  private let well = ColorWellFace()
  private let wellButton: HittableView
  private var popover: PopoverHandle?
  /// The open popover's swatches and sliders.
  private var panel: ColorPickerPanel?

  public init(_ label: String, selection: float4, supportsOpacity: Bool = true, onSelectionChange: ((float4) -> Void)? = nil) {
    self.selection = selection
    self.supportsOpacity = supportsOpacity
    self.onSelectionChange = onSelectionChange
    let label = Text(label).font(FormMetrics.font).foregroundColor(FormMetrics.labelColor)
    self.label = label
    self.well.color = selection
    let well = self.well
    let button = HittableView(onTap: nil) { well }
    self.wellButton = button
    super.init(content: HStack(spacing: FormMetrics.labelSpacing) {
      if !label.text.isEmpty {
        label
        Spacer()
      }
      button
    })
    button.onTap = { [unowned self] _ in self.open() }
  }

  /// A hand-built picker over a binding. In a `@Component` body `$state` is lowered instead.
  public convenience init(_ label: String, selection: Binding<float4>, supportsOpacity: Bool = true) {
    self.init(label, selection: selection.wrappedValue, supportsOpacity: supportsOpacity)
    self.onSelectionChange = { [unowned self] color in
      selection.wrappedValue = color
      if let context = self.context { self.setSelection(selection.wrappedValue, context) }
    }
  }

  public override func unmount(_ context: UIContext) {
    if let popover = self.popover { context.dismissPopover(popover, animated: false) }
    super.unmount(context)
  }

  // MARK: - Popover

  private func open() {
    guard !self.isDisabled, let context = self.context, self.popover?.isPresented != true else { return }
    let panel = ColorPickerPanel(selection: self.selection, supportsOpacity: self.supportsOpacity) { [unowned self] color in
      self.report(color)
    }
    self.panel = panel
    self.popover = context.presentPopover(panel, anchor: self.wellButton) { [weak self] in
      self?.popover = nil
      self?.panel = nil
    }
  }

  private func report(_ color: float4) {
    guard !self.isDisabled, let report = self.onSelectionChange, color != self.selection else { return }
    self.commit { report(color) }
  }

  // MARK: - Setters

  public func setSelection(_ value: float4, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.selection else { return }
    self.selection = value
    self.well.setColor(value, context, animation: animation)
    self.panel?.setSelection(value, context)
  }

  public func setLabel(_ value: String, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.label.text else { return }
    self.label.setText(value, context, animation: animation)
  }
}

/// What a `ColorPicker`'s well opens: a grid of swatches, the selection ringed, and hue,
/// saturation and brightness sliders, with opacity when `supportsOpacity`. Put it in a popover,
/// or in a panel of an app's own.
///
///     ColorPickerPanel(selection: tint) { color in tint = color }
public final class ColorPickerPanel : SingleChildElement {
  public private(set) var selection: float4
  public let supportsOpacity: Bool
  /// Where a pick or a slide reports the new colour.
  public var onSelectionChange: ((float4) -> Void)?

  /// Hue, saturation and brightness, kept apart from the selection so a grey keeps its hue while
  /// the saturation slider passes through zero.
  private var hsb: HSBColor
  /// The colour this last reported: when it comes back as the selection, the channels stay as
  /// the slider left them.
  private var reported: float4?
  private var sliders: [Slider] = []
  private var swatches: [ColorSwatch] = []

  /// 12 hues in three shades, and a row of greys.
  public static var palette: [[float4]] { ColorSwatches.standard }

  public init(selection: float4, supportsOpacity: Bool = true, onSelectionChange: ((float4) -> Void)? = nil) {
    self.selection = selection
    self.supportsOpacity = supportsOpacity
    self.onSelectionChange = onSelectionChange
    self.hsb = HSBColor(rgb: selection)
    super.init()

    let grid = VStack(alignment: .leading, spacing: 4)
    grid.applyContent(Self.palette.map { colors in
      let row = HStack(spacing: 4)
      row.applyContent(colors.map { color in
        let swatch = ColorSwatch(color)
        swatch.isSelected = color == selection
        self.swatches.append(swatch)
        return HittableView(onTap: { [unowned self] _ in self.pick(color) }) { swatch }
      })
      return row
    })

    var channels: [(String, Float)] = [("Hue", self.hsb.hue), ("Saturation", self.hsb.saturation), ("Brightness", self.hsb.brightness)]
    if supportsOpacity { channels.append(("Opacity", selection.w)) }
    self.sliders = channels.enumerated().map { index, channel in
      Slider(value: channel.1, in: 0 ... 1) { [unowned self] value in self.slide(index, Float(value)) }
    }
    let rows = VStack(alignment: .leading, spacing: 6)
    rows.applyContent(zip(channels, self.sliders).map { channel, slider in
      HStack(spacing: 8) {
        Text(channel.0).font(FormMetrics.captionFont).foregroundColor(FormMetrics.secondaryColor)
          .frame(width: 70, alignment: .leading)
        slider
      }
    })

    self.applyContent([
      VStack(alignment: .leading, spacing: 12) {
        grid
        rows.frame(width: 12 * ColorSwatch.size + 11 * 4)
      }
      .padding(12)
    ])
  }

  private func pick(_ color: float4) {
    var color = color
    if !self.supportsOpacity { color.w = 1 } else { color.w = self.selection.w }
    self.hsb = HSBColor(rgb: color)
    self.report(color)
  }

  /// A slider moved: channel 0–2 is hue, saturation, brightness; 3 is opacity.
  private func slide(_ channel: Int, _ value: Float) {
    var alpha = self.selection.w
    switch channel {
    case 0: self.hsb.hue = value
    case 1: self.hsb.saturation = value
    case 2: self.hsb.brightness = value
    default: alpha = value
    }
    self.report(self.hsb.rgb(alpha: alpha))
  }

  private func report(_ color: float4) {
    guard color != self.selection else { return }
    self.reported = color
    self.onSelectionChange?(color)
  }

  public func setSelection(_ value: float4, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.selection else { return }
    self.selection = value
    // A colour from elsewhere resets the channels; one from here already set them.
    if value != self.reported { self.hsb = HSBColor(rgb: value) }
    self.reported = nil
    for swatch in self.swatches {
      swatch.setSelected(swatch.color == value || (swatch.color.xyz == value.xyz && !self.supportsOpacity), context)
    }
    let values = [self.hsb.hue, self.hsb.saturation, self.hsb.brightness, value.w]
    for (slider, value) in zip(self.sliders, values) {
      slider.setValue(value, context)
    }
  }
}

/// A colour on a rounded well, over a checkerboard when translucent: what a `ColorPicker` row
/// shows, 44 × 24, on its own for a spec or a toolbar.
///
///     ColorWell(.hue(.teal))
///
/// With `onColorChange` it is a control: it hovers and presses, takes focus (a ring), and a click
/// or Space or Return opens a popover with a `ColorPickerPanel`; each pick calls `onColorChange`
/// and updates the face, and closing the popover ends the edit.
///
///     ColorWell(tint, label: "Base colour") { tint = $0 }
public final class ColorWell : FormControl {
  /// Where a pick reports the new colour; setting it makes the well interactive. `@Component`
  /// arms it.
  public var onColorChange: ((float4) -> Void)? {
    didSet { self.syncInteractive() }
  }
  /// `true` when its panel opens, `false` when it closes: one edit session, e.g. one undo step.
  public var onEditingChanged: ((Bool) -> Void)?
  public let supportsOpacity: Bool

  private let face = ColorWellFace()
  private let hit: HittableView
  private let focusable: FocusableElement
  private var popover: PopoverHandle?
  private var panel: ColorPickerPanel?

  public init(
    _ color: float4, supportsOpacity: Bool = true, label: String = "", onColorChange: ((float4) -> Void)? = nil
  ) {
    self.supportsOpacity = supportsOpacity
    self.onColorChange = onColorChange
    let face = self.face
    face.color = color
    let hit = HittableView(onTap: nil) { face }
    self.hit = hit
    let focusable = FocusableElement(onColorChange != nil) { hit }
    self.focusable = focusable
    // Around the focusable: a key press goes to the handlers above the focused element.
    let keys = KeyPressElement(keys: [.space, .return], phases: [.down], action: nil) { focusable }
    let content: UIElement = label.isEmpty ? keys : keys.help(label)
    super.init(content: content)
    if !label.isEmpty { _ = self.accessibilityLabel(label) }
    hit.onTap = { [unowned self] _ in self.open() }
    hit.onHover = { [weak self] hovered, _ in
      guard let self, let context = self.context else { return }
      self.face.setHovered(hovered && self.isInteractive, context)
    }
    hit.onPress = { [unowned self] pressed, _ in
      guard let context = self.context else { return }
      self.face.setPressed(pressed && self.isInteractive, context)
    }
    keys.action = { [unowned self] _ in
      guard self.isInteractive else { return .ignored }
      self.open()
      return .handled
    }
    focusable.onFocusChange = { [unowned self] focused in
      guard let context = self.context else { return }
      self.face.setFocused(focused && self.isInteractive, context)
    }
    if onColorChange != nil { hit.pointerStyle = .link }
  }

  public var color: float4 { self.face.color }

  /// Whether a click opens the panel: it has `onColorChange`, and is enabled.
  public var isInteractive: Bool { self.onColorChange != nil && !self.isDisabled }

  /// Whether its panel is open.
  public var isOpen: Bool { self.popover?.isPresented == true }

  public override func mount(_ context: UIContext) {
    super.mount(context)
    self.syncInteractive()
  }

  public override func unmount(_ context: UIContext) {
    if let popover = self.popover { context.dismissPopover(popover, animated: false) }
    self.face.reset()
    super.unmount(context)
  }

  override func disabledChanged(_ context: UIContext) {
    self.syncInteractive()
    if self.isDisabled, let popover = self.popover { context.dismissPopover(popover, animated: true) }
  }

  /// Focusable and pointing only while it does something.
  private func syncInteractive() {
    self.hit.pointerStyle = self.isInteractive ? .link : nil
    if let context = self.context {
      self.focusable.setFocusable(self.isInteractive, context)
      if !self.isInteractive {
        self.face.setHovered(false, context)
        self.face.setPressed(false, context)
        self.face.setFocused(false, context)
      }
    }
  }

  // MARK: - Popover

  private func open() {
    guard self.isInteractive, let context = self.context, self.popover?.isPresented != true else { return }
    let panel = ColorPickerPanel(selection: self.face.color, supportsOpacity: self.supportsOpacity) { [unowned self] color in
      self.report(color)
    }
    self.panel = panel
    self.onEditingChanged?(true)
    self.popover = context.presentPopover(panel, anchor: self.hit) { [weak self] in
      guard let self else { return }
      self.popover = nil
      self.panel = nil
      self.onEditingChanged?(false)
    }
  }

  private func report(_ color: float4) {
    guard self.isInteractive, let report = self.onColorChange, color != self.face.color, let context = self.context
    else { return }
    // The face follows the pick at once; an owner that writes the colour back finds it equal.
    self.face.setColor(color, context, animation: nil)
    self.commit { report(color) }
  }

  // MARK: - Setters

  public func setColor(_ value: float4, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.face.setColor(value, context, animation: self.animation(animation))
    self.panel?.setSelection(value, context)
  }

  /// Renames it for automation and assistive tools (and its tooltip, when set at construction).
  public func setLabel(_ value: String, _ context: UIContext) -> Void {
    self.setAccessibilityLabel(value, context)
  }
}

/// Drawn under a translucent colour, so its opacity shows.
func drawCheckerboard(_ renderer: Graphics2D, origin: float2, size: float2, cell: Float, opacity: Float) {
  let columns = Int((size.x / cell).rounded(.up))
  let rows = Int((size.y / cell).rounded(.up))
  for row in 0 ..< rows {
    for column in 0 ..< columns where (row + column) % 2 == 1 {
      let min = origin + float2(Float(column), Float(row)) * cell
      let max = simd_min(min + cell, origin + size)
      renderer.draw(square: Square(position: (min + max) * 0.5, size: max - min, color: float4.separator.withAlpha(opacity)))
    }
  }
}

/// The row's colour well: the colour on a rounded swatch, over a checkerboard when translucent.
final class ColorWellFace : FormGraphic {
  static let size = float2(44, 24)
  var color: float4 = .black
  private(set) var isHovered = false
  private(set) var isPressed = false
  private(set) var isFocused = false

  func setHovered(_ value: Bool, _ context: UIContext) {
    guard value != self.isHovered else { return }
    self.isHovered = value
    context.invalidate()
  }

  func setPressed(_ value: Bool, _ context: UIContext) {
    guard value != self.isPressed else { return }
    self.isPressed = value
    context.invalidate()
  }

  func setFocused(_ value: Bool, _ context: UIContext) {
    guard value != self.isFocused else { return }
    self.isFocused = value
    context.invalidate()
  }

  func reset() {
    self.isHovered = false
    self.isPressed = false
    self.isFocused = false
  }

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    Self.size
  }

  func setColor(_ value: float4, _ context: UIContext, animation: UIAnimation?) {
    context.animator.set(self, .color, from: self.color, to: value, animation, context) { element, value, context in
      unsafeDowncast(element, to: ColorWellFace.self).color = float4(packed: value)
      context.invalidate()
    }
  }

  override func draw(_ renderer: Graphics2D, origin: float2, size: float2, scale: Float, opacity: Float) {
    let radii = float4(repeating: 6 * scale)
    if self.isFocused {
      // The focus ring, just outside the well.
      let ring: Float = 2 * scale
      renderer.draw(
        roundedRect: origin - ring, size: size + ring * 2, radii: radii + ring,
        color: float4.focusRing.withAlpha(opacity), strokeWidth: ring
      )
    }
    renderer.draw(roundedRect: origin, size: size, radii: radii, color: float4.controlButton.withAlpha(opacity))
    if self.isPressed || self.isHovered {
      // The bezel, a shade darker or lighter under the pointer.
      let tint = self.isPressed ? float4.fillPressed : float4.fillHover
      renderer.draw(roundedRect: origin, size: size, radii: radii, color: tint.withAlpha(opacity))
    }
    let inset = 3 * scale
    let inner = size - inset * 2
    if self.color.w < 1 {
      drawCheckerboard(renderer, origin: origin + inset, size: inner, cell: 5 * scale, opacity: opacity)
    }
    renderer.draw(roundedRect: origin + inset, size: inner, radii: float4(repeating: 3 * scale), color: self.color.withAlpha(opacity))
    var border = FormMetrics.strokeColor
    border.w *= opacity
    renderer.draw(roundedRect: origin, size: size, radii: radii, color: border, strokeWidth: scale)
  }
}

/// One colour in the picker's grid, ringed when it is the selection.
final class ColorSwatch : FormGraphic {
  static let size: Float = 16
  let color: float4
  var isSelected = false

  init(_ color: float4) {
    self.color = color
    super.init()
  }

  func setSelected(_ value: Bool, _ context: UIContext) {
    guard value != self.isSelected else { return }
    self.isSelected = value
    context.invalidate()
  }

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    float2(repeating: Self.size)
  }

  override func draw(_ renderer: Graphics2D, origin: float2, size: float2, scale: Float, opacity: Float) {
    let radii = float4(repeating: 4 * scale)
    renderer.draw(roundedRect: origin, size: size, radii: radii, color: self.color.withAlpha(opacity))
    renderer.draw(roundedRect: origin, size: size, radii: radii, color: float4.border.withAlpha(opacity), strokeWidth: scale)
    if self.isSelected {
      var ring = FormMetrics.accentColor
      ring.w *= opacity
      renderer.draw(
        roundedRect: origin - 2 * scale, size: size + 4 * scale, radii: radii + 2 * scale, color: ring,
        strokeWidth: 2 * scale
      )
    }
  }
}
