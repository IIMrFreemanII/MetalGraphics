import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// What a window shows, as an action's `changes` compare it before and after: each visible
/// element with a label or a value, by ID. Of elements nested in one another under one label
/// (a row, the wrappers that make it draggable, its text), only one is kept: the one with a
/// value (a toggle), else the outermost; a text already in the label around it is left out.
struct AutomationSnapshot: Sendable {
  struct Item: Sendable, Equatable {
    var type: String
    var label: String?
    var value: AutomationValue
    var enabled: Bool
    var selected: Bool?
  }
  var items: [String: Item] = [:]
  /// Tree order, so changes read top to bottom.
  var order: [String] = []
  /// The focused element's ID and label.
  var focused: String?
  var focusedLabel: String?
}

extension AutomationInspector {
  /// `kept` hears each element kept, with its id: the app graph reads more of it.
  func snapshot(root: UIElement, context: UIContext, size: float2, kept keep: ((UIElement, String) -> Void)? = nil) -> AutomationSnapshot {
    var snapshot = AutomationSnapshot()
    var kept: [(UIElement, AutomationSnapshot.Item)] = []
    var index: [ObjectIdentifier: Int] = [:]
    var dropped = Set<ObjectIdentifier>()
    // Ancestors by depth, from the walk itself: a control's own content need not link back.
    var path: [UIElement] = []
    for (element, depth) in nodes(root, context) {
      if path.count > depth { path.removeLast(path.count - depth) }
      defer { path.append(element) }
      guard Self.visible(element, size: size) else { continue }
      let label = Self.label(element)
      let value = Self.value(element)
      guard label != nil || value != .null else { continue }
      let item = AutomationSnapshot.Item(type: Self.typeName(element), label: label, value: value, enabled: Self.enabled(element),
                                         selected: Self.selected(element))
      if let label {
        // Parents come first: an enclosing element of the same label is already kept.
        var duplicate = false
        for e in path.suffix(10).reversed() {
          if let i = index[ObjectIdentifier(e)], !dropped.contains(ObjectIdentifier(e)), let outer = kept[i].1.label {
            if outer == label {
              if value == .null { duplicate = true } else { dropped.insert(ObjectIdentifier(e)) }
              break
            }
            // A row's texts are already in its label, which joins them.
            if element is Text, outer.contains(label) { duplicate = true; break }
          }
        }
        if duplicate { continue }
      }
      index[ObjectIdentifier(element)] = kept.count
      kept.append((element, item))
    }
    for (element, item) in kept where !dropped.contains(ObjectIdentifier(element)) {
      let id = id(element)
      snapshot.items[id] = item
      snapshot.order.append(id)
      keep?(element, id)
    }
    if let focused = context.focused, focused.mounted {
      snapshot.focused = id(focused)
      var current: UIElement? = focused
      for _ in 0..<6 {
        guard let e = current else { break }
        if let label = Self.label(e) { snapshot.focusedLabel = label; break }
        current = e.nearestAncestor(UIElement.self)
      }
    }
    return snapshot
  }

  static func typeName(_ element: UIElement) -> String {
    String(describing: Swift.type(of: element)).split(separator: "<").first.map(String.init) ?? "UIElement"
  }

  /// A control's value: a field's text, a toggle's state, a slider's number. Text has none; its
  /// label is its text.
  static func value(_ element: UIElement) -> AutomationValue {
    if let field = element as? TextField { return .string(field is SecureField ? "" : field.text) }
    if let toggle = element as? Toggle { return .bool(toggle.isOn) }
    if let slider = element as? Slider { return .number(slider.value) }
    if let ruler = element as? TimelineRuler { return .number(ruler.position) }
    return .null
  }

