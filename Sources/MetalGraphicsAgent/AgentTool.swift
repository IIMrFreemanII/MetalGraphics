import AppGraph
import Foundation
import MetalGraphicsAutomationProtocol

/// What a tool does to the app, which decides how each mode treats it.
public enum AgentToolEffect: String, Sendable, Codable {
  /// Reads only (renders and captures offscreen too).
  case readOnly
  /// Changes the app's document (Renderer: the scene; Storybook: a story's args).
  case document
  /// Moves what is shown (a camera, the selected story) without changing a document.
  case view
  /// Writes files: scene files, shader sources, goldens.
  case files
  /// Starts or replaces a process: a build, a relaunch, a headless session.
  case process
}

public struct AgentToolDefinition: Sendable {
  public let name: String
  public let description: String
  public let schema: AutomationValue
  public let effect: AgentToolEffect
  /// Asks in every mode, Auto included (e.g. re-recording goldens).
  public let alwaysAsks: Bool
  /// Whether one call asks in every mode, by its arguments (`run_tests` with no filter runs the
  /// whole suite). Defaults to `alwaysAsks`.
  public let asks: @Sendable (AutomationValue) -> Bool
  /// Whether `asks` looks at the arguments (else it is `alwaysAsks`): a remote host asks the app.
  public let asksByArguments: Bool

  public init(name: String, description: String, schema: AutomationValue, effect: AgentToolEffect, alwaysAsks: Bool = false,
              asks: (@Sendable (AutomationValue) -> Bool)? = nil) {
    self.name = name
    self.description = description
    self.schema = schema
    self.effect = effect
    self.alwaysAsks = alwaysAsks
    self.asks = asks ?? { _ in alwaysAsks }
    self.asksByArguments = asks != nil
  }

  /// The tool as MCP lists it.
  public var mcpValue: AutomationValue {
    ["name": .string(name), "description": .string(description), "inputSchema": schema]
  }
}

/// An app's tools: their definitions, and how the chat graph names what each did to what it touched.
public struct AgentToolCatalog: Sendable {
  public var definitions: [AgentToolDefinition]
  /// Tool → the graph relation to what it touched ("created", "deleted", "edited"); others are
  /// "read" for read-only tools and "changed" for the rest.
  public var relations: [String: String]

  public init(definitions: [AgentToolDefinition], relations: [String: String] = [:]) {
    self.definitions = definitions
    self.relations = relations
  }

  public func definition(_ name: String) -> AgentToolDefinition? { definitions.first { $0.name == name } }
  public var names: [String] { definitions.map(\.name) }
  public var mcpTools: [AutomationValue] { definitions.map(\.mcpValue) }

  public func relation(_ tool: String) -> String {
    if let relation = relations[tool] { return relation }
    switch definition(tool)?.effect {
    case .readOnly, nil: return builtInRelation(tool)
    case .document, .view, .files, .process: return "changed"
    }
  }

  private func builtInRelation(_ tool: String) -> String {
    switch tool {
    case "Edit": "edited"
    case "Write": "wrote"
    default: "read"
    }
  }
}

/// The result of one call: MCP content for the agent, plus what the chat shows.
public struct AgentToolOutcome: Sendable {
  public var content: [AutomationValue]
  public var isError = false
  public var summary: String?
  public var touched: [AgentReference] = []
  /// An image record (Renderer: a render, with the camera it came from and its Before).
  public var render: (png: Data, before: Data?, title: String, camera: AutomationValue, index: Int)?
  public var diff: (file: String, old: String, new: String)?
  public var plan: [AgentPlanStep]?
  public var proposal: AgentPlanProposal?
  /// A pass/fail list, with PNGs the session writes to the chat's folder.
  public var check: (title: String, items: [AgentCheckRecord.Item], images: [Data], subject: AgentReference?)?
  /// A proposed change (inline edit): the session records it for Accept / Reject.
  public var change: AgentChangeProposal?

