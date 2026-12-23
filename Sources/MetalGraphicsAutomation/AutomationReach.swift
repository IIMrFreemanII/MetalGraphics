import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// Where to press so that a press by label lands on what it names: its middle when that takes the press, else a
/// point of it that shows, else the same after scrolling it clear. What cannot be reached fails with
/// `element_covered`, which names what is on top: a press there would be somebody else's.
///
/// `next` is asked on the window's thread, between frames. It answers nil after it has scrolled: let the window
/// run a frame, then ask again.
final class AutomationReach {
  private let request: AutomationValue
  private let inspector: AutomationInspector
  private let button: InputEvent.Button
  /// Offsets to try, for each scroll view around the target, and the one it was at.
  private var tries: [(scroll: ScrollView, to: float2)] = []
  private var began: [(scroll: ScrollView, offset: float2)] = []
  /// Every offset has been tried.
  private var finished = false
  /// Why the target could not be pressed where it was found. Nil until it has been looked at there.
  private var refusal: AutomationError?
  /// What the result says of a press that is not in the target's middle: `at` and `scrolled`.
  private(set) var report: [String: AutomationValue] = [:]

  init(_ request: AutomationValue, _ inspector: AutomationInspector) throws {
    self.request = request
    self.inspector = inspector
    self.button = try AutomationInput.button(request["button"])
  }

  func next(_ tree: AutomationTree, size: float2) throws -> float2? {
    if self.finished, let refusal { throw refusal }
    // An immediate window has no tree to ask: its items are pressed in their middle.
    guard case .retained(let root, let context) = tree else {
      return try self.inspector.bounds(self.request, tree, size: size, hit: true).center
    }
    do {
      let rect = try self.inspector.bounds(self.request, tree, size: size, hit: true)
      guard let target = try self.inspector.target(self.request, root: root, context: context, size: size) else { return rect.center }
      let nodes = self.inspector.nodes(root, context).map(\.0)
      let reach = Reach(target, rect, nodes, root: root, context: context, size: size, button: self.button)
      if let point = reach.point() {
        if point != rect.center {
          let at: AutomationValue = [.number(Double(point.x)), .number(Double(point.y))]
          self.report["at"] = at
          // The refusals were checked for the middle.
          do {
            try self.inspector.checkRefused(["action": self.request["action"], "refuse": self.request["refuse"], "point": at], tree, size: size)
          } catch {
            self.putBack(context)
            throw error
          }
        }
        if self.refusal != nil { self.report["scrolled"] = true }
        return point
      }
      if self.refusal == nil { self.plan(reach) }
    } catch let error as AutomationError where self.refusal != nil && Self.isGone(error) {
      // This offset took it out of sight, or out of a lazy list: not here.
    }
    // The next offset that is another one. One scroll view at a time: the others stay where they were.
    while !self.tries.isEmpty {
      let (scroll, offset) = self.tries.removeFirst()
      let old = scroll.offset
      for (other, start) in self.began where other !== scroll { other.scrollTo(offset: start, context) }
      scroll.scrollTo(offset: offset, context)
      if scroll.offset != old { return nil }
    }
    // Nowhere: a frame with everything back where it was, then the refusal.
    self.finished = true
    self.putBack(context)
    return nil
  }

  private func plan(_ reach: Reach) {
    self.refusal = reach.error(self.inspector)
    for scroll in reach.scrolls {
      self.began.append((scroll, scroll.offset))
      // The target in the middle of what the scroll view shows, then at its start, then at its end.
      for anchor in [Float(0.5), 0, 1] {
        let slack = (scroll.size - reach.rect.size) * anchor
        self.tries.append((scroll, scroll.offset + (reach.rect.origin - scroll.position - slack) * scroll.axes.size))
      }
    }
  }

  private func putBack(_ context: UIContext) {
    for (scroll, start) in self.began { scroll.scrollTo(offset: start, context) }
  }

  private static func isGone(_ error: AutomationError) -> Bool {
    ["element_not_visible", "element_not_found", "stale_element"].contains(error.code)
  }
}

/// One look at a target: which of its points take a press.
private struct Reach {
  let target: UIElement
  let rect: HeadlessRect
  let context: UIContext
  let size: float2
  let button: InputEvent.Button
  /// What in the target takes this press somewhere. Empty for a text or a disabled control: a press on it is for
  /// what it lies in or on.
  let takers: [any Hittable]
  /// The scroll views it can be moved in, from the nearest out.
  let scrolls: [ScrollView]
  /// The part of the window that shows it, as far as scroll views cut it.
  private let shown: HeadlessRect
  /// Where everything is in the tree: what comes later is drawn over what came before.
  private let order: [ObjectIdentifier: Int]

