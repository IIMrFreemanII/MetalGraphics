import Foundation

/// One fact about a node: `key=value`, the value at most 60 characters.
public struct AppGraphAttribute: Sendable, Hashable {
  public var key: String
  public var value: String
  public init(_ key: String, _ value: String) {
    self.key = key
    self.value = AppGraphText.clip(value, 60)
  }
}

/// An item of the running app: a scene object, a dock panel, a button, a chat turn. Its id is
/// an `mg://` URI, so a result can be passed to any tool that takes one.
public struct AppGraphNode: Sendable {
  public let id: String
  /// What it is: `object`, `light`, `panel`, `element`, `turn`…
  public let kind: String
  public let label: String
  /// The structural group it belongs to (`scene`, `panel:<id>`, `turn:3`), for the report.
  public let group: String
  public let attributes: [AppGraphAttribute]
  /// Attributes that change all the time (a field's text, frame times): left out of the
  /// fingerprint, so a diff does not report them.
  public let volatileKeys: Set<String>
  /// The item no longer exists; it is kept so edges can say what removed it.
  public let isTombstone: Bool
  /// A hash of the label, group and non-volatile attributes.
  public let fingerprint: UInt64

  public init(id: String, kind: String, label: String, group: String, attributes: [AppGraphAttribute],
              volatileKeys: Set<String> = [], isTombstone: Bool = false) {
    self.id = id
    self.kind = kind
    self.label = label
    self.group = group
    self.attributes = Array(attributes.prefix(16))
    self.volatileKeys = volatileKeys
    self.isTombstone = isTombstone
    var hash = FNV1a()
    hash.add(kind); hash.add(label); hash.add(group); hash.add(isTombstone ? "1" : "0")
    for attribute in self.attributes where !volatileKeys.contains(attribute.key) {
      hash.add(attribute.key); hash.add(attribute.value)
    }
    self.fingerprint = hash.value
  }

  public func attribute(_ key: String) -> String? { attributes.first { $0.key == key }?.value }
}

/// A directed, named link: `source --relation--> target`, by node index.
public struct AppGraphEdge: Sendable, Hashable {
  public let source: Int
  public let target: Int
  public let relation: String
}

/// The app as a graph at one moment. Immutable; `AppGraphSession` makes a new one when the app
/// changed.
public struct AppGraph: Sendable {
  public let version: Int
  public let nodes: [AppGraphNode]
  public let edges: [AppGraphEdge]
  /// One-line summaries providers wrote, in their order, for the report and the per-turn block.
  public let summaryLines: [String]
  private let index: [String: Int]
  /// Each node's incident edges, by edge index, both directions.
  private let incident: [[Int]]

  public init(version: Int, nodes: [AppGraphNode], edges: [AppGraphEdge], summaryLines: [String] = []) {
    self.version = version
    self.nodes = nodes
    self.edges = edges
    self.summaryLines = summaryLines
    var index: [String: Int] = [:]
    index.reserveCapacity(nodes.count)
    for (i, node) in nodes.enumerated() { index[node.id] = i }
    self.index = index
    var incident = Array(repeating: [Int](), count: nodes.count)
    for (i, edge) in edges.enumerated() {
      incident[edge.source].append(i)
      if edge.target != edge.source { incident[edge.target].append(i) }
    }
    self.incident = incident
  }

  public static let empty = AppGraph(version: 0, nodes: [], edges: [])

  public func index(of id: String) -> Int? { index[id] }
  public func node(_ id: String) -> AppGraphNode? { index[id].map { nodes[$0] } }
  public func degree(_ node: Int) -> Int { incident[node].count }

  /// Each link of `node`: the edge, the node at its other end, and whether it points away.
  public func links(_ node: Int) -> [(edge: AppGraphEdge, other: Int, outgoing: Bool)] {
    incident[node].map { i in
      let edge = edges[i]
      return edge.source == node ? (edge, edge.target, true) : (edge, edge.source, false)
    }
  }

  /// Nodes too connected to walk through (the scene everything renders, a window every element
  /// is in): degree at least max(40, the 99th percentile).
  public var hubThreshold: Int {
    guard !nodes.isEmpty else { return 40 }
    let degrees = (0..<nodes.count).map(degree).sorted()
    let p99 = degrees[min(degrees.count - 1, Int(Double(degrees.count) * 0.99))]
    return max(40, p99)
  }
}

/// 64-bit FNV-1a: stable across runs, unlike `Hasher`.
struct FNV1a {
  private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325
  mutating func add(_ string: String) {
    for byte in string.utf8 {
      value ^= UInt64(byte)
      value = value &* 0x0000_0100_0000_01B3
    }
    value ^= 0xff
    value = value &* 0x0000_0100_0000_01B3
  }
}
