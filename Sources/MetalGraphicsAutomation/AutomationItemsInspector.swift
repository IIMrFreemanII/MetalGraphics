import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// What automation reads in a window: the retained UI's element tree, or the flat item list of
/// content that has no tree (`AutomationItemSource`: an immediate-mode window).
enum AutomationTree {
  case retained(root: UIElement, context: UIContext)
  case items([AutomationItem])

  /// The tree of the window `renderer` draws. On the window's thread, between frames.
  init(_ renderer: RootViewRenderer) {
    if let source = renderer.content as? AutomationItemSource {
      self = .items(source.automationItems())
    } else {
      self = .retained(root: renderer.root, context: renderer.uiContext)
    }
  }
}

/// The inspector's operations on a flat item list, mirroring the element-tree ones: the same
/// record fields, the same selectors (`label`, `element` ids, `type`), the same errors.
extension AutomationInspector {
  func itemID(_ item: AutomationItem) -> String { "\(self.namespace):e\(item.key)" }

  func record(_ item: AutomationItem) -> AutomationValue {
    var value: AutomationValue = .null
    switch item.value {
    case .string(let s): value = .string(s)
    case .number(let n): value = .number(n)
    case .bool(let b): value = .bool(b)
    case nil: break
    }
    var record: [String: AutomationValue] = [
      "id": .string(self.itemID(item)), "type": .string(item.type), "role": .string(item.type),
      "parent": item.parent.map { .string("\(self.namespace):e\($0)") } ?? .null,
      "scrollOffset": .null, "label": item.label.map(AutomationValue.string) ?? .null,
      "value": value, "enabled": .bool(item.enabled), "visible": .bool(item.visible),
      "focused": .bool(item.focused), "depth": .number(Double(item.depth)),
      "actions": .array(item.actions.map(AutomationValue.string)),
      "bounds": ["x": .number(Double(item.bounds.x)), "y": .number(Double(item.bounds.y)),
                 "width": .number(Double(item.bounds.z)), "height": .number(Double(item.bounds.w))],
    ]
    if let selected = item.selected { record["selected"] = .bool(selected) }
    return .object(record)
  }

  /// The items of the immediate regions (`ImmediateRegion`) in a retained tree, in tree order.
  static func regionItems(_ root: UIElement) -> [AutomationItem] {
    var items: [AutomationItem] = []
    func visit(_ e: UIElement) {
      if let source = e as? AutomationItemSource { items += source.automationItems() }
      e.automationForEachChild(visit)
    }
    visit(root)
    return items
  }

  func inspect(_ tree: AutomationTree, size: float2, query: AutomationValue) -> AutomationValue {
    switch tree {
    case .retained(let root, let context):
      let regions = Self.regionItems(root)
      let retained = self.inspect(root: root, context: context, size: size, query: query)
      guard !regions.isEmpty else { return retained }
      // The regions' items after the tree's, filtered and limited the same way.
      let extra = self.inspect(.items(regions), size: size, query: query)
      var elements = (retained["elements"].array ?? []) + (extra["elements"].array ?? [])
      let proposed = query["limit"].number ?? 200
      let limit = Int(min(1000, max(1, proposed.isFinite ? proposed : 200)))
      let total = elements.count
      elements = Array(elements.prefix(limit))
      return ["elements": .array(elements), "total": .number(Double(total)), "truncated": .bool(total > limit)]
    case .items(let items):
      var kept = items.filter { item in
        let row = self.record(item)
        for key in ["label", "type", "role", "id", "visible", "enabled", "focused"] {
          if query[key] != .null && query[key] != row[key] { return false }
        }
        if query["element"] != .null && query["element"] != row["id"] { return false }
        return true
      }
      if let scope = query["within"].string {
        kept = Self.beside(items.filter { $0.label == scope && $0.visible }, kept, in: items)
      }
      let records = kept.map(self.record)
      let proposed = query["limit"].number ?? 200
      let limit = Int(min(1000, max(1, proposed.isFinite ? proposed : 200)))
      return ["elements": .array(Array(records.prefix(limit))), "total": .number(Double(records.count)), "truncated": .bool(records.count > limit)]
    }
  }

