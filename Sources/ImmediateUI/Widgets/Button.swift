import MetalGraphicsCore
import simd

/// How a widget the pointer can press reacted this frame.
public struct Interaction: BitwiseCopyable {
  @usableFromInline var slot: Int32
  /// The pointer is over it.
  public var hovered: Bool
  /// The left button went down on it and is still held.
  public var pressed: Bool
  /// The left button went down and came up on it this frame, without becoming a drag.
  public var clicked: Bool
  /// How many clicks in a row the click `clicked` reports was (2 for a double click); 0 on any
  /// other frame.
  public var clickCount: Int
  /// The right button went down and came up on it this frame.
  public var secondaryClicked: Bool
  /// The left button went down on it and the pointer has moved `dragThreshold` points since:
  /// true on every frame of the drag, the last one included.
  public var dragging: Bool
  /// The pointer minus where the button went down, while `dragging`; zero otherwise.
  public var dragTranslation: float2
  /// The button came up this frame after a drag.
  public var dragEnded: Bool

  /// A double click: `clicked` with a click count of 2.
  @inlinable public var doubleClicked: Bool { self.clicked && self.clickCount == 2 }

  /// How far the pointer moves with the button held before a press is a drag, in points.
  public static var dragThreshold: Float { 3 }

  @inlinable
  init(
    slot: Int32, hovered: Bool, pressed: Bool, clicked: Bool, clickCount: Int = 0, secondaryClicked: Bool = false,
    dragging: Bool = false, dragTranslation: float2 = .zero, dragEnded: Bool = false
  ) {
    self.slot = slot
    self.hovered = hovered
    self.pressed = pressed
    self.clicked = clicked
    self.clickCount = clickCount
    self.secondaryClicked = secondaryClicked
    self.dragging = dragging
    self.dragTranslation = dragTranslation
    self.dragEnded = dragEnded
  }
}

extension ImmediateContext {
  /// The pointer's effect this frame on the widget with `id`, hit against where it was last frame
  /// (what is on screen). Gives it a slot in the interaction pool.
  @inlinable
  func interact(_ id: UInt64, disabled: Bool = false) -> Interaction {
    let slot = self.interactions.slot(for: id, frame: self.frame)
    guard !disabled else { return Interaction(slot: slot, hovered: false, pressed: false, clicked: false) }
    let hovered = self.hoverID == id
    if hovered, self.input.leftMouseDown {
      self.activeID = id
      self.wantsFrame = true
      self.interactions.values[slot].pressPoint = self.pointer
      self.interactions.values[slot].pressCount = Int32(truncatingIfNeeded: self.input.clickCount)
      self.interactions.values[slot].dragging = false
    }
    let active = self.activeID == id
    var dragging = false
    var translation = float2.zero
    var ended = false
    if active, self.input.leftMousePressed || self.input.leftMouseUp {
      translation = self.pointer - self.interactions.values[slot].pressPoint
      let limit = Interaction.dragThreshold
      if !self.interactions.values[slot].dragging, simd_length_squared(translation) >= limit * limit {
        self.interactions.values[slot].dragging = true
      }
      dragging = self.interactions.values[slot].dragging
      if dragging {
        ended = self.input.leftMouseUp
        if ended { self.wantsFrame = true }
      } else {
        translation = .zero
      }
    }
    let clicked = active && hovered && self.input.leftMouseUp && !dragging
    if clicked { self.wantsFrame = true }
    var secondary = false
    if hovered, self.input.rightMouseDown { self.interactions.values[slot].rightHeld = true }
    if self.input.rightMouseUp {
      secondary = hovered && self.interactions.values[slot].rightHeld
      self.interactions.values[slot].rightHeld = false
      if secondary { self.wantsFrame = true }
    }
    return Interaction(
      slot: slot, hovered: hovered, pressed: active && (self.input.leftMousePressed || self.input.leftMouseDown),
      clicked: clicked, clickCount: clicked ? Int(self.interactions.values[slot].pressCount) : 0,
      secondaryClicked: secondary, dragging: dragging, dragTranslation: translation, dragEnded: ended
    )
  }