  /// What appeared, went away or changed between two snapshots of one window, at most `limit`
  /// of each, with the counts left out under `more`.
  static func changes(from old: AutomationSnapshot, to new: AutomationSnapshot, limit: Int = 40) -> [String: AutomationValue] {
    func entry(_ id: String, _ item: AutomationSnapshot.Item) -> AutomationValue {
      var object: [String: AutomationValue] = ["id": .string(id), "type": .string(item.type)]
      if let label = item.label { object["label"] = .string(label) }
      if item.value != .null { object["value"] = item.value }
      if !item.enabled { object["enabled"] = false }
      if let selected = item.selected { object["selected"] = .bool(selected) }
      return .object(object)
    }
    var added: [AutomationValue] = [], removed: [AutomationValue] = [], changed: [AutomationValue] = []
    var more: [String: AutomationValue] = [:]
    func append(_ value: AutomationValue, to list: inout [AutomationValue], _ key: String) {
      if list.count < limit { list.append(value) } else { more[key] = .number((more[key]?.number ?? 0) + 1) }
    }
    for id in new.order {
      guard let item = new.items[id] else { continue }
      guard let before = old.items[id] else { append(entry(id, item), to: &added, "added"); continue }
      guard before != item else { continue }
      var object = entry(id, item).object!
      var fields: [String: AutomationValue] = [:]
      if before.label != item.label { fields["label"] = ["from": before.label.map(AutomationValue.string) ?? .null, "to": item.label.map(AutomationValue.string) ?? .null] }
      if before.value != item.value { fields["value"] = ["from": before.value, "to": item.value] }
      if before.enabled != item.enabled { fields["enabled"] = ["from": .bool(before.enabled), "to": .bool(item.enabled)] }
      if before.selected != item.selected {
        fields["selected"] = ["from": before.selected.map(AutomationValue.bool) ?? .null, "to": item.selected.map(AutomationValue.bool) ?? .null]
      }
      object["changed"] = .object(fields)
      append(.object(object), to: &changed, "changed")
    }
    for id in old.order where new.items[id] == nil {
      append(entry(id, old.items[id]!), to: &removed, "removed")
    }
    var result: [String: AutomationValue] = [:]
    if !added.isEmpty { result["added"] = .array(added) }
    if !removed.isEmpty { result["removed"] = .array(removed) }
    if !changed.isEmpty { result["changed"] = .array(changed) }
    if old.focused != new.focused {
      result["focus"] = new.focused.map { id in
        ["id": .string(id), "label": new.focusedLabel.map(AutomationValue.string) ?? .null]
      } ?? .null
    }
    if !more.isEmpty { result["more"] = .object(more) }
    return result
  }
}

/// The windows' snapshots, taken by a backend before and after a request, and what changed.
struct AutomationWindowSnapshots: Sendable {
  struct Window: Sendable {
    var id: String
    var scene: String
    var title: String
    var snapshot: AutomationSnapshot
  }
  var windows: [Window]

  func changes(to after: AutomationWindowSnapshots) -> AutomationValue {
    var result: [String: AutomationValue] = [:]
    let before = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
    let now = Set(after.windows.map(\.id))
    let opened = after.windows.filter { before[$0.id] == nil }
    let closed = windows.filter { !now.contains($0.id) }
    func describe(_ window: Window) -> AutomationValue { ["id": .string(window.id), "scene": .string(window.scene), "title": .string(window.title)] }
    if !opened.isEmpty { result["opened"] = .array(opened.map(describe)) }
    if !closed.isEmpty { result["closed"] = .array(closed.map(describe)) }
    let several = after.windows.count > 1
    for window in after.windows {
      guard let old = before[window.id] else { continue }
      let diff = AutomationInspector.changes(from: old.snapshot, to: window.snapshot)
      for (key, value) in diff {
        // With several windows, each entry says whose it is.
        if several, let list = value.array {
          let tagged = list.map { item -> AutomationValue in
            guard var object = item.object else { return item }
            object["window"] = .string(window.id)
            return .object(object)
          }
          result[key] = .array((result[key]?.array ?? []) + tagged)
        } else if several, key == "focus" || key == "more" {
          result[key] = ["window": .string(window.id), key: value]
        } else {
          result[key] = value
        }
      }
    }
    if result.isEmpty { result["none"] = true }
    return .object(result)
  }
}
