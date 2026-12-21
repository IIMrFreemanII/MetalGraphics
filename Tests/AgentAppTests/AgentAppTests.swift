@testable import AgentApp
import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import XCTest

/// The Agent app's model against an app served in process: connecting (its own session on the
/// app's host), the app's events, picks and item actions handed over, and `app_relaunch` answered
/// here: built, replaced, reconnected and restored inside the call, or a failed build that leaves
/// the app running.
@MainActor
final class AgentAppTests: XCTestCase {
  private var tiny: TinyHost!
  private var target: AgentSession!
  private var model: AgentAppModel!
  private var pids: [Int32] = [100]
  /// A second app, "Tool2": it appears in `discover` only in the tests that fill `pids2`.
  private var tiny2: TinyHost!
  private var target2: AgentSession!
  private var pids2: [Int32] = []
  private final class Built: @unchecked Sendable { var product = "" }
  private let built = Built()
  private var terminated: [Int32] = []
  private var reconnected: [Int32] = []
  private var remembered: String?
  private var launchedExecutables: [String] = []
  private final class Build: @unchecked Sendable { var status: Int32 = 0 }
  private let build = Build()
  private var buildStatus: Int32 {
    get { build.status }
    set { build.status = newValue }
  }

  func testTheAgentAppLaunchesEveryAppThatServesALink() {
    XCTAssertEqual(AgentAppModel.Environment().launchable, ["Storybook", "ImmediateStorybook", "Demo"])
  }

  override func setUp() async throws {
    tiny = TinyHost()
    target = AgentSession(store: AgentChatStore(directory: nil), host: tiny)
    let server = target.link
    tiny2 = TinyHost(name: "Tool2")
    target2 = AgentSession(store: AgentChatStore(directory: nil), host: tiny2)
    let server2 = target2.link
    model = AgentAppModel()
    var environment = AgentAppModel.Environment()
    environment.discover = { [unowned self] in
      self.pids.map { AgentAppModel.LinkedApp(app: "Tiny", pid: $0, socket: "tiny-\($0)") }
        + self.pids2.map { AgentAppModel.LinkedApp(app: "Tool2", pid: $0, socket: "tool2-\($0)") }
    }
    environment.makeLink = { InProcessAgentLink($0.app == "Tool2" ? server2 : server) }
    environment.reconnect = { [unowned self] _, app in self.reconnected.append(app.pid) }
    environment.store = { _ in AgentChatStore(directory: nil) }
    environment.sessionEnvironment = ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"]
    environment.pollInterval = 0
    environment.relaunchTimeout = 2
    let build = self.build
    environment.launchable = ["Tiny"]
    let built = self.built
    environment.sourceRoot = URL(fileURLWithPath: "/tmp/tiny-root")
    environment.rememberedApp = { [unowned self] in self.remembered }
    environment.remember = { [unowned self] in self.remembered = $0 }
    let counter = BuildCounter.shared
    counter.count = 0
    environment.run = AgentProcessRunner { arguments, _, _ in
      counter.count += 1
      XCTAssertEqual(arguments.prefix(3), ["swift", "build", "--product"])
      built.product = arguments.last ?? ""
      return build.status == 0 ? .init(output: "Build complete!", status: 0, seconds: 1.5)
        : .init(output: "/tmp/tiny/Sources/A.swift:3:7: error: cannot find 'x' in scope", status: 1, seconds: 0.5)
    }
    environment.launch = { [unowned self] executable, _ in
      self.launchedExecutables.append(executable)
      if built.product == "Tool2" {
        self.pids2 = [201]
        return 201
      }
      self.pids = [200]
      return 200
    }
    environment.terminate = { [unowned self] pid in self.terminated.append(pid) }
    environment.knownApps = { [unowned self] in self.known }
    environment.rememberKnownApps = { [unowned self] in self.known = $0 }
    environment.executableProducts = { _ in ["Tool2", "Tool2Smoke"] }
    environment.siblingApps = []
    model.environment = environment
  }

