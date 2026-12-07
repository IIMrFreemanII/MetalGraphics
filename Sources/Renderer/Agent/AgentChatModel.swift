import Foundation
import MetalGraphicsAutomation

/// How much the agent may change before the user approves.
enum AgentMode: String, Codable, CaseIterable, Sendable {
  /// Read-only tools run; each change waits for Allow or Deny.
  case ask
  /// Every tool runs; changes appear live.
  case auto
  /// Read-only until the user approves the agent's plan.
  case plan

  var title: String {
    switch self {
    case .ask: "Ask"
    case .auto: "Auto"
    case .plan: "Plan"
    }
  }
}

enum AgentTurnStatus: String, Codable, Sendable {
  case running, completed, stopped, failed
  var isTerminal: Bool { self != .running }
}

/// A reference as it was when its message was sent.
struct AgentReferenceSnapshot: Codable, Equatable, Sendable {
  var reference: AgentReference
  var label: String
  var snapshot: AutomationValue
}

struct AgentUserMessage: Codable, Equatable, Sendable {
  /// Markdown, with each chip written as `[label](mg://…)`.
  var text: String
  var references: [AgentReferenceSnapshot] = []
  /// Image attachment IDs: files in the chat's folder.
  var images: [String] = []
  var sent = Date()
}

enum AgentToolStatus: String, Codable, Sendable {
  case running, waiting, succeeded, failed, denied, cancelled
}

struct AgentToolRecord: Codable, Equatable, Sendable {
  var callID: String
  var name: String
  var arguments: AutomationValue
  var summary: String
  var status: AgentToolStatus
  /// The result's text, at most 4 KB.
  var result: String?
  var started: Date
  var duration: Double?
  /// The items it changed, as `mg://` URIs.
  var touched: [AgentReference] = []
  /// The number of the render it made, when it rendered.
  var render: Int?
}

enum AgentApprovalDecision: String, Codable, Sendable {
  case allowOnce, allowForTurn, deny
}

struct AgentApprovalRecord: Codable, Equatable, Sendable {
  var id: UUID
  var callID: String
  var title: String
  var detail: String
  var decision: AgentApprovalDecision?
}

struct AgentRenderRecord: Codable, Equatable, Sendable {
  /// Its number within the turn: `mg://render/<turn>/<index>`, `mg://view/<turn>/<index>`.
  var index: Int
  var title: String
  /// A PNG in the chat's folder.
  var image: String
  /// The camera it was rendered from: target, distance, yaw, pitch.
  var camera: AutomationValue
  /// The turn's first render, from before it changed the scene, for Before / After.
  var before: String?
  var callID: String?
}

struct AgentDiffRecord: Codable, Equatable, Sendable {
  var file: String
  var oldText: String
  var newText: String
  var reverted = false
  var callID: String?
}

struct AgentPlanStep: Codable, Equatable, Sendable {
  enum Status: String, Codable, Sendable { case pending, inProgress = "in_progress", completed }
  var text: String
  var status: Status
}

struct AgentPlanProposal: Codable, Equatable, Sendable {
  var summary: String
  var steps: [String]
  var accepted = false
}

enum AgentBlock: Codable, Equatable, Sendable {
  case text(String)
  case thinking(text: String, tokens: Int?, seconds: Double?, streaming: Bool)
  case tool(AgentToolRecord)
  case render(AgentRenderRecord)
  case diff(AgentDiffRecord)
  case approval(AgentApprovalRecord)
  case proposal(AgentPlanProposal)
  /// A message the user sent while the turn ran.
  case interjection(AgentUserMessage)
  case notice(String, isError: Bool)
}

struct AgentBlockEntry: Codable, Equatable, Sendable {
  var id = UUID()
  var block: AgentBlock
}

/// What a rewind restores: the scene and edited shader files as they were when a turn began.
struct AgentCheckpoint: Codable, Equatable, Sendable {
  /// A scene file in the chat's folder.
  var sceneFile: String
  var documentID: UUID
  /// The text each shader file had before this turn first edited it.
  var shaders: [String: String] = [:]
}

struct AgentTurn: Codable, Equatable, Sendable {
  var id = UUID()
  /// From 1 within the chat.
  var number: Int
  var message: AgentUserMessage
  var blocks: [AgentBlockEntry] = []
  var plan: [AgentPlanStep] = []
  var status: AgentTurnStatus = .running
  var started = Date()
  var finished: Date?
  var mode: AgentMode
  var model: String?
  var costUSD: Double?
  /// Later turns rewound to before this one: shown dimmed, never sent again.
  var rewound = false
  /// The scene undo group of this turn's changes, while they are the latest.
  var undoGroup: UUID?
  var undone = false
  var checkpoint: AgentCheckpoint?

  var toolCount: Int {
    blocks.reduce(0) { count, entry in if case .tool = entry.block { count + 1 } else { count } }
  }

  var renders: [AgentRenderRecord] {
    blocks.compactMap { if case .render(let render) = $0.block { render } else { nil } }
  }

  var tools: [AgentToolRecord] {
    blocks.compactMap { if case .tool(let tool) = $0.block { tool } else { nil } }
  }

  /// The final text of the reply: the text blocks after the last tool call, or all of them.
  var replyText: String {
    blocks.compactMap { if case .text(let text) = $0.block { text } else { nil } }.joined(separator: "\n\n")
  }
}

struct AgentChat: Codable, Equatable, Sendable {
  var id = UUID()
  var title = "New Chat"
  /// A name the user gave it; shown instead of `title` (the first message). Old saved chats have none.
  var customTitle: String?
  var created = Date()
  var updated = Date()
  /// The Claude Code session the turns continue. Replaced after a rewind.
  var sessionID = UUID()
  /// Whether the session exists yet (the first turn creates it, later ones resume it).
  var sessionStarted = false
  /// Prior conversation to send with the next turn, after a rewind started a fresh session.
  var seed: String?
  var mode: AgentMode = .auto
  var model: String?
  var turns: [AgentTurn] = []
  /// Bumped on every change, so a view can tell what changed without comparing turns.
  var revision = 0

  /// What the chat list and header show: the user's name for it, else the first message.
  var displayTitle: String { customTitle ?? title }

  var runningTurn: AgentTurn? { turns.last.flatMap { $0.status == .running ? $0 : nil } }
  var nextTurnNumber: Int { (turns.last?.number ?? 0) + 1 }

  func turn(_ number: Int) -> AgentTurn? { turns.first { $0.number == number } }
}
