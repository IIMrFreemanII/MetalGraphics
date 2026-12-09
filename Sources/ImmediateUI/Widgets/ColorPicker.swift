import MetalGraphicsCore
import simd

/// What a colour panel keeps across frames, by id: the hue, saturation and brightness the sliders
/// stand at (so a grey keeps its hue) and the colour they last agreed with. A colour that comes
/// back different from `last` was set from elsewhere and resets the channels.
struct ColorState: BitwiseCopyable {
  var hsb = float3.zero
  var last = float4.zero
  var seeded = false
}

/// Sizes of the colour well and its panel: the retained `ColorWellFace`, `ColorSwatch` and
/// `ColorPickerPanel`'s.
enum ColorMetrics {
  static let well = float2(44, 24)
  static let wellRadius: Float = 6
  static let wellInset: Float = 3
  static let wellInnerRadius: Float = 3
  static let checkerCell: Float = 5
  static let swatch: Float = 16
  static let swatchRadius: Float = 4
  static let swatchGap: Float = 4
  static let swatchColumns = 12
  static let ringWidth: Float = 2
  static let panelSpacing: Float = 12
  static let channelSpacing: Float = 6
  static let channelLabelWidth: Float = 70
  static let channelNames: [ImText] = ["Hue", "Saturation", "Brightness", "Opacity"]
}

extension ImmediateContext {
  /// A colour, picked in a popover: a label at the leading edge and a colour well after it. The
  /// well opens `colorPickerPanel`. `ColorPicker`'s immediate counterpart. True on the frame the
  /// colour changes.
  ///
  ///     ui.colorPicker("Tint", color: &tint)
  @discardableResult
  public func colorPicker(_ label: ImText, color: inout float4, supportsOpacity: Bool = true, _ style: Style = .none) -> Bool {
    var changed = false
    self.labeled(label, style) {
      changed = self.colorWell(label, color: &color, supportsOpacity: supportsOpacity)
    }
    return changed
  }

