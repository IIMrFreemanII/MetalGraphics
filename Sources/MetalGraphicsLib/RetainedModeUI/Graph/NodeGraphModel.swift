import simd

/// One node of a `NodeGraph`: its card and where the card's top-left corner is, in graph points.
public struct NodeGraphNode: Hashable, Sendable, Identifiable {
  /// Unique in its graph; what links, the selection and edits name it by.
  public var id: String
  public var position: SIMD2<Float>
  /// What the card shows. The graph draws its selected ring from the graph's selection and an
  /// input's filled dot from the graph's links, whatever `isSelected` and `linked` say here.
  public var content: NodeCardContent

  public init(_ id: String, at position: SIMD2<Float>, _ content: NodeCardContent) {
    self.id = id
    self.position = position
    self.content = content
  }

  /// The card's size, in graph points.
  public var size: SIMD2<Float> { NodeCardMetrics.size(of: self.content) }

  /// Centre of input socket `index`, in graph points.
  public func inputPoint(_ index: Int) -> SIMD2<Float> {
    self.position + NodeCardMetrics.inputSocket(index, of: self.content)
  }

  /// Centre of output socket `index`, in graph points.
  public func outputPoint(_ index: Int) -> SIMD2<Float> {
    self.position + NodeCardMetrics.outputSocket(index, of: self.content)
  }

  /// Whether `point` (graph points) is on the card.
  public func contains(_ point: SIMD2<Float>) -> Bool {
    let local = point - self.position
    let size = self.size
    return local.x >= 0 && local.y >= 0 && local.x < size.x && local.y < size.y
  }
}

/// A socket of a node: input or output `index` of node `node`.
public struct NodeGraphPort: Hashable, Sendable, CustomStringConvertible {
  public enum Side: String, Hashable, Sendable { case input, output }

  public var node: String
  public var side: Side
  public var index: Int

  public init(_ node: String, _ side: Side, _ index: Int) {
    self.node = node
    self.side = side
    self.index = index
  }

  public static func input(_ node: String, _ index: Int) -> NodeGraphPort { NodeGraphPort(node, .input, index) }
  public static func output(_ node: String, _ index: Int) -> NodeGraphPort { NodeGraphPort(node, .output, index) }

  public var description: String { "\(self.node).\(self.side.rawValue)[\(self.index)]" }
}

/// A wire from an output to an input. An input takes one link at most, so a link is named by the
/// input it arrives at.
public struct NodeGraphLink: Hashable, Sendable, Identifiable, CustomStringConvertible {
  /// The node and output it leaves.
  public var fromNode: String
  public var output: Int
  /// The node and input it arrives at.
  public var toNode: String
  public var input: Int

  public init(from fromNode: String, _ output: Int, to toNode: String, _ input: Int) {
    self.fromNode = fromNode
    self.output = output
    self.toNode = toNode
    self.input = input
  }

  public init(from source: NodeGraphPort, to target: NodeGraphPort) {
    self.init(from: source.node, source.index, to: target.node, target.index)
  }

  /// The input it arrives at, which names it.
  public var id: NodeGraphPort { .input(self.toNode, self.input) }
  public var source: NodeGraphPort { .output(self.fromNode, self.output) }
  public var target: NodeGraphPort { .input(self.toNode, self.input) }

  public var description: String { "\(self.fromNode).out[\(self.output)] → \(self.toNode).in[\(self.input)]" }
}

/// What is selected in a `NodeGraph`: nodes, or one link.
public struct NodeGraphSelection: Hashable, Sendable {
  public var nodes: Set<String>
  /// A clicked wire; selecting nodes clears it.
  public var link: NodeGraphLink?

  public init(nodes: Set<String> = [], link: NodeGraphLink? = nil) {
    self.nodes = nodes
    self.link = link
  }

  public static let empty = NodeGraphSelection()
  public var isEmpty: Bool { self.nodes.isEmpty && self.link == nil }
}

/// Where a `NodeGraph` looks: the view point the graph's origin is drawn at, and the zoom. A
/// graph point `p` is drawn at `p * zoom + offset`, view points from the graph's top-left corner.
public struct NodeGraphViewport: Hashable, Sendable {
  public var offset: SIMD2<Float>
  public var zoom: Float

  /// How far the pointer and the keys zoom: 0.2 to 2.5, as AIStudio's editor does.
  public static let zoomRange: ClosedRange<Float> = 0.2 ... 2.5
  /// Fitting never zooms in past this, so a small graph is not blown up.
  public static let fitMaxZoom: Float = 1.5
  /// Space left round what a fit frames, in view points.
  public static let fitMargin: Float = 40

  public init(offset: SIMD2<Float> = .zero, zoom: Float = 1) {
    self.offset = offset
    self.zoom = Self.clamp(zoom)
  }

