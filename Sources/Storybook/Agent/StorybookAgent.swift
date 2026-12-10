import AppGraph
import AppKit
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The retained Storybook's agent back end: the shared session (`MetalGraphicsAgent`) run with
/// the Storybook's tools, graph provider, references, app events and relaunch path. The chat
/// panel is not here: everything reaches it through the `chat.*`, `agent.*` and `graph.*`
/// automation commands. See docs/AgentModulePlan.md, "Storybook's agent".
@MainActor
final class StorybookAgent {
  static let shared = StorybookAgent()

  let store: AgentChatStore
  let host: StorybookAgentHost
  let session: AgentSession
  /// The inline actions menus and the command palette offer (`StorybookActions`), and the hooks that show the chat.
  let actions = AgentActions()

  /// The comparisons of the last `golden_compare` per story, by appearance, for the graph.
  var lastGolden: [String: [String: StorybookGolden.Result]] = [:]
  /// Moves on with every check, for the graph's stamp.
  var checkRevision = 0
  /// The newest failed checks, newest last (the graph's `mg://check` nodes of the running turn).
  private(set) var failedChecks: [(title: String, story: StoryID?, detail: String)] = []

  /// Builds the project. Replaceable, so tests never run `swift build`.
  var build: (URL) async -> (ok: Bool, output: String) = { root in await StorybookAgent.runBuild(root) }
  /// Replaces this process with the new build, passing the state folder. Replaceable for tests.
  var replaceProcess: (_ stateFolder: URL) -> Void = { folder in StorybookAgent.exec(stateFolder: folder) }

  lazy var graph: AppGraphSession = AppGraphSession(providers: [
    StorybookGraphProvider(agent: self),
    ChatGraphProvider(store: store, catalog: StorybookAgentTools.catalog),
    AgentEventGraphProvider(inbox: session.events),
    WindowsGraphProvider(app: StorybookCanvas.headlessApp),
    DockGraphProvider(spaces: [StorybookDock.space]),
  ])

  init(store: AgentChatStore = .shared, environment: [String: String] = ProcessInfo.processInfo.environment,
       transportFactory: @escaping AgentTransportFactory = { ClaudeCLITransport() }) {
    self.store = store
    host = StorybookAgentHost()
    session = AgentSession(store: store, host: host, builtInRules: Self.builtInRules, environment: environment,
                           transportFactory: transportFactory)
    host.agent = self
    StorybookActions.install(actions)
    session.onRelaunch = { [weak self] record in
      Task { @MainActor in await self?.relaunch(record) }
    }
    StorybookReloadStatus.shared.onChange = { [weak self] reload in self?.reloaded(reload) }
    StorybookReloadStatus.shared.start()
  }

  // MARK: - Commands

  /// The agent's automation commands: `chat.*`, `agent.*` and `graph.*`, merged into the app's.
  static var commands: [String: AutomationHost.Command] {
    AgentAutomation.commands { shared.session }
      .merging(shared.actions.commands { shared.session }) { mine, _ in mine }
      .merging(AppGraphCommands.commands({ shared.graph }, baseline: { AgentCoreTools.endKey(shared.store.selectedChatID) })) { mine, _ in mine }
  }

  // MARK: - Project

