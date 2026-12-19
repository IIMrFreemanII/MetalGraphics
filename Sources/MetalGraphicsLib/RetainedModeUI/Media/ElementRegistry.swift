import Foundation
import MetalGraphicsCore
import simd

/// The elements of one kind mounted, by label, with the thread each lives on: what automation's
/// commands find an `ImageViewer`, a `MaskPainter` or a `MediaPlayer` by. An element registers as
/// it mounts; a command looks it up and posts its work to the element's thread
/// (`docs/Threading.md`). One lock-guarded write per mount, nothing per frame.
public final class ElementRegistry<Element: AnyObject>: @unchecked Sendable {
  private struct Entry {
    weak var element: Element?
    let label: String
    let executor: ThreadExecutor
    let onMainThread: Bool
    let order: Int
  }

  private let lock = NSLock()
  private var entries: [ObjectIdentifier: Entry] = [:]
  private var counter = 0

  public init() {}

  /// Registers `element` as `label`, on the calling thread (its window's). Again under a new label.
  public func register(_ element: Element, label: String) {
    let executor = CoreThreadState.current.executor
    let onMain = Thread.isMainThread
    self.lock.withLock {
      self.counter += 1
      self.entries[ObjectIdentifier(element)] = Entry(
        element: element, label: label, executor: executor, onMainThread: onMain, order: self.counter
      )
    }
  }

  public func unregister(_ element: Element) {
    _ = self.lock.withLock { self.entries.removeValue(forKey: ObjectIdentifier(element)) }
  }

  /// The labels of those mounted, newest last.
  public var labels: [String] {
    self.lock.withLock {
      self.entries = self.entries.filter { $0.value.element != nil }
      return self.entries.values.sorted { $0.order < $1.order }.map(\.label)
    }
  }

  /// Runs `body` with the element labelled `label` (the newest when several, or when `label` is
  /// nil) on its thread, and returns what it returns; nil when there is none or its window dropped
  /// the work.
  public func perform<T: Sendable>(_ label: String?, _ body: @escaping @Sendable (Element) -> T) async -> T? {
    let found = self.lock.withLock { () -> Entry? in
      self.entries.values.filter { entry in
        entry.element != nil && (label.map { entry.label.caseInsensitiveCompare($0) == .orderedSame } ?? true)
      }.max { $0.order < $1.order }
    }
    guard let entry = found, entry.element != nil else { return nil }
    let box = Weak(entry.element)
    if entry.onMainThread {
      return await MainActor.run { box.element.map(body) }
    }
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
      let once = Once(continuation)
      entry.executor.post { once.resume(box.element.map(body)) }
      DispatchQueue.global().asyncAfter(deadline: .now() + 5) { once.resume(nil) }
    }
  }

  private struct Weak: @unchecked Sendable {
    weak var element: Element?
    init(_ element: Element?) { self.element = element }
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

/// A theme shadow drawn as stacked copies of a rounded rect that grow and fade outwards, for
/// elements that draw their own shadows (a blur is not available under the caller's effects).
enum StackedShadow {
  static func draw(
    _ shadow: ThemeShadow, at origin: float2, size: float2, radius: Float, layers: Int = 6, scale s: Float,
    opacity: Float, in renderer: Graphics2D
  ) {
    for i in 0 ..< layers {
      let grow = shadow.radius * Float(i + 1) / Float(layers) * s
      renderer.draw(
        roundedRect: origin + float2(shadow.x, shadow.y) * s - grow, size: size + grow * 2,
        radii: float4(repeating: radius + grow), color: shadow.color.withAlpha(opacity * 0.5 / Float(layers))
      )
    }
  }

  /// Clips what is drawn next to the rect at `origin` (renderer coordinates, centred) within the
  /// clip already set, and returns the clip to put back.
  static func clip(_ g: Graphics2D, origin: float2, size: float2) -> Int32 {
    let outer = g.currentClipIndex
    let lo = origin + g.size * 0.5
    let hi = lo + size
    if let b = g.currentClipBounds {
      let low = simd_max(lo, float2(b.x, b.y))
      g.setClip(min: low, max: simd_max(simd_min(hi, float2(b.z, b.w)), low))
    } else {
      g.setClip(min: lo, max: hi)
    }
    return outer
  }
}
