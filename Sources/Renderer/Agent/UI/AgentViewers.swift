import Foundation
import MetalGraphicsLib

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
