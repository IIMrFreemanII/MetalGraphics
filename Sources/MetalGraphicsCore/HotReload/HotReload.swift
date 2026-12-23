#if DEBUG
import Foundation

/// Debug-only hot reload: Swift edits through InjectionNext, shader and macro edits through our
/// own watchers. See `docs/HotReload.md`.
///
/// Nothing here runs per frame: every piece waits on a file or injection event, off the main
/// thread. Once per reload the main thread posts the rebuild to every window's thread.
@MainActor package enum HotReload {
  /// The repository root, from this file's location at compile time. Missing when the app was
  /// built on another machine, which turns the source watchers off.
  nonisolated static package let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HotReload
    .deletingLastPathComponent()  // MetalGraphicsLib
    .deletingLastPathComponent()  // Sources
    .deletingLastPathComponent()

  /// The packages whose sources reload: the running app's own, which may be in a repository of its
  /// own beside the library's, and the library.
  nonisolated static package var roots: [URL] {
    roots(app: appRoot(of: Bundle.main.executableURL ?? Bundle.main.bundleURL), library: repoRoot)
  }

  nonisolated static package func roots(app: URL?, library: URL) -> [URL] {
    guard let app, app.path != library.path else { return [library] }
    return [app, library]
  }

  /// The folders InjectionNext watches: each package's `Sources`, never its build folder, whose
  /// objects and logs change with every build and whose newest log would be taken for this app's,
  /// and the one `primeInjection` writes to.
  nonisolated static package func watched(_ roots: [URL]) -> [URL] {
    roots.map { root in
      let sources = root.appending(path: "Sources")
      return FileManager.default.fileExists(atPath: sources.path) ? sources : root
    } + [primeFolder]
  }
  nonisolated private static let primeFolder = FileManager.default.temporaryDirectory
    .appending(path: "MetalGraphicsHotReload")

  /// The folder of the package an executable was built from: the nearest one above it with a
  /// `Package.swift` (`.build/debug/App`, `build/App.app`), or the one Xcode's DerivedData names
  /// in its `info.plist`. Nil for an app copied elsewhere.
  nonisolated static package func appRoot(of executable: URL) -> URL? {
    var folder = executable.standardizedFileURL.deletingLastPathComponent()
    while folder.path != "/" {
      if holdsPackage(folder) { return folder }
      if let info = NSDictionary(contentsOf: folder.appending(path: "info.plist")),
        let path = info["WorkspacePath"] as? String
      {
        // The package's folder itself, or a workspace or project in it.
        var workspace = URL(fileURLWithPath: path)
        while workspace.path != "/", !holdsPackage(workspace) { workspace.deleteLastPathComponent() }
        return workspace.path == "/" ? nil : workspace
      }
      folder.deleteLastPathComponent()
    }
    return nil
  }
  nonisolated private static func holdsPackage(_ folder: URL) -> Bool {
    FileManager.default.fileExists(atPath: folder.appending(path: "Package.swift").path)
  }

  private static var started = false
  private static var watchers: [FileWatcher] = []
  private static var pendingRebuild: Task<Void, Never>?
  /// Injections still due from a macro reload, which re-injects every component file one at a
  /// time, about a second apart. The tree is rebuilt once, after the last of them.
  private static var awaitedInjections = 0

  /// Installs the injection observer and the source watchers, once for the whole app. Every
  /// window's renderer calls it; each reload then acts on every window in `WindowRegistry`, on the window's thread.
  /// The windows a reload rebuilds, and what runs once it was posted to them. A headless session
  /// sets both: its windows are in no `WindowRegistry`, and nothing steps them but a request.
  private static var windows: @MainActor () -> [WindowHandle] = { WindowRegistry.live }
  private static var rebuilt: @MainActor () -> Void = {}

  /// Hot reload in a headless automation session, which asks for it with
  /// `METALGRAPHICS_HOT_RELOAD=1`: the smoke and coverage runs of a debug build have no use for it.
  static package func startHeadless(
    windows: @escaping @MainActor () -> [WindowHandle], rebuilt: @escaping @MainActor () -> Void
  ) {
    guard ProcessInfo.processInfo.environment["METALGRAPHICS_HOT_RELOAD"] == "1" else { return }
    self.windows = windows
    self.rebuilt = rebuilt
    startIfNeeded()
  }

  /// Runs `body` on every open window's thread.
  static package func postToWindows(_ body: @escaping @Sendable (RootViewRenderer) -> Void) -> Int {
    let windows = self.windows()
    for window in windows { window.post(body) }
    self.rebuilt()
    return windows.count
  }

  static package func startIfNeeded() {
    guard !started else { return }
    started = true
    // A line at a time also into a log file (a launched session's), which would otherwise fill a
    // block first: a save's outcome is read there.
    setvbuf(stdout, nil, _IOLBF, 0)

    // The sources InjectionNext watches, separated by commas; a launch environment value, if any,
    // wins.
    let roots = self.roots
    try? FileManager.default.createDirectory(at: primeFolder, withIntermediateDirectories: true)
    // FSEvents names files by their real paths, and the temporary folder is behind a link.
    setenv("INJECTION_PROJECT_ROOT", watched(roots).map { $0.resolvingSymlinksInPath().path }.joined(separator: ","), 0)
    var injecting = false
    if let logs = buildLogs(of: Bundle.main.executableURL ?? Bundle.main.bundleURL, roots: roots) {
      useBuildLogs(logs)
      injecting = loadInjectionBundle()
      if injecting { primeInjection() }
    } else {
      print("🔥 HotReload: this build logged no compile commands, so Swift edits need a rebuild (see docs/HotReload.md)")
    }

    // Posted once per injected file.
    NotificationCenter.default.addObserver(
      forName: Notification.Name("INJECTION_BUNDLE_NOTIFICATION"), object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { injected() }
    }

    guard FileManager.default.fileExists(atPath: repoRoot.appending(path: "Sources/MetalGraphicsLib").path) else {
      print("🔥 HotReload: sources not found at \(repoRoot.path); shader and macro reload are off")
      return
    }
    watchers.append(ShaderReloader.watch(repoRoot.appending(path: "Sources/MetalGraphicsCore/Shaders")))
    if injecting, let macros = MacroReloader.watch(repoRoot: repoRoot, apps: roots.filter { $0 != repoRoot }) {
      watchers.append(macros)
    }
  }

  /// The bundle's file watcher takes the first change it hears of as its starting point and drops
  /// it, so the first save after a launch would do nothing. This gives it one of ours to drop.
  private static func primeInjection() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      try? Data("\(Date())\n".utf8).write(to: primeFolder.appending(path: "started"))
    }
  }

  /// Points the injection bundle at `logs`: left alone, it takes the last project built anywhere.
  /// For this run only (the argument domain is not saved).
  private static func useBuildLogs(_ logs: URL) {
    var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    // The bundle's key, and any file in the folder: it reads the folder's newest logs.
    arguments["HotReloadingBuildLogsDir"] = logs.appending(path: "build.xcactivitylog").path
    UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
  }
  /// The logs of the Xcode build that made `executable`: those of the DerivedData folder it is in,
  /// or, for an app packed from its package's `.build/xcode`, of that folder. The commands
  /// `Tools/hot-reload-build.py` kept there come first, as Xcode deletes older logs. Nil for a SwiftPM
  /// build, which logs no compile commands: another build's could inject code laid out differently.
  nonisolated static package func buildLogs(of executable: URL, roots: [URL]) -> URL? {
    var candidates = [URL]()
    var folder = executable.standardizedFileURL.deletingLastPathComponent()
    while folder.path != "/" {
      if folder.lastPathComponent == "Build" { candidates.append(folder.deletingLastPathComponent()) }
      if folder.pathExtension == "app" { candidates += roots.map { $0.appending(path: ".build/xcode") } }
      folder.deleteLastPathComponent()
    }
    return candidates.flatMap { [$0.appending(path: "HotReload"), $0.appending(path: "Logs/Build")] }
      .first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// InjectionNext is the maintained successor of InjectionIII; the latter is a fallback.
  private static func loadInjectionBundle() -> Bool {
    let bundles = [
      "/Applications/InjectionNext.app/Contents/Resources/macOSInjection.bundle",
      "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle",
    ]
    var installed = false
    for path in bundles where FileManager.default.fileExists(atPath: path) {
      installed = true
      do {
        try Bundle(path: path)?.loadAndReturnError()
        print("🔥 HotReload: loaded \(path)")
        return true
      } catch {
        // Usually library validation: the Debug app must not use the hardened runtime.
        print("🔥 HotReload: could not load \(path): \(error)")
      }
    }
    if !installed {
      print("🔥 HotReload: InjectionNext is not installed, so Swift edits need a rebuild (see docs/HotReload.md)")
    }
    return false
  }

  /// Called by `MacroReloader` just before it re-saves `count` files for re-injection.
  static package func expectInjections(_ count: Int) {
    awaitedInjections = count
  }

  private static func injected() {
    if awaitedInjections > 0 { awaitedInjections -= 1 }
    // Mid-batch, wait long enough to cover the next file's compile, so a file that fails to
    // inject cannot hold the rebuild back for good; otherwise rebuild after a short quiet period.
    scheduleRebuild(after: awaitedInjections > 0 ? .seconds(5) : .milliseconds(200))
  }

  private static func scheduleRebuild(after delay: Duration) {
    pendingRebuild?.cancel()
    pendingRebuild = Task {
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      awaitedInjections = 0
      let count = postToWindows { $0.hotReload() }
      print("🔥 HotReload: rebuilt the UI tree in \(count) window(s)")
    }
  }

  /// Runs a tool to completion, stdout and stderr merged. Blocks, so only call it off the main
  /// thread.
  nonisolated static package func run(_ arguments: [String], in directory: URL? = nil) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
    if let directory { process.currentDirectoryURL = directory }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
      try process.run()
    } catch {
      return (-1, String(describing: error))
    }
    // Read before waiting: a full pipe would otherwise block the tool forever.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  nonisolated static package func elapsed(since start: Date) -> String {
    String(format: "%.1f s", Date().timeIntervalSince(start))
  }
}
#endif
