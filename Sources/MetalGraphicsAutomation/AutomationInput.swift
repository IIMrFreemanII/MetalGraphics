import AppKit
import Carbon.HIToolbox
import MetalGraphicsLib
import MetalGraphicsAutomationProtocol

/// Shared event construction keeps live and deterministic automation input equivalent.
enum AutomationInput {
  static func button(_ value: AutomationValue) throws -> InputEvent.Button {
    switch value {
    case .null, .string("left"): return .left
    case .string("right"): return .right
    case .string("middle"): return .middle
    default: throw AutomationError("invalid_argument", "button must be left, right, or middle.")
    }
  }

  static func flags(_ modifiers: NSEvent.ModifierFlags, releasing: Bool = false) -> [InputEvent] {
    let keys: [(NSEvent.ModifierFlags, UInt16)] = [
      (.command, UInt16(kVK_Command)), (.shift, UInt16(kVK_Shift)),
      (.option, UInt16(kVK_Option)), (.control, UInt16(kVK_Control)),
    ]
    var current: NSEvent.ModifierFlags = releasing ? modifiers : []
    var events: [InputEvent] = []
    for (flag, code) in releasing ? Array(keys.reversed()) : keys where modifiers.contains(flag) {
      if releasing { current.remove(flag) } else { current.insert(flag) }
      events.append(.flagsChanged(keyCode: code, flags: current))
    }
    return events
  }

  static func key(_ request: AutomationValue) throws -> InputEvent.Key {
    let key = try AutomationInspector.key(request["key"])
    let modifiers = try AutomationInspector.modifiers(request["modifiers"])
    let text = String(key.character)
    return InputEvent.Key(keyCode: HeadlessWindow.keyCode(for: key),
                          characters: HeadlessWindow.typedCharacters(for: key, modifiers: modifiers),
                          charactersIgnoringModifiers: text, modifiers: modifiers)
  }
}