  init(_ target: UIElement, _ rect: HeadlessRect, _ nodes: [UIElement], root: UIElement, context: UIContext, size: float2, button: InputEvent.Button) {
    self.order = Dictionary(nodes.enumerated().map { (ObjectIdentifier($1), $0) }, uniquingKeysWith: { first, _ in first })
    self.target = target
    self.rect = rect
    self.context = context
    self.size = size
    self.button = button
    context.automationRefreshHits(root)
    var takers: [any Hittable] = []
    func visit(_ element: UIElement) {
      if let hit = element as? any Hittable, context.automationTakesPress(hit, button) { takers.append(hit) }
      element.automationForEachChild(visit)
    }
    visit(target)
    self.takers = takers
    var scrolls: [ScrollView] = [], low = float2.zero, high = size
    var current = target.nearestAncestor(UIElement.self)
    while let element = current {
      if let scroll = element as? ScrollView {
        low = simd_max(low, scroll.position)
        high = simd_min(high, scroll.position + scroll.size)
        if !scroll.isScrollDisabled { scrolls.append(scroll) }
      }
      current = element.nearestAncestor(UIElement.self)
    }
    self.scrolls = scrolls
    self.shown = HeadlessRect(origin: low, size: simd_max(high - low, .zero))
  }

  /// The target's middle if it takes the press, else the point nearest to the middle of those that do.
  func point() -> float2? {
    if self.lands(self.rect.center) { return self.rect.center }
    for area in [self.rect] + self.takers.map({ HeadlessRect(origin: $0.hitPosition, size: $0.hitSize) }) {
      let low = simd_max(area.origin, self.shown.origin), high = simd_min(area.max, self.shown.max)
      guard all(high .> low) else { continue }
      let count = simd_clamp(((high - low) / 1.5).rounded(.up), float2(1, 1), float2(48, 48))
      var found: [float2] = [], sum = float2.zero
      for row in 0..<Int(count.y) {
        for column in 0..<Int(count.x) {
          let p = low + (high - low) * (float2(Float(column), Float(row)) + 0.5) / count
          if self.lands(p) { found.append(p); sum += p }
        }
      }
      let middle = sum / Float(max(1, found.count))
      if let best = found.min(by: { simd_distance_squared($0, middle) < simd_distance_squared($1, middle) }) { return best }
    }
    return nil
  }

  private func lands(_ point: float2) -> Bool {
    guard self.shown.contains(point) else { return false }
    let hit = self.context.automationPressTarget(at: point, self.button)
    if let hit, Self.isInside(hit, self.target) { return true }
    guard self.takers.isEmpty else { return false }
    // It lets presses through: to what it is in, or what it lies on.
    return hit.map { !self.covers($0) } ?? true
  }

  /// Whether `hit` is over the target, and not the press area of what they are both in.
  private func covers(_ hit: UIElement) -> Bool {
    guard !Self.isInside(self.target, hit),
          self.order[ObjectIdentifier(hit), default: 0] > self.order[ObjectIdentifier(self.target), default: 0] else { return false }
    let overlays = self.context.automationOverlays
    var current: UIElement? = hit
    while let element = current, !Self.isInside(self.target, element) {
      if overlays.contains(where: { $0 === element }) { return true }
      current = element.nearestAncestor(UIElement.self)
    }
    // A clear layer over a whole row that takes the row's presses is the row's. One over the whole window covers it.
    guard let row = current, let whole = AutomationInspector.bounds(of: row), let own = AutomationInspector.bounds(of: hit),
          any(whole.size .< self.size - 1) else { return true }
    return simd_reduce_max(simd_abs(whole.origin - own.origin)) > 1 || simd_reduce_max(simd_abs(whole.size - own.size)) > 1
  }

  /// Through a popover's anchor too: what an element presented is its own.
  private static func isInside(_ element: UIElement, _ outer: UIElement) -> Bool {
    var current: UIElement? = element
    while let e = current {
      if e === outer { return true }
      current = e.nearestAncestor(UIElement.self)
    }
    return false
  }

  func error(_ inspector: AutomationInspector) -> AutomationError {
    let name = AutomationInspector.label(self.target).map { "\"\($0)\"" } ?? AutomationInspector.typeName(self.target)
    func record(_ element: UIElement) -> AutomationValue { inspector.record(element, depth: 0, context: self.context, size: self.size) }
    let middle = simd_clamp(self.rect.center, self.shown.origin, self.shown.max)
    guard let hit = self.context.automationPressTarget(at: middle, self.button) else {
      return AutomationError("element_covered", "No point of \(name) that shows takes a press.", details: ["target": record(self.target)])
    }
    let type = AutomationInspector.typeName(hit)
    let cover = AutomationInspector.label(hit).map { "\"\($0)\" (\(type))" }
      ?? AutomationInspector.nearbyLabel(hit).map { "a \(type) in \"\($0)\"" } ?? "a \(type) with no label"
    return AutomationError("element_covered", "\(name) is covered by \(cover): a press on it would go there. Move or close that, or press a point.",
                           details: ["target": record(self.target), "by": record(hit)])
  }
}

extension AutomationInspector {
  /// The element a request names, or the one that draws the item it names (a node graph's node, an immediate
  /// region's button).
  func target(_ request: AutomationValue, root: UIElement, context: UIContext, size: float2) throws -> UIElement? {
    do {
      return try self.resolve(request, root: root, context: context, size: size)
    } catch let error as AutomationError where error.code == "element_not_found" || error.code == "stale_element" {
      let item = try self.resolve(request, items: Self.regionItems(root))
      var found: UIElement?
      func visit(_ element: UIElement) {
        if found != nil { return }
        if let source = element as? any AutomationItemSource,
           source.automationItems().contains(where: { $0.key == item.key && $0.bounds == item.bounds }) { found = element; return }
        element.automationForEachChild(visit)
      }
      visit(root)
      return found
    }
  }
}
