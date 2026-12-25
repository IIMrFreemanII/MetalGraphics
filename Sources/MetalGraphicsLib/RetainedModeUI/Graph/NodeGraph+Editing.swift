import simd

// The parts of a `NodeGraph` that open something over it: the menu a right click opens, a card's
// widgets edited in place (a toggle, a field laid over the value, a menu of values), a note's
// words edited in place, and the hovered wire's label.

extension NodeGraph {
  // MARK: Hidden wires

  /// Whether `link` leaves an output of a hidden type and touches nothing selected.
  func isHidden(_ link: NodeGraphLink) -> Bool {
    guard !self.hiddenWireTypes.isEmpty, link != self.selection.link,
          !self.selection.nodes.contains(link.fromNode), !self.selection.nodes.contains(link.toNode),
          let type = NodeGraphGeometry.socket(link.source, in: self.nodes, index: self.nodeIndex)?.type
    else { return false }
    return self.hiddenWireTypes.contains(type)
  }

  /// The wire drawn within reach of graph point `g`: hidden ones are not there to hit.
  func link(near g: SIMD2<Float>) -> NodeGraphLink? {
    let links = self.hiddenWireTypes.isEmpty ? self.links : self.links.filter { !self.isHidden($0) }
    return NodeGraphGeometry.link(
      near: g, links: links, nodes: self.nodes, index: self.nodeIndex,
      tolerance: NodeGraphGeometry.wireGrab / self.viewport.zoom, style: self.wireStyle
    )
  }

  // MARK: Widgets

  /// The editable widget under graph point `g`: a toggle's whole row, a field's or a menu's well.
  func widget(at g: SIMD2<Float>) -> (node: Int, widget: Int)? {
    guard let i = NodeGraphGeometry.node(at: g, in: self.nodes) else { return nil }
    let node = self.nodes[i]
    guard node.content.kind == .card, !node.content.isCollapsed else { return nil }
    let local = g - node.position
    for (w, widget) in node.content.widgets.enumerated() where widget.isEditable {
      guard let row = NodeCardMetrics.widgetRow(w, of: node.content), local.y >= row.top,
            local.y < row.top + row.height else { continue }
      if case .toggle = widget.control { return (i, w) }
      let width = self.cardLayout(node.id)?.wellWidth(w) ?? 0
      guard let well = NodeCardMetrics.wellFrame(w, width: width, of: node.content) else { return nil }
      // A little round the well, so a click on its edge still takes it.
      if local.x >= well.min.x - 4, local.x <= well.max.x + 4 { return (i, w) }
      return nil
    }
    return nil
  }

  /// What a click on widget `index` of `node` does: flips a toggle, opens a field or a menu.
  func editWidget(node id: String, index: Int) {
    guard let node = self.nodes.first(where: { $0.id == id }), node.content.widgets.indices.contains(index) else { return }
    let widget = node.content.widgets[index]
    switch widget.control {
    case .none: break
    case .toggle(let on): self.onEdit?(.setValue(node: id, key: widget.key, value: on ? "false" : "true"))
    case .field: self.beginEditing(node: id, key: widget.key)
    case .menu(let options): self.openValueMenu(node: node, index: index, options: options)
    }
  }

  /// Sets widget `key` of `node` (or a note's words, `NodeGraphEdit.noteKey`) as an edit on the
  /// card does: one `.setValue`. False when there is no such widget, or it would not change.
  @discardableResult public func setValue(node id: String, key: String, value: String) -> Bool {
    guard let node = self.nodes.first(where: { $0.id == id }) else { return false }
    let current: String
    if node.content.kind == .note, key == NodeGraphEdit.noteKey {
      current = node.content.text
    } else if let widget = node.content.widgets.first(where: { $0.key == key }) {
      current = widget.value
    } else {
      return false
    }
    guard current != value else { return false }
    self.onEdit?(.setValue(node: id, key: key, value: value))
    return true
  }

