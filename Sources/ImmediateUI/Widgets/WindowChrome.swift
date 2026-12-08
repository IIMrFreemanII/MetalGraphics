import MetalGraphicsCore
import simd

// A custom window's own chrome: the three traffic lights and a title bar, as the retained
// `TrafficLights` and `TitleBar` (`RetainedModeUI/Docking/DockChrome.swift`) draw them. What a
// dock window's title bar shows; the real window's lights are AppKit's.

extension ImmediateContext {
  /// A window's buttons.
  public enum TrafficLight: UInt8, Sendable, CaseIterable {
    case close, minimize, zoom

    var label: ImText {
      switch self {
      case .close: "Close window"
      case .minimize: "Minimize window"
      case .zoom: "Zoom window"
      }
    }

    var glyphLabel: ImText {
      switch self {
      case .close: "Close glyph"
      case .minimize: "Minimize glyph"
      case .zoom: "Zoom glyph"
      }
    }
  }

  /// A window's close, minimise and zoom buttons: 12 pt dots 20 apart, their glyphs showing
  /// while the pointer is over any of them (or `showsGlyphs`), grey when `inactive`. Returns the
  /// one clicked this frame. Automation finds them by "Close window", "Minimize window" and
  /// "Zoom window". The retained `TrafficLights`.
  ///
  ///     if let light = ui.trafficLights() { window.perform(light) }
  @discardableResult
  public func trafficLights(inactive: Bool = false, showsGlyphs: Bool = false, _ style: Style = .none) -> TrafficLight? {
    // Hovering one shows every glyph, as macOS does.
    var hovered = showsGlyphs
    if !hovered {
      for light in TrafficLight.allCases where self.hoverID == self.id(light.label) { hovered = true }
    }
    var clicked: TrafficLight?
    self.open(.hstack, style.spacing(8), align: float2(0, 0.5))
    for light in TrafficLight.allCases {
      let id = self.id(light.label)
      let state = self.interact(id)
      var color: float4 = switch light {
      case _ where inactive && !hovered: .fillPressed
      case .close: float4(1, 0.37, 0.34, 1)  // design: the macOS traffic lights
      case .minimize: float4(1, 0.74, 0.18, 1)  // design: the macOS traffic lights
      case .zoom: float4(0.16, 0.78, 0.25, 1)  // design: the macOS traffic lights
      }
      if state.pressed { color.w *= 0.8 }
      let meta = self.nodes.metas.append(NodeMeta(label: light.label, role: .button))
      self.open(
        .zstack, Style().frame(width: 12, height: 12).background(color).capsule(), id: id, align: float2(0.5, 0.5),
        flags: .interactive, interact: state.slot, meta: meta)
      if hovered { self.trafficLightGlyph(light) }
      self.close()
      if state.clicked { clicked = light }
    }
    self.close()
    return clicked
  }

  /// A light's glyph: a cross, a bar, a plus, in translucent black, 1.1 points thick.
  private func trafficLightGlyph(_ light: TrafficLight) {
    self.canvas(light.glyphLabel, width: 12, height: 12, Style().hitTesting(false)) { c in
      let glyph = float4(0, 0, 0, 0.55)  // design: the macOS traffic lights
      let center = float2(6, 6)
      let r: Float = 12 * 0.22
      switch light {
      case .close:
        c.line(from: center - r, to: center + r, width: 1.1, color: glyph)
        c.line(from: center + float2(r, -r), to: center + float2(-r, r), width: 1.1, color: glyph)
      case .minimize:
        c.line(from: center - float2(r * 1.2, 0), to: center + float2(r * 1.2, 0), width: 1.1, color: glyph)
      case .zoom:
        c.line(from: center - float2(r * 1.2, 0), to: center + float2(r * 1.2, 0), width: 1.1, color: glyph)
        c.line(from: center - float2(0, r * 1.2), to: center + float2(0, r * 1.2), width: 1.1, color: glyph)
      }
    }
  }

  /// A floating panel's or a dock window's own title bar: 28 tall on the bar tint, the traffic
  /// lights at its leading edge and `title` centred. Fills the width it is offered. The retained
  /// `TitleBar`.
  public func titleBar(_ title: ImText, inactive: Bool = false, _ style: Style = .none) {
    var bar = style.background(.barTint)
    if bar.spec.x.mode == .fit, bar.spec.x.max == .infinity { bar.spec.x.mode = .grow }
    if bar.spec.y.mode == .fit { bar = bar.frame(height: ImmediateContext.titleBarHeight) }
    self.open(.zstack, bar, align: float2(0.5, 0.5))
    self.open(.hstack, Style().frame(maxWidth: .infinity).padding(horizontal: 12), align: float2(0, 0.5))
    self.trafficLights(inactive: inactive)
    self.append(.spacer, Style())
    self.close()
    self.appendText(title, role: .callout, color: .label, lineLimit: 1, style: Style())
    self.close()
  }

  /// `DockMetrics.titleBarHeight`.
  static var titleBarHeight: Float { 28 }
}
