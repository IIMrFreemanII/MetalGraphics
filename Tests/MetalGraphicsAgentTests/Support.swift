import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// Stands in for Claude Code: replays a script of stream events and calls the app's tools
/// through the turn's real socket, as the tool bridge would.
final class FakeClaude: AgentTransport, @unchecked Sendable {
  typealias Script = @Sendable (FakeClaude) async throws -> Void
  private let lock = NSLock()
  private let script: Script
  private var eventHandler: (@Sendable ([ClaudeEvent]) -> Void)?
  private var exitHandler: (@Sendable (Int32, String) -> Void)?
  private(set) var launch: ClaudeLaunch?
  private var sentMessages: [AutomationValue] = []
  private var connection: AutomationConnection?
  private var nextBlock = 0
  let server: String

  init(server: String = "app", _ script: @escaping Script) {
    self.server = server
    self.script = script
  }

  var sent: [AutomationValue] { lock.withLock { sentMessages } }
  var sentTexts: [String] { sent.compactMap { $0["message"]["content"].array?.first?["text"].string } }

  func start(_ launch: ClaudeLaunch, events: @escaping @Sendable ([ClaudeEvent]) -> Void,
             exit: @escaping @Sendable (Int32, String) -> Void) throws {
    lock.withLock {
      self.launch = launch
      eventHandler = events
      exitHandler = exit
    }
    Task.detached { [self] in
      emit(.initialized(sessionID: "fake", tools: [], toolsConnected: true))
      do { try await script(self) } catch { emit(.result(.init(subtype: "error", isError: true, text: "\(error)", errors: []))) }
      exitHandler?(0, "")
    }
  }

  func send(_ message: AutomationValue) { lock.withLock { sentMessages.append(message) } }
  func interrupt() {}
  func closeInput() {}
  func terminate() {}

  func emit(_ events: ClaudeEvent...) { eventHandler?(events) }

  /// Streams a tool use of the app, calls it through the socket, and reports its result.
  @discardableResult
  func tool(_ name: String, _ arguments: AutomationValue) async throws -> AutomationValue {
    let id = nextID()
    let qualified = "mcp__\(server)__" + name
    emit(.blockStarted(index: 0, kind: .toolUse(id: id, name: qualified)),
         .assistant(blocks: [.toolUse(id: id, name: qualified, input: arguments)]))
    let reply = try await Task.detached { [self] in try call(["op": "call", "name": .string(name), "arguments": arguments]) }.value
    let text = reply["content"].array?.first?["text"].string ?? ""
    emit(.toolResult(toolUseID: id, isError: reply["isError"].bool ?? false, text: text))
    return reply
  }

  /// A built-in tool use: the CLI asks the app's approve tool first, then runs it itself (`run`).
  @discardableResult
  func builtIn(_ name: String, _ input: AutomationValue, run: @Sendable () throws -> String) async throws -> AutomationValue {
    let id = nextID()
    emit(.blockStarted(index: 0, kind: .toolUse(id: id, name: name)), .assistant(blocks: [.toolUse(id: id, name: name, input: input)]))
    let reply = try await Task.detached { [self] in
      try call(["op": "call", "name": "approve", "arguments": ["tool_name": .string(name), "input": input, "tool_use_id": .string(id)]])
    }.value
    let text = reply["content"].array?.first?["text"].string ?? "{}"
    let answer = try JSONDecoder().decode(AutomationValue.self, from: Data(text.utf8))
    if answer["behavior"] == "allow" {
      let output = try run()
      emit(.toolResult(toolUseID: id, isError: false, text: output))
    } else {
      emit(.toolResult(toolUseID: id, isError: true, text: answer["message"].string ?? "denied"))
    }
    return answer
  }

  func toolList() throws -> AutomationValue { try call(["op": "tools"]) }

  private func nextID() -> String {
    lock.withLock { () -> String in nextBlock += 1; return "toolu_\(nextBlock)" }
  }

  private func call(_ message: AutomationValue) throws -> AutomationValue {
    guard let launch = lock.withLock({ self.launch }) else { throw AutomationError("no_launch", "Not started") }
    var fields = message.object ?? [:]
    fields["token"] = .string(launch.toolToken)
    let connection = try lock.withLock { () -> AutomationConnection in
      if let connection { return connection }
      let made = try AutomationConnection(path: launch.toolSocket, timeout: 0)
      self.connection = made
      return made
    }
    return try connection.call(.object(fields))
  }

  func say(_ text: String) {
    emit(.blockStarted(index: 0, kind: .text), .textDelta(index: 0, text: text), .assistant(blocks: [.text(text)]))
  }

