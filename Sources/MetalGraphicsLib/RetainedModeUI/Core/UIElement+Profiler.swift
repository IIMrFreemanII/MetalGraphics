import ProfilerRuntime
import simd

extension UIElement {
  /// How profiler recordings name this element: stable while it lives (its address).
  public var profilerID: UInt64 { UInt64(UInt(bitPattern: ObjectIdentifier(self))) }
}

extension UIContext {
  /// The mounted tree under `root`, and the overlays, as the profiler's tree view lists it: one
  /// node per element in tree order, with its type, its text when it shows one, and its frame in
  /// window coordinates (an element that keeps no rect takes its children's). On the window's
  /// thread, never per frame; called while recording only.
  package func profilerTreeNodes(root: UIElement) -> [ProfilerChunk.TreeNode] {
    var nodes: [ProfilerChunk.TreeNode] = []
    /// Returns the rect (origin, max) the element and everything under it covers, if any.
    @discardableResult
    func visit(_ element: UIElement, parent: UInt64) -> (min: float2, max: float2)? {
      guard element.mounted, !element.isLeaving else { return nil }
      let index = nodes.count
      let id = element.profilerID
      let name = String(describing: type(of: element)).split(separator: "<").first.map(String.init) ?? "UIElement"
      let label = (element as? Text)?.text ?? (element as? TextField)?.text ?? ""
      nodes.append(.init(id: id, parent: parent, type: name, label: label, x: 0, y: 0, w: 0, h: 0))
      var covered: (min: float2, max: float2)?
      if let own = ElementGeometry.ownRect(of: element) {
        covered = (own.origin, own.max)
      }
      element.forEachChild { child in
        guard let rect = visit(child, parent: id) else { return }
        if let old = covered {
          covered = (simd_min(old.min, rect.min), simd_max(old.max, rect.max))
        } else {
          covered = rect
        }
      }
      if let covered {
        nodes[index].x = covered.min.x
        nodes[index].y = covered.min.y
        nodes[index].w = covered.max.x - covered.min.x
        nodes[index].h = covered.max.y - covered.min.y
      }
      return covered
    }
    visit(root, parent: 0)
    for overlay in self.automationOverlays { visit(overlay, parent: 0) }
    return nodes
  }
}
