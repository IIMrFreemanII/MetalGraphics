import AppKit
import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// What an `act` may not reach, for a caller that drives the app on someone's behalf: the agent's
/// own tools pass the chat panel and its cards, so the agent cannot approve its own requests,
/// switch its own mode or send itself messages. A request without `refuse` is never checked.
///
/// `refuse: {inside: [type names], menus: [title words]}`:
/// - `inside`: an element of one of these types, anything inside it, and what it presented (a
///   popover's ancestors run through its anchor). A point target is refused when it lands in one
///   of their frames, or in an overlay one of them presented; a key or typed text when the focus is
///   inside one.
/// - `menus`: a ⌘ or ⌃ key that would choose a menu item whose path has one of these words.
extension AutomationInspector {
  static func refusal(_ request: AutomationValue) -> (inside: Set<String>, menus: [String])? {
    let refuse = request["refuse"]
    guard refuse != .null else { return nil }
    let inside = Set((refuse["inside"].array ?? []).compactMap(\.string))
    let menus = (refuse["menus"].array ?? []).compactMap(\.string).map { $0.lowercased() }
    return inside.isEmpty && menus.isEmpty ? nil : (inside, menus)
  }

  /// The refused type `element` is or lies in (through popover anchors), if any.
  static func refusedOwner(_ element: UIElement?, _ names: Set<String>) -> String? {
    var current = element
    while let e = current {
      let name = typeName(e)
      if names.contains(name) { return name }
      current = e.nearestAncestor(UIElement.self)
    }
    return nil
  }

  /// Throws `refused_target` when the act `request` describes would reach a refused element.
  /// On the window's thread, before any input is sent.
  func checkRefused(_ request: AutomationValue, _ tree: AutomationTree, size: float2) throws {
    guard let (names, _) = Self.refusal(request), !names.isEmpty,
          case .retained(let root, let context) = tree else { return }
    func refuse(_ owner: String, _ what: String) -> AutomationError {
      AutomationError("refused_target", "\(what) is inside the agent's own \(owner); the agent may not act on its own chat, cards or prompts.",
                      details: ["owner": .string(owner)])
    }
    // Where the refused elements are drawn: their frames, and the overlays they presented.
    var regions: [(HeadlessRect, String)] = []
    for (element, _) in nodes(root, context) {
      let name = Self.typeName(element)
      if names.contains(name), Self.visible(element, size: size), let frame = Self.bounds(of: element) { regions.append((frame, name)) }
    }
    for overlay in context.automationOverlays {
      if let owner = Self.refusedOwner(overlay, names), let frame = Self.bounds(of: overlay) { regions.append((frame, owner)) }
    }
    func checkPoint(_ p: float2, _ what: String) throws {
      if let (_, owner) = regions.first(where: { $0.0.contains(p) }) { throw refuse(owner, what) }
    }
    let action = request["action"].string ?? ""
    // Keys and text go to the focus; text with a target clicks the target first.
    if ["type", "key", "keyDown", "keyUp"].contains(action), let owner = Self.refusedOwner(context.focused, names) {
      throw refuse(owner, "The focused control")
    }
    if !["key", "keyDown", "keyUp"].contains(action) {
      if request["point"] != .null {
        try checkPoint(try Self.point(request["point"]), "That point")
      } else if request["element"] != .null || request["label"] != .null || request["id"] != .null {
        // An item of an immediate region has no element: its point alone decides.
        let element = try? resolve(request, root: root, context: context, size: size)
        let name = "\"\(element.flatMap(Self.label) ?? request["label"].string ?? element.map(Self.typeName) ?? "The target")\""
        if let owner = Self.refusedOwner(element, names) { throw refuse(owner, name) }
        try checkPoint(try bounds(request, tree, size: size, hit: true).center, name)
      }
      if action == "drag", request["to"] != .null { try checkPoint(try Self.point(request["to"]), "The drag's end") }
    }
  }
}