  func finish(error: Bool = false) {
    emit(.result(.init(subtype: error ? "error_during_execution" : "success", isError: error, text: error ? nil : "done",
                       costUSD: 0.01, sessionID: "fake", errors: [])))
  }

  func waitForMessages(_ count: Int) async {
    while sent.count < count { try? await Task.sleep(nanoseconds: 10_000_000) }
  }
}

/// A small app for the session: a counter document with undo groups, two tools and change kinds.
@MainActor
final class FakeApp: AgentSessionHost {
  var counter = 0
  var groups: [(UUID, Int)] = []
  var applied: [AgentChangeProposal] = []
  var root: URL?
  var builtIns: [String] = []

  var appName: String { "FakeApp" }
  var launchProfile: AgentLaunchProfile { AgentLaunchProfile(toolServer: "app", builtIns: builtIns, projectRoot: root) }
  var systemPrompt: String { "You are a test agent.\n\n" + AgentPrompts.shared }
  var catalog: AgentToolCatalog {
    AgentToolCatalog(definitions: [
      AgentToolDefinition(name: "read_counter", description: "Read", schema: AgentSchema.object([:]), effect: .readOnly),
      AgentToolDefinition(name: "add", description: "Add", schema: AgentSchema.object(["n": AgentSchema.number]), effect: .document),
      AgentToolDefinition(name: "reset_everything", description: "Asks always", schema: AgentSchema.object([:]), effect: .files, alwaysAsks: true),
      AgentToolDefinition(name: "add_many", description: "Asks above 100", schema: AgentSchema.object(["n": AgentSchema.number]), effect: .document,
                          asks: { ($0["n"].number ?? 0) > 100 }),
    ] + AgentCoreTools.plan + AgentCoreTools.state + [AgentCoreTools.askUser, AgentCoreTools.proposeChange], relations: ["add": "changed"])
  }

  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: ["counter": .number(Double(counter))]), nil)
  }

  func summary(_ tool: String, _ arguments: AutomationValue) -> String { tool == "add" ? "+\(Int(arguments["n"].number ?? 0))" : "" }

  func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint? {
    turn.appState = counter
    let file = try? store.writeFile(chat: turn.chatID, data: Data("\(counter)".utf8), extension: "txt")
    return AgentCheckpoint(sceneFile: file ?? "", documentID: UUID())
  }

  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    switch tool {
    case "read_counter":
      // verbose: a result long enough for the session to answer a repeat with "unchanged".
      if arguments["verbose"].bool == true { return .text(String(repeating: "The counter is \(counter). ", count: 30)) }
      return .json(["counter": .number(Double(counter))])
    case "add", "reset_everything", "add_many":
      let n = Int(arguments["n"].number ?? 0)
      counter += n
      groups.append((turn.undoGroup, n))
      var outcome = AgentToolOutcome.json(["counter": .number(Double(counter))])
      outcome.touched = [.component("Counter")]
      return outcome
    default: return .text("Unknown \(tool)", isError: true)
    }
  }

  func endTurn(_ turn: AgentTurnInfo, status: AgentTurnStatus) -> Bool { groups.contains { $0.0 == turn.undoGroup } }

  func captureState() throws -> AutomationValue { ["counter": .number(Double(counter))] }
  func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws {
    let target = Int(state["counter"].number ?? 0)
    groups.append((turn.undoGroup, target - counter))
    counter = target
  }
  func canUndo(group: UUID) -> Bool { groups.last?.0 == group }
  func undo(group: UUID) -> Bool {
    let undone = groups.filter { $0.0 == group }.reduce(0) { $0 + $1.1 }
    counter -= undone
    groups.removeAll { $0.0 == group }
    return true
  }

  func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {
    // The counter file the turn began with.
    let store = AgentTests.currentStore!
    guard let data = store.readFile(chat: chat.id, name: checkpoint.sceneFile), let value = Int(String(decoding: data, as: UTF8.self)) else {
      throw AgentSession.SessionError.cannotRewind("no counter file")
    }
    counter = value
  }

  func previewChange(kind: String, arguments: AutomationValue) throws -> AutomationValue {
    guard kind == "count" else { throw AutomationError("unsupported_change", "No \(kind) changes.") }
    return ["before": ["counter": .number(Double(counter))], "after": ["counter": .number(Double(counter) + (arguments["n"].number ?? 0))]]
  }

  func applyChange(_ change: AgentChangeProposal) throws {
    applied.append(change)
    counter += Int(change.arguments["n"].number ?? 0)
  }
}

@MainActor
enum AgentTests {
  static var currentStore: AgentChatStore?
}

extension XCTestCase {
  @MainActor
  func waitUntil(_ condition: @autoclosure () -> Bool, timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      if Date() > deadline { XCTFail("Timed out", file: file, line: line); return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}
