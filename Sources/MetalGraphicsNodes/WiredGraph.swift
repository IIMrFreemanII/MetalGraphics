import Foundation
import simd

/// A socket of a node, written as two words.
public struct WiredPort: Codable, Hashable, Sendable {
  public var node, socket: String
  public init(_ node: String, _ socket: String) {
    self.node = node
    self.socket = socket
  }

  public init(from decoder: Decoder) throws {
    var words = try decoder.unkeyedContainer()
    node = try words.decode(String.self)
    socket = try words.decode(String.self)
    guard words.isAtEnd else { throw WiredError("A wire ends at a node and a socket, not at more.") }
  }

  public func encode(to encoder: Encoder) throws {
    var words = encoder.unkeyedContainer()
    try words.encode(node)
    try words.encode(socket)
  }
}

public struct WiredLink: Codable, Hashable, Sendable {
  public var from, to: WiredPort
  public init(_ from: WiredPort, _ to: WiredPort) {
    self.from = from
    self.to = to
  }
}

public struct WiredNode<Kind: WiredKind>: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let kind: Kind
  /// Only what differs from the default.
  public internal(set) var settings: [String: WiredValue]
  /// What a person calls it. Nil is the title of its kind.
  public var name: String?
  /// Left out: what comes in goes on as it is.
  public var isOff: Bool
  public var position: SIMD2<Float>

  public init(id: String, kind: Kind, settings: [String: WiredValue] = [:], name: String? = nil, isOff: Bool = false, position: SIMD2<Float> = .zero) {
    self.id = id
    self.kind = kind
    self.settings = settings.filter { name, value in kind.definition.settings.first { $0.name == name }?.standard != value }
    self.name = name
    self.isOff = isOff
    self.position = position
  }

  /// The value of a setting, or its default. The name must be one of the kind's.
  public func value(_ setting: String) -> WiredValue {
    guard let value = settings[setting] ?? kind.definition.settings.first(where: { $0.name == setting })?.standard else {
      preconditionFailure("\(kind.definition.title) has no setting \(setting)")
    }
    return value
  }

  private enum Key: String, CodingKey { case id, kind, settings, name, off, position }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    id = try values.decode(String.self, forKey: .id)
    let word = try values.decode(String.self, forKey: .kind)
    guard let kind = Kind(rawValue: word) else { throw WiredError("There is no node kind \"\(word)\".") }
    self.kind = kind
    let given = try values.decodeIfPresent([String: WiredValue].self, forKey: .settings) ?? [:]
    // What is the default is not kept, so that equal graphs are equal.
    settings = try given.filter { try kind.definition.setting($0.key).standard != $0.value }
    name = Kind.canSwitchOff ? try values.decodeIfPresent(String.self, forKey: .name) : nil
    isOff = Kind.canSwitchOff ? try values.decodeIfPresent(Bool.self, forKey: .off) ?? false : false
    position = try values.decodeIfPresent(SIMD2<Float>.self, forKey: .position) ?? .zero
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(id, forKey: .id)
    try values.encode(kind.rawValue, forKey: .kind)
    if !settings.isEmpty { try values.encode(settings, forKey: .settings) }
    try values.encodeIfPresent(name, forKey: .name)
    if isOff { try values.encode(true, forKey: .off) }
    if position != .zero { try values.encode(position, forKey: .position) }
  }
}

/// Nodes, and the wires from what one gives to what another takes.
public struct WiredGraph<Kind: WiredKind>: Codable, Equatable, Sendable {
  public static var version: Int { 1 }
  public private(set) var nodes: [WiredNode<Kind>]
  public private(set) var wires: [WiredLink]

  /// Checks nothing; `validate()` does.
  public init(nodes: [WiredNode<Kind>] = [], wires: [WiredLink] = []) {
    self.nodes = nodes
    self.wires = wires
  }

  public func node(_ id: String) -> WiredNode<Kind>? { nodes.first { $0.id == id } }

  /// Where the wire into this input comes from. The first, when it takes several.
  public func source(of node: String, _ input: String) -> WiredPort? { wires.first { $0.to == WiredPort(node, input) }?.from }

  /// Adds a node with the defaults of its kind; the id is the kind's raw value, then "wind2", "wind3"… when taken. Returns the id.
  @discardableResult public mutating func add(_ kind: Kind, at position: SIMD2<Float> = .zero) throws -> String {
    guard nodes.count < Kind.mostNodes else { throw Self.tooMany }
    if Kind.single.contains(kind), nodes.contains(where: { $0.kind == kind }) { throw Self.onlyOne(kind) }
    if Kind.oneOf.contains(kind), nodes.contains(where: { Kind.oneOf.contains($0.kind) }) { throw Self.oneOfThem }
    var id = kind.rawValue
    var count = 1
    while node(id) != nil {
      count += 1
      id = "\(kind.rawValue)\(count)"
    }
    nodes.append(WiredNode(id: id, kind: kind, position: position))
    return id
  }

  /// Takes the node away, and its wires with it.
  public mutating func remove(_ id: String) throws {
    nodes.remove(at: try index(id))
    wires.removeAll { $0.from.node == id || $0.to.node == id }
  }

  /// Throws unless the wire fits. A full input is not replaced.
  public mutating func connect(_ from: WiredPort, _ to: WiredPort) throws {
    let wire = WiredLink(from, to)
    try check(wire, beside: wires)
    var next = self
    next.wires.append(wire)
    _ = try next.order()
    self = next
  }

  public mutating func disconnect(_ from: WiredPort, _ to: WiredPort) throws {
    guard let index = wires.firstIndex(of: WiredLink(from, to)) else {
      throw WiredError("There is no wire from \"\(from.node)\" to \"\(to.node)\".")
    }
    wires.remove(at: index)
  }

