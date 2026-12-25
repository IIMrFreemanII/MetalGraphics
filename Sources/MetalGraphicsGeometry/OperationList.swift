import MetalGraphicsNodes

/// A graph as a list: the way from Output back along the first input of every node.
extension GeometryGraph {
  /// An object's mesh, and nothing done to it yet.
  public static func list(from source: OperationKind = .object) -> GeometryGraph {
    precondition(source.isSource)
    return GeometryGraph(nodes: [GeometryNode(id: source.rawValue, kind: source), GeometryNode(id: "output", kind: .output)],
                         wires: [WiredLink(WiredPort(source.rawValue, "mesh"), WiredPort("output", "mesh"))])
  }

  /// The rows of the list, the source first, without Output. What does not lead to Output is not in it.
  public var rows: [GeometryNode] {
    var rows = [GeometryNode](), seen: Set<String> = []
    var next = nodes.first { $0.kind == .output }?.id
    while let id = next, seen.insert(id).inserted {
      if let row = node(id), row.kind != .output { rows.append(row) }
      next = source(of: id, "mesh")?.node
    }
    return rows.reversed()
  }

  /// Puts a new step after a row, or at the end. Returns its id.
  @discardableResult public mutating func insert(_ kind: OperationKind, after row: String? = nil) throws -> String {
    guard kind.isStep else {
      throw WiredError(kind.isSource ? "\"\(kind.definition.title)\" starts a list; it cannot come after something." : "\"\(kind.definition.title)\" is no step of the list.")
    }
    var next = self
    let id = try next.add(kind)
    try next.splice(id, after: row)
    self = next
    return id
  }

  /// Takes a row out and joins what was around it. What only worked for it goes with it: Groups, masks, whole lines beside this one.
  /// A node that is in no line is taken the same way.
  public mutating func take(_ row: String) throws {
    var next = self
    guard let node = next.node(row) else { throw WiredError("There is no operation \"\(row)\".") }
    guard node.kind != .output else { throw WiredError("The list needs its Output.") }
    if node.kind.isSource, wires.contains(where: { $0.from.node == row }) { throw WiredError("The list needs what it starts from; take something else in its place.") }
    if node.kind.isStep { try next.unsplice(row) }
    var beside = next.beside(row)
    try next.remove(row)
    while let id = beside.popLast() {
      guard next.node(id) != nil, !next.wires.contains(where: { $0.from.node == id }) else { continue }
      beside += next.wires.filter { $0.to.node == id }.map(\.from.node)
      try next.remove(id)
    }
    self = next
  }

  /// What is wired to a node beside the line it stands in.
  private func beside(_ id: String) -> [String] { wires.filter { $0.to.node == id && $0.to.socket != "mesh" }.map(\.from.node) }

  /// Puts a step like `row` after it, with its settings, its name and picks, masks and lines beside it of its own. Returns its id.
  @discardableResult public mutating func duplicate(_ row: String) throws -> String {
    guard let old = rows.first(where: { $0.id == row }) else { throw WiredError("There is no operation \"\(row)\" in the list.") }
    guard old.kind.isStep else { throw WiredError("\"\(old.kind.definition.title)\" starts the list; there is only one.") }
    var next = self
    func fill(_ id: String, from node: GeometryNode) throws {
      for (setting, value) in node.settings { try next.set(id, setting, value) }
      try next.rename(id, node.name)
      try next.turn(id, on: !node.isOff)
    }
    let id = try next.insert(old.kind, after: row)
    try fill(id, from: old)
    // What stands in the line itself is not made again: a double picks what the first one picks there.
    let line = Set(rows.map(\.id))
    var made = [row: id]
    func copy(_ old: String, isRow: Bool) throws {
      for wire in wires where wire.to.node == old && !(isRow && wire.to.socket == "mesh") {
        guard let node = node(wire.from.node) else { continue }
        if made[node.id] == nil, !line.contains(node.id) {
          made[node.id] = try next.add(node.kind, at: node.position)
          try fill(made[node.id]!, from: node)
          try copy(node.id, isRow: false)
        }
        try next.connect(WiredPort(made[node.id] ?? node.id, wire.from.socket), WiredPort(made[old]!, wire.to.socket))
      }
    }
    try copy(row, isRow: true)
    self = next
    return id
  }

  /// Puts a row somewhere else in the list, with its settings and its pick.
  public mutating func shift(_ row: String, after other: String) throws {
    guard let node = node(row) else { throw WiredError("There is no operation \"\(row)\".") }
    guard node.kind.isStep else { throw WiredError("\"\(node.kind.definition.title)\" cannot be moved.") }
    guard row != other else { return }
    var next = self
    try next.unsplice(row)
    try next.splice(row, after: other)
    self = next
  }

  /// Starts the list from something else. Returns the id of the new source.
  @discardableResult public mutating func start(from kind: OperationKind) throws -> String {
    guard kind.isSource else { throw WiredError("\"\(kind.definition.title)\" does not start a list.") }
    guard let old = rows.first, old.kind.isSource else { throw WiredError("The list has no start.") }
    guard old.kind != kind else { return old.id }
    var next = self
    let id = try next.add(kind, at: old.position)
    for wire in wires where wire.from.node == old.id {
      try next.disconnect(wire.from, wire.to)
      try next.connect(WiredPort(id, "mesh"), wire.to)
    }
    try next.remove(old.id)
    self = next
    return id
  }

  private mutating func splice(_ id: String, after row: String?) throws {
    let from = try row ?? rows.last?.id ?? { throw WiredError("The list has no start.") }()
    guard rows.contains(where: { $0.id == from }) else { throw WiredError("There is no operation \"\(from)\" in the list.") }
    let after = wires.filter { $0.from == WiredPort(from, "mesh") }
    for wire in after { try disconnect(wire.from, wire.to) }
    try connect(WiredPort(from, "mesh"), WiredPort(id, "mesh"))
    for wire in after { try connect(WiredPort(id, "mesh"), wire.to) }
  }

  private mutating func unsplice(_ id: String) throws {
    let from = source(of: id, "mesh"), after = wires.filter { $0.from == WiredPort(id, "mesh") }
    if let from { try disconnect(from, WiredPort(id, "mesh")) }
    for wire in after {
      try disconnect(wire.from, wire.to)
      if let from { try connect(from, wire.to) }
    }
  }
}
