import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The Demos windows that are mounted, for automation. A command runs on the main actor while a
/// window's tree lives on its own thread: each entry keeps the window's executor, and a command
/// posts the page change there, as the sidebar's write does (`docs/Threading.md`). Nothing here
/// runs unless a command is called, except one lock-guarded write when a window shows a page.
final class DemoWindows: @unchecked Sendable {
  static let shared = DemoWindows()

  private struct Entry: @unchecked Sendable {
    weak var demos: Demos?
    let sceneID: String
    let executor: ThreadExecutor
    let onMainThread: Bool
    var page: DemoPage
  }

  private let lock = NSLock()
  private var entries: [UUID: Entry] = [:]
  /// Oldest first, so `windows` is stable.
  private var order: [UUID] = []

  /// Called by a window as it mounts, on its thread.
  func register(_ demos: Demos, window: UUID, sceneID: String, page: DemoPage) {
    let entry = Entry(demos: demos, sceneID: sceneID, executor: ThreadState.current.executor,
                      onMainThread: Thread.isMainThread, page: page)
    self.lock.withLock {
      if self.entries[window] == nil { self.order.append(window) }
      self.entries[window] = entry
    }
  }

  /// The page a window now shows. Called from where the window saves it.
  func note(_ page: DemoPage, window: UUID) {
    self.lock.withLock { self.entries[window]?.page = page }
  }

  /// The mounted windows, closed ones dropped.
  var windows: [(id: UUID, sceneID: String, page: DemoPage)] {
    self.lock.withLock {
      self.order.removeAll { self.entries[$0]?.demos == nil }
      self.entries = self.entries.filter { $0.value.demos != nil }
      return self.order.compactMap { id in self.entries[id].map { (id, $0.sceneID, $0.page) } }
    }
  }

  /// Selects `page` in the windows (all of them when `window` is nil), on each one's thread.
  func select(_ page: DemoPage, window: UUID?) async throws {
    let targets: [(UUID, Entry)] = try self.lock.withLock {
      let ids = window.map { [$0] } ?? self.order
      let found = ids.compactMap { id in self.entries[id].flatMap { $0.demos == nil ? nil : (id, $0) } }
      if let window, found.isEmpty {
        throw AutomationError("window_not_found", "No Demos window has id \(window.uuidString).")
      }
      return found
    }
    for (id, entry) in targets {
      let apply: @Sendable () -> Void = {
        guard let demos = entry.demos else { return }
        demos.select(page)
        self.note(page, window: id)
      }
      if entry.onMainThread { apply(); continue }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let once = Once(continuation)
        entry.executor.post { apply(); once.resume() }
        // A window that closes before it drains its mailbox drops the work.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { once.resume() }
      }
    }
  }

  private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
    func resume() {
      let pending = self.lock.withLock { () -> CheckedContinuation<Void, Never>? in
        defer { self.continuation = nil }
        return self.continuation
      }
      pending?.resume()
    }
  }
}

/// The Demo's automation commands: its state, its pages, its windows, and saved state.
enum DemoAutomation {
  @MainActor static var commands: [String: AutomationHost.Command] {
    let own: [String: AutomationHost.Command] = [
      "demo.inspect": { _ in inspect() },
      "demo.selectPage": { try await selectPage($0) },
      "demo.openWindow": { try openWindow($0) },
      "demo.immediateState": { _ in
        let form = ImmediateDemo.form.withLock { $0 }
        return ["clicks": .number(Double(ImmediateDemo.clicks.load(ordering: .relaxed))), "name": .string(form.name),
                "notifications": .bool(form.notifications), "volume": .number(Double(form.volume)), "about": .bool(form.about),
                "inspector": .bool(form.inspector)]
      },
      "state.save": { _ in try save() },
      "state.restore": { try await restore($0) },
    ]
    return own.merging(ChartAutomation.commands) { mine, _ in mine }.merging(FrameStatsAutomation.commands) { mine, _ in mine }
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  /// The selected page (the one most recently shown, or nil with no Demos window), the pages, the
  /// scenes and the open Demos windows.
  @MainActor static func inspect() -> AutomationValue {
    let windows = DemoWindows.shared.windows
    return [
      "selectedPage": windows.last.map { .string($0.page.rawValue) } ?? .null,
      "pages": .array(DemoPage.allCases.map { ["id": .string($0.rawValue), "title": .string($0.title)] }),
      "scenes": .array(AppScenes.all.map {
        ["id": .string($0.id), "title": .string($0.title), "kind": .string($0.kind == .group ? "group" : "single")]
      }),
      "windows": .array(windows.map {
        ["window": .string($0.id.uuidString), "scene": .string($0.sceneID), "selectedPage": .string($0.page.rawValue)]
      }),
    ]
  }

  /// The page for a name: its id ("codeEditor") or its title ("Code Editor"), either case.
  static func page(named name: String) throws -> DemoPage {
    let key = name.lowercased()
    if let page = DemoPage.allCases.first(where: { $0.rawValue.lowercased() == key || $0.title.lowercased() == key }) {
      return page
    }
    throw AutomationError("page_not_found", "No page named \(name).",
                          details: ["pages": .array(DemoPage.allCases.map { .string($0.rawValue) })])
  }

  @MainActor static func selectPage(_ a: AutomationValue) async throws -> AutomationValue {
    guard let name = a["page"].string else { throw invalid("demo.selectPage needs a page name.") }
    let page = try page(named: name)
    var window: UUID?
    if a["window"] != .null {
      guard let text = a["window"].string, let id = UUID(uuidString: text) else { throw invalid("window must be a window id from demo.inspect.") }
      window = id
    }
    try await DemoWindows.shared.select(page, window: window)
    return inspect()
  }

  @MainActor static func openWindow(_ a: AutomationValue) throws -> AutomationValue {
    guard let id = a["scene"].string else { throw invalid("demo.openWindow needs a scene id.") }
    guard let scene = AppScenes.all.first(where: { $0.id == id }) else {
      throw AutomationError("scene_not_found", "No scene with id \(id).",
                            details: ["scenes": .array(AppScenes.all.map { .string($0.id) })])
    }
    DemoApp.openWindow(scene: scene.id)
    return ["scene": .string(scene.id)]
  }

  // MARK: State

  @MainActor static func save() throws -> AutomationValue {
    let inspected = inspect()
    return ["selectedPage": inspected["selectedPage"], "windows": inspected["windows"]]
  }

  /// Shows the saved page in every Demos window, and in the ones opened after.
  @MainActor static func restore(_ a: AutomationValue) async throws -> AutomationValue {
    guard let name = a["selectedPage"].string else { return inspect() }
    let page = try page(named: name)
    UIStorage.set(page, for: Demos.selectedKey)
    try await DemoWindows.shared.select(page, window: nil)
    return inspect()
  }
}
