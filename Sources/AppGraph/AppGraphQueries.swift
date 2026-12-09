import Foundation

/// A query's text and the nodes it shows, best first.
public struct AppGraphResult: Sendable {
  public var text: String
  public var nodes: [Int]
  public init(text: String, nodes: [Int]) {
    self.text = text
    self.nodes = nodes
  }
}

extension AppGraph {
  /// The node `target` names: an exact id, else the best match of its words.
  public func resolve(_ target: String, search: AppGraphSearch) -> Int? {
    let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
    if let i = index(of: trimmed) { return i }
    return search.seeds(trimmed, in: self, limit: 1).first?.node
  }

  /// The matches of `query` and their neighbourhood, as graphify's query: at most three seeds,
  /// a breadth-first walk `depth` links out that never walks through a hub (unless it is a
  /// seed), seeds first, then by distance and degree, cut at `budget` tokens (~3 characters
  /// each). Each edge is written once, after the second of its ends.
  public func query(_ query: String, search: AppGraphSearch, depth: Int = 2, budget: Int = 1500,
                    kinds: Set<String> = []) -> AppGraphResult {
    let depth = min(max(depth, 0), 3)
    let seeds = search.seeds(query, in: self, kinds: kinds).map(\.node)
    var lines = AppGraphLines(limit: min(max(budget, 300), 6000) * 3)
    guard !seeds.isEmpty else {
      lines.force("graph v\(version) · \(nodes.count) nodes · no match for \(AppGraphText.quote(query))")
      lines.force("Use words from labels or a kind: " + kindCounts().prefix(12).map(\.kind).joined(separator: ", ")
                  + ". graph_report lists the hubs and groups.")
      return AppGraphResult(text: lines.text, nodes: [])
    }
    let hub = hubThreshold
    var distance: [Int: Int] = [:]
    var queue: [Int] = []
    for seed in seeds where distance[seed] == nil { distance[seed] = 0; queue.append(seed) }
    var hubs = Set<Int>()
    var head = 0
    while head < queue.count {
      let node = queue[head]; head += 1
      let d = distance[node]!
      guard d < depth else { continue }
      if d > 0 && degree(node) >= hub { hubs.insert(node); continue }
      for link in links(node) where distance[link.other] == nil {
        distance[link.other] = d + 1
        queue.append(link.other)
      }
    }
    let seedSet = Set(seeds)
    let rest = distance.keys.filter { !seedSet.contains($0) }.sorted { a, b in
      let da = distance[a]!, db = distance[b]!
      if da != db { return da < db }
      let ga = degree(a), gb = degree(b)
      if ga != gb { return ga > gb }
      return nodes[a].id < nodes[b].id
    }
    let order = seeds + rest
    lines.force("graph v\(version) · \(nodes.count) nodes · \(AppGraphText.quote(query)) → \(seeds.count) seed\(seeds.count == 1 ? "" : "s"), \(order.count) nodes within \(depth)")
    var shown: [Int] = []
    var emitted = Set<Int>()
    for node in order {
      var group = [AppGraphText.nodeLine(nodes[node], suffix: "hop\(distance[node]!)" + (hubs.contains(node) ? " hub" : ""))]
      for link in links(node) where emitted.contains(link.other) || link.other == node {
        group.append(AppGraphText.edgeLine(self, link.edge))
      }
      guard lines.add(group) else { break }
      emitted.insert(node)
      shown.append(node)
    }
    if shown.count < order.count {
      lines.force("TRUNCATED: showed \(shown.count) of \(order.count) nodes. Narrow with kinds or depth 1, or graph_explain <id>.")
    }
    return AppGraphResult(text: lines.text, nodes: shown)
  }

