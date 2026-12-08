import AppKit
import MetalGraphicsCore

/// Keyboard focus and keys: which widget keys go to, the Tab order, and key presses a widget
/// takes so no other acts on them.
extension ImmediateContext {
  /// Enters the widget with `id` in this frame's Tab order and focuses it when `take` (it was
  /// clicked); true while it holds keyboard focus.
  @inlinable @discardableResult
  public func focusable(_ id: UInt64, take: Bool = false) -> Bool {
    self.focusOrder.append(id)
    if take, self.focusID != id {
      self.focusID = id
      self.wantsFrame = true
    }
    return self.focusID == id
  }

  /// Whether the widget with `id` holds keyboard focus.
  @inlinable
  public func isFocused(_ id: UInt64) -> Bool { self.focusID == id }

  /// Gives keyboard focus to the widget with `id` (0 for none) from next frame.
  public func focus(_ id: UInt64) {
    self.focusID = id
    self.wantsFrame = true
  }

  /// True, once, if `key` went down (or repeated) this frame with exactly `modifiers` (of
  /// command, option, control and shift) and no widget took it yet; takes it.
  public func takeKey(_ key: KeyEquivalent, modifiers: NSEvent.ModifierFlags = []) -> Bool {
    guard self.keysAllowed else { return false }
    let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    for (i, press) in self.input.keyPresses.enumerated() where i < 64 {
      guard self.takenKeys & (1 << UInt64(i)) == 0, press.phase != .up, press.key == key,
            press.modifiers.intersection(relevant) == modifiers.intersection(relevant) else { continue }
      self.takenKeys |= 1 << UInt64(i)
      self.wantsFrame = true
      return true
    }
    return false
  }

  /// The id of a widget recorded under `label` in the current id scope: to `focus(_:)` it.
  public func widgetID(_ label: ImText) -> UInt64 { self.id(label) }

  /// After a frame: Tab and ⇧Tab no widget took move focus along the Tab order; a press on
  /// nothing interactive clears it; focus on a widget no longer recorded is dropped.
  func resolveFocus() {
    let order = self.focusOrder
    if self.focusID != 0, !(0..<order.count).contains(where: { order[$0] == self.focusID }) {
      self.focusID = 0
    }
    if self.input.leftMouseDown, self.hoverID == 0 { self.focusID = 0 }
    let back = self.takeKey(.tab, modifiers: .shift)
    let forward = !back && self.takeKey(.tab)
    guard (back || forward), order.count > 0 else { return }
    var index = -1
    for i in 0..<order.count where order[i] == self.focusID { index = i }
    if index < 0 {
      index = forward ? 0 : order.count - 1
    } else {
      index = (index + (forward ? 1 : order.count - 1)) % order.count
    }
    self.focusID = order[index]
  }
}
