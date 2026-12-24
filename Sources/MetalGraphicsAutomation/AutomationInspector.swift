import AppKit
import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// Confined to the tree's owning executor. Weak IDs never keep removed elements alive.
final class AutomationInspector: @unchecked Sendable {
  private final class Entry {
    weak var element: UIElement?
    let id: String
    init(_ element: UIElement, id: String) { self.element = element; self.id = id }
  }
  let namespace: String
  private var next = 0
  private var entries: [ObjectIdentifier: Entry] = [:]
  init(namespace: String) { self.namespace = namespace }

  func id(_ element: UIElement) -> String {
    let key = ObjectIdentifier(element)
    if let entry = entries[key], entry.element === element { return entry.id }
    next += 1
    let entry = Entry(element, id: "\(namespace):e\(next)")
    entries[key] = entry
    return entry.id
  }

  func nodes(_ root: UIElement, _ context: UIContext) -> [(UIElement, Int)] {
    var result: [(UIElement, Int)] = []
    func visit(_ element: UIElement, _ depth: Int) {
      guard element.mounted, !element.isLeaving else { return }
      result.append((element, depth))
      element.automationForEachChild { visit($0, depth + 1) }
    }
    visit(root, 0)
    context.automationOverlays.forEach { visit($0, 0) }
    let current = Set(result.map { ObjectIdentifier($0.0) })
    entries = entries.filter { current.contains($0.key) && $0.value.element != nil }
    return result
  }

  static func geometry(of element: UIElement) -> HeadlessRect? {
    if let own = ElementGeometry.ownRect(of: element) { return own }
    var found: HeadlessRect?
    element.automationForEachChild { if found == nil { found = geometry(of: $0) } }
    return found
  }

  static func bounds(of element: UIElement) -> HeadlessRect? {
    var rect = ElementGeometry.ownRect(of: element)
    element.automationForEachChild { child in
      guard let other = bounds(of: child) else { return }
      if let old = rect {
        let lo = simd_min(old.origin, other.origin)
        rect = HeadlessRect(origin: lo, size: simd_max(old.max, other.max) - lo)
      } else { rect = other }
    }
    return rect
  }

  static func hitGeometry(of element: UIElement) -> HeadlessRect? {
    var found: HeadlessRect?
    func visit(_ node: UIElement) {
      guard found == nil else { return }
      if element is TextField, let focus = node as? FocusableElement {
        found = HeadlessRect(origin: focus.position, size: focus.size)
      } else if let hit = node as? any Hittable, hit.hitSize.x > 0, hit.hitSize.y > 0 {
        found = HeadlessRect(origin: hit.hitPosition, size: hit.hitSize)
      }
      if found == nil { node.automationForEachChild(visit) }
    }
    visit(element)
    return found ?? geometry(of: element)
  }

  static func label(_ element: UIElement) -> String? {
    if let named = element as? any AutomationLabelled, let label = named.automationLabel, !label.isEmpty { return label }
    if let row = element as? ListRow, let label = row.label { return label }
    // An icon with a tooltip, such as a dock rail's tile, is named by its tooltip; content
    // with text of its own keeps that text, so no label is found twice.
    if let help = element as? HelpElement { return help.text.isEmpty || hasText(help) ? nil : help.text }
    if let text = element as? Text { return text.text }
    if let field = element as? TextField, !field.prompt.isEmpty { return field.prompt }
    guard element is FormControl || element is any Hittable else { return nil }
    // What takes a button's press, inside it, goes by the button's own label.
    if !(element is FormControl), let button = element.nearestAncestor(FormControl.self) as? Button, let label = button.automationLabel { return label }
    var texts: [String] = []
    // A wrapper that takes presses of its own (a `.contextMenu`'s right click, an `.onHover`) is named
    // by the control it holds: around an icon by that control's label, and also around a face with
    // text (a menu that shows what is chosen in it) when that is all there is.
    var held: String?
    var controls = 0
    var beside = false
    func visit(_ e: UIElement, inside: Bool) {
      var inside = inside
      if let text = e as? Text, !text.text.isEmpty {
        texts.append(text.text)
        if !inside { beside = true }
      }
      if let named = e as? any AutomationLabelled, let label = named.automationLabel, !label.isEmpty {
        if held == nil { held = label }
        if !inside { controls += 1 }
        inside = true
      } else if held == nil, let help = e as? HelpElement, !help.text.isEmpty { held = help.text }
      e.automationForEachChild { visit($0, inside: inside) }
    }
    element.automationForEachChild { visit($0, inside: false) }
    if controls == 1, !beside { return held }
    return texts.isEmpty ? held : texts.joined(separator: " ")
  }

