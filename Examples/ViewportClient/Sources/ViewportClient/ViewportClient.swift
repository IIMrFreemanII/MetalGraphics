import AppKit
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering

/// A separate SwiftPM client. Pass a scene saved by Renderer, or use --pattern for the 2D source.
@main
@MainActor
final class ViewportClient: NSObject, NSApplicationDelegate {
  private var window: NSWindow?
  private var content: RetainedWindowContent?

  private var scene: RenderScene = .starter
  private var pattern = false

  static func main() {
    let argument = CommandLine.arguments.dropFirst().first
    let pattern = argument == "--pattern"
    do {
      let scene: RenderScene
      if let argument, !pattern { scene = try RenderScene.load(from: URL(fileURLWithPath: argument)) }
      else { scene = .starter }
      let retained = RetainedScene("Viewport Client", id: "sample", defaultSize: CGSize(width: 800, height: 600)) { _ in
        makeRoot(scene: scene, pattern: pattern)
      }
      if AutomationHost.runHeadlessIfRequested(scenes: [retained]) { return }
      let app = NSApplication.shared
      let delegate = ViewportClient()
      delegate.scene = scene
      delegate.pattern = pattern
      app.delegate = delegate
      app.setActivationPolicy(.regular)
      withExtendedLifetime(delegate) { app.run() }
    } catch {
      FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let scene = self.scene, pattern = self.pattern
    let content = RetainedWindowContent(sceneID: "sample") { _ in
      Self.makeRoot(scene: scene, pattern: pattern)
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "Viewport Client"
    window.isReleasedWhenClosed = false
    window.contentView = content.view
    self.content = content
    self.window = window
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    AutomationHost.enableLiveIfRequested()
  }

  nonisolated private static func makeRoot(scene: RenderScene, pattern: Bool) -> UIElement {
    do {
      if pattern {
        let source = try TestPatternRenderer(device: GPUDevice.main)
        return RenderViewport(draw: source.render(size:))
      }
      let gpu = try SceneGPU(device: GPUDevice.main)
      var camera = OrbitCamera()
      let viewport = RenderViewport { size in
        try gpu.render(scene: scene, camera: camera, selected: nil, pixelSize: size)
      }
      viewport.onOrbit = { [weak viewport] delta in
        camera.orbit(delta: delta)
        viewport?.requestRedraw()
      }
      viewport.onZoom = { [weak viewport] amount in
        camera.zoom(by: amount)
        viewport?.requestRedraw()
      }
      viewport.onPan = { [weak viewport] delta in
        guard let viewport else { return }
        camera.pan(delta: delta, viewportHeight: viewport.hitSize.y)
        viewport.requestRedraw()
      }
      return viewport
    } catch {
      return Text(error.localizedDescription)
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
