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

  /// The events of a trackpad's `swipe` (`delta`, `modifiers`, `steps`), `pinch` (`amount`,
  /// `steps`) or `smartZoom`, one a frame.
  static func gesture(_ request: AutomationValue) throws -> [InputEvent] {
    let steps = try HeadlessAutomation.integer(request["steps"], default: 8, range: 1...120)
    switch request["action"].string {
    case "swipe":
      return InputEvent.swipe(by: try AutomationInspector.point(request["delta"]),
                              modifiers: try AutomationInspector.modifiers(request["modifiers"]), steps: steps)
    case "pinch":
      guard let amount = request["amount"].number, amount.isFinite, abs(amount) <= 10 else {
        throw AutomationError("invalid_argument", "pinch needs an amount: fingers apart are positive, 1 doubles the size, at most 10.")
      }
      return InputEvent.pinch(by: Float(amount), steps: steps)
    default: return [.smartMagnify]
    }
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
