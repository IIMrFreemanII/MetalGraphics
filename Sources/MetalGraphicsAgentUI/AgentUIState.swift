import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// The object a reference chip under the pointer names, outlined in every viewport.
/// Written by chat panels, read by viewports, on their own window threads.
public final class AgentHover: @unchecked Sendable {
  public static let shared = AgentHover()
  public let changes = ModelObservers()
  private let lock = NSLock()
  private var id: UUID?

  public var objectID: UUID? { lock.withLock { id } }

  public func set(_ objectID: UUID?) {
    let changed = lock.withLock { () -> Bool in
      guard id != objectID else { return false }
      id = objectID
      return true
    }
    if changed { changes.notify() }
  }
}

/// "Pick in viewport": while armed, a click in a viewport names the object under it in the
/// composer instead of selecting it.
public final class AgentPicking: @unchecked Sendable {
  public static let shared = AgentPicking()
  public let changes = ModelObservers()
  private let lock = NSLock()
  private var isArmed = false
  private var picked: [AgentReference] = []

  public var armed: Bool { lock.withLock { isArmed } }

  public func setArmed(_ armed: Bool) {
    let changed = lock.withLock { () -> Bool in
      guard isArmed != armed else { return false }
      isArmed = armed
      return true
    }
    if changed { changes.notify() }
  }

  /// From a viewport: the click named `reference`. Disarms.
  public func deliver(_ reference: AgentReference) {
    lock.withLock {
      picked.append(reference)
      isArmed = false
    }
    changes.notify()
  }

  /// For the composer: what was picked since the last call.
  public func take() -> [AgentReference] {
    lock.withLock {
      defer { picked.removeAll() }
      return picked
    }
  }
}

/// References other panels add to the chat composer: Reference in Chat from the outliner, the
/// Lights panel and the Shader panel's selected lines. The Chat panel inserts them as chips
/// and shows itself.
public final class AgentComposerInbox: @unchecked Sendable {
  public static let shared = AgentComposerInbox()
  public let changes = ModelObservers()
  private let lock = NSLock()
  private var pending: [AgentReference] = []

  /// Called after `insert` so the app can bring its chat panel forward (Renderer: the dock's Chat tab).
  /// Set once at launch.
  public let onInsert = AgentInsertHook()

  /// Adds chips to the composer of the Chat panel and brings it forward.
  public func insert(_ references: [AgentReference]) {
    guard !references.isEmpty else { return }
    lock.withLock { pending += references }
    changes.notify()
    DispatchQueue.main.async { [onInsert] in onInsert.run() }
  }

  /// For the composer: what was added since the last call.
  public func take() -> [AgentReference] {
    lock.withLock {
      defer { pending.removeAll() }
      return pending
    }
  }
}

/// The app's "show the chat" action, run on the main queue after references are inserted.
public final class AgentInsertHook: @unchecked Sendable {
  private let lock = NSLock()
  private var action: (@Sendable () -> Void)?

  public func set(_ action: (@Sendable () -> Void)?) { lock.withLock { self.action = action } }
  func run() { lock.withLock { action }?() }
}
