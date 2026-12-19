import Foundation
import MetalGraphicsCore

/// The node graphs mounted, by label, with the thread each lives on, for automation's `graph.*`
/// commands. A graph registers as it mounts; a command looks it up and posts its work to the
/// graph's thread (`docs/Threading.md`). One lock-guarded write per mount, nothing per frame.
public final class NodeGraphRegistry: @unchecked Sendable {
  public static let shared = NodeGraphRegistry()

  private struct Entry {
    weak var graph: NodeGraph?
    let label: String
    let executor: ThreadExecutor
    let onMainThread: Bool
    let order: Int
  }

  private let lock = NSLock()
  private var entries: [ObjectIdentifier: Entry] = [:]
  private var counter = 0

  /// Registers `graph` as `label`, on the calling thread (its window's). Again under a new label.
  public func register(_ graph: NodeGraph, label: String) {
    let executor = CoreThreadState.current.executor
    let onMain = Thread.isMainThread
    self.lock.withLock {
      self.counter += 1
      self.entries[ObjectIdentifier(graph)] = Entry(
        graph: graph, label: label, executor: executor, onMainThread: onMain, order: self.counter
      )
    }
  }

  public func unregister(_ graph: NodeGraph) {
    _ = self.lock.withLock { self.entries.removeValue(forKey: ObjectIdentifier(graph)) }
  }

  /// The labels of the graphs mounted, newest last.
  public var labels: [String] {
    self.lock.withLock {
      self.entries = self.entries.filter { $0.value.graph != nil }
      return self.entries.values.sorted { $0.order < $1.order }.map(\.label)
    }
  }

  /// Runs `body` with the graph labelled `label` (the newest when several, or when `label` is nil)
  /// on its thread, and returns what it returns; nil when there is none or its window dropped the
  /// work.
  public func perform<T: Sendable>(_ label: String?, _ body: @escaping @Sendable (NodeGraph) -> T) async -> T? {
    let found = self.lock.withLock { () -> Entry? in
      self.entries.values.filter { entry in
        entry.graph != nil && (label.map { entry.label.caseInsensitiveCompare($0) == .orderedSame } ?? true)
      }.max { $0.order < $1.order }
    }
    guard let entry = found, entry.graph != nil else { return nil }
    let box = WeakGraph(entry.graph)
    if entry.onMainThread {
      return await MainActor.run { box.graph.map(body) }
    }
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
      let once = Once(continuation)
      entry.executor.post { once.resume(box.graph.map(body)) }
      DispatchQueue.global().asyncAfter(deadline: .now() + 5) { once.resume(nil) }
    }
  }

  private struct WeakGraph: @unchecked Sendable {
    weak var graph: NodeGraph?
    init(_ graph: NodeGraph?) { self.graph = graph }
  }

  private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    init(_ continuation: CheckedContinuation<T?, Never>) { self.continuation = continuation }
    func resume(_ value: sending T?) {
      let pending = self.lock.withLock { () -> CheckedContinuation<T?, Never>? in
        defer { self.continuation = nil }
        return self.continuation
      }
      pending?.resume(returning: value)
    }
  }
}
