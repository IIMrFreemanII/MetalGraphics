import Foundation

/// A cheap fingerprint of what a provider reads (a document revision, a chat's revision):
/// while it is unchanged, the provider's last contribution is reused.
public struct AppGraphStamp: Hashable, Sendable {
  private var hasher = 0
  public init() {}
  public init(_ values: any Hashable...) { for value in values { add(value) } }
  public mutating func add(_ value: some Hashable) {
    var h = Hasher()
    h.combine(hasher)
    h.combine(value)
    hasher = h.finalize()
  }
}

/// A part of the app that adds nodes to the graph: the scene, the dock, the windows' UI.
/// Runs on the main actor; providers that read windows hop to their threads themselves.
@MainActor public protocol AppGraphProvider: AnyObject {
  /// Unique among a session's providers.
  var key: String { get }
  /// What the contribution depends on; nil means read it every time.
  func stamp() async -> AppGraphStamp?
  func contribute(into builder: inout AppGraphBuilder) async
}

/// The live graph of an app, built on demand from its providers. Nothing runs until something
/// asks (no observers, no per-frame cost); each ask re-reads only the providers whose stamp
/// moved, and makes a new graph version only if something changed.
@MainActor public final class AppGraphSession {
  public let providers: [any AppGraphProvider]
  private struct Cached {
    var stamp: AppGraphStamp?
    var fragment: AppGraphBuilder
    var hash: UInt64
  }
  private var cache: [String: Cached] = [:]
  public private(set) var graph = AppGraph.empty
  private var search: AppGraphSearch?
  private var building: Task<AppGraph, Never>?
  private var baselines: [String: AppGraph] = [:]
  /// How many times each provider contributed, for tests.
  public private(set) var contributions: [String: Int] = [:]

  public init(providers: [any AppGraphProvider]) {
    self.providers = providers
  }

  /// The graph as the app is now. Concurrent callers share one build.
  public func current() async -> AppGraph {
    if let building { return await building.value }
    let task = Task { await self.rebuild() }
    building = task
    let graph = await task.value
    building = nil
    return graph
  }

  private func rebuild() async -> AppGraph {
    var changed = graph.version == 0
    var fragments: [AppGraphBuilder] = []
    for provider in providers {
      let stamp = await provider.stamp()
      if let stamp, let cached = cache[provider.key], cached.stamp == stamp {
        fragments.append(cached.fragment)
        continue
      }
      var fragment = AppGraphBuilder()
      await provider.contribute(into: &fragment)
      contributions[provider.key, default: 0] += 1
      let hash = fragment.contentHash
      if cache[provider.key]?.hash != hash { changed = true }
      cache[provider.key] = Cached(stamp: stamp, fragment: fragment, hash: hash)
      fragments.append(fragment)
    }
    if changed {
      graph = AppGraphBuilder.merge(fragments, version: graph.version + 1)
      search = nil
    }
    return graph
  }

  /// The search index of `graph`, built once per version.
  public func searchIndex(_ graph: AppGraph) -> AppGraphSearch {
    if let search, search.version == graph.version { return search }
    let made = AppGraphSearch(graph)
    if graph.version == self.graph.version { search = made }
    return made
  }

  // MARK: - Baselines

  /// Remembers the current graph under `key` (`chat:<id>:end`), for a later diff.
  public func record(_ key: String) async {
    baselines[key] = await current()
  }

  public func baseline(_ key: String) -> AppGraph? { baselines[key] }

  public func forget(_ key: String) { baselines[key] = nil }

  /// What changed since the graph recorded under `key`; nil if nothing was recorded.
  public func diff(since key: String) async -> AppGraphDiff? {
    guard let old = baselines[key] else { return nil }
    return AppGraphDiff(from: old, to: await current())
  }

  // MARK: - Queries on the current graph

  public func query(_ text: String, depth: Int = 2, budget: Int = 1500, kinds: Set<String> = []) async -> AppGraphResult {
    let graph = await current()
    return graph.query(text, search: searchIndex(graph), depth: depth, budget: budget, kinds: kinds)
  }

  public func explain(_ target: String) async -> AppGraphResult {
    let graph = await current()
    return graph.explain(target, search: searchIndex(graph))
  }

  public func path(from: String, to: String) async -> AppGraphResult {
    let graph = await current()
    return graph.path(from: from, to: to, search: searchIndex(graph))
  }

  public func report(since key: String?, label: String = "your last turn", budget: Int = 1500) async -> String {
    let graph = await current()
    let diff = key.flatMap { baselines[$0] }.map { AppGraphDiff(from: $0, to: graph) }
    return graph.report(diff: diff, since: label, budget: budget)
  }

  public func summary(since key: String?, label: String = "your last turn", limit: Int = 1200) async -> String {
    let graph = await current()
    let diff = key.flatMap { baselines[$0] }.map { AppGraphDiff(from: $0, to: graph) }
    return graph.summary(diff: diff, since: label, limit: limit)
  }
}
