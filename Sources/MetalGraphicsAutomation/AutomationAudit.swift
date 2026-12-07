import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// Layout problems found in a window's tree, as text, so most need no screenshot:
///
/// - `truncated`: text cut at an ellipsis.
/// - `clipped`: a control partly outside the window (outside any scroll view).
/// - `overlap`: two controls partly over each other, neither inside the other.
/// - `small`: a control whose hit area is under `minTarget` points (12) in a dimension.
/// - `unlabeled`: a control agents cannot name: no label on it or the elements around it.
extension AutomationInspector {
  func audit(root: UIElement, context: UIContext, size: float2, request: AutomationValue) -> AutomationValue {
    let minTarget = Float(request["minTarget"].number ?? 12)
    let limit = Int(min(500, max(1, request["limit"].number ?? 100)))
    let wanted = Set((request["kinds"].array ?? []).compactMap(\.string))
    var issues: [AutomationValue] = []
    var counts: [String: Int] = [:]
    func report(_ kind: String, _ element: UIElement, _ detail: String, rect: HeadlessRect?) {
      guard wanted.isEmpty || wanted.contains(kind) else { return }
      counts[kind, default: 0] += 1
      guard issues.count < limit else { return }
      var issue: [String: AutomationValue] = ["kind": .string(kind), "id": .string(id(element)),
        "type": .string(Self.typeName(element)), "detail": .string(detail)]
      if let label = Self.label(element) ?? Self.nearbyLabel(element) { issue["label"] = .string(label) }
      if let rect { issue["bounds"] = Self.rectValue(rect) }
      issues.append(.object(issue))
    }

    let walk = nodes(root, context)
    let all = walk.map(\.0).filter { Self.visible($0, size: size) }
    // The controls: what takes a press, with a hit area of its own. A control filling the one
    // around it (a button's own hit view) is that control, counted once.
    var controls: [(UIElement, HeadlessRect)] = []
    var path: [(UIElement, HeadlessRect?)] = []
    for (element, depth) in walk {
      if path.count > depth { path.removeLast(path.count - depth) }
      let isControl = (element is FormControl || element is any Hittable) && !(element is ScrollView) && Self.visible(element, size: size)
      let rect = isControl ? Self.ownHitRect(element) : nil
      path.append((element, rect))
      guard let rect, rect.size.x > 0, rect.size.y > 0 else { continue }
      let inner = path.dropLast().reversed().contains { ancestor in
        guard let other = ancestor.1 else { return false }
        return simd_reduce_max(simd_abs(other.origin - rect.origin)) < 0.5 && simd_reduce_max(simd_abs(other.size - rect.size)) < 0.5
      }
      if !inner { controls.append((element, rect)) }
    }
    for element in all {
      if let text = element as? Text, text.isTruncated {
        report("truncated", element, "“\(text.text)” is cut at an ellipsis", rect: Self.bounds(of: element))
      }
    }
    let labelled = all.filter { Self.label($0) != nil }.compactMap { e in Self.bounds(of: e).map { (e, $0) } }

    // A split view's divider is thin on purpose, and reaches into the panes beside it.
    controls.removeAll { Self.isHandle($0.1, minTarget: minTarget) }
    for (element, rect) in controls {
      if !Self.insideScrollView(element), any(rect.origin .< -0.5) || any(rect.max .> size + 0.5) {
        report("clipped", element, "extends past the window's \(Int(size.x))×\(Int(size.y))", rect: rect)
      }
      if min(rect.size.x, rect.size.y) < minTarget, max(rect.size.x, rect.size.y) >= 4 {
        report("small", element, "hit area \(Self.format(rect.size.x))×\(Self.format(rect.size.y)) is under \(Self.format(minTarget)) pt", rect: rect)
      }
      if rect.size.x >= 10, rect.size.y >= 10, Self.label(element) == nil, Self.nearbyLabel(element) == nil,
         !(element is any AutomationLabelled), String(describing: type(of: element)) != "RenderViewport",
         // A background behind named controls (a tab bar's strip) is not itself one.
         !labelled.contains(where: { $0.0 !== element && Self.contains(rect, $0.1) }) {
        report("unlabeled", element, "no label on it or the elements around it", rect: rect)
      }
    }
    for i in controls.indices {
      for j in controls.indices where j > i {
        let (a, ra) = controls[i], (b, rb) = controls[j]
        guard Self.partlyOverlap(ra, rb), !Self.encloses(a, b), !Self.encloses(b, a) else { continue }
        report("overlap", a, "partly covers \(Self.label(b).map { "“\($0)”" } ?? Self.typeName(b)) \(id(b))", rect: ra)
      }
    }
    return ["issues": .array(issues), "counts": .object(counts.mapValues { .number(Double($0)) }),
            "total": .number(Double(counts.values.reduce(0, +))), "truncated": .bool(counts.values.reduce(0, +) > issues.count)]
  }