  /// A rect of a card, card points, in window points as it is drawn now.
  private func anchor(_ node: NodeGraphNode, _ rect: (min: SIMD2<Float>, max: SIMD2<Float>)) -> NodeGraphAnchor {
    let zoom = self.viewport.zoom
    return NodeGraphAnchor(
      self, at: self.hitPosition + self.viewport.toView(node.position + rect.min), size: (rect.max - rect.min) * zoom
    )
  }

  private func openValueMenu(node: NodeGraphNode, index: Int, options: [String]) {
    let widget = node.content.widgets[index]
    let width = self.cardLayout(node.id)?.wellWidth(index) ?? 0
    guard let context = self.context, !options.isEmpty,
          let well = NodeCardMetrics.wellFrame(index, width: width, of: node.content) else { return }
    let id = node.id
    let items: [UIElement] = options.map { option in
      MenuItem(option, checked: option == widget.value) { [weak self] in
        _ = self?.setValue(node: id, key: widget.key, value: option)
      }
    }
    self.present(menu: items, anchor: self.anchor(node, well), alignment: .trailing, context)
  }

  // MARK: Editing in place

  /// Opens a field over widget `key` of `node`, or an editor over a note's body for
  /// `NodeGraphEdit.noteKey`, with the keyboard in it: Return (a field) or a click outside keeps
  /// what was typed as one `.setValue`; Escape gives it up. False when there is nothing to edit
  /// there, or the cards are zoomed out past their rows.
  @discardableResult public func beginEditing(node id: String, key: String) -> Bool {
    guard let context = self.context, self.viewport.zoom >= self.summaryZoom,
          let node = self.nodes.first(where: { $0.id == id }) else { return false }
    self.editor?.end(commit: true, context)
    let zoom = self.viewport.zoom
    let editor: NodeGraphInlineEditor
    let content: UIElement
    let anchor: NodeGraphAnchor
    var chrome = false
    if node.content.kind == .note, key == NodeGraphEdit.noteKey, let body = NodeCardMetrics.noteBody(of: node.content) {
      editor = NodeGraphInlineEditor(self, node: id, key: key, text: node.content.text)
      anchor = self.anchor(node, body)
      let text = TextEditor(text: Binding(get: { [weak editor] in editor?.text ?? "" }, set: { [weak editor] in editor?.text = $0 }))
        .lineWrapping(.soft)
      editor.focus = { [weak text] in text?.focus() }
      content = text.frame(width: max(anchor.hitSize.x, 200), height: max(anchor.hitSize.y, 110))
      chrome = true
    } else if let w = node.content.widgets.firstIndex(where: { $0.key == key }), node.content.widgets[w].isEditable,
              case .field = node.content.widgets[w].control {
      let widget = node.content.widgets[w]
      let width = self.cardLayout(id)?.wellWidth(w) ?? NodeCardMetrics.width * 0.5
      guard let well = NodeCardMetrics.wellFrame(w, width: width, of: node.content) else { return false }
      editor = NodeGraphInlineEditor(self, node: id, key: key, text: widget.value)
      anchor = self.anchor(node, well)
      let field = TextField("", text: Binding(get: { [weak editor] in editor?.text ?? "" }, set: { [weak editor] in editor?.text = $0 }))
      field.onSubmit = { [weak editor, weak context] in editor?.end(commit: true, context) }
      editor.focus = { [weak field, weak context] in
        guard let field, let context else { return }
        field.setFocused(true, context)
      }
      content = field.frame(width: max(anchor.hitSize.x, 90 * min(zoom, 1)))
    } else {
      return false
    }
    // Escape gives the edit up; it reaches here after the field or editor lets it go.
    let keys = KeyPressElement(keys: [.escape], phases: [.down], action: nil) { content }
    keys.action = { [weak editor, weak context] _ in
      editor?.end(commit: false, context)
      return .handled
    }
    self.editor = editor
    // A popover holds its anchor weakly: the editor keeps it.
    editor.anchor = anchor
    editor.handle = context.presentPopover(
      keys, anchor: anchor, parent: self, material: .popover, attachment: .over, chrome: chrome
    ) { [weak editor] in
      // Gone by a click outside, a scroll, or the graph going away: what was typed is kept.
      editor?.end(commit: true, nil)
    }
    context.afterLayout { [weak editor] in editor?.focus?() }
    return true
  }