  /// Apps in packages of their own, kept in memory here (the app keeps them in its preferences).
  private var known: [AgentAppModel.KnownApp] = []

  /// A package folder with a manifest, as "Add App Folder…" takes.
  private func packageFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-known-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "// swift-tools-version: 6.3".write(to: folder.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }

  func testAnAppFolderAddsItsAppsAndLaunchesThemThere() async throws {
    let folder = try packageFolder()
    let added = try await model.addApps(folder: folder)
    XCTAssertEqual(added.map(\.app), ["Tool2"], "the …Smoke runner is not an app")
    XCTAssertTrue(model.launchableApps.contains(AgentAppModel.LaunchableApp(app: "Tool2", pid: nil, folder: folder.standardizedFileURL.path)))
    try await model.launch(app: "Tool2")
    XCTAssertEqual(launchedExecutables, [folder.standardizedFileURL.appendingPathComponent(".build/debug/Tool2").path])
    XCTAssertEqual(model.connection?.app.app, "Tool2")
  }

  // MARK: - Apps that build their own way

  func testAnEntrySavedBeforeBuildCommandsDecodesWithSwiftBuild() throws {
    let old = try JSONDecoder().decode([AgentAppModel.KnownApp].self, from: Data(#"[{"app":"Tool2","folder":"/x/Tool2"}]"#.utf8))
    XCTAssertEqual(old, [AgentAppModel.KnownApp(app: "Tool2", folder: "/x/Tool2")])
    XCTAssertEqual(old[0].buildCommand, ["swift", "build", "--product", "Tool2"])
    XCTAssertEqual(old[0].executablePath, "/x/Tool2/.build/debug/Tool2")
    let own = AgentAppModel.KnownApp(app: "Tool2", folder: "/x/Tool2", build: ["scripts/build.sh"], executable: "build/Tool2.app/Contents/MacOS/Tool2")
    let saved = try JSONEncoder().encode([own])
    XCTAssertEqual(try JSONDecoder().decode([AgentAppModel.KnownApp].self, from: saved), [own])
    XCTAssertEqual(own.buildCommand, ["scripts/build.sh"])
    XCTAssertEqual(own.executablePath, "/x/Tool2/build/Tool2.app/Contents/MacOS/Tool2")
  }

  func testAIStudioIsASiblingThatBuildsWithItsScript() {
    let siblings = AgentAppModel.Environment().siblingApps
    XCTAssertEqual(siblings, [AgentAppModel.KnownApp(app: "AIStudio", folder: "../AIStudio", build: ["scripts/build-app.sh", "Debug"],
                                                     executable: "build/AIStudio.app/Contents/MacOS/AIStudio")])
  }

  /// A source root with a sibling package folder beside it; `Tool2` is that sibling, built with a script.
  private func siblingLayout() throws -> (root: URL, sibling: URL) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("agent-siblings-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("Library", isDirectory: true)
    let sibling = base.appendingPathComponent("Tool2App", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: base) }
    model.environment.sourceRoot = root
    model.environment.siblingApps = [AgentAppModel.KnownApp(app: "Tool2", folder: "../Tool2App", build: ["scripts/build-app.sh", "Debug"],
                                                            executable: "build/Tool2.app/Contents/MacOS/Tool2")]
    return (root, sibling.standardizedFileURL)
  }

  private final class Commands: @unchecked Sendable {
    var ran: [([String], String)] = []
  }

  /// Records each command and the folder it ran in; the launched app is Tool2.
  private func recordCommands() -> Commands {
    let commands = Commands()
    let built = self.built
    model.environment.run = AgentProcessRunner { arguments, folder, _ in
      commands.ran.append((arguments, folder.standardizedFileURL.path))
      built.product = "Tool2"
      return .init(output: "** BUILD SUCCEEDED **", status: 0, seconds: 1)
    }
    return commands
  }

  func testASiblingFoundBesideTheSourceRootLaunchesWithItsOwnBuildAndExecutable() async throws {
    let (_, sibling) = try siblingLayout()
    let commands = recordCommands()
    XCTAssertTrue(model.launchableApps.contains(AgentAppModel.LaunchableApp(app: "Tool2", pid: nil, folder: sibling.path)))
    try await model.launch(app: "Tool2")
    XCTAssertEqual(commands.ran.map(\.0), [["scripts/build-app.sh", "Debug"]])
    XCTAssertEqual(commands.ran.map(\.1), [sibling.path])
    XCTAssertEqual(launchedExecutables, [sibling.appendingPathComponent("build/Tool2.app/Contents/MacOS/Tool2").path])
    XCTAssertEqual(model.connection?.app.app, "Tool2")
  }

  func testASiblingWhoseFolderIsMissingIsNotListed() throws {
    _ = try siblingLayout()
    model.environment.siblingApps[0].folder = "../Elsewhere"
    XCTAssertFalse(model.launchableApps.contains { $0.app == "Tool2" })
  }

  func testARememberedEntryOfASiblingBuildsWithTheSiblingsCommandInItsOwnFolder() async throws {
    _ = try siblingLayout()
    let worktree = try packageFolder()  // the app connected from another checkout
    known = [AgentAppModel.KnownApp(app: "Tool2", folder: worktree.standardizedFileURL.path)]
    let commands = recordCommands()
    try await model.launch(app: "Tool2")
    XCTAssertEqual(commands.ran.map(\.0), [["scripts/build-app.sh", "Debug"]])
    XCTAssertEqual(commands.ran.map(\.1), [worktree.standardizedFileURL.path])
    XCTAssertEqual(launchedExecutables, [worktree.standardizedFileURL.appendingPathComponent("build/Tool2.app/Contents/MacOS/Tool2").path])
    XCTAssertEqual(model.launchableApps.filter { $0.app == "Tool2" }.count, 1, "listed once")
  }

  func testRelaunchOfASiblingBuildsWithItsCommand() async throws {
    _ = try siblingLayout()
    pids2 = [300]
    try model.connect(app: "Tool2")
    let commands = recordCommands()
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let outcome = await model.relaunch(reason: "x", turn: turn)
    XCTAssertFalse(outcome.isError, outcome.recordText)
    XCTAssertEqual(commands.ran.map(\.0), [["scripts/build-app.sh", "Debug"]])
    XCTAssertEqual(commands.ran.map(\.1), [tiny2.root.standardizedFileURL.path], "in the running app's own folder")
  }

  func testAnAppFolderNeedsAPackage() async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-empty-\(UUID().uuidString)")
    do {
      try await model.addApps(folder: folder)
      XCTFail("addApps should throw")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "no_package")
    } catch { XCTFail("\(error)") }
  }

  func testForgettingAnAddedApp() async throws {
    try await model.addApps(folder: try packageFolder())
    model.forgetApp("Tool2")
    XCTAssertFalse(model.launchableApps.contains { $0.app == "Tool2" })
  }

  func testConnectingRemembersAnAppFromAnotherFolderButNotABuiltInOne() throws {
    pids2 = [300]
    try model.connect(app: "Tool2")
    XCTAssertEqual(known, [AgentAppModel.KnownApp(app: "Tool2", folder: tiny2.root.standardizedFileURL.path)])
    try model.connect(app: "Tiny")  // built in (launchable), though its folder is another
    XCTAssertEqual(known.map(\.app), ["Tool2"])
  }

  private final class BuildCounter: @unchecked Sendable {
    static let shared = BuildCounter()
    var count = 0
  }

  func testLaunchBuildsStartsAndConnectsToAnAppThatIsNotRunning() async throws {
    pids = []
    try await model.launch(app: "Tiny")
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(launchedExecutables, ["/tmp/tiny-root/.build/debug/Tiny"])
    XCTAssertEqual(remembered, "Tiny")
    XCTAssertEqual(model.launchableApps, [AgentAppModel.LaunchableApp(app: "Tiny", pid: 200)])
  }

  func testLaunchOfARunningAppOnlyConnects() async throws {
    pids = [100]
    try await model.launch(app: "Tiny")
    XCTAssertEqual(BuildCounter.shared.count, 0)
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(model.connection?.app.pid, 100)
    XCTAssertEqual(launchedExecutables, [])
  }

  func testAFailedLaunchBuildSaysSoAndStartsNothing() async throws {
    pids = []
    buildStatus = 1
    do {
      try await model.launch(app: "Tiny")
      XCTFail("launch should throw")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "build_failed")
    }
    guard case .failed(let message) = model.phase else { return XCTFail("phase \(model.phase)") }
    XCTAssertTrue(message.contains("did not build"), message)
    XCTAssertEqual(launchedExecutables, [])
  }

  func testLaunchRefusesAnAppItDoesNotKnow() async throws {
    pids = []
    do {
      try await model.launch(app: "Nope")
      XCTFail("launch should throw")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "not_launchable")
    }
  }

  func testLaunchableAppsListsNotRunningApps() {
    pids = []
    model.refreshApps()
    XCTAssertEqual(model.launchableApps, [AgentAppModel.LaunchableApp(app: "Tiny", pid: nil)])
  }

  override func tearDown() async throws {
    while !model.connections.isEmpty { model.disconnect() }
  }

  func testConnectingGivesTheAppItsOwnSessionOnItsHost() throws {
    try model.connect(app: "Tiny")
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(model.status, "Tiny · connected")
    let connection = try XCTUnwrap(model.connection)
    XCTAssertEqual(connection.remote.appName, "Tiny")
    XCTAssertNotNil(connection.remote.catalog.definition("count"))
    XCTAssertTrue(connection.remote.catalog.definition("app_relaunch")?.description.contains("then continue") == true,
                  "the Agent app's app_relaunch: the turn goes on")
    XCTAssertTrue(target.link.attached)
    XCTAssertTrue(model.session === connection.session)
    XCTAssertThrowsError(try model.connect(app: "Nope"))
  }

  func testTheAppsEventsPicksAndActionsAreHandedOver() async throws {
    target.post(kind: "reload", title: "Before connecting", toRunningTurn: false)
    try model.connect(app: "Tiny")
    target.post(kind: "reload_failed", title: "Button.swift did not reload", toRunningTurn: false)
    XCTAssertTrue(target.link.forward(text: "Why is this misaligned?", mode: .ask, references: [.component("Counter")]))
    AgentComposerInbox.shared.insert([.component("Picked")])
    await model.pollOnce()
    let session = try XCTUnwrap(model.connection?.session)
    let events = session.store.selectedChat.idleEvents ?? []
    XCTAssertEqual(events.map(\.title), ["Button.swift did not reload"], "only the events after connecting")
    let sent = session.store.summaries.compactMap { session.store.chat($0.id) }.flatMap(\.turns).map(\.message.text)
    XCTAssertTrue(sent.contains("Why is this misaligned?"), "\(sent)")
    XCTAssertTrue(AgentComposerInbox.shared.take().contains(.component("Picked")))
  }

  func testAnActionQueuedBeforeTheAgentAppAttachedRunsAfterItConnects() async throws {
    target.link.servesForTesting = true
    target.link.openAgentApp = { true }
    XCTAssertTrue(target.link.forward(text: "Explain", mode: .ask, references: []))
    try model.connect(app: "Tiny")
    await model.pollOnce()
    let session = try XCTUnwrap(model.connection?.session)
    let sent = session.store.summaries.compactMap { session.store.chat($0.id) }.flatMap(\.turns).map(\.message.text)
    XCTAssertTrue(sent.contains("Explain"), "\(sent)")
  }

  func testConnectToRequestConnectsAndActivates() async throws {
    var activated = 0
    model.environment.activate = { activated += 1 }
    let reply = model.handleAgentAppRequest(["op": "agent.connectTo", "app": "Tiny"])
    XCTAssertEqual(reply["accepted"], true)
    for _ in 0..<100 where activated == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(model.connection?.app.app, "Tiny")
    XCTAssertEqual(activated, 1)
    XCTAssertNotNil(model.handleAgentAppRequest(["op": "nope"])["error"].object)
  }

  func testRelaunchReplacesTheAppAndRestoresItsStateInTheSameCall() async throws {
    try model.connect(app: "Tiny")
    tiny.counter = 7
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let outcome = await model.relaunch(reason: "a new stored property", turn: turn)
    XCTAssertFalse(outcome.isError, outcome.recordText)
    let value = try JSONDecoder().decode(AutomationValue.self, from: Data(outcome.recordText.utf8))
    XCTAssertEqual(value["relaunched"], true)
    XCTAssertEqual(value["stateRestored"], true)
    XCTAssertEqual(terminated, [100])
    XCTAssertEqual(reconnected, [200])
    XCTAssertEqual(model.connection?.app.pid, 200)
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(tiny.restored, [7])
  }

  func testAFailedBuildLeavesTheAppRunningAndReturnsTheDiagnostics() async throws {
    try model.connect(app: "Tiny")
    buildStatus = 1
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let outcome = await model.relaunch(reason: "x", turn: turn)
    XCTAssertTrue(outcome.isError)
    XCTAssertTrue(outcome.recordText.contains("cannot find 'x' in scope"), outcome.recordText)
    XCTAssertEqual(terminated, [])
    XCTAssertEqual(model.phase, .connected)
  }

  func testWhenTheAppQuitsTheConnectionWaitsAndReattachesToItsNextInstance() async throws {
    try model.connect(app: "Tiny")
    let session = try XCTUnwrap(model.connection?.session)
    model.refreshApps()
    XCTAssertEqual(model.phase, .connected, "the app still serves its link")

    pids = []
    model.refreshApps()
    XCTAssertEqual(model.phase, .waiting)
    XCTAssertEqual(model.status, "Tiny quit · waiting for it to come back")
    XCTAssertTrue(model.session === session, "the connection and its chats stay")
    let status = try await XCTUnwrap(AgentApp.automationCommands["agent.status"])(.null)
    XCTAssertNotNil(status["phase"].string)

    target.post(kind: "reload", title: "Before reattaching", toRunningTurn: false)
    pids = [300]
    await model.pollOnce()  // headless: the poller looks again while waiting
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(reconnected, [300])
    XCTAssertEqual(model.connection?.app.pid, 300)
    XCTAssertTrue(model.session === session, "the same session: a running turn goes on")
    XCTAssertTrue(target.link.attached)
    target.post(kind: "reload_failed", title: "After reattaching", toRunningTurn: false)
    await model.pollOnce()
    XCTAssertEqual((session.store.selectedChat.idleEvents ?? []).map(\.title), ["After reattaching"],
                   "only the new process's events after reattaching")
  }

  func testAQuitAppIsReplacedByAnotherInstanceAtOnce() throws {
    try model.connect(app: "Tiny")
    pids = [400]
    model.refreshApps()
    XCTAssertEqual(model.phase, .connected, "no waiting when another instance serves a link")
    XCTAssertEqual(model.connection?.app.pid, 400)
  }

  // MARK: - Several connections

  private func connectBoth() throws -> (a: AgentAppModel.Connection, b: AgentAppModel.Connection) {
    pids2 = [101]
    try model.connect(app: "Tiny")
    try model.connect(app: "Tool2")
    return (try XCTUnwrap(model.connections.first { $0.app.app == "Tiny" }), try XCTUnwrap(model.connections.first { $0.app.app == "Tool2" }))
  }

  func testConnectingToAnotherAppKeepsTheFirstAndSelectsTheNew() throws {
    let (a, b) = try connectBoth()
    XCTAssertEqual(model.connections.count, 2)
    XCTAssertEqual(model.selectedApp, "Tool2")
    XCTAssertTrue(model.connection === b)
    XCTAssertTrue(model.session === b.session)
    XCTAssertEqual(AgentAppModel.view.connectedApps, ["Tiny", "Tool2"])
    XCTAssertEqual(AgentAppModel.view.connected, "Tool2")
    XCTAssertEqual(a.phase, .connected)
    XCTAssertTrue(target.link.attached)
    XCTAssertTrue(target2.link.attached)
    let before = AgentAppModel.view.connection

    try model.connect(app: "Tiny")
    XCTAssertEqual(model.connections.count, 2, "no new connection")
    XCTAssertTrue(model.connection === a)
    XCTAssertEqual(model.selectedApp, "Tiny")
    XCTAssertNotEqual(AgentAppModel.view.connection, before, "the window swaps its chat when the selection changes")
    XCTAssertEqual(remembered, "Tiny")
  }

  func testPollOnceHandsEachAppItsOwnMessages() async throws {
    let (a, b) = try connectBoth()
    XCTAssertTrue(target.link.forward(text: "for Tiny", mode: .ask, references: []))
    XCTAssertTrue(target2.link.forward(text: "for Tool2", mode: .ask, references: []))
    await model.pollOnce()
    func sent(_ session: AgentSession) -> [String] {
      session.store.summaries.compactMap { session.store.chat($0.id) }.flatMap(\.turns).map(\.message.text)
    }
    XCTAssertEqual(sent(a.session).filter { $0.hasPrefix("for ") }, ["for Tiny"])
    XCTAssertEqual(sent(b.session).filter { $0.hasPrefix("for ") }, ["for Tool2"])
  }

  func testDisconnectingOneAppLeavesTheOtherConnectedAndSelected() throws {
    let (a, _) = try connectBoth()
    model.disconnect(app: "Tool2")
    XCTAssertEqual(model.connections.count, 1)
    XCTAssertTrue(model.connection === a)
    XCTAssertEqual(model.selectedApp, "Tiny")
    XCTAssertEqual(model.phase, .connected)
    XCTAssertFalse(target2.link.attached)
    XCTAssertTrue(target.link.attached)
    model.disconnect(app: "Tiny")
    XCTAssertNil(model.selectedApp)
    XCTAssertEqual(model.phase, .disconnected)
  }

  func testRelaunchThroughOneAppsInterceptRelaunchesOnlyThatApp() async throws {
    let (a, b) = try connectBoth()
    let intercept = try XCTUnwrap(b.remote.intercept)
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let result = await intercept("app_relaunch", ["reason": "x"], turn)
    let outcome = try XCTUnwrap(result)
    XCTAssertFalse(outcome.isError, outcome.recordText)
    XCTAssertEqual(b.app.pid, 201)
    XCTAssertEqual(b.phase, .connected)
    XCTAssertEqual(terminated, [101])
    XCTAssertEqual(a.app.pid, 100, "the other app is untouched")
    XCTAssertEqual(a.phase, .connected)
  }

  func testOneAppQuittingWaitsWhileTheOtherStaysConnected() throws {
    let (a, b) = try connectBoth()
    pids2 = []
    model.refreshApps()
    XCTAssertEqual(b.phase, .waiting)
    XCTAssertEqual(a.phase, .connected)
    XCTAssertEqual(model.connections.count, 2)
  }

  func testAgentStatusListsEveryConnection() async throws {
    let shared = AgentAppModel.shared
    let saved = shared.environment
    shared.environment = model.environment
    defer {
      while !shared.connections.isEmpty { shared.disconnect() }
      shared.environment = saved
    }
    pids2 = [101]
    try shared.connect(app: "Tiny")
    try shared.connect(app: "Tool2")
    try shared.connect(app: "Tiny")
    let commands = AgentApp.automationCommands
    let status = try await XCTUnwrap(commands["agent.status"])(.null)
    let rows = status["connections"].array ?? []
    XCTAssertEqual(rows.compactMap { $0["app"].string }, ["Tiny", "Tool2"])
    XCTAssertEqual(rows.compactMap { $0["selected"].bool }, [true, false])
    XCTAssertEqual(rows.compactMap { $0["phase"].string }, ["connected", "connected"])
    XCTAssertEqual(status["connected"].string, "Tiny")
    let apps = try await XCTUnwrap(commands["agent.apps"])(.null)
    XCTAssertEqual((apps["connections"].array ?? []).compactMap(\.string), ["Tiny", "Tool2"])

    _ = try await XCTUnwrap(commands["agent.disconnect"])(["app": "Tiny"])
    XCTAssertEqual(shared.connections.map(\.app.app), ["Tool2"])
    XCTAssertEqual(shared.selectedApp, "Tool2")
    do {
      _ = try await XCTUnwrap(commands["agent.disconnect"])(["app": "Nope"])
      XCTFail("an unknown app is invalid")
    } catch {}
    _ = try await XCTUnwrap(commands["agent.disconnect"])(.null)
    XCTAssertTrue(shared.connections.isEmpty)
  }

  func testTheAutomationCommandsReportTheApps() async throws {
    let apps = try await XCTUnwrap(AgentApp.automationCommands["agent.apps"])(.null)
    XCTAssertNotNil(apps["apps"].array)
    XCTAssertNotNil(AgentApp.automationCommands["chat.send"])
    XCTAssertNotNil(AgentApp.automationCommands["agent.connect"])
  }
}