  public init(content: [AutomationValue], isError: Bool = false) {
    self.content = content
    self.isError = isError
  }

  public static func text(_ text: String, isError: Bool = false) -> Self {
    Self(content: [["type": "text", "text": .string(text)]], isError: isError)
  }

  public static func json(_ value: AutomationValue) -> Self {
    .text(AgentPrompts.encode(value) ?? "{}")
  }

  /// Text and a PNG the model sees.
  public static func image(_ png: Data, text: String) -> Self {
    Self(content: [["type": "text", "text": .string(text)],
                   ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"]])
  }

  /// The result as the chat records it (text only, at most 4 KB).
  public var recordText: String {
    let text = content.compactMap { $0["type"].string == "text" ? $0["text"].string : nil }.joined(separator: "\n")
    return text.count > 4_096 ? String(text.prefix(4_095)) + "…" : text
  }
}

/// JSON schema helpers for tool definitions.
public enum AgentSchema {
  public static let string: AutomationValue = ["type": "string"]
  public static let number: AutomationValue = ["type": "number"]
  public static let integer: AutomationValue = ["type": "integer"]
  public static let boolean: AutomationValue = ["type": "boolean"]
  public static let strings: AutomationValue = ["type": "array", "items": ["type": "string"]]

  public static func object(_ properties: [String: AutomationValue], required: [String] = []) -> AutomationValue {
    ["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) }),
     "additionalProperties": false]
  }

  public static func oneOf(_ values: [String]) -> AutomationValue {
    ["type": "string", "enum": .array(values.map { .string($0) })]
  }
}

public extension AutomationError {
  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_arguments", message) }
}

/// The tools every app's agent has: the app graph, the plan, plan proposals and change proposals.
public enum AgentCoreTools {
  public static let graphNames = ["graph_query", "graph_explain", "graph_path", "graph_report"]

  public static let graph: [AgentToolDefinition] = {
    typealias S = AgentSchema
    return [
      .init(name: "graph_query",
            description: "Search the live app graph: what the app holds right now (its model, this chat's turns and tool calls, the windows with their labelled controls, dock panels, frame stats) as nodes and links. query is words or mg:// ids; returns the best matches with their neighbours as compact text. Cheaper than full dumps: use it to find things.",
            schema: S.object(["query": S.string, "depth": S.integer, "budget": S.integer, "kinds": S.strings], required: ["query"]),
            effect: .readOnly),
      .init(name: "graph_explain", description: "One graph node (an mg:// id from the graph or a reference) with all its attributes and links.",
            schema: S.object(["id": S.string], required: ["id"]), effect: .readOnly),
      .init(name: "graph_path", description: "How two graph nodes are connected: the shortest chain of links between them.",
            schema: S.object(["from": S.string, "to": S.string], required: ["from", "to"]), effect: .readOnly),
      .init(name: "graph_report",
            description: "An overview of the app graph: the summary lines, the busiest nodes, and what changed since your last turn ended (since: last_turn, default) or since this turn began (since: turn_start).",
            schema: S.object(["since": S.oneOf(["last_turn", "turn_start"]), "budget": S.integer]), effect: .readOnly),
    ]
  }()

  public static let plan: [AgentToolDefinition] = {
    typealias S = AgentSchema
    return [
      .init(name: "update_plan",
            description: "Show or update your plan in the chat: 3–7 short steps, each pending, in_progress or completed. Send the whole list each time.",
            schema: S.object(["items": ["type": "array", "items": S.object(["text": S.string, "status": S.oneOf(["pending", "in_progress", "completed"])], required: ["text", "status"])]],
                             required: ["items"]), effect: .readOnly),
      .init(name: "propose_plan",
            description: "Plan mode only: present your plan (summary and steps) for the user to approve, then end your turn. The user runs it with one click.",
            schema: S.object(["summary": S.string, "steps": ["type": "array", "items": S.string, "minItems": 1]], required: ["summary", "steps"]),
            effect: .readOnly),
    ]
  }()

  public static let proposeChange = AgentToolDefinition(
    name: "propose_change",
    description: "Inline edit only: propose the change instead of making it. kind is one of the app's change kinds (Storybook: source {file, old_string, new_string} or args {story, values}). The app checks it and shows it to the user with Accept and Reject; end your turn after proposing.",
    schema: AgentSchema.object(["kind": AgentSchema.string, "summary": AgentSchema.string, "arguments": ["type": "object"]],
                               required: ["kind", "summary", "arguments"]),
    effect: .readOnly)

  public static let askUser = AgentToolDefinition(
    name: "ask_user",
    description: "Ask the user a question with 2–4 answers to pick from, when a choice is theirs to make (an approach, a name, which of several things they meant) and you cannot settle it from the request, the app or sensible defaults. options: [{label, description?}]; allowOther adds a field for an answer of their own; multiSelect lets them pick several. The chat shows a card and your call waits for the answer: you get {choices, text}, or cancelled if the turn stopped. In Plan mode, settle choices this way before propose_plan. Not available in inline edits.",
    schema: AgentSchema.object([
      "question": AgentSchema.string,
      "options": ["type": "array", "minItems": 2, "maxItems": 4,
                  "items": AgentSchema.object(["label": AgentSchema.string, "description": AgentSchema.string], required: ["label"])],
      "allowOther": AgentSchema.boolean, "multiSelect": AgentSchema.boolean,
    ], required: ["question", "options"]),
    effect: .readOnly)

  /// An `ask_user` call's question, checked.
  public static func question(_ a: AutomationValue, id: UUID, callID: String) throws -> AgentQuestionRecord {
    guard let question = a["question"].string?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty else {
      throw AutomationError.invalid("question must be a non-empty string.")
    }
    let options = (a["options"].array ?? []).compactMap { option -> AgentQuestionRecord.Option? in
      guard let label = (option["label"].string ?? option.string)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
      let description = option["description"].string?.trimmingCharacters(in: .whitespacesAndNewlines)
      return .init(label: String(label.prefix(80)), description: description?.isEmpty == false ? String(description!.prefix(200)) : nil)
    }
    guard (2...4).contains(options.count) else { throw AutomationError.invalid("options must hold 2 to 4 answers, each with a label.") }
    guard Set(options.map(\.label)).count == options.count else { throw AutomationError.invalid("each option needs its own label.") }
    return AgentQuestionRecord(id: id, callID: callID, question: String(question.prefix(400)), options: options,
                               allowOther: a["allowOther"].bool ?? false, multiSelect: a["multiSelect"].bool ?? false)
  }

  /// What `ask_user` returns for an answer.
  public static func answerValue(_ answer: AgentQuestionRecord.Answer) -> AutomationValue {
    if answer.cancelled { return ["cancelled": true] }
    var value: [String: AutomationValue] = ["choices": .array(answer.choices.map(AutomationValue.string))]
    if let text = answer.text { value["text"] = .string(text) }
    return .object(value)
  }

  public static let state: [AgentToolDefinition] = [
    .init(name: "state_snapshot",
          description: "Save the app's state under a name, to try variations and put everything back exactly (Storybook: the story, its args and appearance; Renderer: the scene). Kept for this chat. With no name, lists the snapshots.",
          schema: AgentSchema.object(["name": AgentSchema.string]), effect: .readOnly),
    .init(name: "state_restore",
          description: "Put a snapshot from state_snapshot back, as one undo step of this turn.",
          schema: AgentSchema.object(["name": AgentSchema.string], required: ["name"]), effect: .document),
  ]

  public static var all: [AgentToolDefinition] { graph + plan + state + [askUser, proposeChange] }

  /// The baseline keys of a chat's graph: as its last turn ended and as its current turn began.
  public static func endKey(_ chat: UUID) -> String { "chat:\(chat.uuidString):end" }
  public static func startKey(_ chat: UUID) -> String { "chat:\(chat.uuidString):start" }

  public static func summary(_ name: String, _ a: AutomationValue) -> String? {
    switch name {
    case "graph_query": return a["query"].string.map { String($0.prefix(80)) } ?? ""
    case "graph_explain": return a["id"].string ?? ""
    case "graph_path": return "\(a["from"].string ?? "?") → \(a["to"].string ?? "?")"
    case "graph_report": return a["since"].string == "turn_start" ? "since turn start" : "overview"
    case "update_plan": return "\(a["items"].array?.count ?? 0) steps"
    case "propose_plan": return a["summary"].string.map { String($0.prefix(80)) } ?? "plan"
    case "propose_change": return a["summary"].string.map { String($0.prefix(80)) } ?? (a["kind"].string ?? "change")
    case "ask_user": return a["question"].string.map { String($0.prefix(80)) } ?? "question"
    case "state_snapshot": return a["name"].string ?? "list"
    case "state_restore": return a["name"].string ?? ""
    default: return nil
    }
  }

  @MainActor
  public static func graphTool(_ name: String, _ a: AutomationValue, graph: AppGraphSession, chatID: UUID) async throws -> AgentToolOutcome {
    func integer(_ key: String, _ range: ClosedRange<Int>) throws -> Int? {
      guard a[key] != .null else { return nil }
      guard let value = a[key].number, value.isFinite, range.contains(Int(value)) else {
        throw AutomationError.invalid("\(key) must be an integer in \(range.lowerBound)…\(range.upperBound).")
      }
      return Int(value)
    }
    switch name {
    case "graph_query":
      guard let query = a["query"].string, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
        throw AutomationError.invalid("query must be a non-empty string.")
      }
      let kinds = Set((a["kinds"].array ?? []).compactMap(\.string))
      let result = await graph.query(query, depth: try integer("depth", 1...3) ?? 2, budget: try integer("budget", 300...6000) ?? 1500,
                                     kinds: kinds)
      return .text(result.text)
    case "graph_explain":
      guard let id = a["id"].string, !id.isEmpty else { throw AutomationError.invalid("id must be a string.") }
      return .text(await graph.explain(id).text)
    case "graph_path":
      guard let from = a["from"].string, let to = a["to"].string else { throw AutomationError.invalid("from and to must be strings.") }
      return .text(await graph.path(from: from, to: to).text)
    default:
      let start = a["since"].string == "turn_start"
      let key = start ? startKey(chatID) : endKey(chatID)
      let text = await graph.report(since: key, label: start ? "this turn began" : "your last turn",
                                    budget: try integer("budget", 300...6000) ?? 1500)
      return .text(text)
    }
  }

  public static func updatePlan(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let items = a["items"].array, items.count <= 20 else { throw AutomationError.invalid("items must be an array of at most 20 steps.") }
    let steps = try items.map { item -> AgentPlanStep in
      guard let text = item["text"].string, !text.isEmpty,
            let status = item["status"].string.flatMap(AgentPlanStep.Status.init(rawValue:)) else {
        throw AutomationError.invalid("Each step needs text and a status of pending, in_progress or completed.")
      }
      return AgentPlanStep(text: String(text.prefix(200)), status: status)
    }
    var outcome = AgentToolOutcome.text("Plan updated.")
    outcome.plan = steps
    outcome.summary = "\(steps.filter { $0.status == .completed }.count) of \(steps.count) done"
    return outcome
  }

  public static func proposePlan(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let summary = a["summary"].string, let steps = a["steps"].array?.compactMap(\.string), !steps.isEmpty else {
      throw AutomationError.invalid("propose_plan needs a summary and at least one step.")
    }
    var outcome = AgentToolOutcome.text("The plan is shown to the user with a Run Plan button. End your turn now; the user will approve or reply.")
    outcome.proposal = AgentPlanProposal(summary: summary, steps: steps.map { String($0.prefix(300)) })
    outcome.plan = steps.map { AgentPlanStep(text: String($0.prefix(200)), status: .pending) }
    return outcome
  }
}