  /// The package root: `METALGRAPHICS_SOURCE_ROOT`, else this file's place in the tree. Debug builds only;
  /// nil in Release or when the sources are not there.
  static var sourceRoot: URL? {
    #if DEBUG
    func valid(_ url: URL) -> URL? {
      FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) ? url : nil
    }
    if let root = ProcessInfo.processInfo.environment["METALGRAPHICS_SOURCE_ROOT"], !root.isEmpty {
      return valid(URL(fileURLWithPath: root, isDirectory: true))
    }
    // This file is Sources/Storybook/Agent/StorybookAgent.swift.
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    return valid(url)
    #else
    return nil
    #endif
  }

  static var launchProfile: AgentLaunchProfile {
    let root = sourceRoot
    return AgentLaunchProfile(toolServer: "storybook",
                              builtIns: root == nil ? [] : ["Read", "Edit", "Write", "Glob", "Grep", "Bash", "Skill"],
                              projectRoot: root)
  }

  static let builtInRules = AgentBuiltInRules(
    writeFolders: ["Sources/MetalGraphicsLib", "Sources/Storybook", "Sources/ImmediateUI", "Sources/ImmediateStorybook",
                   "DesignSystemWeb", "Tests"],
    autoCommands: [
      #"swift build( --product [A-Za-z]+)?"#,
      #"swift test --filter [A-Za-z0-9_.|'"-]+"#,
      #"swift test -c release --filter '?ImmediateBudgetTests\|ImmediatePassBenchTests'?"#,
      #"swift run Smoke( --(app|check) [A-Za-z0-9_.-]+)*"#,
      #"WRITE_COMPARISON=1 swift test --filter GoldenComparisonTests"#,
    ],
    readOnlyCommands: [#"git (status|diff|log)( .*)?"#, #"ls( .*)?"#],
    alwaysAskCommands: [#"swift test"#, #"python3 Tools/bench/run\.py.*"#],
    // The Storybook's agent code outside Sources/Storybook/Agent and its tests: the chat panel's
    // canvas layers and the agent's test files.
    protectedPaths: AgentBuiltInRules.agentOwnPaths + [
      "Sources/Storybook/UI/CanvasOverlay.swift", "Sources/Storybook/UI/InlineEditLayer.swift",
      "Tests/StorybookTests/StorybookAgentTests.swift", "Tests/StorybookTests/StorybookChatTests.swift",
      "Tests/StorybookTests/StorybookInlineEditTests.swift", "Tests/StorybookTests/StorybookParityTests.swift",
    ]
  )

  static let systemPrompt = """
  You are the component agent inside Storybook, the gallery of MetalGraphics' design-system components. Its tools act \
  on the running app: story_select shows a story, story_inspect reads its args, controls, canvas tree and settings, \
  story_set_args edits the args as the Controls panel does, canvas_capture returns a picture of the canvas (optionally \
  one node outlined), golden_compare checks the story against its golden images, interactions_run plays its play \
  function with real pointer events, design_reference gives the component's DesignSystemWeb entry and boards, \
  theme_tokens the names a component must draw with, parity_compare compares the story with its ImmediateStorybook \
  copy, ref_read reads an mg:// reference, golden_update re-records goldens and app_relaunch rebuilds and restarts the app.

  Edit the project's sources with Edit and Write, only inside the folders you are allowed to change, and follow the \
  project's CLAUDE.md and its skills (design-system, performance, ui-tests): take every colour, size and font from the \
  theme, reuse the library's components, and keep each component's story, golden and DesignSystemWeb entry in step. \
  After an edit, hot reload applies it and an app event reports what happened. When the mg://reload node or an event \
  says a relaunch is needed, call app_relaunch and end your turn: the app builds, restarts and continues this chat. \
  Goldens change only through golden_update, which always asks the user.

  Parity: every component also has an immediate-mode story in ImmediateStorybook (Sources/ImmediateUI widgets, \
  Sources/ImmediateStorybook stories) with the same names and args. parity_compare draws the shown story there and \
  returns both pictures, the share of pixels that differ and the regions; fix layout differences in those regions \
  and leave antialiasing noise. docs/ImmediateStorybookComparison.md lists the current gaps. After changing \
  immediate code, run its story tests and, for a frame pass, the release budgets.

  Building and testing: use build (compiler diagnostics as mg://source references) and run_tests (filter: a target, \
  class or method; affected: true runs the suites the files you edited can break) instead of swift build or swift \
  test through Bash: they come back parsed and need no approval in Auto. The whole suite (run_tests with neither) \
  takes 8–10 minutes and asks the user; run it only when asked.

  Building from the design: the design system's boards are DesignSystemWeb/boards/*.html and the components' web \
  versions DesignSystemWeb/src with their entries in DesignSystemWeb/meta.mjs (design_reference reads them; a board \
  the user attaches is an mg://board reference). To build a component: read the board and the closest existing \
  components; if the board for it is missing, draw the board first (an HTML board in DesignSystemWeb/boards like the \
  others) and show it to the user; then build the retained component in Sources/MetalGraphicsLib (public, with the \
  web version's props), its story in Sources/Storybook/Stories, its immediate widget and story, and its web version \
  and meta.mjs entry, so both ParityTests pass; record goldens with golden_update. Check each step with canvas_capture \
  and parity_compare. A bug you reproduce with ui_act on the canvas becomes an Interactions test: record_play turns \
  the turn's clicks into the story's play steps; propose them in both Storybooks. To see a board, call board_capture (appearance light or dark; section one of the headings \
  design_reference lists for it) and compare it with canvas_capture of the story.

  """

  // MARK: - Checks and reloads

  /// Records a check's outcome for the graph and, when it failed, posts the app event.
  func checked(_ title: String, story: StoryID?, passed: Bool, detail: String) {
    checkRevision += 1
    guard !passed else { return }
    failedChecks.append((title, story, detail))
    if failedChecks.count > 20 { failedChecks.removeFirst(failedChecks.count - 20) }
    session.post(kind: "check_failed", title: title, detail: detail,
                 subject: story.map { AgentReference.story($0.component, $0.story) }, toRunningTurn: true)
  }

  private func reloaded(_ reload: StorybookReloadStatus.Reload) {
    let subject = reload.files.first.map { AgentReference.source($0) }
    if !reload.errors.isEmpty {
      session.post(kind: "reload_failed", title: "Hot reload failed", detail: reload.errors.joined(separator: "\n"),
                   subject: subject, toRunningTurn: true)
    } else {
      var detail = reload.files.isEmpty ? "Code was injected." : "Injected: " + reload.files.joined(separator: ", ")
      if reload.needsRelaunch { detail += "\nA relaunch is needed: " + reload.reason }
      session.post(kind: "reload", title: reload.needsRelaunch ? "Hot reload applied; relaunch needed" : "Hot reload applied",
                   detail: detail, subject: subject, toRunningTurn: true)
    }
  }

  // MARK: - Relaunch

  /// `app_relaunch` ended its turn: build while running, then replace this process (or send the
  /// errors back as a new turn).
  func relaunch(_ record: AgentResumeRecord) async {
    guard let root = Self.sourceRoot else {
      session.post(kind: "build", title: "Relaunch unavailable", detail: "This build has no source tree to build.", toRunningTurn: false)
      return
    }
    store.setStatus("Building Storybook…")
    let result = await build(root)
    store.setStatus(nil)
    guard result.ok else {
      let errors = Self.errors(in: result.output)
      session.post(kind: "build", title: "Build failed", detail: errors, toRunningTurn: false)
      try? await session.send(.init(text: "The build failed:\n" + errors), chat: record.chatID)
      return
    }
    let folder: URL
    do {
      folder = try await saveStateForRelaunch(record)
    } catch {
      session.post(kind: "build", title: "Relaunch failed", detail: "The state could not be saved: \(error)", toRunningTurn: false)
      return
    }
    session.shutDown()
    replaceProcess(folder)
  }

  /// The state the new process comes back with, and the resume record, in a fresh folder:
  /// what `state save` writes (defaults, windows, the app's own `state.save`) plus `agent-resume.json`.
  func saveStateForRelaunch(_ record: AgentResumeRecord) async throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("storybook-relaunch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    RetainedApplication.current?.saveWindows()
    DockSpace.saveAllNow()
    let domain = UIStorage.defaults.persistentDomain(forName: AutomationPreferences.domainName) ?? [:]
    try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)
      .write(to: folder.appendingPathComponent("defaults.plist"))
    let app = try StorybookAutomation.save(["directory": .string(folder.path)])
    let saved: AutomationValue = ["process": .string(ProcessInfo.processInfo.processName), "windows": .array([]), "app": app]
    try JSONEncoder().encode(saved).write(to: folder.appendingPathComponent("state.json"))
    try record.write(to: folder)
    return folder
  }

  /// At startup: the state folder a relaunch left (`METALGRAPHICS_AUTOMATION_STATE`) restores the
  /// story, and its resume record continues the chat. Call after the windows are up.
  func resumeIfRelaunched(environment: [String: String] = ProcessInfo.processInfo.environment) async {
    guard let path = environment["METALGRAPHICS_AUTOMATION_STATE"], !path.isEmpty else { return }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    if let data = try? Data(contentsOf: folder.appendingPathComponent("state.json")),
       let state = try? JSONDecoder().decode(AutomationValue.self, from: data), state["app"] != .null {
      _ = try? StorybookAutomation.restore(state["app"])
    }
    guard let record = AgentResumeRecord.take(from: folder) else { return }
    try? await session.resume(record, message: "Storybook relaunched with your change (\(record.reason)); continue.")
  }

  nonisolated static func errors(in output: String) -> String {
    let lines = output.split(separator: "\n").filter { $0.contains("error:") }.map(String.init)
    let text = (lines.isEmpty ? Array(output.split(separator: "\n").suffix(20).map(String.init)) : lines).prefix(40).joined(separator: "\n")
    return String(text.prefix(6_000))
  }

  nonisolated static func runBuild(_ root: URL) async -> (ok: Bool, output: String) {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", "build", "--product", "Storybook"]
        process.currentDirectoryURL = root
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch {
          continuation.resume(returning: (false, "swift build could not start: \(error)"))
          return
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        continuation.resume(returning: (process.terminationStatus == 0, String(decoding: data, as: UTF8.self)))
      }
    }
  }

  /// Starts the freshly built executable with the state folder, then ends this process.
  static func exec(stateFolder: URL) {
    guard let path = Bundle.main.executablePath else { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = Array(CommandLine.arguments.dropFirst())
    var environment = ProcessInfo.processInfo.environment
    environment["METALGRAPHICS_AUTOMATION_STATE"] = stateFolder.path
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch { return }
    exit(0)
  }
}
