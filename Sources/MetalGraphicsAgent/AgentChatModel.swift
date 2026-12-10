import Foundation
import MetalGraphicsAutomationProtocol

/// How much the agent may change before the user approves.
public enum AgentMode: String, Codable, CaseIterable, Sendable {
  /// Read-only tools run; each change waits for Allow or Deny.
  case ask
  /// Every tool runs; changes appear live.
  case auto
  /// Read-only until the user approves the agent's plan.
  case plan

  public var title: String {
    switch self {
    case .ask: "Ask"
    case .auto: "Auto"
    case .plan: "Plan"
    }
  }
}

/// How hard Claude thinks before it answers: Claude Code's `--effort`. A chat with none uses the
/// CLI's own default.
public enum AgentEffort: String, Codable, CaseIterable, Sendable {
  case low, medium, high, xhigh, max

  public var title: String {
    switch self {
    case .low: "Low"
    case .medium: "Medium"
    case .high: "High"
    case .xhigh: "Extra high"
    case .max: "Max"
    }
  }

  /// The title in a narrow picker.
  public var shortTitle: String { self == .xhigh ? "X-High" : title }
}

/// The models a chat offers by name. A chat with no model runs `defaultModel`; any other model ID
/// (an alias such as `opus`, a dated ID) can be set as a custom one.
public enum AgentModels {
  /// What a chat runs when it names no model.
  public static let defaultModel = "claude-opus-5-5"
  /// The latest of each family, the default first.
  public static let known: [(id: String, title: String)] = [
    ("claude-opus-5-5", "Opus 5.5"), ("claude-fable-5-2", "Fable 5.2"), ("claude-sonnet-5-5", "Sonnet 5.5"), ("claude-haiku-5-5", "Haiku 5.5"),
  ]

  /// The model a chat's turns run: its own, or the default.
  public static func resolved(_ model: String?) -> String {
    guard let model, !model.isEmpty else { return defaultModel }
    return model
  }
}

public enum AgentTurnStatus: String, Codable, Sendable {
  case running, completed, stopped, failed
  public var isTerminal: Bool { self != .running }
}

/// A reference as it was when its message was sent.
public struct AgentReferenceSnapshot: Codable, Equatable, Sendable {
  public var reference: AgentReference
  public var label: String
  public var snapshot: AutomationValue

  public init(reference: AgentReference, label: String, snapshot: AutomationValue) {
    self.reference = reference
    self.label = label
    self.snapshot = snapshot
  }
}

public struct AgentUserMessage: Codable, Equatable, Sendable {
  /// Markdown, with each chip written as `[label](mg://…)`.
  public var text: String
  public var references: [AgentReferenceSnapshot] = []
  /// Image attachment IDs: files in the chat's folder.
  public var images: [String] = []
  public var sent = Date()

  public init(text: String, references: [AgentReferenceSnapshot] = [], images: [String] = []) {
    self.text = text
    self.references = references
    self.images = images
  }
}

public enum AgentToolStatus: String, Codable, Sendable {
  case running, waiting, succeeded, failed, denied, cancelled
}

public struct AgentToolRecord: Codable, Equatable, Sendable {
  public var callID: String
  public var name: String
  public var arguments: AutomationValue
  public var summary: String
  public var status: AgentToolStatus
  /// The result's text, at most 4 KB.
  public var result: String?
  public var started: Date
  public var duration: Double?
  /// The items it changed, as `mg://` URIs.
  public var touched: [AgentReference] = []
  /// The number of the render it made, when it rendered.
  public var render: Int?

  public init(callID: String, name: String, arguments: AutomationValue, summary: String, status: AgentToolStatus, result: String? = nil, started: Date, duration: Double? = nil, touched: [AgentReference] = [], render: Int? = nil) {
    self.callID = callID
    self.name = name
    self.arguments = arguments
    self.summary = summary
    self.status = status
    self.result = result
    self.started = started
    self.duration = duration
    self.touched = touched
    self.render = render
  }
}

public enum AgentApprovalDecision: String, Codable, Sendable {
  case allowOnce, allowForTurn, deny
}