  public static func clamp(_ zoom: Float) -> Float {
    guard zoom.isFinite else { return 1 }
    return min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound)
  }

  /// Graph point to view point.
  @inline(__always) public func toView(_ point: SIMD2<Float>) -> SIMD2<Float> { point * self.zoom + self.offset }
  /// View point to graph point.
  @inline(__always) public func toGraph(_ point: SIMD2<Float>) -> SIMD2<Float> { (point - self.offset) / self.zoom }

  /// Zoomed to `zoom` (clamped), keeping the graph point under `anchor` (a view point) there.
  public func zoomed(to zoom: Float, around anchor: SIMD2<Float>) -> NodeGraphViewport {
    let z = Self.clamp(zoom)
    let fixed = self.toGraph(anchor)
    return NodeGraphViewport(offset: anchor - fixed * z, zoom: z)
  }

  public func panned(by delta: SIMD2<Float>) -> NodeGraphViewport {
    NodeGraphViewport(offset: self.offset + delta, zoom: self.zoom)
  }

  /// The viewport that shows graph rect `bounds` (min, max) whole and centred in a view of
  /// `size`, with `margin` round it, zoomed no further in than `maxZoom`.
  public static func fitting(
    _ bounds: (min: SIMD2<Float>, max: SIMD2<Float>), in size: SIMD2<Float>, margin: Float = fitMargin,
    maxZoom: Float = fitMaxZoom
  ) -> NodeGraphViewport {
    let extent = simd_max(bounds.max - bounds.min, SIMD2(repeating: 1))
    let room = simd_max(size - margin * 2, SIMD2(repeating: 1))
    let fit = min(room.x / extent.x, room.y / extent.y)
    let zoom = Self.clamp(min(fit, maxZoom))
    let centre = (bounds.min + bounds.max) * 0.5
    return NodeGraphViewport(offset: size * 0.5 - centre * zoom, zoom: zoom)
  }
}

/// Nodes moved by a drag, as a `NodeGraph` reports it on release: where they are now and where
/// they were when the drag began. Applying `positions` is the whole edit, one undo step (back to
/// `start`). While the pointer moves the graph draws the cards there itself.
public struct NodeGraphMove: Hashable, Sendable {
  public var positions: [String: SIMD2<Float>]
  public var start: [String: SIMD2<Float>]

  public init(positions: [String: SIMD2<Float>], start: [String: SIMD2<Float>]) {
    self.positions = positions
    self.start = start
  }
}

/// An edit a `NodeGraph` asks its app to make. The graph changes nothing itself: the app applies
/// the edit to its own model (one undo step each, a move's when it finishes) and passes the new
/// nodes and links back. It may refuse one, a link that would make a cycle, by doing nothing.
public enum NodeGraphEdit: Hashable, Sendable {
  /// Nodes dragged, once the pointer is released.
  case move(NodeGraphMove)
  /// A new wire. It replaces whatever link arrived at the same input.
  case connect(NodeGraphLink)
  /// A wire removed: dropped on nothing after being picked up from its input, or deleted.
  case disconnect(NodeGraphLink)
  /// A wire picked up from its input and dropped on another input: one step.
  case reconnect(NodeGraphLink, to: NodeGraphLink)
  /// Delete pressed with nodes selected. Remove them and every link to or from them.
  case delete(Set<String>)
  /// A new wire dropped on empty canvas, from `port`, at a graph point: offer the nodes that
  /// could take it there.
  case dropWire(NodeGraphPort, at: SIMD2<Float>)
  /// A double click on a node, or on the canvas (node nil), at a graph point.
  case activate(node: String?, at: SIMD2<Float>)
}

/// A graph's nodes and links as plain values, with the edits a `NodeGraph` asks for applied the
/// plain way: what a story, a test or a small app keeps; an app with a model of its own applies
/// edits to that instead.
public struct NodeGraphDocument: Hashable, Sendable {
  public var nodes: [NodeGraphNode]
  public var links: [NodeGraphLink]

  public init(nodes: [NodeGraphNode] = [], links: [NodeGraphLink] = []) {
    self.nodes = nodes
    self.links = links
  }

  /// Applies `edit`; false when it changes nothing or is refused (a wire that would close a
  /// cycle, or names a socket that is not there). `.dropWire` and `.activate` are requests for
  /// the app, not changes, and return false.
  @discardableResult public mutating func apply(_ edit: NodeGraphEdit) -> Bool {
    switch edit {
    case .move(let move):
      var changed = false
      for i in self.nodes.indices {
        if let p = move.positions[self.nodes[i].id], p != self.nodes[i].position {
          self.nodes[i].position = p
          changed = true
        }
      }
      return changed
    case .connect(let link):
      guard self.accepts(link) else { return false }
      self.links.removeAll { $0.target == link.target }
      self.links.append(link)
      return true
    case .disconnect(let link):
      let count = self.links.count
      self.links.removeAll { $0 == link }
      return self.links.count != count
    case .reconnect(let old, let new):
      var without = self
      without.links.removeAll { $0 == old }
      guard without.accepts(new) else { return false }
      without.links.removeAll { $0.target == new.target }
      without.links.append(new)
      self = without
      return true
    case .delete(let ids):
      let count = self.nodes.count
      self.nodes.removeAll { ids.contains($0.id) }
      self.links.removeAll { ids.contains($0.fromNode) || ids.contains($0.toNode) }
      return self.nodes.count != count
    case .dropWire, .activate:
      return false
    }
  }

  /// Whether `link` joins sockets that exist and accept each other, without closing a cycle.
  public func accepts(_ link: NodeGraphLink) -> Bool {
    guard link.fromNode != link.toNode,
          let from = self.nodes.first(where: { $0.id == link.fromNode }),
          let to = self.nodes.first(where: { $0.id == link.toNode }),
          from.content.outputs.indices.contains(link.output), to.content.inputs.indices.contains(link.input),
          to.content.inputs[link.input].accepts(from.content.outputs[link.output]) else { return false }
    return !self.reaches(from: link.toNode, to: link.fromNode)
  }

  /// Whether following links downstream from `start` arrives at `goal`.
  public func reaches(from start: String, to goal: String) -> Bool {
    var seen: Set<String> = [start]
    var stack = [start]
    while let id = stack.popLast() {
      if id == goal { return true }
      for link in self.links where link.fromNode == id && seen.insert(link.toNode).inserted {
        stack.append(link.toNode)
      }
    }
    return false
  }
}