  /// `AutomationScope.beside` for items, which know only the labelled item they are inside:
  /// the matches sharing a container with an anchor that holds no other match.
  static func beside(_ anchors: [AutomationItem], _ matches: [AutomationItem], in items: [AutomationItem]) -> [AutomationItem] {
    guard !anchors.isEmpty else { return [] }
    var parents: [String: String] = [:]
    for item in items { if let parent = item.parent { parents[item.key] = parent } }
    // The keys of an item's labelled containers, outwards, then "" for the window. Buttons that
    // share a label in different rows can share a key, so an item itself is not looked up by it.
    func containers(_ item: AutomationItem) -> [String] {
      var result: [String] = [], current = item.parent
      while let next = current, !result.contains(next) { result.append(next); current = parents[next] }
      return result + [""]
    }
    var aroundAnchors = Set<String>()
    for anchor in anchors { aroundAnchors.insert(anchor.key); aroundAnchors.formUnion(containers(anchor)) }
    let outer = matches.map { Set(containers($0)) }
    return matches.indices.filter { i in
      // The match's nearest container that is around an anchor (a match is a control, not
      // the container of what names its row).
      guard let box = containers(matches[i]).first(where: { aroundAnchors.contains($0) }) else { return false }
      // No other match, one neither inside this one nor around it, is in that box.
      return !matches.indices.contains { j in
        guard j != i else { return false }
        let nested = outer[i].contains(matches[j].key) || outer[j].contains(matches[i].key)
        return !nested && outer[j].contains(box)
      }
    }.map { matches[$0] }
  }

  func resolve(_ request: AutomationValue, items: [AutomationItem]) throws -> AutomationItem {
    let selector = request["element"].string ?? request["id"].string
    if let selector, selector.contains(":e") {
      guard let item = items.first(where: { self.itemID($0) == selector }) else {
        throw AutomationError("stale_element", "Element no longer belongs to this window.", details: ["id": .string(selector)])
      }
      return item
    }
    guard let label = request["label"].string ?? selector else { throw AutomationError("invalid_argument", "Provide element, label, or point.") }
    var matches = items.filter { $0.label == label && $0.visible }
    if let type = request["type"].string { matches = matches.filter { $0.type == type } }
    if let scope = request["within"].string {
      let anchors = items.filter { $0.label == scope && $0.visible }
      guard !anchors.isEmpty else { throw AutomationError("element_not_found", "No visible element matches within: \"\(scope)\".") }
      matches = Self.beside(anchors, matches, in: items)
    }
    // A control before the text inside or beside it.
    let controls = matches.filter { !$0.actions.isEmpty }
    if !controls.isEmpty { matches = controls }
    guard !matches.isEmpty else { throw AutomationError("element_not_found", "No visible element matches \"\(label)\".") }
    // The same label nested (a row and its button): the innermost, the deepest.
    if matches.count > 1, let deepest = matches.max(by: { $0.depth < $1.depth }), matches.filter({ $0.depth == deepest.depth }).count == 1 {
      matches = [deepest]
    }
    guard matches.count == 1 else {
      throw AutomationError("ambiguous_element", "More than one element matches \"\(label)\". Use an ID, or within: the label of what is beside the one you mean (its row's title).", details: .array(matches.map(self.record)))
    }
    return matches[0]
  }

  func assertMatches(_ request: AutomationValue, _ tree: AutomationTree, size: float2) throws -> AutomationValue {
    switch tree {
    case .retained(let root, let context):
      do {
        return try self.assertMatches(request, root: root, context: context, size: size)
      } catch let error as AutomationError where error.code == "element_not_found" || error.code == "stale_element" {
        let regions = Self.regionItems(root)
        guard !regions.isEmpty else { throw error }
        return try self.assertMatches(request, .items(regions), size: size)
      }
    case .items(let items):
      let actual = self.record(try self.resolve(request, items: items))
      guard let expected = request["expected"].object ?? request["expect"].object, !expected.isEmpty else {
        throw AutomationError("invalid_argument", "assert requires a nonempty expected object.")
      }
      for (key, value) in expected where actual[key] != value {
        throw AutomationError("assertion_failed", "Expected \(key) to match.", details: ["expected": .object(expected), "actual": actual])
      }
      return ["passed": true, "element": actual]
    }
  }

