import Foundation

/// What changed between two graphs: nodes added, removed, and changed (with the attribute keys
/// that did). Volatile attributes are not changes.
public struct AppGraphDiff: Sendable {
  public struct Item: Sendable {
    public let id: String
    public let kind: String
    public let label: String
    /// For a change: what changed (`label`, `group` or attribute keys).
    public let keys: [String]
  }

  public var added: [Item] = []
  public var removed: [Item] = []
  public var changed: [Item] = []

  public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty }

  public init(from old: AppGraph, to new: AppGraph) {
    for node in new.nodes where !node.isTombstone {
      guard let before = old.node(node.id), !before.isTombstone else {
        added.append(Item(id: node.id, kind: node.kind, label: node.label, keys: []))
        continue
      }
      guard before.fingerprint != node.fingerprint else { continue }
      var keys: [String] = []
      if before.label != node.label { keys.append("label") }
      if before.group != node.group { keys.append("group") }
      var old: [String: String] = [:]
      for attribute in before.attributes where !before.volatileKeys.contains(attribute.key) { old[attribute.key] = attribute.value }
      var seen = Set<String>()
      for attribute in node.attributes where !node.volatileKeys.contains(attribute.key) {
        seen.insert(attribute.key)
        if old[attribute.key] != attribute.value { keys.append(attribute.key) }
      }
      for key in old.keys.sorted() where !seen.contains(key) { keys.append(key) }
      changed.append(Item(id: node.id, kind: node.kind, label: node.label, keys: keys))
    }
    for node in old.nodes where !node.isTombstone {
      if let now = new.node(node.id), !now.isTombstone { continue }
      removed.append(Item(id: node.id, kind: node.kind, label: node.label, keys: []))
    }
  }

  /// One line: `+Cube 2 (object) · ~Red Sphere (baseColor, position) · −Key Light (light)`,
  /// at most `limit` items; kinds in `countOnly` (UI elements, whose ids change as panels
  /// rebuild) only as counts.
  public func describe(limit: Int = 12, countOnly: Set<String> = ["element"]) -> String {
    guard !isEmpty else { return "nothing changed" }
    var parts: [String] = []
    var hidden = 0
    func list(_ items: [Item], _ sign: String, _ detail: (Item) -> String) {
      for item in items where !countOnly.contains(item.kind) {
        if parts.count < limit { parts.append(sign + AppGraphText.clip(item.label, 40) + " (" + detail(item) + ")") }
        else { hidden += 1 }
      }
    }
    list(added, "+") { $0.kind }
    list(changed, "~") { $0.keys.prefix(4).joined(separator: ", ") }
    list(removed, "−") { $0.kind }
    if hidden > 0 { parts.append("+\(hidden) more") }
    for kind in countOnly.sorted() {
      let a = added.filter { $0.kind == kind }.count
      let r = removed.filter { $0.kind == kind }.count
      let c = changed.filter { $0.kind == kind }.count
      guard a + r + c > 0 else { continue }
      parts.append("\(kind)s: +\(a) −\(r) ~\(c)")
    }
    return parts.joined(separator: " · ")
  }
}