public struct AgentApprovalRecord: Codable, Equatable, Sendable {
  public var id: UUID
  public var callID: String
  public var title: String
  public var detail: String
  public var decision: AgentApprovalDecision?

  public init(id: UUID, callID: String, title: String, detail: String, decision: AgentApprovalDecision? = nil) {
    self.id = id
    self.callID = callID
    self.title = title
    self.detail = detail
    self.decision = decision
  }
}

public struct AgentRenderRecord: Codable, Equatable, Sendable {
  /// Its number within the turn: `mg://render/<turn>/<index>`, `mg://view/<turn>/<index>`.
  public var index: Int
  public var title: String
  /// A PNG in the chat's folder.
  public var image: String
  /// The camera it was rendered from: target, distance, yaw, pitch.
  public var camera: AutomationValue
  /// The turn's first render, from before it changed the scene, for Before / After.
  public var before: String?
  public var callID: String?

  public init(index: Int, title: String, image: String, camera: AutomationValue, before: String? = nil, callID: String? = nil) {
    self.index = index
    self.title = title
    self.image = image
    self.camera = camera
    self.before = before
    self.callID = callID
  }
}

public struct AgentDiffRecord: Codable, Equatable, Sendable {
  public var file: String
  public var oldText: String
  public var newText: String
  public var reverted = false
  public var callID: String?

  public init(file: String, oldText: String, newText: String, callID: String? = nil) {
    self.file = file
    self.oldText = oldText
    self.newText = newText
    self.callID = callID
  }
}

public struct AgentPlanStep: Codable, Equatable, Sendable {
  public enum Status: String, Codable, Sendable { case pending, inProgress = "in_progress", completed }
  public var text: String
  public var status: Status

  public init(text: String, status: Status) {
    self.text = text
    self.status = status
  }
}

public struct AgentPlanProposal: Codable, Equatable, Sendable {
  public var summary: String
  public var steps: [String]
  public var accepted = false

  public init(summary: String, steps: [String]) {
    self.summary = summary
    self.steps = steps
  }
}

/// A pass/fail list: an interaction run, a golden or parity comparison.
public struct AgentCheckRecord: Codable, Equatable, Sendable {
  public struct Item: Codable, Equatable, Sendable {
    public var title: String
    public var passed: Bool
    public var detail: String?
    public init(title: String, passed: Bool, detail: String? = nil) {
      self.title = title
      self.passed = passed
      self.detail = detail
    }
  }
  /// Its number within the turn: `mg://check/<turn>/<index>`.
  public var index: Int
  public var title: String
  public var items: [Item]
  /// Images in the chat's folder, e.g. both sides of a parity comparison or a diff image.
  public var images: [String]
  /// What it checked, e.g. `mg://story/Button/Primary`.
  public var subject: AgentReference?
  public var callID: String?
  public var passed: Bool { items.allSatisfy(\.passed) }

  public init(index: Int, title: String, items: [Item], images: [String] = [], subject: AgentReference? = nil, callID: String? = nil) {
    self.index = index
    self.title = title
    self.items = items
    self.images = images
    self.subject = subject
    self.callID = callID
  }
}

/// Something the app reported: a hot reload, a failed step, a build. See `AgentEventInbox`.
public struct AgentEventRecord: Codable, Equatable, Sendable, Identifiable {
  public var id: Int
  /// "reload", "reload_failed", "check_failed", "build"…
  public var kind: String
  public var title: String
  public var detail: String
  public var subject: AgentReference?
  public var date: Date

  public init(id: Int, kind: String, title: String, detail: String = "", subject: AgentReference? = nil, date: Date = Date()) {
    self.id = id
    self.kind = kind
    self.title = title
    self.detail = detail
    self.subject = subject
    self.date = date
  }

  public var reference: AgentReference { .event(id) }
}

/// A change the agent proposed instead of making it (inline edit in place): the app shows it
/// and the user accepts or rejects it.
public struct AgentChangeProposal: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable { case pending, accepted, rejected }
  public var id: UUID
  /// The app's change kind: "source", "args", "scene"…
  public var kind: String
  public var summary: String
  public var arguments: AutomationValue
  /// What the panel shows: a diff for source (file, old, new), before/after values for args.
  public var preview: AutomationValue
  public var state: State
  public var callID: String?

  public init(id: UUID = UUID(), kind: String, summary: String, arguments: AutomationValue, preview: AutomationValue,
              state: State = .pending, callID: String? = nil) {
    self.id = id
    self.kind = kind
    self.summary = summary
    self.arguments = arguments
    self.preview = preview
    self.state = state
    self.callID = callID
  }
}

