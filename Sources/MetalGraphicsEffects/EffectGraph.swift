import Foundation
import simd

/// A socket of a node, written as two words.
public struct EffectPort: Codable, Hashable, Sendable {
  public var node: String
  public var socket: String
  public init(_ node: String, _ socket: String) {
    self.node = node
    self.socket = socket
  }

  public init(from decoder: Decoder) throws {
    var words = try decoder.unkeyedContainer()
    node = try words.decode(String.self)
    socket = try words.decode(String.self)
    guard words.isAtEnd else { throw EffectError("A wire ends at a node and a socket, not at more.") }
  }

  public func encode(to encoder: Encoder) throws {
    var words = encoder.unkeyedContainer()
    try words.encode(node)
    try words.encode(socket)
  }
}

public struct EffectWire: Codable, Hashable, Sendable {
  public var from, to: EffectPort
  public init(_ from: EffectPort, _ to: EffectPort) {
    self.from = from
    self.to = to
  }
}

public struct EffectNode: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let kind: EffectNodeKind
  /// Only what differs from the default.
  public internal(set) var settings: [String: EffectValue]
  public var position: SIMD2<Float>

  public init(id: String, kind: EffectNodeKind, settings: [String: EffectValue] = [:], position: SIMD2<Float> = .zero) {
    self.id = id
    self.kind = kind
    self.settings = settings
    self.position = position
  }

  private enum Key: String, CodingKey { case id, kind, settings, position }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    id = try values.decode(String.self, forKey: .id)
    let word = try values.decode(String.self, forKey: .kind)
    guard let kind = EffectNodeKind(rawValue: word) else { throw EffectError("There is no node kind \"\(word)\".") }
    self.kind = kind
    settings = try values.decodeIfPresent([String: EffectValue].self, forKey: .settings) ?? [:]
    position = try values.decodeIfPresent(SIMD2<Float>.self, forKey: .position) ?? .zero
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(id, forKey: .id)
    try values.encode(kind, forKey: .kind)
    if !settings.isEmpty { try values.encode(settings, forKey: .settings) }
    if position != .zero { try values.encode(position, forKey: .position) }
  }
}

/// Written to JSON as itself: a number, three numbers, a word, true or false.
public enum EffectValue: Codable, Equatable, Sendable {
  case number(Double), vector(SIMD3<Double>), text(String), flag(Bool)

  public init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if let flag = try? value.decode(Bool.self) {
      self = .flag(flag)
    } else if let number = try? value.decode(Double.self) {
      self = .number(number)
    } else if let text = try? value.decode(String.self) {
      self = .text(text)
    } else if let numbers = try? value.decode([Double].self), numbers.count == 3 {
      self = .vector(SIMD3(numbers[0], numbers[1], numbers[2]))
    } else {
      throw EffectError("A setting is a number, three numbers, a word, true or false.")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .number(let number): try value.encode(number)
    case .vector(let vector): try value.encode([vector.x, vector.y, vector.z])
    case .text(let text): try value.encode(text)
    case .flag(let flag): try value.encode(flag)
    }
  }
}

/// How an effect is made: nodes, and the wires from what one gives to what another takes.
public struct EffectGraph: Codable, Equatable, Sendable {
  public static let version = 1
  static let mostNodes = 64
  public private(set) var nodes: [EffectNode]
  public private(set) var wires: [EffectWire]

  /// Checks nothing; `validate()` does.
  public init(nodes: [EffectNode] = [], wires: [EffectWire] = []) {
    self.nodes = nodes
    self.wires = wires
  }

  public func node(_ id: String) -> EffectNode? { nodes.first { $0.id == id } }

  /// Adds a node with the defaults of its kind; the id is the kind's raw value, then "wind2", "wind3"… when taken. Returns the id.
  @discardableResult public mutating func add(_ kind: EffectNodeKind, at position: SIMD2<Float> = .zero) throws -> String {
    guard nodes.count < Self.mostNodes else { throw EffectError("An effect has at most \(Self.mostNodes) nodes.") }
    if kind == .air || kind == .output, nodes.contains(where: { $0.kind == kind }) { throw Self.onlyOne(kind) }
    var id = kind.rawValue
    var count = 1
    while node(id) != nil {
      count += 1
      id = "\(kind.rawValue)\(count)"
    }
    nodes.append(EffectNode(id: id, kind: kind, position: position))
    return id
  }

  /// Takes the node away, and its wires with it.
  public mutating func remove(_ id: String) throws {
    nodes.remove(at: try index(id))
    wires.removeAll { $0.from.node == id || $0.to.node == id }
  }

  /// Throws unless the wire fits. A full input is not replaced.
  public mutating func connect(_ from: EffectPort, _ to: EffectPort) throws {
    let wire = EffectWire(from, to)
    try check(wire, beside: wires)
    var next = self
    next.wires.append(wire)
    _ = try next.order()
    self = next
  }

