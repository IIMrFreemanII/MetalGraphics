import Foundation

/// A chart automation can reach: the retained `ChartPlot`, or an immediate chart's adapter. Its
/// engine is touched only on its own thread.
public protocol ChartAutomationTarget: AnyObject {
  var engine: ChartEngine { get }
  /// The engine changed from outside (a command): redraw, and report it as the UI's own input
  /// would (callbacks, legend).
  func automationDidChange(_ change: ChartChange)
}

/// The charts on screen, by title, with the thread each lives on, for automation's `chart.*`
/// commands. A chart registers as it mounts (retained) or is first recorded (immediate); a
/// command looks it up and posts its work to the chart's thread (`docs/Threading.md`). Costs one
/// lock-guarded write per mount, nothing per frame.
public final class ChartRegistry: @unchecked Sendable {
  public static let shared = ChartRegistry()

  private struct Entry {
    weak var target: (any ChartAutomationTarget)?
    let title: String
    let executor: ThreadExecutor
    let onMainThread: Bool
    let order: Int
  }

  private let lock = NSLock()
  private var entries: [ObjectIdentifier: Entry] = [:]
  private var counter = 0

  /// Registers `target` as `title`, on the calling thread (the one its engine lives on).
  public func register(_ target: any ChartAutomationTarget, title: String) {
    let executor = CoreThreadState.current.executor
    let onMain = Thread.isMainThread
    self.lock.withLock {
      self.counter += 1
      self.entries[ObjectIdentifier(target)] = Entry(target: target, title: title, executor: executor, onMainThread: onMain, order: self.counter)
    }
  }

  public func unregister(_ target: any ChartAutomationTarget) {
    _ = self.lock.withLock { self.entries.removeValue(forKey: ObjectIdentifier(target)) }
  }

  /// The titles of the charts alive, newest last.
  public var titles: [String] {
    self.lock.withLock {
      self.entries = self.entries.filter { $0.value.target != nil }
      return self.entries.values.sorted { $0.order < $1.order }.map(\.title)
    }
  }

  /// Runs `body` with the chart titled `title` (the newest, if several) on its thread, and
  /// returns what it returns; nil when there is no such chart, or its window dropped the work.
  public func perform<T: Sendable>(_ title: String, _ body: @escaping @Sendable (any ChartAutomationTarget) -> T) async -> T? {
    let found = self.lock.withLock { () -> Entry? in
      self.entries.values.filter { $0.target != nil && $0.title.caseInsensitiveCompare(title) == .orderedSame }.max { $0.order < $1.order }
    }
    guard let entry = found, entry.target != nil else { return nil }
    let box = UncheckedTarget(entry.target)
    if entry.onMainThread {
      return await MainActor.run { box.target.map(body) }
    }
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
      let once = Once(continuation)
      entry.executor.post { once.resume(box.target.map(body)) }
      DispatchQueue.global().asyncAfter(deadline: .now() + 5) { once.resume(nil) }
    }
  }

  private struct UncheckedTarget: @unchecked Sendable {
    weak var target: (any ChartAutomationTarget)?
    init(_ target: (any ChartAutomationTarget)?) { self.target = target }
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