/// A question the agent asked with `ask_user`, and how the user answered it.
public struct AgentQuestionRecord: Codable, Equatable, Sendable {
  public struct Option: Codable, Equatable, Sendable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
      self.label = label
      self.description = description
    }
  }

  /// The user's answer: the labels picked and the text typed, or `cancelled` when the turn
  /// stopped first.
  public struct Answer: Codable, Equatable, Sendable {
    public var choices: [String]
    public var text: String?
    public var cancelled: Bool

    public init(choices: [String] = [], text: String? = nil, cancelled: Bool = false) {
      self.choices = choices
      self.text = text
      self.cancelled = cancelled
    }

    public static let cancelled = Answer(cancelled: true)
  }

  public var id: UUID
  public var callID: String
  public var question: String
  public var options: [Option]
  public var allowOther: Bool
  public var multiSelect: Bool
  public var answer: Answer?

  public init(id: UUID, callID: String, question: String, options: [Option], allowOther: Bool = false,
              multiSelect: Bool = false, answer: Answer? = nil) {
    self.id = id
    self.callID = callID
    self.question = question
    self.options = options
    self.allowOther = allowOther
    self.multiSelect = multiSelect
    self.answer = answer
  }
}

public enum AgentBlock: Codable, Equatable, Sendable {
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
  case check(AgentCheckRecord)
  /// An app event delivered to the running turn.
  case event(AgentEventRecord)
  /// The app relaunched between two turns of this chain (the reason).
  case relaunch(String)
  case change(AgentChangeProposal)
  /// A question the agent asked (`ask_user`), held until the user answers.
  case question(AgentQuestionRecord)
}

public struct AgentBlockEntry: Codable, Equatable, Sendable {
  public var id = UUID()
  public var block: AgentBlock

  public init(block: AgentBlock) {
    self.block = block
  }
}

/// A file as a turn found and left it.
public struct AgentFileSnapshot: Codable, Equatable, Sendable {
  /// Its text before the turn first changed it; nil when the turn created it.
  public var old: String?
  /// Its text when the turn ended; set as the turn ends, so Undo can tell it was not changed since.
  public var new: String?
  public init(old: String?, new: String? = nil) {
    self.old = old
    self.new = new
  }
}

/// What a rewind restores: the app's state (Renderer: the scene) and the files edited, as they
/// were when a turn began.
public struct AgentCheckpoint: Codable, Equatable, Sendable {
  /// The app's saved state in the chat's folder (Renderer: a scene file).
  public var sceneFile: String
  /// The document the turn worked on.
  public var documentID: UUID
  /// The text each shader file had before this turn first edited it (Renderer).
  public var shaders: [String: String] = [:]
  /// Files edited by Claude Code's built-in tools: path relative to the project root → texts.
  public var files: [String: AgentFileSnapshot]? = nil

  public init(sceneFile: String = "", documentID: UUID = UUID(), shaders: [String: String] = [:], files: [String: AgentFileSnapshot]? = nil) {
    self.sceneFile = sceneFile
    self.documentID = documentID
    self.shaders = shaders
    self.files = files
  }
}

/// What a turn cost in tokens, and how full the session's context was after it.
public struct AgentTurnUsage: Codable, Equatable, Sendable {
  public var input = 0, output = 0, cacheRead = 0, cacheCreation = 0
  /// Tokens in the session's context after the turn's last model call: that call's prompt and output.
  public var context = 0
  public var contextWindow: Int? = nil