/// A small app: a counter, one tool, `app_relaunch`, snapshots.
@MainActor
final class TinyHost: AgentSessionHost {
  var counter = 0
  var restored: [Int] = []
  /// What every call reports it touched, the references it was asked a snapshot of, and the tools it ran.
  var touched: [AgentReference] = []
  var snapshots: [AgentReference] = []
  var calls: [String] = []
  let name: String
  init(name: String = "Tiny") { self.name = name }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("tiny", isDirectory: true)
  var appName: String { name }
  var launchProfile: AgentLaunchProfile { AgentLaunchProfile(toolServer: name.lowercased(), projectRoot: root) }
  var systemPrompt: String { "Tiny." }
  var catalog: AgentToolCatalog {
    AgentToolCatalog(definitions: [
      AgentToolDefinition(name: "count", description: "Count", schema: AgentSchema.object([:]), effect: .document),
      AgentToolDefinition(name: "app_relaunch", description: "Relaunch after this turn.", schema: AgentSchema.object(["reason": AgentSchema.string]), effect: .process),
    ] + AgentCoreTools.state)
  }
  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    snapshots.append(reference)
    return (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: [:]), nil)
  }
  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    counter += 1
    calls.append(tool)
    var outcome = AgentToolOutcome.json(["counter": .number(Double(counter))])
    outcome.touched = touched
    return outcome
  }
  func captureState() throws -> AutomationValue { ["counter": .number(Double(counter))] }
  func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws { restored.append(Int(state["counter"].number ?? 0)) }
}

import MetalGraphicsSmoke
import MetalGraphicsSmokeInProcess
import SmokeChecks
import Testing

/// The Agent app's smoke checks, in memory.
@Suite(.serialized) struct AgentAppSmokeTests {
  @Test(arguments: AgentAppSmoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async {
    await InProcessSmoke.run(check, of: AgentAppSmoke.suite, app: AgentApp.automation)
  }
}