  /// Whether the element is selected, for what has a selected state: a list row, a picker's
  /// segment (its tap target, around the one mark that knows). Nil for everything else.
  static func selected(_ element: UIElement) -> Bool? {
    if let selectable = element as? any AutomationSelectable { return selectable.automationSelected }
    guard element is any Hittable else { return nil }
    var found: Bool?
    var count = 0
    element.automationForEachChild { child in
      if let selectable = child as? any AutomationSelectable { found = selectable.automationSelected; count += 1 }
    }
    return count == 1 ? found : nil
  }

  /// The match every other match encloses, if there is one.
  private static func innermost(of matches: [UIElement]) -> UIElement? {
    func ancestors(_ element: UIElement) -> [ObjectIdentifier] {
      var result: [ObjectIdentifier] = []
      var current = element.nearestAncestor(UIElement.self)
      while let e = current { result.append(ObjectIdentifier(e)); current = e.nearestAncestor(UIElement.self) }
      return result
    }
    for candidate in matches {
      let above = Set(ancestors(candidate))
      if matches.allSatisfy({ $0 === candidate || above.contains(ObjectIdentifier($0)) }) { return candidate }
    }
    return nil
  }

  private static func hasText(_ element: UIElement) -> Bool {
    var found = false
    func visit(_ e: UIElement) {
      if found { return }
      if let text = e as? Text, !text.text.isEmpty, !text.isHidden { found = true; return }
      e.automationForEachChild(visit)
    }
    element.automationForEachChild(visit)
    return found
  }

  static func visible(_ element: UIElement, size: float2) -> Bool {
    guard element.mounted, !element.isLeaving, let frame = geometry(of: element),
          frame.size.x > 0, frame.size.y > 0,
          all(frame.origin .< size), all(frame.max .> .zero) else { return false }
    var current: UIElement? = element
    while let e = current {
      if e.isHidden || e.isLeaving { return false }
      if e !== element, let scroll = e as? ScrollView,
         !(all(frame.origin .< (scroll.position + scroll.size)) && all(frame.max .> scroll.position)) { return false }
      current = e.nearestAncestor(UIElement.self)
    }
    return true
  }

  /// A native view's `value`: where the UI last placed it (window points: `frame`, the shown part
  /// `clip`, `opacity`) or `hidden`, and how far the view has followed the UI (`lag`).
  static func nativeValue(_ host: NativeViewHost) -> AutomationValue {
    func rect(_ r: CGRect) -> AutomationValue {
      [.number(Double(r.minX)), .number(Double(r.minY)), .number(Double(r.width)), .number(Double(r.height))]
    }
    let lag = host.lag
    var value: [String: AutomationValue] = [
      "hidden": .bool(host.placement == nil),
      "lag": ["placements": .number(Double(lag.placements)), "lastMilliseconds": .number(lag.lastMilliseconds),
              "meanMilliseconds": .number(lag.meanMilliseconds), "maxMilliseconds": .number(lag.maxMilliseconds)],
    ]
    if let placement = host.placement {
      value["frame"] = rect(placement.frame)
      value["clip"] = rect(placement.clip)
      value["opacity"] = .number(Double(placement.opacity))
    }
    return .object(value)
  }

  static func enabled(_ element: UIElement) -> Bool {
    var current: UIElement? = element
    while let e = current {
      if let control = e as? FormControl, control.isDisabled { return false }
      current = e.nearestAncestor(UIElement.self)
    }
    return true
  }

