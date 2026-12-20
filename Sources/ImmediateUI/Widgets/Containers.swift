import MetalGraphicsCore
import simd

/// Containers and primitives: stacks, spacers, text, shapes, dividers, scroll views.
extension ImmediateContext {
  /// Children top to bottom, `style`'s spacing apart (0 unless set), centred across unless the
  /// style's alignment says otherwise. `VStack`'s immediate counterpart.
  @inlinable
  public func vstack(_ style: Style = .none, _ body: () -> Void) {
    self.open(.vstack, style, align: float2(0.5, 0.5))
    body()
    self.close()
  }

  /// Children leading to trailing. `HStack`'s immediate counterpart.
  @inlinable
  public func hstack(_ style: Style = .none, _ body: () -> Void) {
    self.open(.hstack, style, align: float2(0.5, 0.5))
    body()
    self.close()
  }

  /// Children on top of each other, the last on top, aligned by the style (centred). `ZStack`'s
  /// immediate counterpart.
  @inlinable
  public func zstack(_ style: Style = .none, _ body: () -> Void) {
    self.open(.zstack, style, align: float2(0.5, 0.5))
    body()
    self.close()
  }

  /// Children left to right, wrapping onto the next line when the width runs out: chips, tags,
  /// suggestions. `WrapStack`'s immediate counterpart: `spacing` between neighbours on a line,
  /// `lineSpacing` between lines; `alignment.horizontal` places each line, `alignment.vertical`
  /// each child in its line's height. Each child is no wider than a line.
  @inlinable
  public func wrapStack(
    spacing: Float = 8, lineSpacing: Float = 8, alignment: Alignment = .topLeading, _ style: Style = .none,
    _ body: () -> Void
  ) {
    self.open(
      .wrap, style, spacing: spacing, align: alignment.unit, payload: Int32(bitPattern: lineSpacing.bitPattern))
    body()
    self.close()
  }

  /// A plain box around `body`, for a style (padding, a background) on a group.
  @inlinable
  public func box(_ style: Style = .none, _ body: () -> Void = {}) {
    self.open(.zstack, style, align: float2(0.5, 0.5))
    body()
    self.close()
  }

  /// Takes the room left along the stack it is in, at least `minLength`.
  @inlinable
  public func spacer(minLength: Float = 0) {
    var style = Style()
    let parent = self.nodes.kind[self.current]
    if parent == .hstack { style.spec.x.min = minLength } else { style.spec.y.min = minLength }
    self.append(.spacer, style)
  }

  /// A line of text, in `role` from the theme's type scale, in `color` (a role: `.label`,
  /// `.secondaryLabel`). Wraps to the width it is given unless `lineLimit` is 1. Automation
  /// finds it by its text.
  @inlinable
  public func text(_ text: ImText, role: TextRole = .body, color: float4 = .label, lineLimit: Int = 0, _ style: Style = .none) {
    self.appendText(text, role: role, color: color, lineLimit: Int32(lineLimit), style: style)
  }

  /// A filled rect in `color`: a swatch, a bar. Like a SwiftUI shape it takes all the room it is
  /// offered along an axis its style leaves open; a frame sizes it.
  @inlinable
  public func rect(_ color: float4, _ style: Style = .none) {
    self.append(.shape, Self.flexible(style).background(color))
  }

  /// A filled circle or capsule, flexible like `rect`.
  @inlinable
  public func circle(_ color: float4, _ style: Style = .none) {
    self.append(.shape, Self.flexible(style).background(color).capsule())
  }

  /// `style` growing along each axis it leaves to the content: what a shape does, having none.
  @inlinable
  static func flexible(_ style: Style) -> Style {
    var s = style
    if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s.spec.x.mode = .grow }
    if s.spec.y.mode == .fit, s.spec.y.max == .infinity { s.spec.y.mode = .grow }
    return s
  }

  /// A line across the stack it is in, `thickness` points thick (a hairline by default), in the
  /// theme's separator colour.
  @inlinable
  public func divider(thickness: Float = 1, _ style: Style = .none) {
    var s = style.background(.separator)
    if self.nodes.kind[self.current] == .hstack {
      s = s.frame(width: thickness).frame(maxHeight: .infinity)
    } else {
      s = s.frame(height: thickness).frame(maxWidth: .infinity)
    }
    self.append(.divider, s)
  }

  /// A view of `body` that scrolls along `axis` (down unless `.horizontal`), clipped to itself and
  /// filling what it is offered unless the style says otherwise. The wheel and trackpad scroll it
  /// while the pointer is over it; its offset is kept by `id`.
  @inlinable
  public func scroll(_ id: ImText, axis: Axis2 = .vertical, _ style: Style = .none, _ body: () -> Void) {
    let key = self.id(id)
    let slot = self.scrolls.slot(for: key, frame: self.frame)
    self.applyScroll(slot, axis: axis)
    var s = style
    if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s.spec.x.mode = .grow }
    if s.spec.y.mode == .fit, s.spec.y.max == .infinity { s.spec.y.mode = .grow }
    var flags: NodeFlags = .clips
    if axis == .horizontal { flags.insert(.horizontal) }
    self.open(.scroll, s, id: key, align: float2(0, 0), flags: flags, payload: slot)
    body()
    self.close()
  }

  /// The scroll offset of the view with `id`, as of last frame; zero if it has none yet.
  public func scrollOffset(_ id: ImText) -> float2 {
    let slot = self.scrolls.existing(self.id(id))
    return slot >= 0 ? self.scrolls.values[slot].offset : .zero
  }

  /// Scrolls the view with `id` to `offset` (clamped to its content next frame).
  public func setScrollOffset(_ id: ImText, _ offset: float2) {
    let slot = self.scrolls.slot(for: self.id(id), frame: self.frame)
    if self.scrolls.values[slot].offset != offset {
      self.scrolls.values[slot].offset = offset
      // Moving it shows its bar, as the retained `scrollTo` does.
      self.scrolls.values[slot].flash = self.time
    }
    self.wantsFrame = true
  }

  /// Keeps a scroll view's offset inside its content, as last frame measured them. The wheel
  /// moved it already, at the start of the frame (`routeWheel`).
  @usableFromInline
  func applyScroll(_ slot: Int32, axis: Axis2) {
    var state = self.scrolls.values[slot]
    let main = axis == .horizontal ? 0 : 1
    let limit = max(0, state.contentSize[main] - state.viewport[main])
    state.offset[main] = min(max(state.offset[main], 0), limit)
    state.offset[1 - main] = 0
    // Its bar: a frame when it starts to fade, and every frame while it does.
    if state.flash >= 0 {
      let t = self.time - state.flash
      if t < Self.scrollBarHold {
        self.wake(at: state.flash + Self.scrollBarHold)
      } else if t < Self.scrollBarHold + Self.scrollBarFade {
        self.wantsFrame = true
      }
    }
    self.scrolls.values[slot] = state
  }

  /// An axis to scroll along.
  public enum Axis2: Sendable {
    case horizontal, vertical
  }
}
