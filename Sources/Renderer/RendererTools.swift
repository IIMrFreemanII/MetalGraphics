import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering

/// The title bar's tool. Select draws no transform gizmo; a click only selects.
enum EditorTool: String, CaseIterable, Sendable {
  case select, move, rotate, scale

  var title: String { rawValue.capitalized }

  /// The gizmo it shows, if any.
  var transform: TransformTool? {
    switch self {
    case .select: nil
    case .move: .move
    case .rotate: .rotate
    case .scale: .scale
    }
  }
}

/// The tool every viewport uses, chosen in the title bar or with Q/W/E/R. Observers are told on
/// their own window's thread.
final class RendererTools: @unchecked Sendable {
  static let shared = RendererTools()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var current: EditorTool = .move

  var tool: EditorTool { lock.withLock { current } }

  func setTool(_ tool: EditorTool) {
    let changed = lock.withLock {
      guard current != tool else { return false }
      current = tool
      return true
    }
    if changed { changes.notify() }
  }
}
