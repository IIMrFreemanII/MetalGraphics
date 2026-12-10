import simd

/// An icicle of aggregated zones: a box per node, `depth` rows down from the top, spanning `x0`
/// to `x1` of the width, filled in its hue (stronger hovered), outlined in the accent when
/// selected, named when wide enough and with its detail (a duration) after the name when wider
/// still. As tall as its deepest node needs.
///
/// Drawn by `FlameGraphEngine`, the engine the immediate `ui.flameGraph` draws with, so the two
/// match to the pixel.
///
/// ```swift
/// FlameGraph(nodes: nodes).selected(node).onSelectNode { node = $0 }
/// ```
public final class FlameGraph: ProfilingView {
  private let flame = FlameGraphEngine()
  public private(set) var nodes: FlameNodes
  public private(set) var selectedNode: Int

  /// Called with the node a click lands on.
  public var onSelectNode: ((Int) -> Void)?
  public var onDoubleClickNode: ((Int) -> Void)?
  /// Called with the node under the pointer, nil when it is over none.
  public var onHoverNode: ((Int?) -> Void)?

  public init(nodes: FlameNodes = FlameNodes(), selected: Int = -1, label: String = "Flame graph") {
    self.nodes = nodes
    self.selectedNode = selected
    super.init(label: label)
    self.flame.update(nodes: nodes, selected: selected)
  }

  override var profilingEngine: ProfilingEngine { self.flame }
  override var idealHeight: Float { self.flame.contentHeight }

  /// The engine, for tests and automation.
  public var engine: FlameGraphEngine { self.flame }

  private func apply() {
    let before = self.flame.contentHeight
    if self.flame.update(nodes: self.nodes, selected: self.selectedNode) {
      self.invalidate(layout: self.flame.contentHeight != before)
    }
  }

  // MARK: Data

  /// Replaces the nodes of a live graph: one redraw, a layout only when the rows it needs change.
  public func update(nodes: FlameNodes) {
    self.nodes = nodes
    self.apply()
  }

  public func setNodes(_ nodes: FlameNodes, _ context: UIContext) {
    self.update(nodes: nodes)
  }

  public func setSelected(_ selected: Int, _ context: UIContext) {
    self.selectedNode = selected
    self.apply()
  }

  // MARK: Modifiers

  /// The node outlined, or -1 for none.
  @discardableResult
  public func selected(_ node: Int) -> FlameGraph {
    self.selectedNode = node
    self.apply()
    return self
  }

  /// Its name to automation.
  @discardableResult
  public func label(_ label: String) -> FlameGraph {
    self.label = label
    return self
  }

  @discardableResult
  public func onSelectNode(_ action: @escaping (Int) -> Void) -> FlameGraph {
    self.onSelectNode = action
    return self
  }

  @discardableResult
  public func onDoubleClickNode(_ action: @escaping (Int) -> Void) -> FlameGraph {
    self.onDoubleClickNode = action
    return self
  }

  @discardableResult
  public func onHoverNode(_ action: @escaping (Int?) -> Void) -> FlameGraph {
    self.onHoverNode = action
    return self
  }

  // MARK: Pointer

  override func pointerMoved(_ local: float2?) {
    let node = local.map { self.flame.node(at: $0) } ?? -1
    let before = self.flame.hovered
    if self.flame.setHovered(node) {
      self.invalidate()
      if node != before { self.onHoverNode?(node >= 0 ? node : nil) }
    }
  }

  override func pressEnded(_ local: float2, from press: float2, dragged: Bool, count: Int, inside: Bool) {
    guard !dragged, inside else { return }
    let node = self.flame.node(at: local)
    guard node >= 0 else { return }
    self.onSelectNode?(node)
    if count == 2 { self.onDoubleClickNode?(node) }
  }
}