  /// One node with every attribute and its links grouped by relation, at most `limit`.
  public func explain(_ target: String, search: AppGraphSearch, limit: Int = 60) -> AppGraphResult {
    guard let node = resolve(target, search: search) else {
      return AppGraphResult(text: "No node matches \(AppGraphText.quote(target)). Try graph_query.", nodes: [])
    }
    let item = nodes[node]
    var lines = [AppGraphText.nodeLine(item, suffix: "group=\(item.group) degree=\(degree(node))", attributes: 16)]
    let links = self.links(node).sorted { a, b in
      if a.edge.relation != b.edge.relation { return a.edge.relation < b.edge.relation }
      if a.outgoing != b.outgoing { return a.outgoing }
      return nodes[a.other].id < nodes[b.other].id
    }
    var shown = [node]
    var more: [String: Int] = [:]
    for (i, link) in links.enumerated() {
      guard i < limit else { more[link.edge.relation, default: 0] += 1; continue }
      let other = nodes[link.other]
      let arrow = link.outgoing ? "--\(link.edge.relation)-->" : "<--\(link.edge.relation)--"
      lines.append("  \(arrow) \(AppGraphText.ref(other)) \(other.kind)\(other.isTombstone ? " deleted" : "")")
      shown.append(link.other)
    }
    if !more.isEmpty {
      lines.append("  +\(more.values.reduce(0, +)) more (" + more.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ") + ")")
    }
    return AppGraphResult(text: lines.joined(separator: "\n"), nodes: shown)
  }

  /// The shortest chain of links between two nodes, either direction; through hubs only when
  /// there is no other way.
  public func path(from: String, to: String, search: AppGraphSearch) -> AppGraphResult {
    guard let a = resolve(from, search: search) else { return AppGraphResult(text: "No node matches \(AppGraphText.quote(from)).", nodes: []) }
    guard let b = resolve(to, search: search) else { return AppGraphResult(text: "No node matches \(AppGraphText.quote(to)).", nodes: []) }
    let hub = hubThreshold
    func walk(avoidingHubs: Bool) -> [(node: Int, edge: AppGraphEdge?)]? {
      var previous: [Int: (Int, AppGraphEdge)] = [:]
      var seen: Set<Int> = [a]
      var queue = [a]
      var head = 0
      while head < queue.count {
        let node = queue[head]; head += 1
        if node == b { break }
        if avoidingHubs && node != a && degree(node) >= hub { continue }
        for link in links(node) where !seen.contains(link.other) {
          seen.insert(link.other)
          previous[link.other] = (node, link.edge)
          queue.append(link.other)
        }
      }
      guard a == b || previous[b] != nil else { return nil }
      var chain: [(Int, AppGraphEdge?)] = [(b, nil)]
      var current = b
      while current != a, let (before, edge) = previous[current] {
        chain[chain.count - 1].1 = edge
        chain.append((before, nil))
        current = before
      }
      return chain.reversed().map { ($0.0, $0.1) }
    }
    guard let chain = walk(avoidingHubs: true) ?? walk(avoidingHubs: false) else {
      return AppGraphResult(text: "No path between \(AppGraphText.ref(nodes[a])) and \(AppGraphText.ref(nodes[b])).", nodes: [a, b])
    }
    // chain[i + 1].edge links chain[i] to chain[i + 1].
    var lines = ["path \(AppGraphText.ref(nodes[a])) → \(AppGraphText.ref(nodes[b])): \(chain.count - 1) link\(chain.count == 2 ? "" : "s")"]
    for i in 0..<(chain.count - 1) {
      guard let edge = chain[i + 1].edge else { continue }
      let here = chain[i].node, next = chain[i + 1].node
      let arrow = edge.source == here ? "--\(edge.relation)-->" : "<--\(edge.relation)--"
      lines.append("\(AppGraphText.ref(nodes[here])) \(arrow) \(AppGraphText.ref(nodes[next]))")
    }
    return AppGraphResult(text: lines.joined(separator: "\n"), nodes: chain.map(\.node))
  }