  public mutating func disconnect(_ from: EffectPort, _ to: EffectPort) throws {
    guard let index = wires.firstIndex(of: EffectWire(from, to)) else {
      throw EffectError("There is no wire from \"\(from.node)\" to \"\(to.node)\".")
    }
    wires.remove(at: index)
  }

  /// Turns a setting, if the catalogue allows the value.
  public mutating func set(_ id: String, _ setting: String, _ value: EffectValue) throws {
    let index = try index(id)
    let known = try nodes[index].kind.definition.setting(setting)
    try known.check(value)
    nodes[index].settings[setting] = value == known.standard ? nil : value
  }

  public mutating func move(_ id: String, to position: SIMD2<Float>) throws {
    nodes[try index(id)].position = position
  }

  /// The node's value of a setting, or its default.
  public func value(_ id: String, _ setting: String) throws -> EffectValue {
    let node = nodes[try index(id)]
    let known = try node.kind.definition.setting(setting)
    return node.settings[setting] ?? known.standard
  }

  /// Every node after those it takes from. Among nodes that may come in any order, as they stand in `nodes`.
  public func order() throws -> [EffectNode] {
    var waiting = nodes
    var ordered: [EffectNode] = []
    while !waiting.isEmpty {
      let ids = Set(waiting.map(\.id))
      guard let next = waiting.firstIndex(where: { node in !wires.contains { $0.to.node == node.id && ids.contains($0.from.node) } }) else {
        throw EffectError("The wires go in a circle.")
      }
      ordered.append(waiting.remove(at: next))
    }
    return ordered
  }

  /// Throws the first thing that is wrong with the graph.
  public func validate() throws {
    guard nodes.count <= Self.mostNodes else { throw EffectError("An effect has at most \(Self.mostNodes) nodes.") }
    var ids: Set<String> = []
    for node in nodes {
      guard !node.id.isEmpty else { throw EffectError("A node needs an id.") }
      guard ids.insert(node.id).inserted else { throw EffectError("Two nodes are called \"\(node.id)\".") }
      for (name, value) in node.settings.sorted(by: { $0.key < $1.key }) {
        try node.kind.definition.setting(name).check(value)
      }
    }
    for (index, wire) in wires.enumerated() { try check(wire, beside: Array(wires[..<index])) }
    _ = try order()
    if !nodes.isEmpty {
      for kind in [EffectNodeKind.air, .output] where nodes.count(where: { $0.kind == kind }) != 1 { throw Self.onlyOne(kind) }
    }
  }

