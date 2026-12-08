import CoreGraphics
import ImmediateUI
import MetalGraphicsLib

// The app's windows, declared once: `DemoApp` opens them in AppKit, and the
// end-to-end tests (`DemoTests`) open the same ones in a `HeadlessApp`.
enum AppScenes {
  /// First, so it opens at launch, and File ▸ New Window (⌘N) opens another.
  static let demos = RetainedScene("Demos", id: "main", defaultSize: CGSize(width: 1000, height: 760), chrome: .translucent) { scene in
    Demos(scene: scene)
  }

  static let sharedState = RetainedScene(
    "Shared State", id: SharedStateWindow.id, kind: .single, defaultSize: CGSize(width: 420, height: 320),
    chrome: .translucent
  ) { _ in
    SharedStateWindow()
  }

  static let workspace = RetainedScene(
    "Workspace", id: Workspace.windowID, kind: .single, defaultSize: CGSize(width: 1000, height: 640),
    chrome: .translucent
  ) { _ in
    DockArea(Workspace.space, host: "main")
  }

  /// An immediate-mode window: its UI is a closure run every frame (`ImmediateDemo`).
  static let immediate = AppScene(
    "Immediate", id: "immediate", kind: .single, defaultSize: CGSize(width: 520, height: 520), mode: .onDemand
  ) { ui in
    ImmediateDemo.frame(ui)
  }

  static let all = [demos, sharedState, workspace, immediate]

  /// What a new process starts from: the shared model's first values, and a workspace loaded
  /// afresh from storage. For tests, before a `HeadlessApp` launches or relaunches.
  static func resetForTesting() {
    AppModel.shared.reset()
    Workspace.space = Workspace.makeSpace()
  }
}