  /// A swatch of `color` (over a checkerboard when translucent) that opens a popover with the
  /// colour panel when clicked, or on Space or Return while focused. `label` is what automation
  /// finds it by: its value is the colour as `#rrggbbaa`. `showsLabel` draws `label` as text
  /// before the swatch. `ColorWell` with its popover, immediate. True on the frame the colour
  /// changes.
  ///
  ///     ui.colorWell("Tint", color: &tint, showsLabel: true)
  @discardableResult
  public func colorWell(
    _ label: ImText, color: inout float4, supportsOpacity: Bool = true, showsLabel: Bool = false, _ style: Style = .none
  ) -> Bool {
    guard showsLabel, !label.isEmpty else { return self.colorWellSwatch(label, color: &color, supportsOpacity: supportsOpacity, style) }
    self.open(.hstack, Style(), spacing: ControlMetrics.labelSpacing)
    self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style())
    let changed = self.colorWellSwatch(label, color: &color, supportsOpacity: supportsOpacity, style)
    self.close()
    return changed
  }

  private func colorWellSwatch(_ label: ImText, color: inout float4, supportsOpacity: Bool, _ style: Style) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) || self.takeKey(.return) { state.clicked = true }
    let slot = self.toggles.slot(for: id, frame: self.frame)
    if state.clicked {
      self.toggles.values[slot].toggle()
      self.wantsFrame = true
    }
    var isOpen = self.toggles.values[slot]

    var well = Style()
      .frame(width: ColorMetrics.well.x, height: ColorMetrics.well.y)
      .background(state.pressed ? .selection : .controlButton)
      .border(focused ? .focusRing : .border, width: focused ? 2 : 1)
      .cornerRadius(ColorMetrics.wellRadius)
    well.spec.offset = style.spec.offset
    well.flags = style.flags
    var wellMeta = NodeMeta(label: self.automationLabel(label, style), role: .button, text: self.hexText(color))
    wellMeta.tooltip = !style.help.isEmpty
    let meta = self.nodes.metas.append(wellMeta)
    self.open(.zstack, well, id: id, flags: .interactive, interact: state.slot, meta: meta)
    self.drawWellFace(color)
    self.close()

    var changed = false
    if isOpen {
      self.idStack.append(id)
      self.popover("popover", isPresented: true, onDismiss: { isOpen = false }, content: {
        changed = self.colorPickerPanel("panel", color: &color, supportsOpacity: supportsOpacity)
      })
      self.idStack.count -= 1
    }
    self.toggles.values[slot] = isOpen
    return changed
  }

  /// The colour on its rounded face, over a checkerboard when translucent.
  private func drawWellFace(_ color: float4) {
    let inset = ColorMetrics.wellInset
    let inner = float2(ColorMetrics.well.x - inset * 2, ColorMetrics.well.y - inset * 2)
    self.open(.zstack, Style().frame(width: inner.x, height: inner.y), align: float2(0, 0))
    if color.w < 1 {
      let cell = ColorMetrics.checkerCell
      let columns = Int((inner.x / cell).rounded(.up)), rows = Int((inner.y / cell).rounded(.up))
      var row = 0
      while row < rows {
        var column = 0
        while column < columns {
          if (row + column) % 2 == 1 {
            let x = Float(column) * cell, y = Float(row) * cell
            self.append(.shape, Style().frame(width: min(cell, inner.x - x), height: min(cell, inner.y - y)).offset(x: x, y: y).background(.separator))
          }
          column += 1
        }
        row += 1
      }
    }
    self.append(.shape, Self.flexible(Style()).background(color).cornerRadius(ColorMetrics.wellInnerRadius))
    self.close()
  }

  /// `color` as `#rrggbbaa`, lowercase, written into the frame's arena.
  func hexText(_ color: float4) -> ImText {
    let start = self.arena.pointee.count
    self.arena.pointee.append(byte: 0x23)
    for channel in 0..<4 {
      let byte = UInt8(truncatingIfNeeded: Int((min(max(color[channel], 0), 1) * 255).rounded()))
      for nibble in [byte >> 4, byte & 15] {
        self.arena.pointee.append(byte: nibble < 10 ? 0x30 + nibble : 0x57 + nibble)
      }
    }
    return ImText(pointer: nil, offset: start, length: self.arena.pointee.count - start)
  }

  /// What a colour well opens, for a panel of an app's own: a grid of swatches, the selection
  /// ringed, and hue, saturation and brightness sliders, with opacity when `supportsOpacity`.
  /// The panel keeps its hue, saturation and brightness by `id`, so a grey keeps its hue while
  /// the saturation slider passes through zero; `color` is written only when it changes.
  /// `ColorPickerPanel`'s immediate counterpart. True on the frame the colour changes.
  ///
  ///     ui.colorPickerPanel("tint panel", color: &tint)
  @discardableResult
  public func colorPickerPanel(_ id: ImText, color: inout float4, supportsOpacity: Bool = true) -> Bool {
    let key = self.id(id)
    let slot = self.colorStates.slot(for: key, frame: self.frame)
    var state = self.colorStates.values[slot]
    if !state.seeded || color != state.last {
      let hsb = HSBColor(rgb: color)
      state.hsb = float3(hsb.hue, hsb.saturation, hsb.brightness)
      state.last = color
      state.seeded = true
    }
    var hsb = HSBColor(hue: state.hsb.x, saturation: state.hsb.y, brightness: state.hsb.z)
    var result = color
    var picked: float4?

    self.idStack.append(key)
    self.open(.vstack, Style().spacing(ColorMetrics.panelSpacing), align: float2(0, 0))
    // The swatches, a row of twelve each.
    self.open(.vstack, Style().spacing(ColorMetrics.swatchGap), align: float2(0, 0))
    var index = 0
    for row in ColorSwatches.standard {
      self.open(.hstack, Style().spacing(ColorMetrics.swatchGap))
      for swatch in row {
        let selected = swatch == color || (!supportsOpacity && swatch.xyz == color.xyz)
        if self.colorSwatch(index, swatch, selected: selected) { picked = swatch }
        index += 1
      }
      self.close()
    }
    self.close()
    // Hue, saturation, brightness and opacity.
    self.open(.vstack, Style().spacing(ColorMetrics.channelSpacing).frame(width: Self.swatchRowWidth), align: float2(0, 0))
    var values = SIMD4<Float>(hsb.hue, hsb.saturation, hsb.brightness, color.w)
    var slid = -1
    for channel in 0..<(supportsOpacity ? 4 : 3) {
      self.id(index: channel) {
        self.open(.hstack, Style().spacing(8).frame(maxWidth: .infinity))
        self.appendText(ColorMetrics.channelNames[channel], role: .subheadline, color: .secondaryLabel, lineLimit: 1, style: Style().frame(width: ColorMetrics.channelLabelWidth, alignment: .leading))
        if self.slider("", value: &values[channel], in: 0...1, .help(ColorMetrics.channelNames[channel])) { slid = channel }
        self.close()
      }
    }
    self.close()
    self.close()
    self.idStack.count -= 1

    if let picked {
      var c = picked
      c.w = supportsOpacity ? color.w : 1
      hsb = HSBColor(rgb: c)
      result = c
    } else if slid >= 0 {
      hsb = HSBColor(hue: values[0], saturation: values[1], brightness: values[2])
      result = hsb.rgb(alpha: slid == 3 ? values[3] : color.w)
    }
    state.hsb = float3(hsb.hue, hsb.saturation, hsb.brightness)
    var changed = false
    if result != color {
      color = result
      changed = true
    }
    state.last = color
    self.colorStates.values[slot] = state
    return changed
  }

  /// The width of a swatch row: twelve swatches and the gaps between.
  static var swatchRowWidth: Float {
    Float(ColorMetrics.swatchColumns) * ColorMetrics.swatch + Float(ColorMetrics.swatchColumns - 1) * ColorMetrics.swatchGap
  }

  /// One colour of the grid: a rounded swatch, ringed when it is the selection. True when clicked.
  private func colorSwatch(_ index: Int, _ swatch: float4, selected: Bool) -> Bool {
    let id = self.id(UInt64(index) &+ 0x5C)
    let state = self.interact(id)
    let side = ColorMetrics.swatch
    let meta = self.nodes.metas.append(NodeMeta(label: "Swatch \(index)", role: .button))
    self.open(
      .zstack, Style().frame(width: side, height: side).background(swatch).border(.border, width: 1).cornerRadius(ColorMetrics.swatchRadius),
      id: id, flags: .interactive, interact: state.slot, meta: meta
    )
    if selected {
      let ring = side + ColorMetrics.ringWidth * 2
      self.append(
        .shape, Style().frame(width: ring, height: ring).border(.accent, width: ColorMetrics.ringWidth)
          .cornerRadius(ColorMetrics.swatchRadius + ColorMetrics.ringWidth)
      )
    }
    self.close()
    return state.clicked
  }
}
