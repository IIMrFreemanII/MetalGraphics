import simd

/// The hit tests and measures of a node graph, in graph points unless a name says view: pure
/// functions of the nodes, links and viewport, which `NodeGraph` and its tests call.
public enum NodeGraphGeometry {
  /// How near a press must be to a socket's centre to start a wire from it, in view points.
  public static let socketGrab: Float = 11
  /// How near a dragged wire's end must come to a socket to snap to it: 22 view points, kept
  /// generous when zoomed out (AIStudio's `22·max(zoom, 0.6)`).
  public static func socketSnap(zoom: Float) -> Float { 22 * max(zoom, 0.6) }
  /// How near a click must be to a wire to select it, in view points.
  public static let wireGrab: Float = 6

  /// The topmost node at `point`: the last in drawing order whose card holds it.
  public static func node(at point: SIMD2<Float>, in nodes: [NodeGraphNode]) -> Int? {
    nodes.indices.last { nodes[$0].contains(point) }
  }

  /// The socket whose centre is nearest `point`, within `radius`: either side, or only `side`.
  public static func socket(
    near point: SIMD2<Float>, in nodes: [NodeGraphNode], radius: Float, side: NodeGraphPort.Side? = nil
  ) -> NodeGraphPort? {
    var best: NodeGraphPort?
    var bestDistance = radius * radius
    for node in nodes where !node.content.isCollapsed {
      // A socket's dot sits on the card's edge: skip cards the point is nowhere near. A collapsed
      // card's dots stand for all its sockets, so none is taken there.
      let size = node.size
      let local = point - node.position
      guard local.x > -radius, local.x < size.x + radius, local.y > -radius, local.y < size.y + radius else { continue }
      if side != .output {
        for i in node.content.inputs.indices {
          let d = simd_distance_squared(node.inputPoint(i), point)
          if d <= bestDistance { bestDistance = d; best = .input(node.id, i) }
        }
      }
      if side != .input {
        for i in node.content.outputs.indices {
          let d = simd_distance_squared(node.outputPoint(i), point)
          if d <= bestDistance { bestDistance = d; best = .output(node.id, i) }
        }
      }
    }
    return best
  }

  /// The ends of `link`, output first; nil when either node or socket is gone.
  public static func ends(
    of link: NodeGraphLink, in nodes: [NodeGraphNode], index: [String: Int]
  ) -> (SIMD2<Float>, SIMD2<Float>)? {
    guard let a = index[link.fromNode], let b = index[link.toNode], link.output >= 0, link.input >= 0,
          link.output < nodes[a].content.outputs.count, link.input < nodes[b].content.inputs.count else { return nil }
    return (nodes[a].outputPoint(link.output), nodes[b].inputPoint(link.input))
  }

  /// The route `link` is drawn along in `style`: from its output to its input, round the two cards
  /// when it runs backwards, its vertical run moved off the middle by the input's row (its lane).
  /// `moved` stands in for the positions of cards being dragged. Nil when a node or socket is gone.
  public static func route(
    of link: NodeGraphLink, in nodes: [NodeGraphNode], index: [String: Int], style: NodeWireStyle,
    moved: [String: SIMD2<Float>]? = nil
  ) -> NodeWireRoute? {
    guard let i = index[link.fromNode], let j = index[link.toNode], link.output >= 0, link.input >= 0,
          link.output < nodes[i].content.outputs.count, link.input < nodes[j].content.inputs.count else { return nil }
    let source = nodes[i], target = nodes[j]
    let sourceAt = moved?[source.id] ?? source.position
    let targetAt = moved?[target.id] ?? target.position
    return NodeWireRouter.route(
      from: sourceAt + NodeCardMetrics.outputSocket(link.output, of: source.content),
      to: targetAt + NodeCardMetrics.inputSocket(link.input, of: target.content), style: style,
      sourceFrame: NodeWireFrame(origin: sourceAt, size: source.size),
      targetFrame: NodeWireFrame(origin: targetAt, size: target.size),
      lane: link.input - target.content.inputs.count / 2
    )
  }

