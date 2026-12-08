import MetalGraphicsCore
import simd

/// How a widget the pointer can press reacted this frame.
public struct Interaction: BitwiseCopyable {
  @usableFromInline var slot: Int32
  /// The pointer is over it.
  public var hovered: Bool
  /// The left button went down on it and is still held.
  public var pressed: Bool
  /// The left button went down and came up on it this frame.
  public var clicked: Bool

  @inlinable
  init(slot: Int32, hovered: Bool, pressed: Bool, clicked: Bool) {
    self.slot = slot
    self.hovered = hovered
    self.pressed = pressed
    self.clicked = clicked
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
    }
    let active = self.activeID == id
    let clicked = active && hovered && self.input.leftMouseUp
    if clicked { self.wantsFrame = true }
    return Interaction(slot: slot, hovered: hovered, pressed: active && (self.input.leftMousePressed || self.input.leftMouseDown), clicked: clicked)
  }

  /// A push button with `label`, in the design system's bordered style: true on the frame it is
  /// clicked. Automation finds it by its label.
  ///
  ///     if ui.button("Reset") { stats.reset() }
  @inlinable @discardableResult
  public func button(_ label: ImText, _ style: Style = .none) -> Bool {
    self.button(label, style) { self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style()) }
  }

  /// A push button that draws `content` (an icon, an icon and a text) instead of its label; the
  /// label is still what automation finds it by and what its id is made from. Icons in `content`
  /// play on its hover and press. The retained `Button(action:) { … }`.
  ///
  ///     if ui.button("Next", content: { ui.animatedIcon(.chevronRight) }) { next() }
  @inlinable @discardableResult
  public func button(_ label: ImText, _ style: Style = .none, content: () -> Void) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    var state = self.interact(id, disabled: disabled)
    let focused = !disabled && self.focusable(id, take: state.pressed)
    if focused, self.takeKey(.space) || self.takeKey(.return) { state.clicked = true }
    let theme = self.theme
    var s = Style()
      .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xxs)
      .background(state.pressed ? .selection : .controlBackground)
      .border(focused || state.hovered ? .accent : .separator, width: focused ? 2 : 1)
      .cornerRadius(theme.radii.md)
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
}
