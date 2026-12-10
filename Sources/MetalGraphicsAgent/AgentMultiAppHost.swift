import AppGraph
import Foundation
import MetalGraphicsAutomationProtocol

/// The host of a chat that uses several apps: its own app's host (`primary`), plus the hosts of the apps the
/// chat attaches, whose tools are named "<prefix>_<tool>" (prefix: the app name lowercased) and whose references
/// carry the app.
///
/// Which apps are attached is asked each time (`others`), so attaching or detaching takes effect on the next turn's
/// tool list and the next call. Everything but tools, summaries, approvals, snapshots and the prompt is the primary's:
/// the launch profile, rules, checkpoints, undo, rewind, graph and expected checks. A change made in another app is
/// therefore not in the turn's checkpoint, not undone by Undo turn and not rewound.
@MainActor
public final class AgentMultiAppHost: AgentSessionHost {
  public let primary: AgentSessionHost
  /// The attached apps' names and hosts for the turn starting or running now.
  public var others: @MainActor () -> [(app: String, host: AgentSessionHost)]

  public init(primary: AgentSessionHost, others: @escaping @MainActor () -> [(app: String, host: AgentSessionHost)]) {
    self.primary = primary
    self.others = others
  }

  public static func prefix(_ app: String) -> String { app.lowercased() }

  public var appName: String { primary.appName }
  public var launchProfile: AgentLaunchProfile { primary.launchProfile }
  public var graph: AppGraphSession? { primary.graph }
  public var projectRoot: URL? { primary.projectRoot }

  private static let coreNames = Set(AgentCoreTools.all.map(\.name))

  public var systemPrompt: String {
    var text = primary.systemPrompt
    for other in others() {
      text += "\n\n## Also attached: \(other.app)\nIts tools are named \(Self.prefix(other.app))_<tool>; references to its items carry ?app=\(other.app). Its guidance:\n\(other.host.systemPrompt)"
    }
    return text
  }

  public var catalog: AgentToolCatalog {
    var catalog = primary.catalog
    for other in others() {
      let prefix = Self.prefix(other.app)
      let theirs = other.host.catalog
      for definition in theirs.definitions where !Self.coreNames.contains(definition.name) {
        catalog.definitions.append(AgentToolDefinition(
          name: "\(prefix)_\(definition.name)", description: "[\(other.app)] " + definition.description, schema: definition.schema,
          effect: definition.effect, alwaysAsks: definition.alwaysAsks, asks: definition.asksByArguments ? definition.asks : nil))
        if let relation = theirs.relations[definition.name] { catalog.relations["\(prefix)_\(definition.name)"] = relation }
      }
    }
    return catalog
  }

  /// The attached app a namespaced tool belongs to, and the tool's name there.
  private func route(_ tool: String) -> (app: String, host: AgentSessionHost, tool: String)? {
    for other in others() {
      let prefix = Self.prefix(other.app) + "_"
      guard tool.hasPrefix(prefix) else { continue }
      let rest = String(tool.dropFirst(prefix.count))
      if !Self.coreNames.contains(rest), other.host.catalog.definition(rest) != nil { return (other.app, other.host, rest) }
    }
    return nil
  }

  public func turnContext(chat: AgentChat, turn: AgentTurnInfo?) -> AutomationValue { primary.turnContext(chat: chat, turn: turn) }

  public func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    guard let app = reference.app, let other = others().first(where: { $0.app == app }) else {
      return await primary.snapshot(reference, chat: chat)
    }
    var (snapshot, image) = await other.host.snapshot(reference.withApp(nil), chat: chat)
    snapshot.reference = snapshot.reference.withApp(app)
    return (snapshot, image)
  }

  public func summary(_ tool: String, _ arguments: AutomationValue) -> String {
    guard let route = route(tool) else { return primary.summary(tool, arguments) }
    let text = route.host.summary(route.tool, arguments)
    return text.isEmpty ? "" : "\(route.app): \(text)"
  }

  public func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String {
    guard let route = route(tool) else { return primary.approvalTitle(tool, arguments) }
    return "\(route.app): " + route.host.approvalTitle(route.tool, arguments)
  }

  public func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint? { primary.beginTurn(turn, store: store) }

  public func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    guard let route = route(tool) else { return await primary.call(tool, arguments: arguments, turn: turn) }
    var outcome = await route.host.call(route.tool, arguments: arguments, turn: turn)
    outcome.touched = outcome.touched.map { $0.withApp(route.app) }
    if let subject = outcome.check?.subject { outcome.check?.subject = subject.withApp(route.app) }
    outcome.content = outcome.content.map { Self.tag($0, app: route.app) }
    return outcome
  }

  /// Best effort: bare `mg://` URIs in a text item become app-tagged ones.
  private static func tag(_ item: AutomationValue, app: String) -> AutomationValue {
    guard item["type"].string == "text", let text = item["text"].string, text.contains("mg://") else { return item }
    var copy = item.object ?? [:]
    copy["text"] = .string(tagText(text, app: app))
    return .object(copy)
  }

  static func tagText(_ text: String, app: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: #"mg://[^\s"'\)\]\\<>]+"#) else { return text }
    var result = ""
    var last = text.startIndex
    for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      guard let range = Range(match.range, in: text) else { continue }
      result += text[last..<range.lowerBound]
      let uri = String(text[range])
      if let reference = AgentReference.parse(uri), reference.app == nil { result += reference.withApp(app).uri } else { result += uri }
      last = range.upperBound
    }
    result += text[last...]
    return result
  }

  public func endTurn(_ turn: AgentTurnInfo, status: AgentTurnStatus) -> Bool { primary.endTurn(turn, status: status) }
  public func canUndo(group: UUID) -> Bool { primary.canUndo(group: group) }
  public func undo(group: UUID) -> Bool { primary.undo(group: group) }
  public func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {
    try primary.rewind(chat: chat, to: checkpoint, fromTurn: number)
  }
  public func revertDiff(_ diff: AgentDiffRecord) throws { try primary.revertDiff(diff) }
  public func previewChange(kind: String, arguments: AutomationValue) throws -> AutomationValue {
    try primary.previewChange(kind: kind, arguments: arguments)
  }
  public func applyChange(_ change: AgentChangeProposal) throws { try primary.applyChange(change) }
  public func captureState() throws -> AutomationValue { try primary.captureState() }
  public func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws { try primary.restoreState(state, turn: turn) }
  public func graphSummary(since key: String?, label: String) async -> String? { await primary.graphSummary(since: key, label: label) }
  public func graphRecord(_ key: String) async { await primary.graphRecord(key) }
  public func graphTool(_ name: String, _ arguments: AutomationValue, chatID: UUID) async throws -> AgentToolOutcome {
    try await primary.graphTool(name, arguments, chatID: chatID)
  }
  public func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] {
    primary.expectedChecks(changedFiles: changedFiles, items: items)
  }
  public var sweepTemplates: [AgentSweepTemplate] { primary.sweepTemplates }
  public func sweepItems(template id: String) -> [AgentReference] { primary.sweepItems(template: id) }
}