  static func distance(from p: SIMD2<Float>, toSegment a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
    let ab = b - a
    let length = simd_length_squared(ab)
    let t = length > 0 ? simd_clamp(simd_dot(p - a, ab) / length, 0, 1) : 0
    return simd_distance(p, a + ab * t)
  }

  /// The wire nearest `point`, within `tolerance`, as drawn in `style`. A wire's box is tested first,
  /// so far ones cost four comparisons.
  public static func link(
    near point: SIMD2<Float>, links: [NodeGraphLink], nodes: [NodeGraphNode], index: [String: Int], tolerance: Float,
    style: NodeWireStyle = .curved
  ) -> NodeGraphLink? {
    var best: NodeGraphLink?
    var bestDistance = tolerance
    for link in links {
      guard let route = self.route(of: link, in: nodes, index: index, style: style) else { continue }
      let box = route.bounds
      guard point.x >= box.min.x - tolerance, point.y >= box.min.y - tolerance, point.x <= box.max.x + tolerance,
            point.y <= box.max.y + tolerance else { continue }
      let distance = route.distance(to: point)
      if distance <= bestDistance { bestDistance = distance; best = link }
    }
    return best
  }

  /// The nodes whose cards meet the rect between `a` and `b`.
  public static func nodes(inRectFrom a: SIMD2<Float>, to b: SIMD2<Float>, in nodes: [NodeGraphNode]) -> Set<String> {
    let low = simd_min(a, b)
    let high = simd_max(a, b)
    var result = Set<String>()
    for node in nodes {
      let end = node.position + node.size
      if node.position.x <= high.x, end.x >= low.x, node.position.y <= high.y, end.y >= low.y { result.insert(node.id) }
    }
    return result
  }

  /// The box round `nodes` and `groups`; nil when there are none.
  public static func bounds(
    of nodes: [NodeGraphNode], groups: [NodeGraphGroup]
  ) -> (min: SIMD2<Float>, max: SIMD2<Float>)? {
    var box = self.bounds(of: nodes)
    for g in groups {
      box = box.map { (simd_min($0.min, g.position), simd_max($0.max, g.position + g.size)) } ?? (g.position, g.position + g.size)
    }
    return box
  }

  /// The box round `nodes` (all, or the ones in `only`); nil when there are none.
  public static func bounds(
    of nodes: [NodeGraphNode], only: Set<String>? = nil
  ) -> (min: SIMD2<Float>, max: SIMD2<Float>)? {
    var low = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
    var high = -low
    var any = false
    for node in nodes where only?.contains(node.id) ?? true {
      low = simd_min(low, node.position)
      high = simd_max(high, node.position + node.size)
      any = true
    }
    return any ? (low, high) : nil
  }

  /// The socket at `port`, if the node and socket exist.
  public static func socket(_ port: NodeGraphPort, in nodes: [NodeGraphNode], index: [String: Int]) -> NodeSocket? {
    guard let i = index[port.node] else { return nil }
    let sockets = port.side == .input ? nodes[i].content.inputs : nodes[i].content.outputs
    return sockets.indices.contains(port.index) ? sockets[port.index] : nil
  }