  // MARK: The menu

  /// What a right click at graph point `g` is on: a card, a wire, a group's title, or the canvas.
  func menuTarget(at g: SIMD2<Float>) -> NodeGraphMenuTarget {
    if let i = NodeGraphGeometry.node(at: g, in: self.nodes) { return .node(self.nodes[i].id) }
    if let link = self.link(near: g) { return .link(link) }
    if let (i, _) = NodeGraphGeometry.groupHandle(at: g, in: self.groups, zoom: self.viewport.zoom) {
      return .group(self.groups[i].id)
    }
    return .canvas
  }

  /// Opens the menu for `target` at view point `view` (the graph's top-left corner), selecting
  /// what it is on as a right click does: a card not selected becomes the selection, a wire or a
  /// group is selected. False when there is no `menu` or it has no items for it.
  @discardableResult public func openMenu(for target: NodeGraphMenuTarget, at view: SIMD2<Float>) -> Bool {
    guard let context = self.context, let menu = self.menu else { return false }
    switch target {
    case .canvas: break
    case .node(let id):
      if !self.selection.nodes.contains(id) { self.select(NodeGraphSelection(nodes: [id])) }
    case .link(let link): self.select(NodeGraphSelection(link: link))
    case .group(let id): self.select(NodeGraphSelection(group: id))
    }
    let items = menu(target, self.viewport.toGraph(view))
    guard !items.isEmpty else { return false }
    let anchor = NodeGraphAnchor(self, at: self.hitPosition + view, size: SIMD2(1, 1))
    self.present(menu: items, anchor: anchor, alignment: .leading, context)
    return true
  }

  private func present(menu items: [UIElement], anchor: NodeGraphAnchor, alignment: HorizontalAlignment, _ context: UIContext) {
    if let open = self.openMenuHandle { context.dismissPopover(open, animated: false) }
    let list = MenuList(items)
    list.onChoose = { [weak self] in
      guard let self, let open = self.openMenuHandle, let context = self.context else { return }
      context.dismissPopover(open, animated: true)
    }
    list.startSearch()
    self.openMenuHandle = context.presentPopover(list, anchor: anchor, parent: self, alignment: alignment) { [weak self, anchor] in
      _ = anchor
      self?.openMenuHandle = nil
    }
  }

  /// A right click: the menu for what is under the pointer, when there is a `menu`.
  package func beginSecondaryDrag(at point: SIMD2<Float>) -> Bool {
    guard self.menu != nil, self.gesture == .none else { return false }
    let view = point - self.hitPosition
    if self.showsMinimap, let map = self.minimap(), map.contains(view) { return false }
    return self.openMenu(for: self.menuTarget(at: self.viewport.toGraph(view)), at: view)
  }

  // MARK: The hovered wire's label

