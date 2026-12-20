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

/// A labelled rect behind cards: AIStudio's `GraphGroup`. Purely visual. A card is in it when the
/// card's top-left corner is inside it, so moving the group moves those cards.
public struct NodeGraphGroup: Hashable, Sendable, Identifiable {
  public var id: String
  public var title: String
  /// Its top-left corner and size, graph points; the 28-point title bar is inside, at the top.
  public var position: SIMD2<Float>
  public var size: SIMD2<Float>
  public var hue: ThemeHue

  public init(_ id: String, title: String, at position: SIMD2<Float>, size: SIMD2<Float>, hue: ThemeHue = .blue) {
    self.id = id
    self.title = title
    self.position = position
    self.size = size
    self.hue = hue
  }

  /// The title bar's height, graph points.
  public static let barHeight: Float = 28
  /// The smallest a resize leaves it.
  public static let minimumSize = SIMD2<Float>(120, 80)
  /// Room round the cards when grouping them, and the bar's share above them: AIStudio's ⌘G.
  public static let padding: Float = 24
  public static let headerRoom: Float = 30

  /// Whether `point` (graph points) is inside it, edges included.
  public func contains(_ point: SIMD2<Float>) -> Bool {
    let local = point - self.position
    return local.x >= 0 && local.y >= 0 && local.x <= self.size.x && local.y <= self.size.y
  }
}

/// What is selected in a `NodeGraph`: nodes, one link, or one group.
public struct NodeGraphSelection: Hashable, Sendable {
  public var nodes: Set<String>
  /// A clicked wire; selecting nodes clears it.
  public var link: NodeGraphLink?
  /// A clicked group title; selecting nodes or a wire clears it.
  public var group: String?

  public init(nodes: Set<String> = [], link: NodeGraphLink? = nil, group: String? = nil) {
    self.nodes = nodes
    self.link = link
    self.group = group
  }

  public static let empty = NodeGraphSelection()
  public var isEmpty: Bool { self.nodes.isEmpty && self.link == nil && self.group == nil }
}

/// A group dragged by its title, as a `NodeGraph` reports it on release: where the group is now and
/// was, and its cards' move (empty when it holds none). One undo step.
public struct NodeGraphGroupMove: Hashable, Sendable {
  public var group: String
  public var position: SIMD2<Float>
  public var start: SIMD2<Float>
  public var nodes: NodeGraphMove

  public init(group: String, position: SIMD2<Float>, start: SIMD2<Float>, nodes: NodeGraphMove) {
    self.group = group
    self.position = position
    self.start = start
    self.nodes = nodes
  }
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
  /// ⌘G with cards selected: put them in a new group (`NodeGraphGeometry.groupFrame(around:)`
  /// gives AIStudio's rect).
  case group(Set<String>)
  /// A group dragged by its title, with its cards, on release.
  case moveGroup(NodeGraphGroupMove)
  /// A group's corner dragged, on release: its new size and the old one.
  case resizeGroup(String, size: SIMD2<Float>, from: SIMD2<Float>)
  /// Delete with a group selected: the group goes, its cards stay.
  case deleteGroup(String)
  /// A card's chevron clicked, or ⌥C with cards selected: collapse them (true) or expand them.
  /// Reroutes do not collapse.
  case collapse(Set<String>, Bool)
  /// ⌥-click on a wire: split it with a Reroute at a graph point (the pill's centre), one step.
  case insertReroute(NodeGraphLink, at: SIMD2<Float>)
  /// A widget edited on its card (a toggle clicked, a field typed in, a menu item picked), or a
  /// note's words edited (key `NodeGraphEdit.noteKey`): the new value, as text. One step.
  case setValue(node: String, key: String, value: String)

  /// The key a note's text is set by.
  public static let noteKey = "text"
}

/// What a right click on a `NodeGraph` was on: what its `menu` is asked to build items for.
public enum NodeGraphMenuTarget: Hashable, Sendable {
  /// The canvas, where nothing else is.
  case canvas
  /// A card; it is selected first when it was not.
  case node(String)
  /// A wire.
  case link(NodeGraphLink)
  /// A group's title bar.
  case group(String)
}