  /// A push button with `label`: true on the frame it is clicked. Automation finds it by its
  /// label. `style` is how it is drawn, as the retained `.buttonStyle`: `.bordered` (a
  /// control-background fill with a hairline border, the default), `.borderedProminent` (the
  /// accent fill), `.borderless` (the label in the accent colour, a highlight on hover) and
  /// `.plain` (the label as it is, no highlight). `role` tints it: `.destructive` colours the
  /// label, or the fill of a prominent one, with the destructive role; `.cancel` looks as
  /// `.bordered` does.
  ///
  ///     if ui.button("Reset") { stats.reset() }
  ///     if ui.button("Delete", style: .borderedProminent, role: .destructive) { delete() }
  @discardableResult
  public func button(
    _ label: ImText, style buttonStyle: ButtonStyle = .bordered, role: ButtonRole? = nil, _ style: Style = .none
  ) -> Bool {
    let color = Self.buttonLabelColor(buttonStyle, role)
    return self.button(label, style: buttonStyle, role: role, style) {
      self.appendText(label, role: .body, color: color, lineLimit: 1, style: Style())
    }
  }

  /// A push button that draws `content` (an icon, an icon and a text) instead of its label; the
  /// label is still what automation finds it by and what its id is made from. Icons in `content`
  /// play on its hover and press. The retained `Button(action:) { … }`.
  ///
  ///     if ui.button("Next", content: { ui.animatedIcon(.chevronRight) }) { next() }
  @discardableResult
  public func button(
    _ label: ImText, style buttonStyle: ButtonStyle = .bordered, role: ButtonRole? = nil, _ style: Style = .none,
    content: () -> Void
  ) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) || self.takeKey(.return) { state.clicked = true }
    let theme = self.theme
    var s = Style()
      .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xxs)
      .cornerRadius(theme.radii.md)
    switch buttonStyle {
    case .bordered:
      s = s.background(state.pressed ? .selection : .controlBackground)
        .border(focused || state.hovered ? .accent : .separator, width: focused ? 2 : 1)
    case .borderedProminent:
      // The tint, a little see-through while hovered and more while pressed.
      let tint: ThemeColor = role == .destructive ? .destructive : .accent
      s = s.background(.role(tint, alpha: state.pressed ? 0.78 : (state.hovered ? 0.9 : 1)))
      if focused { s = s.border(.accentForeground, width: 2) }
    case .borderless, .plain:
      if buttonStyle == .borderless, state.hovered || state.pressed { s = s.background(.hover) }
      if focused { s = s.border(.accent, width: 2) }
      if state.pressed { s = s.opacity(0.45) }
    }
    s.spec.x = style.spec.x.mode == .fit && style.spec.x.max == .infinity && style.spec.x.min == 0 ? s.spec.x : style.spec.x
    s.spec.y = style.spec.y.mode == .fit && style.spec.y.max == .infinity && style.spec.y.min == 0 ? s.spec.y : style.spec.y
    s.spec.offset = style.spec.offset
    s.flags = style.flags
    s.effect = style.effect
    s.hasEffect = style.hasEffect
    var buttonMeta = NodeMeta(label: style.help.isEmpty ? label : style.help, role: .button)
    buttonMeta.tooltip = !style.help.isEmpty
    let meta = self.nodes.metas.append(buttonMeta)
    self.open(.hstack, s, id: id, spacing: theme.spacing.xs, flags: .interactive, interact: state.slot, meta: meta)
    content()
    self.close()
    return state.clicked
  }

  /// What a button's label is drawn in, by style and role.
  private static func buttonLabelColor(_ style: ButtonStyle, _ role: ButtonRole?) -> float4 {
    switch style {
    case .borderedProminent: return .accentForeground
    case .bordered, .plain: return role == .destructive ? .destructive : .label
    case .borderless: return role == .destructive ? .destructive : .accent
    }
  }

  /// An interactive container with no chrome of its own: `content` laid out as an hstack by
  /// `style`, which reports clicks, double clicks, right clicks and drags through its
  /// `Interaction`. Automation finds it as a button by `label` (or its `.help`). Animated icons
  /// in `content` play on its hover and press. The retained `.onTapGesture` and `DragGesture` on
  /// any element.
  ///
  ///     let row = ui.pressable("Row 3", .padding(4)) { ui.text("Row 3") }
  ///     if row.doubleClicked { open(3) }
  @discardableResult
  public func pressable(_ label: ImText, _ style: Style = .none, content: () -> Void) -> Interaction {
    let id = self.id(label)
    let state = self.interact(id, disabled: style.flags.contains(.disabled))
    var buttonMeta = NodeMeta(label: style.help.isEmpty ? label : style.help, role: .button)
    buttonMeta.tooltip = !style.help.isEmpty
    let meta = self.nodes.metas.append(buttonMeta)
    self.open(.hstack, style, id: id, spacing: self.theme.spacing.xs, flags: .interactive, interact: state.slot, meta: meta)
    content()
    self.close()
    return state
  }
}
