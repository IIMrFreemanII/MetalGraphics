import Foundation
import MetalGraphicsLib
import MetalGraphicsAutomationProtocol

/// Runs work on a window's thread and awaits it, never blocking the main thread
/// (docs/Threading.md). Fails if the window closes first or takes longer than `timeout`.
enum AutomationRendererHop {
  static func run<T: Sendable>(_ handle: WindowHandle, timeout seconds: Double,
                               _ work: @escaping @Sendable (RootViewRenderer) throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      let completion = Completion(continuation)
      let timeout = DispatchWorkItem {
        completion.finish(.failure(AutomationError("window_timeout", "Window did not finish automation within \(Int(seconds)) seconds")))
      }
      completion.timeout = timeout
      DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timeout)
      handle.postAutomation { renderer in
        guard completion.isPending else { return }
        guard let renderer else { completion.finish(.failure(AutomationError("window_closed", "Window closed before automation ran"))); return }
        completion.finish(Result { try work(renderer) })
      }
    }
  }

  private final class Completion<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    var timeout: DispatchWorkItem?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    var isPending: Bool { lock.withLock { continuation != nil } }
    func finish(_ result: Result<T, Error>) {
      let (continuation, timeout) = lock.withLock {
        let value = (self.continuation, self.timeout)
        self.continuation = nil; self.timeout = nil
        return value
      }
      guard let continuation else { return }
      timeout?.cancel()
      continuation.resume(with: result)
    }
  }
}

/// One inspector per window, shared by `inspect`/`act` (live and headless) and the app graph,
/// so an element has the same `<window>:eN` id in all of them.
@MainActor enum AutomationInspectors {
  private static var inspectors: [String: AutomationInspector] = [:]

  static func inspector(_ window: String) -> AutomationInspector {
    if let inspector = inspectors[window] { return inspector }
    let inspector = AutomationInspector(namespace: window)
    inspectors[window] = inspector
    return inspector
  }

  /// Forgets the inspectors of windows not in `windows`.
  static func keep(_ windows: Set<String>) {
    inspectors = inspectors.filter { windows.contains($0.key) }
  }
}

/// A window the app graph reads: a live one on its own thread, or a headless one stepped on
/// the main thread. Its id is the one `windows` reports.
@MainActor struct AutomationGraphWindow {
  enum Source {
    case live(WindowHandle)
    case headless(HeadlessWindow)
  }
  let id: String
  let title: String
  let isKey: Bool
  let handle: WindowHandle
  let source: Source

  /// The app's open windows: a headless session's while one is served, else the live ones.
  static func all(app: HeadlessApp? = nil) -> [AutomationGraphWindow] {
    if let app = app ?? AutomationHost.headlessApp {
      return app.windows.filter(\.isOpen).map {
        AutomationGraphWindow(id: $0.scene.id.uuidString, title: $0.title, isKey: $0.isKey, handle: $0.handle, source: .headless($0))
      }
    }
    return WindowRegistry.live.map { handle in
      let window = WindowRegistry.view(for: handle)?.window
      return AutomationGraphWindow(id: handle.automationID, title: window?.title ?? "", isKey: window?.isKeyWindow ?? false,
                                   handle: handle, source: .live(handle))
    }
  }

  /// Runs `work` with the window's renderer on its thread.
  func read<T: Sendable>(timeout: Double = 1, _ work: @escaping @Sendable (RootViewRenderer) -> T) async throws -> T {
    switch source {
    case .live(let handle): return try await AutomationRendererHop.run(handle, timeout: timeout, work)
    case .headless(let window):
      let renderer = window.renderer
      return window.perform { work(renderer) }
    }
  }
}
