import Foundation
import MetalGraphicsLib

/// The object a reference chip under the pointer names, outlined in every viewport.
/// Written by chat panels, read by viewports, on their own window threads.
final class AgentHover: @unchecked Sendable {
  static let shared = AgentHover()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var id: UUID?

  var objectID: UUID? { lock.withLock { id } }

  func set(_ objectID: UUID?) {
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
final class AgentPicking: @unchecked Sendable {
  static let shared = AgentPicking()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var isArmed = false
  private var picked: [AgentReference] = []

  var armed: Bool { lock.withLock { isArmed } }

  func setArmed(_ armed: Bool) {
    let changed = lock.withLock { () -> Bool in
      guard isArmed != armed else { return false }
      isArmed = armed
      return true
    }
    if changed { changes.notify() }
  }

  /// From a viewport: the click named `reference`. Disarms.
  func deliver(_ reference: AgentReference) {
    lock.withLock {
      picked.append(reference)
      isArmed = false
    }
    changes.notify()
  }

  /// For the composer: what was picked since the last call.
  func take() -> [AgentReference] {
    lock.withLock {
      defer { picked.removeAll() }
      return picked
    }
  }
}

/// What the Shader and Render panels show, set by clicking a chip.
final class AgentViewers: @unchecked Sendable {
  static let shared = AgentViewers()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var shader: (file: String, lines: ClosedRange<Int>?, serial: Int) = ("Scene.metal", nil, 0)
  private var render: (path: String?, title: String) = (nil, "Render")

  var shaderRequest: (file: String, lines: ClosedRange<Int>?, serial: Int) { lock.withLock { shader } }
  var renderRequest: (path: String?, title: String) { lock.withLock { render } }

  func showShader(_ file: String, lines: ClosedRange<Int>?) {
    lock.withLock { shader = (file, lines, shader.serial + 1) }
    changes.notify()
    DispatchQueue.main.async { RendererDock.show(kind: "shader", title: "Shader") }
  }

  /// Re-reads the file in an open Shader panel (after the agent edits it).
  func shaderChanged() {
    lock.withLock { shader.serial += 1 }
    changes.notify()
  }

  func showRender(path: String, title: String) {
    lock.withLock { render = (path, title) }
    changes.notify()
    DispatchQueue.main.async { RendererDock.show(kind: "render", title: "Render") }
  }
}

/// References other panels add to the chat composer: Reference in Chat from the outliner, the
/// Lights panel and the Shader panel's selected lines. The Chat panel inserts them as chips
/// and shows itself.
final class AgentComposerInbox: @unchecked Sendable {
  static let shared = AgentComposerInbox()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var pending: [AgentReference] = []

  /// Adds chips to the composer of the Chat panel and brings it forward.
  func insert(_ references: [AgentReference]) {
    guard !references.isEmpty else { return }
    lock.withLock { pending += references }
    changes.notify()
    DispatchQueue.main.async { RendererDock.showAgent() }
  }

  /// For the composer: what was added since the last call.
  func take() -> [AgentReference] {
    lock.withLock {
      defer { pending.removeAll() }
      return pending
    }
  }
}