  public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheCreation: Int = 0, context: Int = 0, contextWindow: Int? = nil) {
    self.input = input
    self.output = output
    self.cacheRead = cacheRead
    self.cacheCreation = cacheCreation
    self.context = context
    self.contextWindow = contextWindow
  }

  /// What the model read across the turn's calls.
  public var prompt: Int { input + cacheRead + cacheCreation }

  /// The share of `prompt` read from the prompt cache, in whole percent rounded down (so 100
  /// means all of it), billed at a tenth of new input; nil when nothing came from it.
  public var cachedPercent: Int? {
    guard cacheRead > 0, prompt > 0 else { return nil }
    return cacheRead * 100 / prompt
  }
}

public struct AgentTurn: Codable, Equatable, Sendable {
  public var id = UUID()
  /// From 1 within the chat.
  public var number: Int
  public var message: AgentUserMessage
  public var blocks: [AgentBlockEntry] = []
  public var plan: [AgentPlanStep] = []
  public var status: AgentTurnStatus = .running
  public var started = Date()
  public var finished: Date?
  public var mode: AgentMode
  /// The model it ran, as the chat named it (nil: the default).
  public var model: String?
  /// The effort it ran at (nil: the CLI's default).
  public var effort: AgentEffort?
  public var costUSD: Double?
  /// Later turns rewound to before this one: shown dimmed, never sent again.
  public var rewound = false
  /// The scene undo group of this turn's changes, while they are the latest.
  public var undoGroup: UUID?
  public var undone = false
  public var checkpoint: AgentCheckpoint?
  /// What the turn did and checked, built by the app as the turn ended (nil: nothing to show).
  public var summary: AgentTurnSummary? = nil
  /// Tokens the turn used and the session's context after it (nil: not reported). Old saved turns have none.
  public var usage: AgentTurnUsage? = nil
  /// Whether the turn shows only its essentials; nil follows the chat's default (`AgentChat.isFolded`). Old saved turns have none.
  public var folded: Bool? = nil

  public var toolCount: Int {
    blocks.reduce(0) { count, entry in if case .tool = entry.block { count + 1 } else { count } }
  }

  public var checks: [AgentCheckRecord] {
    blocks.compactMap { if case .check(let check) = $0.block { check } else { nil } }
  }

  public var changes: [AgentChangeProposal] {
    blocks.compactMap { if case .change(let change) = $0.block { change } else { nil } }
  }

  public var renders: [AgentRenderRecord] {
    blocks.compactMap { if case .render(let render) = $0.block { render } else { nil } }
  }

  public var tools: [AgentToolRecord] {
    blocks.compactMap { if case .tool(let tool) = $0.block { tool } else { nil } }
  }

  /// The final text of the reply: the text blocks after the last tool call, or all of them.
  public var replyText: String {
    blocks.compactMap { if case .text(let text) = $0.block { text } else { nil } }.joined(separator: "\n\n")
  }

  public init(number: Int, message: AgentUserMessage, blocks: [AgentBlockEntry] = [], plan: [AgentPlanStep] = [], status: AgentTurnStatus = .running, finished: Date? = nil, mode: AgentMode, model: String? = nil, costUSD: Double? = nil, undoGroup: UUID? = nil, checkpoint: AgentCheckpoint? = nil) {
    self.number = number
    self.message = message
    self.blocks = blocks
    self.plan = plan
    self.status = status
    self.finished = finished
    self.mode = mode
    self.model = model
    self.costUSD = costUSD
    self.undoGroup = undoGroup
    self.checkpoint = checkpoint
  }
}

/// A chat's link to the one it continues: that chat's summary, sent with the first turn.
public struct AgentChatContinuation: Codable, Equatable, Sendable {
  public var chatID: UUID
  public var title: String
  public var summary: String

  public init(chatID: UUID, title: String, summary: String) {
    self.chatID = chatID
    self.title = title
    self.summary = summary
  }

  /// The turn that has Claude write the summary.
  public static let prompt = "Summarize this chat for a fresh session that will continue it: the goal, what was done (files, items, decisions), what is left, and anything to watch out for. Plain prose and short lists, under 300 words. Do not use tools."
}

/// A message waiting for the running turn to end; it is sent as the next turn. Images are not queued.
public struct AgentQueuedMessage: Codable, Equatable, Sendable, Identifiable {
  public var id = UUID()
  public var text: String
  public var references: [AgentReference]

  public init(text: String, references: [AgentReference] = []) {
    self.text = text
    self.references = references
  }
}