  /// How many nodes of each kind, most first.
  public func kindCounts() -> [(kind: String, count: Int)] {
    var counts: [String: Int] = [:]
    for node in nodes where !node.isTombstone { counts[node.kind, default: 0] += 1 }
    return counts.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.kind < $1.kind }
  }

  /// The most connected nodes: graphify's god nodes.
  public func hubs(_ limit: Int = 8) -> [Int] {
    (0..<nodes.count).filter { !nodes[$0].isTombstone && degree($0) > 0 }
      .sorted { degree($0) != degree($1) ? degree($0) > degree($1) : nodes[$0].id < nodes[$1].id }
      .prefix(limit).map { $0 }
  }

  /// Nodes whose links reach at least two groups other than their own, most groups first:
  /// what ties the app's parts together (a tool call that touched objects, a viewport in a panel).
  public func bridges(_ limit: Int = 8) -> [(node: Int, groups: [String])] {
    var result: [(node: Int, groups: [String])] = []
    for i in 0..<nodes.count where !nodes[i].isTombstone {
      var groups = Set<String>()
      for link in links(i) where nodes[link.other].group != nodes[i].group { groups.insert(nodes[link.other].group) }
      if groups.count >= 2 { result.append((i, groups.sorted())) }
    }
    return Array(result.sorted { $0.groups.count != $1.groups.count ? $0.groups.count > $1.groups.count : nodes[$0.node].id < nodes[$1.node].id }.prefix(limit))
  }

  /// The overview: counts, the providers' summary, hubs, groups, bridges, stale parts and what
  /// changed, cut at `budget` tokens.
  public func report(diff: AppGraphDiff?, since: String = "your last turn", budget: Int = 1500) -> String {
    var lines = AppGraphLines(limit: min(max(budget, 300), 6000) * 3)
    lines.force("graph v\(version) · \(nodes.count) nodes · \(edges.count) edges")
    lines.add(["kinds: " + kindCounts().map { "\($0.kind) \($0.count)" }.joined(separator: " · ")])
    if let diff { lines.add(["changed since \(since): " + diff.describe(limit: 20)]) }
    lines.add(summaryLines)
    let hubs = self.hubs()
    if !hubs.isEmpty {
      lines.add(["hubs:"] + hubs.map { "  \(AppGraphText.ref(nodes[$0])) \(nodes[$0].kind) degree=\(degree($0))" })
    }
    var members: [String: [Int]] = [:]
    for i in 0..<nodes.count where !nodes[i].isTombstone { members[nodes[i].group, default: []].append(i) }
    let groups = members.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
    if !groups.isEmpty {
      lines.add(["groups:"])
      for (name, list) in groups.prefix(16) {
        let top = list.sorted { degree($0) > degree($1) }.prefix(3).map { AppGraphText.quote(nodes[$0].label) }
        if !lines.add(["  \(name) (\(list.count)): " + top.joined(separator: ", ")]) { break }
      }
      if groups.count > 16 { lines.add(["  +\(groups.count - 16) more groups"]) }
    }
    let bridges = self.bridges()
    if !bridges.isEmpty {
      lines.add(["bridges:"] + bridges.map { "  \(AppGraphText.ref(nodes[$0.node])) links \($0.groups.prefix(4).joined(separator: ", "))" })
    }
    let stale = nodes.filter { $0.attribute("stale") == "true" }
    if !stale.isEmpty { lines.add(["stale (not read this time): " + stale.map(\.id).joined(separator: ", ")]) }
    if lines.full { lines.force("TRUNCATED: raise budget, or use graph_query for a part.") }
    return lines.text
  }

  /// The short block sent with each message: the providers' summary lines, what changed, and
  /// the hubs, at most `limit` characters.
  public func summary(diff: AppGraphDiff?, since: String = "your last turn", limit: Int = 1200) -> String {
    var lines = AppGraphLines(limit: limit)
    for line in summaryLines { lines.add([line]) }
    if let diff { lines.add(["since \(since): " + diff.describe(limit: 10)]) }
    let hubs = self.hubs(4).map { AppGraphText.clip(nodes[$0].label, 30) + " (\(degree($0)))" }
    if !hubs.isEmpty { lines.add(["hubs: " + hubs.joined(separator: ", ") + " · graph v\(version), \(nodes.count) nodes"]) }
    return lines.text
  }
}