/// A graph's nodes and links as plain values, with the edits a `NodeGraph` asks for applied the
/// plain way: what a story, a test or a small app keeps; an app with a model of its own applies
/// edits to that instead.
public struct NodeGraphDocument: Hashable, Sendable {
  public var nodes: [NodeGraphNode]
  public var links: [NodeGraphLink]
  public var groups: [NodeGraphGroup]

  /// The hues a new group takes in turn: AIStudio's six.
  public static let groupHues: [ThemeHue] = [.blue, .green, .yellow, .red, .purple, .gray]

  public init(nodes: [NodeGraphNode] = [], links: [NodeGraphLink] = [], groups: [NodeGraphGroup] = []) {
    self.nodes = nodes
    self.links = links
    self.groups = groups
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
    case .group(let ids):
      guard let frame = NodeGraphGeometry.groupFrame(around: ids, in: self.nodes) else { return false }
      var k = self.groups.count + 1
      while self.groups.contains(where: { $0.id == "group\(k)" }) { k += 1 }
      self.groups.append(NodeGraphGroup(
        "group\(k)", title: "Group \(k)", at: frame.position, size: frame.size,
        hue: Self.groupHues[(k - 1) % Self.groupHues.count]
      ))
      return true
    case .moveGroup(let move):
      guard let i = self.groups.firstIndex(where: { $0.id == move.group }) else { return false }
      self.groups[i].position = move.position
      self.apply(.move(move.nodes))
      return true
    case .resizeGroup(let id, let size, _):
      guard let i = self.groups.firstIndex(where: { $0.id == id }) else { return false }
      self.groups[i].size = simd_max(size, NodeGraphGroup.minimumSize)
      return true
    case .deleteGroup(let id):
      let count = self.groups.count
      self.groups.removeAll { $0.id == id }
      return self.groups.count != count
    case .collapse(let ids, let collapsed):
      var changed = false
      for i in self.nodes.indices where ids.contains(self.nodes[i].id) && self.nodes[i].content.collapses
        && self.nodes[i].content.isCollapsed != collapsed {
        self.nodes[i].content.isCollapsed = collapsed
        changed = true
      }
      return changed
    case .insertReroute(let link, let point):
      return self.insertReroute(into: link, at: point) != nil
    case .setValue(let id, let key, let value):
      guard let i = self.nodes.firstIndex(where: { $0.id == id }) else { return false }
      if self.nodes[i].content.kind == .note, key == NodeGraphEdit.noteKey {
        guard self.nodes[i].content.text != value else { return false }
        self.nodes[i].content.text = value
        return true
      }
      guard let w = self.nodes[i].content.widgets.firstIndex(where: { $0.key == key }),
            self.nodes[i].content.widgets[w].value != value else { return false }
      self.nodes[i].content.widgets[w].value = value
      if case .toggle = self.nodes[i].content.widgets[w].control {
        self.nodes[i].content.widgets[w].control = .toggle(value == "true")
      }
      return true
    case .dropWire, .activate:
      return false
    }
  }

  /// Splits `link` with a Reroute centred on `point`: `reroute1`, `reroute2`… titled "Reroute 1"…,
  /// in the hue and type of the output the link leaves, so a wire through it is checked as one
  /// straight from that output would be. Returns its id; nil when the link is not there.
  @discardableResult public mutating func insertReroute(into link: NodeGraphLink, at point: SIMD2<Float>) -> String? {
    guard self.links.contains(link), let from = self.nodes.first(where: { $0.id == link.fromNode }),
          from.content.outputs.indices.contains(link.output) else { return nil }
    var k = 1
    while self.nodes.contains(where: { $0.id == "reroute\(k)" }) { k += 1 }
    let id = "reroute\(k)"
    let socket = from.content.outputs[link.output]
    self.nodes.append(NodeGraphNode(
      id, at: point - NodeCardMetrics.rerouteSize * 0.5,
      .reroute("Reroute \(k)", hue: socket.hue, type: socket.type)
    ))
    self.links.removeAll { $0 == link }
    self.links.append(NodeGraphLink(from: link.fromNode, link.output, to: id, 0))
    self.links.append(NodeGraphLink(from: id, 0, to: link.toNode, link.input))
    return id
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

/// A part of a group the pointer can take.
public enum NodeGraphGroupPart: Hashable, Sendable {
  /// The title bar, or the title floating above it: a click selects, a drag moves.
  case title
  /// The bottom-right corner: a drag resizes.
  case corner
}