  /// A label on the element or one of the seven around it, as an agent's `label` would reach.
  static func nearbyLabel(_ element: UIElement) -> String? {
    var current = element.nearestAncestor(UIElement.self)
    for _ in 0..<7 {
      guard let e = current else { return nil }
      if let label = label(e) { return label }
      current = e.nearestAncestor(UIElement.self)
    }
    return nil
  }

  private static func isHandle(_ rect: HeadlessRect, minTarget: Float) -> Bool {
    let thin = min(rect.size.x, rect.size.y), long = max(rect.size.x, rect.size.y)
    return thin < minTarget && long >= thin * 8
  }

  private static func ownHitRect(_ element: UIElement) -> HeadlessRect? {
    if let hit = element as? any Hittable, hit.hitSize.x > 0, hit.hitSize.y > 0 {
      return HeadlessRect(origin: hit.hitPosition, size: hit.hitSize)
    }
    return ElementGeometry.ownRect(of: element) ?? hitGeometry(of: element)
  }

  private static func insideScrollView(_ element: UIElement) -> Bool {
    var current = element.nearestAncestor(UIElement.self)
    while let e = current {
      if e is ScrollView { return true }
      current = e.nearestAncestor(UIElement.self)
    }
    return false
  }

  private static func encloses(_ outer: UIElement, _ inner: UIElement) -> Bool {
    var current = inner.nearestAncestor(UIElement.self)
    while let e = current {
      if e === outer { return true }
      current = e.nearestAncestor(UIElement.self)
    }
    return false
  }

  private static func contains(_ outer: HeadlessRect, _ inner: HeadlessRect) -> Bool {
    all(inner.origin .>= outer.origin - 0.5) && all(inner.max .<= outer.max + 0.5) && any(inner.size .< outer.size)
  }

  /// Over each other by more than a sliver, neither inside the other.
  private static func partlyOverlap(_ a: HeadlessRect, _ b: HeadlessRect) -> Bool {
    let lo = simd_max(a.origin, b.origin), hi = simd_min(a.max, b.max)
    guard all(hi .> lo) else { return false }
    let overlap = (hi - lo).x * (hi - lo).y
    let smaller = min(a.size.x * a.size.y, b.size.x * b.size.y)
    guard overlap >= 4, overlap > smaller * 0.1 else { return false }
    let aInB = all(a.origin .>= b.origin - 0.5) && all(a.max .<= b.max + 0.5)
    let bInA = all(b.origin .>= a.origin - 0.5) && all(b.max .<= a.max + 0.5)
    return !aInB && !bInA
  }

  static func rectValue(_ rect: HeadlessRect) -> AutomationValue {
    ["x": .number(Double(rect.origin.x)), "y": .number(Double(rect.origin.y)),
     "width": .number(Double(rect.size.x)), "height": .number(Double(rect.size.y))]
  }

  private static func format(_ value: Float) -> String {
    value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
  }
}
