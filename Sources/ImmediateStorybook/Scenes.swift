import CoreGraphics
import ImmediateUI
import MetalGraphicsCore

// The Storybook's window, declared once: `ImmediateStorybookApp` shows it, and the tests open the
// same one in a `HeadlessApp`.
enum Scenes {
  static let main = AppScene(
    "Storybook (Immediate)", id: "immediate-storybook", kind: .single, defaultSize: CGSize(width: 1280, height: 820),
    chrome: .translucent
  ) { scene in
    let content = ImmediateContent(mode: .onDemand) { ui in
      Store.state.withLock { Root.frame(ui, &$0) }
    }
    // The window keeps its settings in its scene storage and is woken through its handle.
    Store.attach(handle: scene.handle, storage: scene.storage)
    return content
  }

  static let all = [main]

  /// What a new process starts from. For tests, before a `HeadlessApp` launches or relaunches.
  static func resetForTesting() {
    Store.reset()
  }
}
