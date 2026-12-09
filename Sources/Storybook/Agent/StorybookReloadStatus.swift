import Foundation

/// The last hot reload, for the app graph (`mg://reload`) and the agent's app events.
///
/// `HotReload` (MetalGraphicsCore) posts InjectionNext's `INJECTION_BUNDLE_NOTIFICATION` once per
/// injected file and keeps no status of its own, so this observes the same notification from the
/// Storybook target: the smallest hook that needs no change to the core. A compile error never
/// reaches the app (InjectionNext reports it in its own window), so errors arrive through
/// `recordFailure`, which the agent's build and test runs call, and a reload that cannot apply
/// (docs/HotReload.md: a new stored property, a new override, a new story in the catalog) is
/// recorded with `needsRelaunch`.
@MainActor
final class StorybookReloadStatus {
  static let shared = StorybookReloadStatus()

  struct Reload: Equatable {
    var date: Date
    var files: [String]
    var errors: [String]
    var needsRelaunch: Bool
    var reason: String
  }

  private(set) var last: Reload?
  /// Moves on with every record, for the graph's stamp.
  private(set) var revision = 0
  /// Called after each record, with the reload (the agent posts its app event here).
  var onChange: ((Reload) -> Void)?
  private var observer: NSObjectProtocol?

  init() {}

  /// Listens for injections. Idempotent.
  func start() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: Notification.Name("INJECTION_BUNDLE_NOTIFICATION"), object: nil, queue: .main
    ) { [weak self] notification in
      let files = Self.files(in: notification)
      MainActor.assumeIsolated { self?.recordInjection(files: files) }
    }
  }

  /// The file names a notification carries (a path in `object`, or `userInfo` values), if any.
  nonisolated static func files(in notification: Notification) -> [String] {
    var names: [String] = []
    if let path = notification.object as? String { names.append(path) }
    if let info = notification.userInfo {
      for value in info.values {
        if let path = value as? String, path.hasSuffix(".swift") { names.append(path) }
      }
    }
    return names.map { URL(fileURLWithPath: $0).lastPathComponent }
  }

  func recordInjection(files: [String]) {
    // A reload of the catalog's file cannot add stories: they need a relaunch.
    let catalogEdited = files.contains("StoryRegistry.swift")
    record(Reload(date: Date(), files: files, errors: [], needsRelaunch: catalogEdited,
                  reason: catalogEdited ? "StoryRegistry.swift changed: new stories need a relaunch." : ""))
  }

  /// A reload that did not apply: its compiler errors, or that it needs a relaunch.
  func recordFailure(files: [String] = [], errors: [String], needsRelaunch: Bool = false, reason: String = "") {
    record(Reload(date: Date(), files: files, errors: errors, needsRelaunch: needsRelaunch, reason: reason))
  }

  func record(_ reload: Reload) {
    last = reload
    revision += 1
    onChange?(reload)
  }
}