  func record(_ element: UIElement, depth: Int, context: UIContext, size: float2) -> AutomationValue {
    let type = String(describing: Swift.type(of: element)).split(separator: "<").first.map(String.init) ?? "UIElement"
    var actions: [AutomationValue] = []
    if element is FormControl || element is any Hittable || (element is HelpElement && Self.label(element) != nil) {
      actions = ["click", "drag"]
    }
    if element is TextField { actions.append("type") }
    if element is ScrollView { actions.append("scroll") }
    var focused = false
    var cursor: UIElement? = context.focused
    while let e = cursor { if e === element { focused = true; break }; cursor = e.nearestAncestor(UIElement.self) }
    var value: AutomationValue = .null
    if let field = element as? TextField { value = .string(field is SecureField ? "" : field.text) }
    else if let toggle = element as? Toggle { value = .bool(toggle.isOn) }
    else if let slider = element as? Slider { value = .number(slider.value) }
    else if let ruler = element as? TimelineRuler { value = .number(ruler.position) }
    else if let text = element as? Text { value = .string(text.text) }
    else if let native = element as? NativeView { value = Self.nativeValue(native.host) }
    else if let graph = element as? NodeGraph {
      // The counts; the whole graph is `graph.inspect`'s.
      value = ["nodes": .number(Double(graph.nodes.count)), "links": .number(Double(graph.links.count)),
               "groups": .number(Double(graph.groups.count)),
               "selected": .array(graph.selection.nodes.sorted().map { .string($0) }),
               "zoom": .number(Double(graph.viewport.zoom))]
    }
    else if let viewer = element as? ImageViewer {
      value = ["mode": .string(viewer.mode.rawValue), "percent": .number(Double(viewer.zoom.percent(fit: viewer.fit))),
               "split": .number(Double(viewer.split))]
    }
    else if let painter = element as? MaskPainter { value = ["strokes": .number(Double(painter.strokes.count))] }
    else if let spectrum = element as? SpectrumView {
      value = ["columns": .number(Double(spectrum.store.count)), "loudest": spectrum.store.loudest.map { .number($0) } ?? .null,
               "marks": .object(Dictionary(spectrum.store.last.map { ($0.name, .number($0.hertz)) }) { $1 })]
    }
    else if let player = element as? MediaPlayer {
      value = ["kind": .string(player.kind.rawValue), "playing": .bool(player.isPlaying),
               "position": .number(player.position), "duration": .number(player.duration)]
    }
    let frame = Self.bounds(of: element)
    var record: [String: AutomationValue] = ["id": .string(id(element)), "type": .string(type), "role": .string(type),
      "parent": element.nearestAncestor(UIElement.self).map { .string(id($0)) } ?? .null,
      "scrollOffset": (element as? ScrollView).map { [.number(Double($0.offset.x)), .number(Double($0.offset.y))] } ?? .null,
      "label": Self.label(element).map(AutomationValue.string) ?? .null,
      "value": value, "enabled": .bool(Self.enabled(element)), "visible": .bool(Self.visible(element, size: size)),
      "focused": .bool(focused), "depth": .number(Double(depth)), "actions": .array(actions),
      "bounds": frame.map { ["x": .number(Double($0.origin.x)), "y": .number(Double($0.origin.y)), "width": .number(Double($0.size.x)), "height": .number(Double($0.size.y))] } ?? .null]
    // Only what has a selected state says whether it is.
    if let selected = Self.selected(element) { record["selected"] = .bool(selected) }
    return .object(record)
  }

  func inspect(root: UIElement, context: UIContext, size: float2, query: AutomationValue) -> AutomationValue {
    let all = nodes(root, context)
    var rows = all.map { ($0.0, record($0.0, depth: $0.1, context: context, size: size)) }.filter { _, row in
      for key in ["label", "type", "role", "id", "visible", "enabled", "focused"] {
        if query[key] != .null && query[key] != row[key] { return false }
      }
      if query["element"] != .null && query["element"] != row["id"] { return false }
      // `labelled`: only what has a label or takes an action, not the layout around it.
      if query["labelled"].bool == true && row["label"] == .null && (row["actions"].array?.isEmpty ?? true) { return false }
      if let part = query["labelContains"].string?.lowercased(), row["label"].string?.lowercased().contains(part) != true { return false }
      return true
    }
    // `within`: only those beside the element so named, as `act` narrows them.
    if let scope = query["within"].string {
      let anchors = all.map(\.0).filter { Self.label($0) == scope && Self.visible($0, size: size) }
      let kept = Set(AutomationScope.beside(anchors, rows.map(\.0)).map(ObjectIdentifier.init))
      rows = rows.filter { kept.contains(ObjectIdentifier($0.0)) }
    }
    let records = rows.map(\.1)
    let proposed = query["limit"].number ?? 200
    let limit = Int(min(1000, max(1, proposed.isFinite ? proposed : 200)))
    return ["elements": .array(Array(records.prefix(limit))), "total": .number(Double(records.count)), "truncated": .bool(records.count > limit)]
  }