  /// `link`'s label, shaped once while it is the hovered wire.
  func hoverLabelLayout(_ link: NodeGraphLink) -> (type: TextLayout?, text: TextLayout, hue: ThemeHue)? {
    if let cached = self.hoverLabel, cached.link == link { return (cached.type, cached.text, cached.hue) }
    guard let f = self.index(of: link.fromNode), let t = self.index(of: link.toNode) else { return nil }
    let from = self.nodes[f].content, to = self.nodes[t].content
    guard from.outputs.indices.contains(link.output), to.inputs.indices.contains(link.input) else { return nil }
    let socket = from.outputs[link.output]
    let font = Theme.current.typography.footnote
    func line(_ text: String, _ font: TextFont) -> TextLayout {
      layoutText(
        runs: [TextRunInput(string: text, style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: 1),
        maxSize: SIMD2(.greatestFiniteMagnitude, .greatestFiniteMagnitude), keepsFirstLine: true
      )
    }
    var bold = font
    bold.weight = .bold
    let type = socket.type.flatMap { $0 == "*" || $0.isEmpty ? nil : line($0.uppercased(), bold) }
    let text = line("\(from.title).\(socket.name) → \(to.title).\(to.inputs[link.input].name)", font)
    self.hoverLabel = (link, type, text, socket.hue)
    return (type, text, socket.hue)
  }

  private func index(of id: String) -> Int? { self.nodeIndex[id] }

  /// A capsule on the floating panel's glass by the pointer: the wire's type in its hue, bold,
  /// then `From.output → To.input`. Shaped once per wire.
  func drawHoverLabel(_ link: NodeGraphLink, _ renderer: Graphics2D, origin: SIMD2<Float>, scale s: Float, opacity: Float) {
    guard let label = self.hoverLabelLayout(link) else { return }
    let gap: Float = 6
    let typeWidth = label.type.map { $0.size.x + gap } ?? 0
    let pill = SIMD2(typeWidth + label.text.size.x + 16, max(label.text.size.y, label.type?.size.y ?? 0) + 8)
    var at = self.hoverPoint + 14
    // Kept inside the graph.
    at = simd_min(at, simd_max(self.hitSize - pill - 4, SIMD2(repeating: 4)))
    let p = origin + at * s
    let size = pill * s
    let radii = float4(repeating: size.y * 0.5)
    let material = renderer.theme[.floatingPanel]
    renderer.draw(
      glass: p, size: size, radii: radii, material: material,
      sigma: max(material.blurRadius, 0) * ShadowState.sigmaPerRadius * s, opacity: opacity
    )
    renderer.draw(roundedRect: p, size: size, radii: radii, color: float4.border.withAlpha(opacity), strokeWidth: 0.5 * s)
    var x = p.x + 8 * s
    let mid = p.y + size.y * 0.5
    if let type = label.type {
      renderer.draw(
        textLayout: type, at: SIMD2(x, mid - type.size.y * s * 0.5), color: float4.hue(label.hue, alpha: opacity), scale: s
      )
      x += (type.size.x + gap) * s
    }
    renderer.draw(
      textLayout: label.text, at: SIMD2(x, mid - label.text.size.y * s * 0.5),
      color: renderer.resolve(.label).withAlpha(opacity), scale: s
    )
  }
}

/// A rect of a `NodeGraph` a popover points at: a card's value, or where a right click was. It
/// is there as long as the graph is mounted.
final class NodeGraphAnchor: Hittable {
  private weak var graph: NodeGraph?
  let hitPosition: SIMD2<Float>
  let hitSize: SIMD2<Float>
  var isHovered = false
  var isPressed = false
  var onTap: ((Input) -> Void)? { nil }
  var onHover: ((Bool, Input) -> Void)? { nil }
  var onPress: ((Bool, Input) -> Void)? { nil }
  var onDrag: ((Input) -> Void)? { nil }
  var pointer: PointerHandlers? { nil }

  init(_ graph: NodeGraph, at position: SIMD2<Float>, size: SIMD2<Float>) {
    self.graph = graph
    self.hitPosition = position
    self.hitSize = size
  }

  var mounted: Bool { self.graph?.mounted ?? false }
  func hitTest(_ point: SIMD2<Float>) -> Bool { false }
}

/// A field or note editor open over a `NodeGraph` card: what was there, what is typed, and how
/// it ends (kept as one `.setValue`, or given up).
final class NodeGraphInlineEditor {
  private weak var graph: NodeGraph?
  let node: String
  let key: String
  let original: String
  var text: String
  var handle: PopoverHandle?
  /// What the popover points at; it holds it weakly.
  var anchor: NodeGraphAnchor?
  /// Gives the field or editor the keyboard, once it is laid out.
  var focus: (() -> Void)?
  private(set) var ended = false

  init(_ graph: NodeGraph, node: String, key: String, text: String) {
    self.graph = graph
    self.node = node
    self.key = key
    self.original = text
    self.text = text
  }

  /// Closes the editor; with `commit`, asks for what was typed when it changed.
  func end(commit: Bool, _ context: UIContext?) {
    guard !self.ended else { return }
    self.ended = true
    if let handle = self.handle, let context { context.dismissPopover(handle, animated: false) }
    guard let graph = self.graph else { return }
    if graph.editor === self { graph.editor = nil }
    if commit, self.text != self.original {
      graph.onEdit?(.setValue(node: self.node, key: self.key, value: self.text))
    }
  }
}