  /// The visible bounds of the element `request` names: a crop for `capture`, a point for `act`.
  func bounds(_ request: AutomationValue, _ tree: AutomationTree, size: float2, hit: Bool) throws -> HeadlessRect {
    switch tree {
    case .retained(let root, let context):
      let element: UIElement
      do {
        element = try self.resolve(request, root: root, context: context, size: size)
      } catch let error as AutomationError where error.code == "element_not_found" || error.code == "stale_element" {
        // Not in the tree: in an immediate region of it?
        let regions = Self.regionItems(root)
        guard !regions.isEmpty else { throw error }
        return try self.bounds(request, .items(regions), size: size, hit: hit)
      }
      if hit {
        guard Self.visible(element, size: size), let rect = Self.hitGeometry(of: element) ?? Self.geometry(of: element) else {
          throw AutomationError("element_not_visible", "Element has no visible hit bounds.")
        }
        return rect
      }
      guard let rect = Self.bounds(of: element) else { throw AutomationError("empty_crop", "Element is outside the window") }
      return rect
    case .items(let items):
      let item = try self.resolve(request, items: items)
      guard item.visible else { throw AutomationError("element_not_visible", "Element has no visible hit bounds.") }
      return HeadlessRect(origin: float2(item.bounds.x, item.bounds.y), size: float2(item.bounds.z, item.bounds.w))
    }
  }

  func snapshot(_ tree: AutomationTree, size: float2) -> AutomationSnapshot {
    switch tree {
    case .retained(let root, let context):
      var snapshot = self.snapshot(root: root, context: context, size: size)
      let regions = Self.regionItems(root)
      if !regions.isEmpty {
        let extra = self.snapshot(.items(regions), size: size)
        for id in extra.order where snapshot.items[id] == nil {
          snapshot.items[id] = extra.items[id]
          snapshot.order.append(id)
        }
        if snapshot.focused == nil, let focused = extra.focused {
          snapshot.focused = focused
          snapshot.focusedLabel = extra.focusedLabel
        }
      }
      return snapshot
    case .items(let items):
      var snapshot = AutomationSnapshot()
      var labelOf: [String: String] = [:]
      for item in items where item.visible && (item.label != nil || item.value != nil) {
        // A text already in the label of the item around it is left out.
        if item.type == "Text", let parent = item.parent, let outer = labelOf[parent], let label = item.label, outer.contains(label) { continue }
        let id = self.itemID(item)
        var value: AutomationValue = .null
        switch item.value {
        case .string(let s): value = item.type == "Text" ? .null : .string(s)
        case .number(let n): value = .number(n)
        case .bool(let b): value = .bool(b)
        case nil: break
        }
        snapshot.items[id] = .init(type: item.type, label: item.label, value: value, enabled: item.enabled, selected: item.selected)
        snapshot.order.append(id)
        if let label = item.label { labelOf[item.key] = label }
        if item.focused {
          snapshot.focused = id
          snapshot.focusedLabel = item.label
        }
      }
      return snapshot
    }
  }

  func audit(_ tree: AutomationTree, size: float2, request: AutomationValue) -> AutomationValue {
    switch tree {
    case .retained(let root, let context):
      return self.audit(root: root, context: context, size: size, request: request)
    case .items(let items):
      // Every control has a label by construction; what is left to check is size and overlap.
      var issues: [AutomationValue] = []
      let minTarget = Float(request["minTarget"].number ?? 16)
      for item in items where item.visible && !item.actions.isEmpty {
        if item.bounds.z < minTarget && item.bounds.w < minTarget {
          issues.append(["kind": "small_target", "element": .string(self.itemID(item)), "label": item.label.map(AutomationValue.string) ?? .null,
                         "detail": .string("hit target smaller than \(Int(minTarget)) points")])
        }
        if item.label?.isEmpty ?? true {
          issues.append(["kind": "unlabelled", "element": .string(self.itemID(item)), "detail": "control has no label"])
        }
      }
      var counts: [String: AutomationValue] = [:]
      for issue in issues { if let kind = issue["kind"].string { counts[kind] = .number((counts[kind]?.number ?? 0) + 1) } }
      return ["issues": .array(issues), "counts": .object(counts)]
    }
  }
}