  func resolve(_ request: AutomationValue, root: UIElement, context: UIContext, size: float2) throws -> UIElement {
    let nodes = nodes(root, context).map(\.0)
    let selector = request["element"].string ?? request["id"].string
    if let selector, selector.contains(":e") {
      guard let node = nodes.first(where: { id($0) == selector }) else { throw AutomationError("stale_element", "Element no longer belongs to this window.", details: ["id": .string(selector)]) }
      return node
    }
    guard let label = request["label"].string ?? selector else { throw AutomationError("invalid_argument", "Provide element, label, or point.") }
    var matches = nodes.filter { Self.label($0) == label && Self.visible($0, size: size) }
    // A type narrows the matches before any is preferred: `type: "ListRow"` picks the row.
    if let type = request["type"].string { matches = matches.filter { String(describing: Swift.type(of: $0)) == type } }
    // `within` too: the "Delete" beside "Milk", where every row has a "Delete".
    if let scope = request["within"].string {
      let anchors = nodes.filter { Self.label($0) == scope && Self.visible($0, size: size) }
      guard !anchors.isEmpty else { throw AutomationError("element_not_found", "No visible element matches within: \"\(scope)\".") }
      matches = AutomationScope.beside(anchors, matches)
    }
    // The thing to act on before the text inside or beside it: a control, then something that
    // takes a press (or an icon named by its tooltip), then a list row over its own label.
    for tier in [{ $0 is FormControl }, { $0 is any Hittable || $0 is HelpElement }, { $0 is ListRow || $0 is any AutomationLabelled }] as [(UIElement) -> Bool] {
      let preferred = matches.filter(tier)
      if !preferred.isEmpty { matches = preferred; break }
    }
    // Wrappers around one control (a row made draggable, given a menu) share its label: when
    // every match encloses the innermost one, that one is meant.
    if matches.count > 1, let innermost = Self.innermost(of: matches) { matches = [innermost] }
    guard !matches.isEmpty else { throw AutomationError("element_not_found", "No visible element matches \"\(label)\".") }
    guard matches.count == 1 else { throw AutomationError("ambiguous_element", "More than one element matches \"\(label)\". Use an ID, or within: the label of what is beside the one you mean (its row's title).", details: .array(matches.map { record($0, depth: 0, context: context, size: size) })) }
    return matches[0]
  }

  func assertMatches(_ request: AutomationValue, root: UIElement, context: UIContext, size: float2) throws -> AutomationValue {
    let element = try resolve(request, root: root, context: context, size: size)
    let actual = record(element, depth: 0, context: context, size: size)
    guard let expected = request["expected"].object ?? request["expect"].object, !expected.isEmpty else { throw AutomationError("invalid_argument", "assert requires a nonempty expected object.") }
    for (key, value) in expected where actual[key] != value {
      throw AutomationError("assertion_failed", "Expected \(key) to match.", details: ["expected": .object(expected), "actual": actual])
    }
    return ["passed": true, "element": actual]
  }

  static func point(_ value: AutomationValue) throws -> float2 {
    guard let values = value.array, values.count == 2, let x = values[0].number, let y = values[1].number,
          x.isFinite, y.isFinite, abs(x) <= 1_000_000, abs(y) <= 1_000_000 else { throw AutomationError("invalid_argument", "A point must be two finite coordinates.") }
    return float2(Float(x), Float(y))
  }

  static func key(_ value: AutomationValue) throws -> KeyEquivalent {
    guard let name = value.string else { throw AutomationError("invalid_argument", "key is required.") }
    let keys: [String: KeyEquivalent] = ["return": .return, "enter": .return, "tab": .tab, "escape": .escape, "delete": .delete, "backspace": .delete, "space": .space, "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow, "home": .home, "end": .end, "pageUp": .pageUp, "pageDown": .pageDown, "deleteForward": .deleteForward]
    if let key = keys[name] { return key }
    guard name.count == 1, let character = name.first else { throw AutomationError("invalid_argument", "Unknown key \(name).") }
    return KeyEquivalent(character)
  }

  static func modifiers(_ value: AutomationValue) throws -> NSEvent.ModifierFlags {
    if value == .null { return [] }
    guard let names = value.array else { throw AutomationError("invalid_argument", "modifiers must be an array.") }
    let flags: [String: NSEvent.ModifierFlags] = ["command": .command, "shift": .shift, "option": .option, "control": .control]
    var result: NSEvent.ModifierFlags = []
    for name in names { guard let flag = flags[name.string ?? ""] else { throw AutomationError("invalid_argument", "Unknown modifier.") }; result.insert(flag) }
    return result
  }

  static func png(_ image: CGImage) throws -> AutomationValue {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw AutomationError("capture_failed", "PNG encoding failed.") }
    return ["image": .string(data.base64EncodedString()), "mimeType": "image/png", "width": .number(Double(image.width)), "height": .number(Double(image.height))]
  }
}
