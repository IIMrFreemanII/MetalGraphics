import AppKit
import MetalGraphicsCore
import simd

/// A key and the modifiers held with it: one constant serves a menu item (which draws it) and
/// `shortcut(_:)` (which fires on it).
public struct Shortcut: Hashable, Sendable {
  public var key: KeyEquivalent
  public var modifiers: NSEvent.ModifierFlags

  public init(_ key: KeyEquivalent, _ modifiers: NSEvent.ModifierFlags = []) {
    self.key = key
    self.modifiers = modifiers
  }

  public static func == (a: Shortcut, b: Shortcut) -> Bool { a.key == b.key && a.modifiers == b.modifiers }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(self.key)
    hasher.combine(self.modifiers.rawValue)
  }
}

extension ImmediateContext {
  /// True, once, on the frame `s` is pressed and no widget took it: `takeKey` with its key and
  /// modifiers. Inside a `keyScope` it fires only when the scope has the keys. Window-wide
  /// shortcuts belong in a `menu`, which reads them while it is closed.
  public func shortcut(_ s: Shortcut) -> Bool {
    self.takeKey(s.key, modifiers: s.modifiers)
  }

  /// A plain container (a zstack) around `content` that scopes keys: inside it, `takeKey` and
  /// `shortcut` see a press only when the focused widget was recorded inside the scope last
  /// frame, or, with nothing focused, when no focusable widget was. Outside any scope `takeKey`
  /// keeps its window-wide meaning. The retained `.onKeyPress`. Scopes nest (8 deep).
  ///
  ///     ui.keyScope("editor") { editor(); if ui.shortcut(.init("s", .command)) { save() } }
  public func keyScope(_ label: ImText, _ style: Style = .none, content: () -> Void) {
    let id = self.id(label)
    self.open(.zstack, style, id: id, align: float2(0.5, 0.5))
    let tracked = self.keyScopes.count < 8
    if tracked {
      self.keyScopes.append(id)
      self.keyScopeHasFocusable.append(false)
    }
    content()
    if tracked {
      self.keyScopes.count -= 1
      self.keyScopeHasFocusable.count -= 1
    }
    self.close()
  }

  /// `s` written as a menu shows it ("⇧⌘S"), into the frame's arena.
  func shortcutText(_ s: Shortcut) -> ImText {
    let arena = self.arena
    let start = arena.pointee.count
    arena.pointee.bytes.reserve(24)
    let m = s.modifiers
    if m.contains(.control) { arena.pointee.append(scalar: "\u{2303}") }
    if m.contains(.option) { arena.pointee.append(scalar: "\u{2325}") }
    if m.contains(.shift) { arena.pointee.append(scalar: "\u{21E7}") }
    if m.contains(.command) { arena.pointee.append(scalar: "\u{2318}") }
    switch s.key.character {
    case "\r": arena.pointee.append(scalar: "\u{21A9}")
    case "\t": arena.pointee.append(scalar: "\u{21E5}")
    case "\u{1B}": arena.pointee.append(scalar: "\u{238B}")
    case "\u{7F}": arena.pointee.append(scalar: "\u{232B}")
    case "\u{F728}": arena.pointee.append(scalar: "\u{2326}")
    case "\u{F700}": arena.pointee.append(scalar: "\u{2191}")
    case "\u{F701}": arena.pointee.append(scalar: "\u{2193}")
    case "\u{F702}": arena.pointee.append(scalar: "\u{2190}")
    case "\u{F703}": arena.pointee.append(scalar: "\u{2192}")
    case " ": arena.pointee.append(text: "Space")
    default:
      for scalar in s.key.character.unicodeScalars {
        if scalar.value >= 0x61, scalar.value <= 0x7A {
          arena.pointee.append(scalar: Unicode.Scalar(scalar.value - 32)!)
        } else {
          arena.pointee.append(scalar: scalar)
        }
      }
    }
    return ImText(pointer: nil, offset: start, length: arena.pointee.count - start)
  }
}