  /// Where a wire dragged from `from` and let go at `point` would join, or nil: the nearest socket
  /// on the other side within `snap` that accepts it (not on its own node, nor a collapsed card's);
  /// else, when the point is on a node, the one such socket it has, or the first of several that
  /// `isFree`.
  public static func target(
    for from: NodeGraphPort, at point: SIMD2<Float>, nodes: [NodeGraphNode], index: [String: Int], snap: Float,
    isFree: (NodeGraphPort) -> Bool = { _ in false }
  ) -> NodeGraphPort? {
    guard let socket = self.socket(from, in: nodes, index: index) else { return nil }
    let side: NodeGraphPort.Side = from.side == .output ? .input : .output
    func fits(_ node: NodeGraphNode, _ i: Int) -> Bool {
      guard node.id != from.node else { return false }
      let other = side == .input ? node.content.inputs[i] : node.content.outputs[i]
      return other.accepts(socket)
    }
    var best: NodeGraphPort?
    var bestDistance = snap * snap
    for node in nodes where !node.content.isCollapsed {
      let count = side == .input ? node.content.inputs.count : node.content.outputs.count
      for i in 0 ..< count where fits(node, i) {
        let centre = side == .input ? node.inputPoint(i) : node.outputPoint(i)
        let d = simd_distance_squared(centre, point)
        if d <= bestDistance { bestDistance = d; best = NodeGraphPort(node.id, side, i) }
      }
    }
    if let best { return best }
    guard let hit = self.node(at: point, in: nodes) else { return nil }
    let node = nodes[hit]
    let count = side == .input ? node.content.inputs.count : node.content.outputs.count
    let fitting = (0 ..< count).filter { fits(node, $0) }.map { NodeGraphPort(node.id, side, $0) }
    return fitting.count == 1 ? fitting[0] : fitting.first(where: isFree)
  }

  /// The cards in `group`: those whose top-left corner is inside it (AIStudio's rule).
  public static func members(of group: NodeGraphGroup, in nodes: [NodeGraphNode]) -> [String] {
    nodes.filter { group.contains($0.position) }.map(\.id)
  }

  /// The rect a new group round `ids` takes: their box, 24 points round it and 30 more above for
  /// the title bar (AIStudio's ⌘G). Nil when none of them is there.
  public static func groupFrame(
    around ids: Set<String>, in nodes: [NodeGraphNode]
  ) -> (position: SIMD2<Float>, size: SIMD2<Float>)? {
    guard let box = self.bounds(of: nodes, only: ids) else { return nil }
    let pad = NodeGraphGroup.padding
    let position = box.min - pad - SIMD2(0, NodeGraphGroup.headerRoom)
    return (position, box.max + pad - position)
  }

  /// Which part of a group `point` (graph points) is on, the topmost group first: its corner handle
  /// (18 view points square inside its bottom-right corner), its title bar, or the title floating
  /// above it when the bar is shorter than 16 view points. The body is nothing: the pointer passes
  /// through to the canvas.
  public static func groupHandle(
    at point: SIMD2<Float>, in groups: [NodeGraphGroup], zoom: Float
  ) -> (group: Int, part: NodeGraphGroupPart)? {
    let handle = 18 / zoom
    let floats = NodeGraphGroup.barHeight * zoom < 16
    for i in groups.indices.reversed() {
      let g = groups[i]
      let local = point - g.position
      if local.x >= g.size.x - handle, local.y >= g.size.y - handle, local.x <= g.size.x, local.y <= g.size.y {
        return (i, .corner)
      }
      let barTop: Float = floats ? -28 / zoom : 0
      let barBottom: Float = floats ? 0 : NodeGraphGroup.barHeight
      if local.x >= 0, local.x <= g.size.x, local.y >= barTop, local.y <= barBottom { return (i, .title) }
    }
    return nil
  }

  /// The card whose chevron is at `point`: the topmost card that can collapse with its header's
  /// leading 21 points there.
  public static func chevron(at point: SIMD2<Float>, in nodes: [NodeGraphNode]) -> Int? {
    guard let i = self.node(at: point, in: nodes), let box = NodeCardMetrics.chevron(of: nodes[i].content) else {
      return nil
    }
    let local = point - nodes[i].position
    return local.x >= box.min.x && local.y >= box.min.y && local.x <= box.max.x && local.y <= box.max.y ? i : nil
  }

  /// Snaps `value` to the nearest multiple of `grid` (a grid of 0 or less leaves it).
  @inline(__always)
  public static func snap(_ value: SIMD2<Float>, to grid: Float) -> SIMD2<Float> {
    guard grid > 0 else { return value }
    return (value / grid).rounded(.toNearestOrAwayFromZero) * grid
  }
}
