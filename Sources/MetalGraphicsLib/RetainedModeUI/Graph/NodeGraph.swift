import AppKit
import simd

/// A node graph editor's canvas: node cards (`NodeCardDrawing`) and the wires between them over a
/// dot grid, panned, zoomed, selected, dragged and wired with the pointer and keys. One element;
/// it draws only what is in view and shapes a card's text only when its content changes.
///
/// It is controlled: it never changes the graph. Moves, wires and deletions come to `onEdit`, for
/// the app to apply to its model (one undo step each) and pass the new `nodes` and `links` back.
/// The selection and the viewport are bindings it writes as the user changes them.
///
/// ```swift
/// NodeGraph("Workflow", nodes: graph.nodes, links: graph.links, selection: $selection,
///           viewport: $viewport) { edit in model.apply(edit) }
/// ```
///
/// Pointer: drag the canvas or scroll to pan; ⌘-scroll or pinch to zoom round the pointer (0.2
/// to 2.5); click a card to select it, ⇧ or ⌘ to toggle; ⇧-drag the canvas for a marquee; drag a
/// card to move the selection (snapped to the grid, ⌘ for free); drag from an output, or back
/// from an input, to wire it; drag a linked input to pick its wire up; click a wire to select it;
/// double-click for `.activate`; click a card's chevron to collapse or expand it; ⌥-click a wire
/// to put a Reroute on it; click or drag the minimap to move the view there. Keys while it has
/// focus: Delete, Esc, F (frame the selection or everything), ⌘A, ⌘G, ⌥C (collapse or expand the
/// selection), `=` `-` `0` (zoom).
public final class NodeGraph: UIRenderableElement, Hittable, CanvasInputTarget, PointerHandling, AutomationLabelled,
  AutomationItemSource
{
  /// What automation finds it by: `graph.*` commands' `graph`, and its `inspect` label.
  public private(set) var label: String
  public private(set) var nodes: [NodeGraphNode] = []
  public private(set) var links: [NodeGraphLink] = []
  /// Labelled rects behind the cards; drawn under the wires.
  public private(set) var groups: [NodeGraphGroup] = []
  public private(set) var selection = NodeGraphSelection.empty
  public private(set) var viewport = NodeGraphViewport()
  /// The dots' spacing and what a drag snaps to, in graph points.
  public var grid: Float = 20
  /// Whether a dragged card snaps to `grid`; ⌘ held lets it go free.
  public var snapsToGrid = true
  /// How wires are drawn and hit: AIStudio's curved, right-angle or straight.
  public private(set) var wireStyle: NodeWireStyle = .curved
  /// Below this zoom a card shows its title alone, big enough to read, in place of its rows.
  public var summaryZoom: Float = 0.6
  /// Space left round what `frame(_:)` and F show, in view points.
  public var frameMargin: Float = NodeGraphViewport.fitMargin
  /// `frame(_:)` and F zoom in no further than this.
  public var frameMaxZoom: Float = NodeGraphViewport.fitMaxZoom
  /// Whether the minimap shows in the bottom-right corner (when the graph is big enough to hold it).
  public private(set) var showsMinimap = false

  /// The selection's write-back: `selection: $state`.
  public var onSelectionChange: ((NodeGraphSelection) -> Void)?
  /// The viewport's write-back: `viewport: $state`.
  public var onViewportChange: ((NodeGraphViewport) -> Void)?
  /// Called with each edit the user makes.
  public var onEdit: ((NodeGraphEdit) -> Void)?
  /// The items of the menu a right click opens, for what was clicked and the graph point: menu
  /// items, separators and submenus, as `.contextMenu` takes. Nil or none: no menu.
  public var menu: ((NodeGraphMenuTarget, SIMD2<Float>) -> [UIElement])?
  /// Wires leaving outputs of these types are drawn, and hit, only while one of their cards (or
  /// the wire) is selected: AIStudio's Model Wires turned off. Their inputs still show linked.
  public private(set) var hiddenWireTypes: Set<String> = []

  public static let idealSize = float2(640, 420)

  // Hittable
  public var onHover: ((Bool, Input) -> Void)? { nil }
  public var onTap: ((Input) -> Void)? { nil }
  public private(set) var onPress: ((Bool, Input) -> Void)?
  public private(set) var onDrag: ((Input) -> Void)?
  public var pointer: PointerHandlers?
  public var isHovered = false
  public var isPressed = false
  public private(set) var hitPosition = float2.zero
  public private(set) var hitSize = float2.zero

  public private(set) weak var context: UIContext?

  /// Node index by id, a card's shaped text by id, and which inputs are linked (bit per input).
  private var index: [String: Int] = [:]
  private var layouts: [String: NodeCardLayout] = [:]
  var nodeIndex: [String: Int] { self.index }
  func cardLayout(_ id: String) -> NodeCardLayout? { self.layouts[id] }
  private var linkedInputs: [String: UInt64] = [:]
  /// Links in and out of each node: what a collapsed card counts.
  private var linkCounts: [String: Int] = [:]
  private var hoveredLink: NodeGraphLink?
  /// Where the pointer is over the hovered wire, view points: where its label is drawn.
  var hoverPoint = float2.zero
  /// The hovered wire's label, shaped once per wire: its type, then where it runs.
  var hoverLabel: (link: NodeGraphLink, type: TextLayout?, text: TextLayout, hue: ThemeHue)?
  /// Cards (and a group) a drag let go of, drawn where it left them until the app's new nodes
  /// (or groups) arrive, so they do not jump back for the frames in between.
  private var heldNodes: [String: float2]?
  private var heldGroup: (id: String, position: float2, size: float2)?
  var heldNodesForTesting: [String: float2]? { self.heldNodes }
  /// The field or note editor laid over a card, while one is open.
  var editor: NodeGraphInlineEditor?
  /// The menu a right click or a widget opened, while it is open.
  var openMenuHandle: PopoverHandle?

  enum Gesture: Equatable {
    case none
    /// Pressed on the canvas: a pan once it moves, a click on a wire or nothing if it does not.
    case pan
    /// ⇧-pressed on the canvas: graph points of its corners.
    case marquee(from: float2, to: float2)
    /// Pressed on a selected card: the selection's positions at the press, and the last report.
    case move(anchor: String, start: [String: float2], press: float2, last: [String: float2], single: String?)
    /// A wire from `from`, its loose end at a graph point; `pickedUp` when it was a link lifted
    /// off its input.
    case wire(from: NodeGraphPort, pickedUp: NodeGraphLink?, end: float2)
    /// A group's title pressed: its position and its cards' at the press, and where the drag has
    /// them now.
    case moveGroup(id: String, start: float2, press: float2, last: float2, members: [String: float2])
    /// A group's corner pressed: its size at the press and now.
    case resizeGroup(id: String, start: float2, press: float2, last: float2)
    /// The minimap pressed: the view follows the pointer over the map as it was at the press.
    case minimap(NodeGraphMinimap)
    /// An editable widget pressed: it is edited on the release, unless the press became a drag.
    case widget(node: String, index: Int)
  }
  private(set) var gesture = Gesture.none
  private var pressView = float2.zero
  private var lastView = float2.zero
  private var dragged = false
  /// ⌥ was held at the press: a click on a wire puts a Reroute there.
  private var reroutes = false

  public init(
    _ label: String = "Node graph", nodes: [NodeGraphNode] = [], links: [NodeGraphLink] = [],
    groups: [NodeGraphGroup] = [], selection: NodeGraphSelection = .empty,
    viewport: NodeGraphViewport = NodeGraphViewport(), wireStyle: NodeWireStyle = .curved, minimap: Bool = false,
    hiddenWireTypes: Set<String> = [], grid: Float = 20, snaps: Bool = true, onEdit: ((NodeGraphEdit) -> Void)? = nil,
    menu: ((NodeGraphMenuTarget, SIMD2<Float>) -> [UIElement])? = nil
  ) {
    self.label = label
    self.grid = grid
    self.snapsToGrid = snaps
    self.wireStyle = wireStyle
    self.hiddenWireTypes = hiddenWireTypes
    self.menu = menu
    self.showsMinimap = minimap
    self.selection = selection
    self.viewport = viewport
    self.onEdit = onEdit
    super.init()
    self.nodes = nodes
    self.links = links
    self.groups = groups
    self.rebuild()
    self.onPress = { [unowned self] down, input in self.press(down, input) }
    self.onDrag = { [unowned self] input in self.drag(input) }
    self.onContinuousHover = { [weak self] phase in self?.hovered(phase) }
  }

  /// A hand-built graph over bindings. In a `@Component` body `$state` is lowered instead.
  public convenience init(
    _ label: String = "Node graph", nodes: [NodeGraphNode] = [], links: [NodeGraphLink] = [],
    groups: [NodeGraphGroup] = [], selection: Binding<NodeGraphSelection>, viewport: Binding<NodeGraphViewport>,
    wireStyle: NodeWireStyle = .curved, minimap: Bool = false, hiddenWireTypes: Set<String> = [], grid: Float = 20,
    snaps: Bool = true, onEdit: ((NodeGraphEdit) -> Void)? = nil,
    menu: ((NodeGraphMenuTarget, SIMD2<Float>) -> [UIElement])? = nil
  ) {
    self.init(
      label, nodes: nodes, links: links, groups: groups, selection: selection.wrappedValue,
      viewport: viewport.wrappedValue, wireStyle: wireStyle, minimap: minimap, hiddenWireTypes: hiddenWireTypes,
      grid: grid, snaps: snaps, onEdit: onEdit, menu: menu
    )
    self.onSelectionChange = { selection.wrappedValue = $0 }
    self.onViewportChange = { viewport.wrappedValue = $0 }
  }

  package var automationLabel: String? { self.label }

  // MARK: Setters

  public func setLabel(_ value: String, _ context: UIContext) {
    guard value != self.label else { return }
    self.label = value
    if self.mounted { NodeGraphRegistry.shared.register(self, label: value) }
  }

  /// Skips equal nodes; reshapes only the cards whose text changed.
  public func setNodes(_ value: [NodeGraphNode], _ context: UIContext) {
    guard value != self.nodes else { return }
    self.nodes = value
    self.heldNodes = nil
    self.rebuild()
    context.invalidate(.render)
  }

  public func setGroups(_ value: [NodeGraphGroup], _ context: UIContext) {
    guard value != self.groups else { return }
    self.groups = value
    self.heldGroup = nil
    if self.groupTitles.count > value.count {
      self.groupTitles = self.groupTitles.filter { id, _ in value.contains { $0.id == id } }
    }
    context.invalidate(.render)
  }

  /// A group's title, shaped once (semibold headline) and scaled where it is drawn.
  private var groupTitles: [String: (title: String, layout: TextLayout)] = [:]
  private func titleLayout(_ group: NodeGraphGroup) -> TextLayout {
    if let cached = self.groupTitles[group.id], cached.title == group.title { return cached.layout }
    var font = Theme.current.typography.headline
    font.weight = .semibold
    let layout = layoutText(
      runs: [TextRunInput(string: group.title, style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: 1),
      maxSize: float2(.greatestFiniteMagnitude, .greatestFiniteMagnitude), keepsFirstLine: true
    )
    self.groupTitles[group.id] = (group.title, layout)
    return layout
  }

  public func setLinks(_ value: [NodeGraphLink], _ context: UIContext) {
    guard value != self.links else { return }
    self.links = value
    self.rebuildLinks()
    if let hovered = self.hoveredLink, !value.contains(hovered) { self.hoveredLink = nil }
    context.invalidate(.render)
  }

  public func setSelection(_ value: NodeGraphSelection, _ context: UIContext, animation: UIAnimation? = nil) {
    guard value != self.selection else { return }
    self.selection = value
    context.invalidate(.render)
  }

  public func setWireStyle(_ value: NodeWireStyle, _ context: UIContext) {
    guard value != self.wireStyle else { return }
    self.wireStyle = value
    self.hoveredLink = nil
    context.invalidate(.render)
  }

  /// The dots' spacing and what a drag snaps to.
  public func setGrid(_ value: Float, _ context: UIContext) {
    guard value != self.grid else { return }
    self.grid = value
    context.invalidate(.render)
  }

  public func setSnapsToGrid(_ value: Bool, _ context: UIContext) {
    self.snapsToGrid = value
  }

  public func setHiddenWireTypes(_ value: Set<String>, _ context: UIContext) {
    guard value != self.hiddenWireTypes else { return }
    self.hiddenWireTypes = value
    self.hoveredLink = nil
    context.invalidate(.render)
  }

  public func setShowsMinimap(_ value: Bool, _ context: UIContext) {
    guard value != self.showsMinimap else { return }
    self.showsMinimap = value
    context.invalidate(.render)
  }

  public func setViewport(_ value: NodeGraphViewport, _ context: UIContext, animation: UIAnimation? = nil) {
    guard value != self.viewport else { return }
    self.viewport = value
    context.invalidate(.render)
  }

  private func rebuild() {
    self.index.removeAll(keepingCapacity: true)
    for (i, node) in self.nodes.enumerated() { self.index[node.id] = i }
    if self.layouts.count > self.nodes.count {
      self.layouts = self.layouts.filter { self.index[$0.key] != nil }
    }
    for node in self.nodes {
      if let layout = self.layouts[node.id], Self.drawsTheSame(layout.content, node.content) { continue }
      // The text alone: selection and links are drawn from the graph's own.
      var text = node.content
      text.isSelected = false
      for i in text.inputs.indices { text.inputs[i].linked = true }
      self.layouts[node.id] = NodeCardLayout(text)
    }
    self.rebuildLinks()
  }

  /// Whether a card of `b` draws as one of `a` does, apart from its selection and which inputs are
  /// linked: compared in place, so a move or a new link allocates nothing.
  static func drawsTheSame(_ a: NodeCardContent, _ b: NodeCardContent) -> Bool {
    guard a.title == b.title, a.hue == b.hue, a.status == b.status, a.width == b.width, a.kind == b.kind,
          a.isCollapsed == b.isCollapsed, a.state == b.state, a.preview == b.preview, a.outputs == b.outputs,
          a.widgets == b.widgets, a.text == b.text, a.inputs.count == b.inputs.count else { return false }
    for i in a.inputs.indices {
      let x = a.inputs[i], y = b.inputs[i]
      if x.name != y.name || x.hue != y.hue || x.type != y.type { return false }
    }
    return true
  }

  private func rebuildLinks() {
    self.linkedInputs.removeAll(keepingCapacity: true)
    self.linkCounts.removeAll(keepingCapacity: true)
    for link in self.links {
      self.linkCounts[link.toNode, default: 0] += 1
      self.linkCounts[link.fromNode, default: 0] += 1
      guard link.input >= 0, link.input < 64 else { continue }
      self.linkedInputs[link.toNode, default: 0] |= 1 << UInt64(link.input)
    }
  }

  /// Writes the selection and tells the binding.
  func select(_ value: NodeGraphSelection) {
    guard value != self.selection else { return }
    self.selection = value
    self.context?.invalidate(.render)
    self.onSelectionChange?(value)
  }

  /// Writes the viewport and tells the binding.
  private func look(_ value: NodeGraphViewport) {
    guard value != self.viewport else { return }
    self.viewport = value
    self.context?.invalidate(.render)
    self.onViewportChange?(value)
  }

  // MARK: Tree

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
    context.registerHittableView(self)
    NodeGraphRegistry.shared.register(self, label: self.label)
  }

  public override func unmount(_ context: UIContext) {
    if let menu = self.openMenuHandle { context.dismissPopover(menu, animated: false) }
    self.editor?.end(commit: false, context)
    NodeGraphRegistry.shared.unregister(self)
    context.unregisterHittableView(self)
    context.unregisterRenderableView(self)
    self.context = nil
    self.gesture = .none
    self.hoveredLink = nil
    self.isHovered = false
    self.isPressed = false
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    simd_max(.zero, proposal.replacingUnspecified(with: Self.idealSize))
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.hitSize = self.sizeThatFits(proposal)
    return self.hitSize
  }

  public override func getSize() -> float2 { self.hitSize }
  public override func calcPosition(_ position: float2) { self.hitPosition = position }
  public override var paintBounds: ClipRect? { ClipRect(position: self.hitPosition, size: self.hitSize) }

  public func hitTest(_ point: float2) -> Bool {
    let local = point - self.hitPosition
    return local.x >= 0 && local.y >= 0 && local.x < self.hitSize.x && local.y < self.hitSize.y
  }

  // MARK: Pointer

  @inline(__always) private func local(_ input: Input) -> float2 { input.mousePosition - self.hitPosition }

  private var socketGrab: Float { NodeGraphGeometry.socketGrab / self.viewport.zoom }
  private var socketSnap: Float { NodeGraphGeometry.socketSnap(zoom: self.viewport.zoom) / self.viewport.zoom }

  private func hovered(_ phase: HoverPhase) {
    guard !self.isPressed else { return }
    var link: NodeGraphLink?
    if case .active(let point) = phase, !(self.showsMinimap && self.minimap()?.contains(point) == true) {
      let g = self.viewport.toGraph(point)
      if NodeGraphGeometry.node(at: g, in: self.nodes) == nil { link = self.link(near: g) }
      if link != nil, point != self.hoverPoint {
        // The label follows the pointer along the wire.
        self.hoverPoint = point
        if link == self.hoveredLink { self.context?.invalidate(.render) }
      }
    }
    guard link != self.hoveredLink else { return }
    self.hoveredLink = link
    self.context?.invalidate(.render)
  }

  private func press(_ down: Bool, _ input: Input) {
    let view = self.local(input)
    if down {
      self.pressView = view
      self.lastView = view
      self.dragged = false
      self.begin(at: view, clickCount: input.clickCount, toggles: input.shiftPressed || input.commandPressed,
                 marquee: input.shiftPressed, reroute: input.heldModifiers.contains(.option))
      return
    }
    if self.gesture != .none { self.drag(to: view, free: input.commandPressed) }
    self.end(at: view)
  }

  private func drag(_ input: Input) {
    self.drag(to: self.local(input), free: input.commandPressed)
  }

  /// A press at view point `view`.
  func begin(at view: float2, clickCount: Int = 1, toggles: Bool = false, marquee: Bool = false, reroute: Bool = false) {
    let g = self.viewport.toGraph(view)
    self.gesture = .none
    self.reroutes = reroute
    self.heldNodes = nil
    self.heldGroup = nil
    if self.showsMinimap, let map = self.minimap(), map.contains(view) {
      self.gesture = .minimap(map)
      self.look(self.viewport.centred(on: map.toGraph(view), in: self.hitSize))
      return
    }
    if clickCount >= 2 {
      let hit = NodeGraphGeometry.node(at: g, in: self.nodes)
      // A note's body edits its words in place.
      if let i = hit, self.viewport.zoom >= self.summaryZoom, let body = NodeCardMetrics.noteBody(of: self.nodes[i].content) {
        let local = g - self.nodes[i].position
        if local.x >= body.min.x, local.y >= body.min.y, local.x < body.max.x, local.y < body.max.y {
          self.beginEditing(node: self.nodes[i].id, key: NodeGraphEdit.noteKey)
          return
        }
      }
      self.onEdit?(.activate(node: hit.map { self.nodes[$0].id }, at: g))
      return
    }
    if self.viewport.zoom >= self.summaryZoom, !toggles, let i = NodeGraphGeometry.chevron(at: g, in: self.nodes) {
      self.onEdit?(.collapse([self.nodes[i].id], !self.nodes[i].content.isCollapsed))
      return
    }
    if let port = NodeGraphGeometry.socket(near: g, in: self.nodes, radius: self.socketGrab) {
      if port.side == .input, let link = self.links.first(where: { $0.target == port }) {
        self.gesture = .wire(from: link.source, pickedUp: link, end: g)
      } else {
        self.gesture = .wire(from: port, pickedUp: nil, end: g)
      }
      return
    }
    if !toggles, self.viewport.zoom >= self.summaryZoom, let (i, w) = self.widget(at: g) {
      let id = self.nodes[i].id
      if !self.selection.nodes.contains(id) || self.selection.link != nil || self.selection.group != nil {
        self.select(NodeGraphSelection(nodes: [id]))
      }
      self.gesture = .widget(node: id, index: w)
      return
    }
    if let hit = NodeGraphGeometry.node(at: g, in: self.nodes) {
      let id = self.nodes[hit].id
      var single: String?
      if toggles {
        var nodes = self.selection.nodes
        if nodes.contains(id) { nodes.remove(id) } else { nodes.insert(id) }
        self.select(NodeGraphSelection(nodes: nodes))
      } else if !self.selection.nodes.contains(id) || self.selection.link != nil || self.selection.group != nil {
        self.select(NodeGraphSelection(nodes: self.selection.nodes.contains(id) ? self.selection.nodes : [id]))
      } else if self.selection.nodes.count > 1 {
        // A click without a drag on one of several selected leaves it alone selected.
        single = id
      }
      guard self.selection.nodes.contains(id) else { return }
      var start: [String: float2] = [:]
      for node in self.nodes where self.selection.nodes.contains(node.id) { start[node.id] = node.position }
      self.gesture = .move(anchor: id, start: start, press: g, last: start, single: single)
      return
    }
    if !marquee, let (i, part) = NodeGraphGeometry.groupHandle(at: g, in: self.groups, zoom: self.viewport.zoom) {
      let group = self.groups[i]
      self.select(NodeGraphSelection(group: group.id))
      switch part {
      case .title:
        var members: [String: float2] = [:]
        for node in self.nodes where group.contains(node.position) { members[node.id] = node.position }
        self.gesture = .moveGroup(id: group.id, start: group.position, press: g, last: group.position, members: members)
      case .corner:
        self.gesture = .resizeGroup(id: group.id, start: group.size, press: g, last: group.size)
      }
      return
    }
    self.gesture = marquee ? .marquee(from: g, to: g) : .pan
  }

  /// The pointer at view point `view` while pressed; `free` turns snapping off.
  func drag(to view: float2, free: Bool = false) {
    if !self.dragged {
      guard simd_distance_squared(view, self.pressView) >= 9 else { return }
      self.dragged = true
    }
    let delta = view - self.lastView
    self.lastView = view
    let g = self.viewport.toGraph(view)
    switch self.gesture {
    case .none, .widget: break
    case .minimap(let map):
      self.look(self.viewport.centred(on: map.toGraph(view), in: self.hitSize))
    case .pan:
      self.look(self.viewport.panned(by: delta))
    case .marquee(let from, _):
      self.gesture = .marquee(from: from, to: g)
      self.select(NodeGraphSelection(nodes: NodeGraphGeometry.nodes(inRectFrom: from, to: g, in: self.nodes)))
      self.context?.invalidate(.render)
    case .move(let anchor, let start, let press, let last, _):
      var offset = g - press
      if self.snapsToGrid, !free, let origin = start[anchor] {
        offset = NodeGraphGeometry.snap(origin + offset, to: self.grid) - origin
      }
      // Drawn there by the graph until the release reports the move: the app hears of it once.
      guard let origin = start[anchor], last[anchor] != origin + offset else { return }
      let positions = start.mapValues { $0 + offset }
      self.gesture = .move(anchor: anchor, start: start, press: press, last: positions, single: nil)
      self.context?.invalidate(.render)
    case .wire(let from, let pickedUp, _):
      self.gesture = .wire(from: from, pickedUp: pickedUp, end: g)
      self.context?.invalidate(.render)
    case .moveGroup(let id, let start, let press, let last, let members):
      var position = start + (g - press)
      if self.snapsToGrid, !free { position = NodeGraphGeometry.snap(position, to: self.grid) }
      guard position != last else { return }
      self.gesture = .moveGroup(id: id, start: start, press: press, last: position, members: members)
      self.context?.invalidate(.render)
    case .resizeGroup(let id, let start, let press, let last):
      let size = simd_max(start + (g - press), NodeGraphGroup.minimumSize)
      guard size != last else { return }
      self.gesture = .resizeGroup(id: id, start: start, press: press, last: size)
      self.context?.invalidate(.render)
    }
  }

  /// The release at view point `view`.
  func end(at view: float2) {
    let gesture = self.gesture
    self.gesture = .none
    let g = self.viewport.toGraph(view)
    switch gesture {
    case .none, .minimap: break
    case .widget(let node, let index):
      guard !self.dragged else { break }
      self.editWidget(node: node, index: index)
    case .pan:
      guard !self.dragged else { break }
      let link = self.link(near: g)
      if self.reroutes, let link {
        self.select(.empty)
        self.onEdit?(.insertReroute(link, at: g))
        break
      }
      self.select(NodeGraphSelection(link: link))
    case .marquee:
      if !self.dragged { self.select(.empty) }
      self.context?.invalidate(.render)
    case .move(_, let start, _, let last, let single):
      if last != start {
        self.context?.invalidate(.render)
        self.heldNodes = last
        self.onEdit?(.move(NodeGraphMove(positions: last, start: start)))
      } else if let single, !self.dragged {
        self.select(NodeGraphSelection(nodes: [single]))
      }
    case .wire(let from, let pickedUp, _):
      self.context?.invalidate(.render)
      guard self.dragged else { break }
      self.finishWire(from: from, pickedUp: pickedUp, at: g)
    case .moveGroup(let id, let start, _, let last, let members):
      guard last != start else { break }
      self.context?.invalidate(.render)
      let moved = members.mapValues { $0 + (last - start) }
      if !moved.isEmpty { self.heldNodes = moved }
      if let group = self.groups.first(where: { $0.id == id }) { self.heldGroup = (id, last, group.size) }
      self.onEdit?(.moveGroup(NodeGraphGroupMove(
        group: id, position: last, start: start,
        nodes: NodeGraphMove(positions: members.mapValues { $0 + (last - start) }, start: members)
      )))
    case .resizeGroup(let id, let start, _, let last):
      guard last != start else { break }
      self.context?.invalidate(.render)
      if let group = self.groups.first(where: { $0.id == id }) { self.heldGroup = (id, group.position, last) }
      self.onEdit?(.resizeGroup(id, size: last, from: start))
    }
  }

  /// Where the dragged wire would join at `g`. Over a card that has several sockets for it, that is
  /// the first input without a wire; a wire put back on the card it was lifted off goes where it was.
  private func target(for from: NodeGraphPort, pickedUp: NodeGraphLink?, at g: float2) -> NodeGraphPort? {
    func find(_ isFree: (NodeGraphPort) -> Bool) -> NodeGraphPort? {
      NodeGraphGeometry.target(for: from, at: g, nodes: self.nodes, index: self.index, snap: self.socketSnap, isFree: isFree)
    }
    if let pickedUp, let own = find({ $0 == pickedUp.target }) { return own }
    return find { port in
      port.side == .input && port.index < 64 && (self.linkedInputs[port.node] ?? 0) & (1 << UInt64(port.index)) == 0
    }
  }

  private func finishWire(from: NodeGraphPort, pickedUp: NodeGraphLink?, at g: float2) {
    let target = self.target(for: from, pickedUp: pickedUp, at: g)
    if let pickedUp {
      if let target, target.side == .input {
        if target != pickedUp.target {
          self.onEdit?(.reconnect(pickedUp, to: NodeGraphLink(from: pickedUp.source, to: target)))
        }
      } else {
        self.onEdit?(.disconnect(pickedUp))
      }
      return
    }
    if let target {
      let link = from.side == .output ? NodeGraphLink(from: from, to: target) : NodeGraphLink(from: target, to: from)
      if !self.links.contains(link) { self.onEdit?(.connect(link)) }
      return
    }
    if NodeGraphGeometry.node(at: g, in: self.nodes) == nil { self.onEdit?(.dropWire(from, at: g)) }
  }

  package func handleScroll(_ input: Input) -> Bool {
    let view = self.local(input)
    if input.magnification != 0 || input.commandPressed {
      let factor = exp(input.scrollDelta.y * 0.01 + input.magnification)
      guard factor != 1 else { return true }
      self.look(self.viewport.zoomed(to: self.viewport.zoom * factor, around: view))
      return true
    }
    guard input.scrollDelta != .zero else { return false }
    self.look(self.viewport.panned(by: input.scrollDelta))
    return true
  }

  package func beginMiddleDrag(at point: float2) { self.lastView = point - self.hitPosition }
  package func moveMiddleDrag(to point: float2) {
    let view = point - self.hitPosition
    self.look(self.viewport.panned(by: view - self.lastView))
    self.lastView = view
  }

  package func handleCanvasKey(_ press: KeyPress, captured: Bool) -> Bool {
    guard press.phase == .down, !captured else { return false }
    // An open menu or editor takes the keys: Escape closes it, not the selection.
    guard self.openMenuHandle?.isPresented != true, self.editor == nil else { return false }
    let modifiers = press.modifiers.intersection([.command, .control, .option])
    if modifiers == [.command], press.characters.lowercased() == "g" {
      return self.groupSelection()
    }
    if modifiers == [.command], press.characters.lowercased() == "a" {
      self.selectAll()
      return true
    }
    if modifiers == [.option], ["c", "ç"].contains(press.characters.lowercased()) {
      return self.toggleCollapseSelection()
    }
    guard modifiers.isEmpty else { return false }
    switch press.key {
    case .delete, .deleteForward: return self.deleteSelection()
    case .escape: return self.cancel()
    default: break
    }
    let centre = self.hitSize * 0.5
    switch press.characters {
    case "f", "F":
      if let id = self.selection.group, let group = self.groups.first(where: { $0.id == id }) {
        self.frame((group.position, group.position + group.size))
      } else {
        self.frame(self.selection.nodes.isEmpty ? nil : self.selection.nodes)
      }
    case "=", "+": self.look(self.viewport.zoomed(to: self.viewport.zoom * 1.2, around: centre))
    case "-": self.look(self.viewport.zoomed(to: self.viewport.zoom / 1.2, around: centre))
    case "0": self.look(self.viewport.zoomed(to: 1, around: centre))
    default: return false
    }
    return true
  }

  // MARK: Actions (the keys', and automation's)

  public func selectAll() {
    self.select(NodeGraphSelection(nodes: Set(self.nodes.map(\.id))))
  }

  /// Selects `nodes`, or one `link`: what clicks and the marquee do.
  public func select(nodes: Set<String> = [], link: NodeGraphLink? = nil) {
    self.select(NodeGraphSelection(nodes: link == nil ? nodes : [], link: link))
  }

  /// What ⌘G does: asks for a group round the selected cards. False when none is selected.
  @discardableResult public func groupSelection() -> Bool {
    guard !self.selection.nodes.isEmpty else { return false }
    self.onEdit?(.group(self.selection.nodes))
    return true
  }

  /// Moves group `id` to `position`, with its cards, as a drag of its title does.
  public func moveGroup(_ id: String, to position: float2) {
    guard let group = self.groups.first(where: { $0.id == id }), position != group.position else { return }
    var members: [String: float2] = [:]
    for node in self.nodes where group.contains(node.position) { members[node.id] = node.position }
    self.onEdit?(.moveGroup(NodeGraphGroupMove(
      group: id, position: position, start: group.position,
      nodes: NodeGraphMove(positions: members.mapValues { $0 + (position - group.position) }, start: members)
    )))
  }

  /// Resizes group `id` (no smaller than `NodeGraphGroup.minimumSize`), as a drag of its corner does.
  public func resizeGroup(_ id: String, to size: float2) {
    guard let group = self.groups.first(where: { $0.id == id }) else { return }
    let size = simd_max(size, NodeGraphGroup.minimumSize)
    guard size != group.size else { return }
    self.onEdit?(.resizeGroup(id, size: size, from: group.size))
  }

  /// Collapses (true) or expands the cards `ids`, as their chevrons do.
  public func setCollapsed(_ ids: Set<String>, _ collapsed: Bool) {
    let changing = Set(self.nodes.filter {
      ids.contains($0.id) && $0.content.collapses && $0.content.isCollapsed != collapsed
    }.map(\.id))
    guard !changing.isEmpty else { return }
    self.onEdit?(.collapse(changing, collapsed))
  }

  /// What ⌥C does: collapses the selected cards, or expands them when all are collapsed. False
  /// when no card that collapses is selected.
  @discardableResult public func toggleCollapseSelection() -> Bool {
    let cards = self.nodes.filter { self.selection.nodes.contains($0.id) && $0.content.collapses }
    guard !cards.isEmpty else { return false }
    let collapse = cards.contains { !$0.content.isCollapsed }
    self.onEdit?(.collapse(Set(cards.map(\.id)), collapse))
    return true
  }

  /// Asks for a Reroute on `link` centred on graph point `point` (the middle of its route when
  /// nil), as ⌥-clicking the wire does. False when the link is not there.
  @discardableResult public func insertReroute(into link: NodeGraphLink, at point: float2? = nil) -> Bool {
    guard self.links.contains(link),
          let route = NodeGraphGeometry.route(of: link, in: self.nodes, index: self.index, style: self.wireStyle)
    else { return false }
    self.onEdit?(.insertReroute(link, at: point ?? route.midpoint))
    return true
  }

  /// Moves the view to show graph point `point` at its middle, as a click on the minimap does.
  public func centre(on point: float2) {
    self.look(self.viewport.centred(on: point, in: self.hitSize))
  }

  /// The minimap as it is now, nil when the graph is too small to hold it.
  package func minimap() -> NodeGraphMinimap? {
    NodeGraphMinimap(
      content: NodeGraphGeometry.bounds(of: self.nodes, groups: self.groups), viewport: self.viewport,
      viewSize: self.hitSize
    )
  }

  /// Selects group `id`, as a click on its title does.
  public func select(group id: String) { self.select(NodeGraphSelection(group: id)) }

  /// What Delete does: the selected wire, else the selected group, else the selected nodes. False
  /// when nothing is selected.
  @discardableResult public func deleteSelection() -> Bool {
    if let group = self.selection.group {
      self.select(.empty)
      self.onEdit?(.deleteGroup(group))
      return true
    }
    if let link = self.selection.link {
      self.select(.empty)
      self.onEdit?(.disconnect(link))
      return true
    }
    guard !self.selection.nodes.isEmpty else { return false }
    let nodes = self.selection.nodes
    self.select(.empty)
    self.onEdit?(.delete(nodes))
    return true
  }

  /// What Esc does: drops a wire being dragged, else the selected wire, else the selection.
  @discardableResult public func cancel() -> Bool {
    if case .wire = self.gesture {
      self.gesture = .none
      self.context?.invalidate(.render)
      return true
    }
    if self.selection.link != nil || self.selection.group != nil {
      self.select(NodeGraphSelection(nodes: self.selection.nodes))
      return true
    }
    guard !self.selection.nodes.isEmpty else { return false }
    self.select(.empty)
    return true
  }

  /// Fits `nodes` (all when nil) in view: what F does.
  public func frame(_ nodes: Set<String>? = nil) {
    let box = nodes == nil
      ? NodeGraphGeometry.bounds(of: self.nodes, groups: self.groups) : NodeGraphGeometry.bounds(of: self.nodes, only: nodes)
    guard self.hitSize.min() > 0, let bounds = box else { return }
    self.frame(bounds)
  }
  private func frame(_ bounds: (min: SIMD2<Float>, max: SIMD2<Float>)) {
    self.look(NodeGraphViewport.fitting(bounds, in: self.hitSize, margin: self.frameMargin, maxZoom: self.frameMaxZoom))
  }

  /// Sets the viewport as panning and zooming do.
  public func setViewport(_ value: NodeGraphViewport) { self.look(value) }

  /// Asks for `link`, as a drag from socket to socket does; false when a socket is missing or the
  /// types do not match.
  @discardableResult public func connect(_ link: NodeGraphLink) -> Bool {
    guard let a = NodeGraphGeometry.socket(link.source, in: self.nodes, index: self.index),
          let b = NodeGraphGeometry.socket(link.target, in: self.nodes, index: self.index),
          link.fromNode != link.toNode, b.accepts(a) else { return false }
    if let old = self.links.first(where: { $0.target == link.target }) {
      if old != link { self.onEdit?(.reconnect(old, to: link)) }
    } else {
      self.onEdit?(.connect(link))
    }
    return true
  }

  /// Asks to remove `link`, as dropping it on nothing does.
  public func disconnect(_ link: NodeGraphLink) {
    self.onEdit?(.disconnect(link))
  }

  /// Moves nodes to `positions`, as a drag's release does.
  public func move(_ positions: [String: float2]) {
    var start: [String: float2] = [:]
    for (id, _) in positions { if let i = self.index[id] { start[id] = self.nodes[i].position } }
    let known = positions.filter { start[$0.key] != nil }
    guard !known.isEmpty, known != start else { return }
    self.onEdit?(.move(NodeGraphMove(positions: known, start: start)))
  }

  /// Reports a double click at graph point `point`.
  public func activate(node: String?, at point: float2) { self.onEdit?(.activate(node: node, at: point)) }

  // MARK: Drawing

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, self.hitSize.min() > 0 else { return }
    let s = effect.scale
    let opacity = effect.opacity
    let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
    let size = self.hitSize * s
    let outer = self.clip(renderer, origin: origin, size: size)
    defer { renderer.setClip(outer) }

    renderer.draw(roundedRect: origin, size: size, radii: .zero, color: float4.contentBackground.withAlpha(opacity))
    self.drawGrid(renderer, origin: origin, scale: s, opacity: opacity)

    let viewport = self.viewport
    let zoom = viewport.zoom * s
    // What is in view, in graph points, to cull by.
    let low = viewport.toGraph(.zero)
    let high = viewport.toGraph(self.hitSize)
    @inline(__always) func place(_ g: float2) -> float2 { origin + viewport.toView(g) * s }
    // `place` as a scale and a shift, for routes: `g * zoom + shift`.
    let shift = origin + viewport.offset * s

    // Wires under the cards. Those touching the selection are wider and drawn last; the rest dim
    // while something is selected.
    let picked: NodeGraphLink? = if case .wire(_, let link, _) = self.gesture { link } else { nil }
    // Cards being dragged are drawn where the drag has them, until the release reports the move.
    let moved: [String: float2]? = switch self.gesture {
    case .move(_, _, _, let last, _) where self.dragged: last
    case .moveGroup(_, let start, _, let last, let members) where self.dragged && last != start:
      members.mapValues { $0 + (last - start) }
    default: self.heldNodes
    }
    self.drawGroups(renderer, place: place, zoom: zoom, s: s, opacity: opacity, low: low, high: high)
    @inline(__always) func position(_ node: NodeGraphNode) -> float2 { moved?[node.id] ?? node.position }
    let base = max(1.25, 2 * viewport.zoom) / viewport.zoom
    let dims = !self.selection.nodes.isEmpty
    for pass in 0 ..< 2 {
      for link in self.links where link != picked {
        let related = self.selection.nodes.contains(link.fromNode) || self.selection.nodes.contains(link.toNode)
          || link == self.selection.link
        guard related == (pass == 1) else { continue }
        if !related, !self.hiddenWireTypes.isEmpty, self.isHidden(link) { continue }
        guard let route = NodeGraphGeometry.route(
          of: link, in: self.nodes, index: self.index, style: self.wireStyle, moved: moved
        ) else { continue }
        let box = route.bounds
        guard box.max.x >= low.x, box.max.y >= low.y, box.min.x <= high.x, box.min.y <= high.y else { continue }
        let hue = NodeGraphGeometry.socket(link.source, in: self.nodes, index: self.index)?.hue ?? .gray
        var width = base * (related ? 1.35 : 1)
        if link == self.hoveredLink { width *= 1.6 / (related ? 1.35 : 1) }
        if link == self.selection.link {
          route.draw(
            scale: zoom, offset: shift, width: (width + 5 / viewport.zoom) * zoom,
            color: float4.accent.withAlpha(0.35 * opacity), in: renderer
          )
        }
        // Dimmed towards the canvas rather than made translucent, so the strokes' overlaps at
        // the joints do not show.
        var color = float4.hue(hue, alpha: opacity)
        if dims && !related {
          let mixed = simd_mix(renderer.resolve(color), renderer.resolve(.contentBackground), float4(repeating: 0.65))
          color = float4(mixed.x, mixed.y, mixed.z, opacity)
        }
        route.draw(scale: zoom, offset: shift, width: width * zoom, color: color, in: renderer)
      }
    }

    // Zoomed out, a card's title alone, 13 points on screen (AIStudio's), no bigger than 56 points
    // of the card's own.
    let detail: NodeCardDetail = viewport.zoom < self.summaryZoom
      ? .title(size: min(13 * s, 56 * zoom)) : .full
    // Cards, in order; a margin for the selected one's shadow.
    for node in self.nodes {
      let size = node.size
      let p = position(node)
      let below = NodeCardMetrics.overhang(of: node.content)
      guard p.x + size.x + 28 >= low.x, p.y + size.y + below + 28 >= low.y, p.x - 28 <= high.x, p.y - 28 <= high.y,
            let layout = self.layouts[node.id] else { continue }
      var linked = self.linkedInputs[node.id] ?? 0
      // A wire lifted off its input leaves the input a ring until it is dropped.
      if let picked, picked.toNode == node.id, picked.input < 64 { linked &= ~(1 << UInt64(picked.input)) }
      NodeCardDrawing.draw(
        layout, at: place(p), scale: zoom, opacity: opacity, selected: self.selection.nodes.contains(node.id),
        linkedInputs: linked, linkCount: self.linkCounts[node.id] ?? 0, detail: detail, in: renderer
      )
    }

    switch self.gesture {
    case .wire(let from, let pickedUp, let end):
      guard self.dragged, let socket = NodeGraphGeometry.socket(from, in: self.nodes, index: self.index),
            let i = self.index[from.node] else { break }
      let fixed = from.side == .output ? self.nodes[i].outputPoint(from.index) : self.nodes[i].inputPoint(from.index)
      var loose = end
      var looseFrame: NodeWireFrame?
      if let target = self.target(for: from, pickedUp: pickedUp, at: end), let t = self.index[target.node] {
        loose = target.side == .output ? self.nodes[t].outputPoint(target.index) : self.nodes[t].inputPoint(target.index)
        looseFrame = NodeWireFrame(origin: self.nodes[t].position, size: self.nodes[t].size)
      }
      let fixedFrame = NodeWireFrame(origin: self.nodes[i].position, size: self.nodes[i].size)
      // Routed as it will be once dropped; a loose end goes round nothing.
      let route = from.side == .output
        ? NodeWireRouter.route(from: fixed, to: loose, style: self.wireStyle, sourceFrame: looseFrame.map { _ in fixedFrame },
                               targetFrame: looseFrame)
        : NodeWireRouter.route(from: loose, to: fixed, style: self.wireStyle, sourceFrame: looseFrame,
                               targetFrame: looseFrame.map { _ in fixedFrame })
      route.draw(
        scale: zoom, offset: shift, width: base * zoom, color: float4.hue(socket.hue, alpha: opacity),
        dash: SIMD2(6, 4) * s, in: renderer
      )
    case .marquee(let from, let to) where self.dragged:
      let a = place(simd_min(from, to))
      let extent = simd_max(simd_abs(to - from) * zoom, float2(repeating: 1))
      renderer.draw(roundedRect: a, size: extent, radii: .zero, color: float4.accent.withAlpha(0.12 * opacity))
      renderer.draw(
        roundedRect: a, size: extent, radii: .zero, color: float4.accent.withAlpha(opacity), strokeWidth: 1 * s
      )
    default: break
    }

    if let link = self.hoveredLink, self.gesture == .none || !self.dragged {
      self.drawHoverLabel(link, renderer, origin: origin, scale: s, opacity: opacity)
    }

    if self.showsMinimap {
      let frozen: NodeGraphMinimap? = if case .minimap(let map) = self.gesture { map } else { nil }
      if let map = frozen ?? self.minimap() {
        self.drawMinimap(map, renderer, origin: origin, scale: s, opacity: opacity)
      }
    }
  }

  /// The minimap: a floating glass panel; the groups in their hue at 18%, the cards at 70% (the
  /// selected ones whole, with an accent edge), and the part in view in the selection colour with
  /// an accent edge.
  private func drawMinimap(_ map: NodeGraphMinimap, _ renderer: Graphics2D, origin: float2, scale s: Float, opacity: Float) {
    let at = origin + map.origin * s
    let size = NodeGraphMinimap.size * s
    let radius = renderer.theme.radii.lg * s
    let material = renderer.theme[.floatingPanel]
    self.drawPanelShadow(renderer, at: at, size: size, radius: radius, scale: s, opacity: opacity)
    renderer.draw(
      glass: at, size: size, radii: float4(repeating: radius), material: material,
      sigma: max(material.blurRadius, 0) * ShadowState.sigmaPerRadius * s, opacity: opacity
    )
    renderer.draw(
      roundedRect: at, size: size, radii: float4(repeating: radius), color: float4.border.withAlpha(opacity),
      strokeWidth: 0.5 * s
    )
    @inline(__always) func rect(_ low: float2, _ high: float2) -> (float2, float2) {
      (origin + map.toView(low) * s, simd_max((high - low) * map.scale * s, float2(repeating: 1)))
    }
    for group in self.groups {
      let (p, extent) = rect(group.position, group.position + group.size)
      renderer.draw(roundedRect: p, size: extent, radii: float4(repeating: 2 * s), color: float4.hue(group.hue, alpha: 0.18 * opacity))
    }
    for node in self.nodes {
      let (p, extent) = rect(node.position, node.position + node.size)
      let selected = self.selection.nodes.contains(node.id)
      renderer.draw(
        roundedRect: p, size: extent, radii: float4(repeating: 1.5 * s),
        color: float4.hue(node.content.hue, alpha: (selected ? 1 : 0.7) * opacity)
      )
      if selected {
        renderer.draw(
          roundedRect: p - 1 * s, size: extent + 2 * s, radii: float4(repeating: 2 * s),
          color: float4.accent.withAlpha(opacity), strokeWidth: 1 * s
        )
      }
    }
    let (v, extent) = rect(self.viewport.toGraph(.zero), self.viewport.toGraph(self.hitSize))
    renderer.draw(roundedRect: v, size: extent, radii: float4(repeating: 3 * s), color: float4.selection.withAlpha(opacity))
    renderer.draw(
      roundedRect: v, size: extent, radii: float4(repeating: 3 * s), color: float4.accent.withAlpha(opacity),
      strokeWidth: 1 * s
    )
  }

  /// The floating panel's shadow under the minimap, as stacked copies that grow and fade.
  private func drawPanelShadow(
    _ renderer: Graphics2D, at origin: float2, size: float2, radius: Float, scale s: Float, opacity: Float
  ) {
    let shadow = renderer.theme.shadows.popover
    let layers = 6
    for i in 0 ..< layers {
      let grow = shadow.radius * Float(i + 1) / Float(layers) * s
      renderer.draw(
        roundedRect: origin + float2(shadow.x, shadow.y) * s - grow, size: size + grow * 2,
        radii: float4(repeating: radius + grow), color: shadow.color.withAlpha(opacity * 0.5 / Float(layers))
      )
    }
  }

  /// The groups, under the wires: a body of the hue at 10%, a 28-point title bar at 30% (or, when it
  /// would be under 16 view points, the title in a capsule above the frame), an edge at 55% (the
  /// accent while selected), and the resize grip in the bottom-right corner.
  private func drawGroups(
    _ renderer: Graphics2D, place: (float2) -> float2, zoom: Float, s: Float, opacity: Float, low: float2, high: float2
  ) {
    guard !self.groups.isEmpty else { return }
    let viewZoom = self.viewport.zoom
    let floats = NodeGraphGroup.barHeight * viewZoom < 16
    for group in self.groups {
      var position = group.position
      var size = group.size
      switch self.gesture {
      case .moveGroup(let id, _, _, let last, _) where id == group.id: position = last
      case .resizeGroup(let id, _, _, let last) where id == group.id: size = last
      default:
        if let held = self.heldGroup, held.id == group.id {
          position = held.position
          size = held.size
        }
      }
      let above: Float = floats ? 28 / viewZoom : 0
      guard position.x + size.x >= low.x, position.y + size.y >= low.y, position.x <= high.x,
            position.y - above <= high.y else { continue }
      let o = place(position)
      let extent = size * zoom
      let r = 8 * zoom
      let radii = float4(repeating: r)
      renderer.draw(roundedRect: o, size: extent, radii: radii, color: float4.hue(group.hue, alpha: 0.10 * opacity))
      let title = self.titleLayout(group)
      let label = renderer.resolve(.label).withAlpha(opacity)
      if !floats {
        let bar = NodeGraphGroup.barHeight * zoom
        renderer.draw(
          roundedRect: o, size: float2(extent.x, bar), radii: float4(0, r, 0, r),
          color: float4.hue(group.hue, alpha: 0.30 * opacity)
        )
        // max(10, 14 × zoom) view points, as AIStudio's; cut short rather than past the bar.
        let inset = 10 * zoom
        if title.size.y > 0, extent.x > inset * 2 {
          let scale = min(max(10, 14 * viewZoom) * s / title.size.y, (extent.x - inset * 2) / max(title.size.x, 1))
          renderer.draw(
            textLayout: title, at: float2(o.x + inset, o.y + (bar - title.size.y * scale) * 0.5), color: label,
            scale: scale
          )
        }
      } else if title.size.y > 0 {
        // The capsule: 12-point text, 8 by 2 points round it, its bottom 2 points above the frame.
        let scale = 12 * s / title.size.y
        let text = title.size * scale
        let pill = text + float2(16, 4) * s
        let at = float2(o.x, o.y - 2 * s - pill.y)
        renderer.draw(
          roundedRect: at, size: pill, radii: float4(repeating: pill.y * 0.5),
          color: float4.hue(group.hue, alpha: 0.45 * opacity)
        )
        renderer.draw(textLayout: title, at: at + float2(8, 2) * s, color: label, scale: scale)
      }
      let selected = self.selection.group == group.id
      renderer.draw(
        roundedRect: o, size: extent, radii: radii,
        color: selected ? float4.accent.withAlpha(opacity) : float4.hue(group.hue, alpha: 0.55 * opacity),
        strokeWidth: (selected ? 2 : 1) * s
      )
      // The grip: three diagonal strokes in the 18-point corner.
      let corner = o + extent - 4 * s
      for k in [Float(4), 8, 12] {
        renderer.draw(
          stroke: corner - float2(k, 0) * s, to: corner - float2(0, k) * s, width: 1.2 * s,
          color: float4.hue(group.hue, alpha: 0.8 * opacity)
        )
      }
    }
  }

  /// The dot grid: a dot every `grid` points (doubled while closer than 12 view points), in the
  /// tertiary label at 55%.
  private func drawGrid(_ renderer: Graphics2D, origin: float2, scale s: Float, opacity: Float) {
    guard self.grid > 0 else { return }
    var spacing = self.grid * self.viewport.zoom
    while spacing < 12 { spacing *= 2 }
    let color = float4.tertiaryLabel.withAlpha(0.55 * opacity)
    let diameter: Float = 1.6 * s
    let radii = float4(repeating: diameter * 0.5)
    // The first dot on each axis: the viewport's offset, wrapped into the view.
    let first = self.viewport.offset - (self.viewport.offset / spacing).rounded(.down) * spacing
    var y = first.y
    while y < self.hitSize.y {
      var x = first.x
      while x < self.hitSize.x {
        renderer.draw(
          roundedRect: origin + float2(x, y) * s - diameter * 0.5, size: float2(repeating: diameter), radii: radii,
          color: color
        )
        x += spacing
      }
      y += spacing
    }
  }

  /// Clips what is drawn next to the graph's rect within the clip already set, and returns the
  /// clip to put back.
  private func clip(_ g: Graphics2D, origin: float2, size: float2) -> Int32 {
    let outer = g.currentClipIndex
    let lo = origin + g.size * 0.5
    let hi = lo + size
    if let b = g.currentClipBounds {
      let low = simd_max(lo, float2(b.x, b.y))
      g.setClip(min: low, max: simd_max(simd_min(hi, float2(b.z, b.w)), low))
    } else {
      g.setClip(min: lo, max: hi)
    }
    return outer
  }

  // MARK: Automation

  /// Each card in view as a `GraphNode` (label its title, value its id), and each of its sockets
  /// as a `GraphSocket` (label `title.socket`), in window points.
  public func automationItems() -> [AutomationItem] {
    guard self.mounted, self.hitSize.min() > 0 else { return [] }
    let low = self.hitPosition
    let high = self.hitPosition + self.hitSize
    let zoom = self.viewport.zoom
    var items: [AutomationItem] = []
    func clipped(_ a: float2, _ b: float2) -> float4? {
      let lo = simd_max(a, low)
      let hi = simd_min(b, high)
      guard hi.x > lo.x, hi.y > lo.y else { return nil }
      return float4(lo.x, lo.y, hi.x - lo.x, hi.y - lo.y)
    }
    // A group is found by its title bar (or the title floating above it), what a click selects and a
    // drag moves; its corner is `title resize`.
    let floats = NodeGraphGroup.barHeight * zoom < 16
    for group in self.groups {
      let a = self.hitPosition + self.viewport.toView(group.position)
      let extent = group.size * zoom
      let bar = floats ? (a - float2(0, 28), a + float2(extent.x, 0)) : (a, a + float2(extent.x, NodeGraphGroup.barHeight * zoom))
      let key = "graph:\(self.label):group:\(group.id)"
      if let bounds = clipped(bar.0, bar.1) {
        items.append(AutomationItem(
          key: key, type: "GraphGroup", label: group.title, value: .string(group.id), bounds: bounds, visible: true,
          enabled: true, selected: self.selection.group == group.id, focused: false, depth: 0, parent: nil,
          actions: ["click", "drag"]
        ))
      }
      if let bounds = clipped(a + extent - 18, a + extent) {
        items.append(AutomationItem(
          key: "\(key).resize", type: "GraphGroupResize", label: "\(group.title) resize", value: .string(group.id),
          bounds: bounds, visible: true, enabled: true, selected: nil, focused: false, depth: 1, parent: key,
          actions: ["drag"]
        ))
      }
    }
    for node in self.nodes {
      let a = self.hitPosition + self.viewport.toView(node.position)
      guard let bounds = clipped(a, a + node.size * zoom) else { continue }
      let key = "graph:\(self.label):\(node.id)"
      items.append(AutomationItem(
        key: key, type: "GraphNode", label: node.content.title, value: .string(node.id), bounds: bounds,
        visible: true, enabled: true, selected: self.selection.nodes.contains(node.id), focused: false, depth: 0,
        parent: nil, actions: ["click", "drag"]
      ))
      // The chevron, while cards show their headers: "Collapse Title", or "Expand Title".
      if zoom >= self.summaryZoom, let chevron = NodeCardMetrics.chevron(of: node.content),
         let box = clipped(a + chevron.min * zoom, a + chevron.max * zoom) {
        let collapsed = node.content.isCollapsed
        items.append(AutomationItem(
          key: "\(key).chevron", type: "GraphNodeToggle", label: "\(collapsed ? "Expand" : "Collapse") \(node.content.title)",
          value: .string(collapsed ? "collapsed" : "expanded"), bounds: box, visible: true, enabled: true,
          selected: nil, focused: false, depth: 1, parent: key, actions: ["click"]
        ))
      }
      // A collapsed card's dots stand for all its sockets: none is offered alone.
      guard !node.content.isCollapsed else { continue }
      let half = max(NodeCardMetrics.socketRadius * zoom, 3)
      for (side, sockets) in [(NodeGraphPort.Side.input, node.content.inputs), (.output, node.content.outputs)] {
        for (i, socket) in sockets.enumerated() {
          let centre = self.hitPosition
            + self.viewport.toView(side == .input ? node.inputPoint(i) : node.outputPoint(i))
          guard let box = clipped(centre - half, centre + half) else { continue }
          items.append(AutomationItem(
            key: "\(key).\(side.rawValue)\(i)", type: "GraphSocket", label: "\(node.content.title).\(socket.name)",
            value: .string(side.rawValue), bounds: box, visible: true, enabled: true, selected: nil, focused: false,
            depth: 1, parent: key, actions: ["drag"]
          ))
        }
      }
    }
    if self.showsMinimap, let map = self.minimap() {
      let a = self.hitPosition + map.origin
      items.append(AutomationItem(
        key: "graph:\(self.label):minimap", type: "GraphMinimap", label: "Minimap", value: .string(self.label),
        bounds: float4(a.x, a.y, NodeGraphMinimap.size.x, NodeGraphMinimap.size.y), visible: true, enabled: true,
        selected: nil, focused: false, depth: 0, parent: nil, actions: ["click", "drag"]
      ))
    }
    return items
  }
}