/// A branched chat's link to the chat it was branched from, and the turn it was branched at.
public struct AgentChatParent: Codable, Equatable, Sendable {
  public var chatID: UUID
  public var title: String
  public var turn: Int

  public init(chatID: UUID, title: String, turn: Int) {
    self.chatID = chatID
    self.title = title
    self.turn = turn
  }
}

public struct AgentChat: Codable, Equatable, Sendable {
  public var id = UUID()
  public var title = "New Chat"
  /// A name the user gave it; shown instead of `title` (the first message). Old saved chats have none.
  public var customTitle: String?
  public var created = Date()
  public var updated = Date()
  /// The Claude Code session the turns continue. Replaced after a rewind.
  public var sessionID = UUID()
  /// Whether the session exists yet (the first turn creates it, later ones resume it).
  public var sessionStarted = false
  /// Prior conversation to send with the next turn, after a rewind started a fresh session.
  public var seed: String?
  public var mode: AgentMode = .auto
  /// The model the chat's turns run; nil is `AgentModels.defaultModel`.
  public var model: String?
  /// How hard its turns think; nil is the CLI's default. Old saved chats have none.
  public var effort: AgentEffort?
  public var turns: [AgentTurn] = []
  /// Bumped on every change, so a view can tell what changed without comparing turns.
  public var revision = 0
  /// A hidden chat of an inline edit: proposals only, not in the chat list. Old saved chats have none.
  public var inline: Bool? = nil
  /// App events that arrived while no turn ran: offered as chips, never sent on their own.
  public var idleEvents: [AgentEventRecord]? = nil
  /// How many relaunches the current chain of turns made (a second one asks first).
  public var relaunches: Int? = nil
  /// The chat this one continues, with its summary (Summarize and continue). Old saved chats have none.
  public var continues: AgentChatContinuation? = nil
  /// Other connected apps whose tools this chat uses besides its own (Agent app). Old saved chats have none.
  public var attachedApps: [String]? = nil
  public var attached: [String] { attachedApps ?? [] }
  /// Marks a sweep's chat and holds the sweep's state. Old saved chats have none.
  public var sweep: AgentSweepRun? = nil
  /// The chat this one was branched from. Old saved chats have none.
  public var parent: AgentChatParent? = nil
  /// Stored optional so old saved chats, which lack the key, still decode; read and write `queued`.
  public var queuedMessages: [AgentQueuedMessage]? = nil
  /// Messages to send, in order, as the next turns once the running one completes.
  public var queued: [AgentQueuedMessage] {
    get { queuedMessages ?? [] }
    set { queuedMessages = newValue.isEmpty ? nil : newValue }
  }

  public static let defaultContextWindow = 200_000

  /// How full the session's context is: after the last turn that reports usage and was not rewound.
  public var contextUsage: (used: Int, window: Int)? {
    guard let usage = turns.last(where: { $0.usage != nil && !$0.rewound })?.usage else { return nil }
    return (usage.context, usage.contextWindow ?? Self.defaultContextWindow)
  }

  public var isInline: Bool { inline ?? false }

  /// What the chat list and header show: the user's name for it, else the first message.
  public var displayTitle: String { customTitle ?? title }

  public var runningTurn: AgentTurn? { turns.last.flatMap { $0.status == .running ? $0 : nil } }
  public var nextTurnNumber: Int { (turns.last?.number ?? 0) + 1 }

  public func turn(_ number: Int) -> AgentTurn? { turns.first { $0.number == number } }

  /// Whether a turn shows folded: its own choice, else open while it runs and for the newest finished turn
  /// that was not rewound, folded for every other finished turn.
  public func isFolded(_ turn: AgentTurn) -> Bool {
    if let folded = turn.folded { return folded }
    guard turn.status.isTerminal else { return false }
    let newest = turns.last { $0.status.isTerminal && !$0.rewound }
    return newest?.id != turn.id
  }

  public init(customTitle: String? = nil, seed: String? = nil, mode: AgentMode = .auto, model: String? = nil, turns: [AgentTurn] = []) {
    self.customTitle = customTitle
    self.seed = seed
    self.mode = mode
    self.model = model
    self.turns = turns
  }
}