  /// The ready effect of + Add ▸ Effect ▸ Smoke.
  public static var smoke: EffectGraph {
    EffectGraph(nodes: [
      EffectNode(id: "point", kind: .point),
      EffectNode(id: "wind", kind: .wind, position: [0, 120]),
      EffectNode(id: "turbulence", kind: .turbulence, position: [0, 240]),
      EffectNode(id: "objects", kind: .objects, position: [0, 360]),
      EffectNode(id: "air", kind: .air, position: [220, 0]),
      EffectNode(id: "smokeLook", kind: .smokeLook, position: [440, 0]),
      EffectNode(id: "output", kind: .output, position: [660, 0]),
    ], wires: [
      EffectWire(.init("point", "out"), .init("air", "sources")),
      EffectWire(.init("wind", "out"), .init("air", "forces")),
      EffectWire(.init("turbulence", "out"), .init("air", "forces")),
      EffectWire(.init("objects", "out"), .init("air", "forces")),
      EffectWire(.init("air", "gas"), .init("smokeLook", "gas")),
      EffectWire(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Fire. Things near it that are marked to burn catch fire from it.
  public static var fire: EffectGraph {
    EffectGraph(nodes: [
      EffectNode(id: "burner", kind: .burner),
      EffectNode(id: "burning", kind: .burning, position: [0, 120]),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.1, 0, 0]), "gusts": .number(0.4)], position: [0, 240]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(0.5), "size": .number(0.3), "swirl": .number(2)], position: [0, 360]),
      EffectNode(id: "objects", kind: .objects, position: [0, 480]),
      EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.02), "fine": .number(0.005), "size": .vector([2.5, 2.5, 2.5]), "cooling": .number(0.1)],
                 position: [220, 0]),
      EffectNode(id: "fireLook", kind: .fireLook, position: [440, 0]),
      EffectNode(id: "embers", kind: .embers, position: [440, 120]),
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([0.35, 0.34, 0.33])], position: [440, 240]),
      EffectNode(id: "output", kind: .output, position: [660, 0]),
    ], wires: [
      EffectWire(.init("burner", "out"), .init("air", "sources")),
      EffectWire(.init("burning", "out"), .init("air", "sources")),
      EffectWire(.init("wind", "out"), .init("air", "forces")),
      EffectWire(.init("turbulence", "out"), .init("air", "forces")),
      EffectWire(.init("objects", "out"), .init("air", "forces")),
      EffectWire(.init("air", "gas"), .init("fireLook", "gas")),
      EffectWire(.init("air", "gas"), .init("embers", "gas")),
      EffectWire(.init("air", "gas"), .init("smokeLook", "gas")),
      EffectWire(.init("fireLook", "look"), .init("output", "looks")),
      EffectWire(.init("embers", "look"), .init("output", "looks")),
      EffectWire(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Campfire: a small flame that lights a pile of wood low at one side, and the wood, which burns down to coals in about a
  /// minute. The wood is the object that is given, or all that is marked to burn.
  public static func campfire(wood: UUID? = nil, lighting: SIMD3<Float>) -> EffectGraph {
    let place = SIMD3<Double>(lighting)
    return EffectGraph(nodes: [
      EffectNode(id: "burner", kind: .burner, settings: ["power": .number(6), "radius": .number(0.045), "lasts": .number(6), "offset": .vector(place)]),
      EffectNode(id: "burning", kind: .burning, settings: ["object": .text(wood?.uuidString ?? ""), "strength": .number(2), "pace": .number(25)], position: [0, 120]),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.05, 0, 0]), "gusts": .number(0.4)], position: [0, 240]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(0.6), "size": .number(0.3), "swirl": .number(2)], position: [0, 360]),
      EffectNode(id: "objects", kind: .objects, position: [0, 480]),
      EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.015), "fine": .number(0.0075), "size": .vector([1.44, 1.92, 1.44]), "cooling": .number(0.1)],
                 position: [220, 0]),
      EffectNode(id: "fireLook", kind: .fireLook, settings: ["blue": .number(0.06)], position: [440, 0]),
      EffectNode(id: "embers", kind: .embers, position: [440, 120]),
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([0.75, 0.75, 0.76]), "density": .number(0.4)], position: [440, 240]),
      EffectNode(id: "output", kind: .output, position: [660, 0]),
    ], wires: [
      EffectWire(.init("burner", "out"), .init("air", "sources")),
      EffectWire(.init("burning", "out"), .init("air", "sources")),
      EffectWire(.init("wind", "out"), .init("air", "forces")),
      EffectWire(.init("turbulence", "out"), .init("air", "forces")),
      EffectWire(.init("objects", "out"), .init("air", "forces")),
      EffectWire(.init("air", "gas"), .init("fireLook", "gas")),
      EffectWire(.init("air", "gas"), .init("embers", "gas")),
      EffectWire(.init("air", "gas"), .init("smokeLook", "gas")),
      EffectWire(.init("fireLook", "look"), .init("output", "looks")),
      EffectWire(.init("embers", "look"), .init("output", "looks")),
      EffectWire(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  private enum Key: String, CodingKey { case version, nodes, wires }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    guard try values.decode(Int.self, forKey: .version) <= Self.version else { throw EffectError("This effect was made by a newer version.") }
    nodes = try values.decode([EffectNode].self, forKey: .nodes)
    wires = try values.decode([EffectWire].self, forKey: .wires)
    try validate()
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(Self.version, forKey: .version)
    try values.encode(nodes, forKey: .nodes)
    try values.encode(wires, forKey: .wires)
  }

  private func index(_ id: String) throws -> Int {
    guard let index = nodes.firstIndex(where: { $0.id == id }) else { throw EffectError("There is no node \"\(id)\".") }
    return index
  }

  private static func onlyOne(_ kind: EffectNodeKind) -> EffectError { EffectError("An effect has one \(kind.definition.title) node.") }

  /// Whether the wire may join the others; circles are `order()`'s to find.
  private func check(_ wire: EffectWire, beside others: [EffectWire]) throws {
    let from = nodes[try index(wire.from.node)].kind.definition
    let to = nodes[try index(wire.to.node)].kind.definition
    guard let output = from.outputs.first(where: { $0.name == wire.from.socket }) else {
      throw EffectError("\"\(from.title)\" gives no \"\(wire.from.socket)\".")
    }
    guard let input = to.inputs.first(where: { $0.name == wire.to.socket }) else {
      throw EffectError("\"\(to.title)\" takes no \"\(wire.to.socket)\".")
    }
    guard output.type == input.type else {
      throw EffectError("\"\(input.label)\" of \"\(to.title)\" takes a \(input.type.rawValue), not a \(output.type.rawValue).")
    }
    guard !others.contains(wire) else { throw EffectError("\"\(from.title)\" already leads to \"\(input.label)\" of \"\(to.title)\".") }
    guard input.many || !others.contains(where: { $0.to == wire.to }) else {
      throw EffectError("\"\(input.label)\" of \"\(to.title)\" already has a wire.")
    }
  }
}