  /// Turns a setting, if its kind allows the value.
  public mutating func set(_ id: String, _ setting: String, _ value: WiredValue) throws {
    let index = try index(id)
    let known = try nodes[index].kind.definition.setting(setting)
    try known.check(value)
    nodes[index].settings[setting] = value == known.standard ? nil : value
  }

  public mutating func move(_ id: String, to position: SIMD2<Float>) throws { nodes[try index(id)].position = position }
  public mutating func turn(_ id: String, on: Bool) throws {
    try checkSwitches()
    nodes[try index(id)].isOff = !on
  }
  /// Nil or nothing but spaces gives back the title of its kind.
  public mutating func rename(_ id: String, _ name: String?) throws {
    try checkSwitches()
    let index = try index(id)
    let text = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard text.utf8.count <= 80 else { throw WiredError("A name has up to 80 letters.") }
    nodes[index].name = text.isEmpty ? nil : text
  }

  /// The node's value of a setting, or its default.
  public func value(_ id: String, _ setting: String) throws -> WiredValue {
    let node = nodes[try index(id)]
    return try node.settings[setting] ?? node.kind.definition.setting(setting).standard
  }

  /// Every node after those it takes from. Among nodes that may come in any order, as they stand in `nodes`.
  public func order() throws -> [WiredNode<Kind>] {
    var waiting = nodes
    var ordered: [WiredNode<Kind>] = []
    while !waiting.isEmpty {
      let ids = Set(waiting.map(\.id))
      guard let next = waiting.firstIndex(where: { node in !wires.contains { $0.to.node == node.id && ids.contains($0.from.node) } }) else {
        throw WiredError("The wires go in a circle.")
      }
      ordered.append(waiting.remove(at: next))
    }
    return ordered
  }

  /// Throws the first thing that is wrong with the graph.
  public func validate() throws {
    guard nodes.count <= Kind.mostNodes else { throw Self.tooMany }
    var ids: Set<String> = []
    for node in nodes {
      guard !node.id.isEmpty else { throw WiredError("A node needs an id.") }
      guard ids.insert(node.id).inserted else { throw WiredError("Two nodes are called \"\(node.id)\".") }
      for (name, value) in node.settings.sorted(by: { $0.key < $1.key }) { try node.kind.definition.setting(name).check(value) }
    }
    for (index, wire) in wires.enumerated() { try check(wire, beside: Array(wires[..<index])) }
    _ = try order()
    if !nodes.isEmpty {
      for kind in Kind.allCases where Kind.single.contains(kind) && nodes.count(where: { $0.kind == kind }) != 1 { throw Self.onlyOne(kind) }
      if !Kind.oneOf.isEmpty, nodes.count(where: { Kind.oneOf.contains($0.kind) }) != 1 { throw Self.oneOfThem }
    }
  }

  private enum Key: String, CodingKey { case version, nodes, wires }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    guard try values.decodeIfPresent(Int.self, forKey: .version) ?? 1 <= Self.version else { throw WiredError("\(Kind.whole) made by a newer version cannot be read.") }
    nodes = try values.decode([WiredNode<Kind>].self, forKey: .nodes)
    wires = try values.decode([WiredLink].self, forKey: .wires)
    try validate()
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(Self.version, forKey: .version)
    try values.encode(nodes, forKey: .nodes)
    try values.encode(wires, forKey: .wires)
  }

  private func index(_ id: String) throws -> Int {
    guard let index = nodes.firstIndex(where: { $0.id == id }) else { throw WiredError("There is no node \"\(id)\".") }
    return index
  }

  private func checkSwitches() throws {
    guard Kind.canSwitchOff else { throw WiredError("\(Kind.whole) has no nodes that can be named or switched off.") }
  }

  private static var tooMany: WiredError { WiredError("\(Kind.whole) has at most \(Kind.mostNodes) nodes.") }
  private static var oneOfThem: WiredError {
    let titles = Kind.allCases.filter(Kind.oneOf.contains).map(\.definition.title)
    return WiredError("\(Kind.whole) has one \(titles.dropLast().joined(separator: ", ")) or \(titles.last ?? "") node.")
  }
  private static func onlyOne(_ kind: Kind) -> WiredError { WiredError("\(Kind.whole) has one \(kind.definition.title) node.") }

  /// Whether the wire may join the others; circles are `order()`'s to find.
  private func check(_ wire: WiredLink, beside others: [WiredLink]) throws {
    let from = nodes[try index(wire.from.node)].kind.definition
    let to = nodes[try index(wire.to.node)].kind.definition
    guard let output = from.outputs.first(where: { $0.name == wire.from.socket }) else {
      throw WiredError("\"\(from.title)\" gives no \"\(wire.from.socket)\".")
    }
    guard let input = to.inputs.first(where: { $0.name == wire.to.socket }) else {
      throw WiredError("\"\(to.title)\" takes no \"\(wire.to.socket)\".")
    }
    guard output.cargo == input.cargo else {
      let one = { (cargo: Kind.Cargo) in cargo.rawValue.hasSuffix("s") ? cargo.rawValue : "a \(cargo.rawValue)" }
      throw WiredError("\"\(input.label)\" of \"\(to.title)\" takes \(one(input.cargo)), not \(one(output.cargo)).")
    }
    guard !others.contains(wire) else { throw WiredError("\"\(from.title)\" already leads to \"\(input.label)\" of \"\(to.title)\".") }
    guard input.many || !others.contains(where: { $0.to == wire.to }) else {
      throw WiredError("\"\(input.label)\" of \"\(to.title)\" already has a wire.")
    }
  }
}
