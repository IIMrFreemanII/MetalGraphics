import Foundation

/// What one provider contributes: nodes, edges (by id, possibly to another provider's nodes)
/// and summary lines. Writing a node id again replaces it.
public struct AppGraphBuilder: Sendable {
  struct PendingEdge: Sendable, Hashable {
    var source: String
    var target: String
    var relation: String
  }

  private(set) var nodes: [AppGraphNode] = []
  private var positions: [String: Int] = [:]
  private(set) var edges: [PendingEdge] = []
  private var edgeSet: Set<PendingEdge> = []
  private(set) var summaryLines: [String] = []

  public init() {}

  public var nodeCount: Int { nodes.count }
  public func contains(_ id: String) -> Bool { positions[id] != nil }

  /// Adds or replaces a node. `attributes` with an empty value are left out.
  public mutating func node(_ id: String, kind: String, label: String, group: String,
                            attributes: [(String, String)] = [], volatile: Set<String> = []) {
    let node = AppGraphNode(id: id, kind: kind, label: label, group: group,
                            attributes: attributes.filter { !$0.1.isEmpty }.map { AppGraphAttribute($0.0, $0.1) },
                            volatileKeys: volatile)
    insert(node)
  }

  /// An item that no longer exists, named so edges to it still read ("turn 3 deleted Cube").
  /// A live node of the same id wins over it.
  public mutating func tombstone(_ id: String, kind: String, label: String) {
    guard positions[id] == nil else { return }
    insert(AppGraphNode(id: id, kind: kind, label: label, group: "deleted", attributes: [], isTombstone: true))
  }

  public mutating func edge(_ source: String, _ target: String, _ relation: String) {
    let edge = PendingEdge(source: source, target: target, relation: relation)
    if edgeSet.insert(edge).inserted { edges.append(edge) }
  }

  /// A line for the report and the per-turn summary, such as the scene's counts.
  public mutating func summary(_ line: String) { summaryLines.append(line) }

  private mutating func insert(_ node: AppGraphNode) {
    if let i = positions[node.id] {
      nodes[i] = node
    } else {
      positions[node.id] = nodes.count
      nodes.append(node)
    }
  }

  /// Merges fragments in order (a later node of the same id wins, except over a live one with a
  /// tombstone) and drops edges whose ends are missing.
  public static func merge(_ fragments: [AppGraphBuilder], version: Int) -> AppGraph {
    var nodes: [AppGraphNode] = []
    var index: [String: Int] = [:]
    var lines: [String] = []
    for fragment in fragments {
      for node in fragment.nodes {
        if let i = index[node.id] {
          if node.isTombstone && !nodes[i].isTombstone { continue }
          nodes[i] = node
        } else {
          index[node.id] = nodes.count
          nodes.append(node)
        }
      }
      lines += fragment.summaryLines
    }
    var edges: [AppGraphEdge] = []
    var seen = Set<AppGraphEdge>()
    for fragment in fragments {
      for pending in fragment.edges {
        guard let s = index[pending.source], let t = index[pending.target] else { continue }
        let edge = AppGraphEdge(source: s, target: t, relation: pending.relation)
        if seen.insert(edge).inserted { edges.append(edge) }
      }
    }
    return AppGraph(version: version, nodes: nodes, edges: edges, summaryLines: lines)
  }

  /// A hash of everything in the fragment, volatile attributes included: whether a rebuild
  /// changed anything.
  var contentHash: UInt64 {
    var hash = FNV1a()
    for node in nodes {
      hash.add(node.id); hash.add(String(node.fingerprint))
      for attribute in node.attributes where node.volatileKeys.contains(attribute.key) { hash.add(attribute.value) }
    }
    for edge in edges { hash.add(edge.source); hash.add(edge.target); hash.add(edge.relation) }
    for line in summaryLines { hash.add(line) }
    return hash.value
  }
}
