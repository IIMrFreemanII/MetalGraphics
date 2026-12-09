import Foundation

/// The pure part of serving an app's agent tools as MCP tools: which tools sessions offer
/// (the `agent.tools` command), how they are named and listed, and how a call is routed to a
/// session's `agent.call` command and its reply turned into an MCP tool result.
///
/// An app answers `agent.tools` with `{"tools":[{name, description, inputSchema, effect}]}` and
/// `agent.call {tool, arguments}` with `{"content":[MCP content…], "isError": bool, "touched": [uri]}`.
/// A session whose `agent.tools` command errors publishes nothing.
///
/// Naming: `<app>_<tool>`, the app's name lowercased (anything outside a-z, 0-9, `-` becomes
/// `-`). When a second session of the same app is open its tools are `<app>_<first 8 characters
/// of the session id>_<tool>`; the first keeps the plain name (the earliest still open). Every
/// published tool also takes an optional `session` argument: with it a call goes to that session
/// (of the same app) whatever name was used.
public struct AgentToolPublishing: Sendable {
  public struct Offer: Sendable, Equatable {
    public var session: String
    public var app: String
    /// The app's tool entries, verbatim from `agent.tools`.
    public var tools: [AutomationValue]
    public init(session: String, app: String, tools: [AutomationValue]) {
      self.session = session; self.app = app; self.tools = tools
    }
  }

  /// Where a call goes.
  public struct Route: Sendable, Equatable {
    public var session: String
    public var tool: String
    /// The call's arguments without `session`.
    public var arguments: AutomationValue
    public init(session: String, tool: String, arguments: AutomationValue) {
      self.session = session; self.tool = tool; self.arguments = arguments
    }
  }

  /// Sessions in the order they were registered.
  public private(set) var offers: [Offer] = []

  public init() {}

  // MARK: Reading `agent.tools`

  /// The tool entries of an `agent.tools` reply: nil when the command errored or answered
  /// something else, so the app publishes nothing. Entries without a name are dropped.
  public static func parseTools(reply: AutomationValue) -> [AutomationValue]? {
    guard reply["error"] == .null, let tools = reply["tools"].array else { return nil }
    return tools.filter { $0["name"].string?.isEmpty == false }
  }

  /// Registers (or replaces) a session's tools from its `agent.tools` reply. Returns whether the
  /// published set changed. A reply that is an error or holds no tools removes the session.
  @discardableResult
  public mutating func register(session: String, app: String, reply: AutomationValue) -> Bool {
    guard let tools = Self.parseTools(reply: reply), !tools.isEmpty else { return remove(session: session) }
    let offer = Offer(session: session, app: app, tools: tools)
    if let index = offers.firstIndex(where: { $0.session == session }) {
      guard offers[index] != offer else { return false }
      offers[index] = offer
    } else {
      offers.append(offer)
    }
    return true
  }

  /// Drops a session's tools (it closed). Returns whether anything was published for it.
  @discardableResult
  public mutating func remove(session: String) -> Bool {
    let before = offers.count
    offers.removeAll { $0.session == session }
    return offers.count != before
  }

  /// Drops sessions not in `open`. Returns the removed session IDs.
  @discardableResult
  public mutating func retain(sessions open: Set<String>) -> [String] {
    let gone = offers.filter { !open.contains($0.session) }.map(\.session)
    offers.removeAll { !open.contains($0.session) }
    return gone
  }

  public func publishes(session: String) -> Bool { offers.contains { $0.session == session } }

  // MARK: Listing

  public static func slug(_ app: String) -> String {
    String(app.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "-" ? $0 : "-" })
  }

  /// The published name of `tool` of the offer at `index`.
  private func name(of tool: String, at index: Int) -> String {
    let offer = offers[index]
    let app = Self.slug(offer.app)
    let isFirst = !offers[..<index].contains { Self.slug($0.app) == app }
    return isFirst ? "\(app)_\(tool)" : "\(app)_\(offer.session.prefix(8))_\(tool)"
  }

  /// The MCP tool entries (`name`, `description`, `inputSchema`), each schema extended with an
  /// optional `session`. Names that appear twice keep the first.
  public func listing(reserved: Set<String> = []) -> [AutomationValue] {
    var seen = reserved
    var result: [AutomationValue] = []
    for (index, offer) in offers.enumerated() {
      for tool in offer.tools {
        guard let toolName = tool["name"].string else { continue }
        let name = name(of: toolName, at: index)
        guard seen.insert(name).inserted else { continue }
        var schema = tool["inputSchema"].object ?? ["type": "object"]
        if schema["type"] == nil { schema["type"] = "object" }
        var properties = schema["properties"]?.object ?? [:]
        if properties["session"] == nil {
          let hint = "Session of the \(offer.app) app to call; default \(offer.session)"
          properties["session"] = ["type": "string", "description": AutomationValue.string(hint)]
        }
        schema["properties"] = .object(properties)
        var description = tool["description"].string ?? ""
        if let effect = tool["effect"].string, !effect.isEmpty { description += (description.isEmpty ? "" : " ") + "[effect: \(effect)]" }
        result.append(["name": .string(name), "description": .string(description), "inputSchema": .object(schema)])
      }
    }
    return result
  }

  // MARK: Calling

  /// Where a call of the published tool `name` goes; nil when no published tool has that name.
  public func route(name: String, arguments: AutomationValue, reserved: Set<String> = []) -> Route? {
    var seen = reserved
    for (index, offer) in offers.enumerated() {
      for tool in offer.tools {
        guard let toolName = tool["name"].string else { continue }
        let published = self.name(of: toolName, at: index)
        guard seen.insert(published).inserted, published == name else { continue }
        var session = offer.session
        var rest = arguments.object ?? [:]
        if let chosen = rest.removeValue(forKey: "session")?.string, !chosen.isEmpty, chosen != session {
          // The same app's tool in the session the caller named.
          guard offers.contains(where: { $0.session == chosen && Self.slug($0.app) == Self.slug(offer.app)
            && $0.tools.contains { $0["name"].string == toolName } }) else { return nil }
          session = chosen
        }
        return Route(session: session, tool: toolName, arguments: .object(rest))
      }
    }
    return nil
  }

  /// The automation request that runs a tool in its session.
  public static func callRequest(_ route: Route) -> AutomationValue {
    ["op": "command", "name": "agent.call", "arguments": ["tool": .string(route.tool), "arguments": route.arguments]]
  }

  /// The request that reads a session's tools.
  public static var toolsRequest: AutomationValue { ["op": "command", "name": "agent.tools"] }

  /// An `agent.call` reply as an MCP `tools/call` result: its `content` and `isError` as they
  /// are, `touched` (and any other fields) as `structuredContent`. A reply with an `error` (the
  /// command failed) is an error result carrying its message.
  public static func toolResult(reply: AutomationValue) -> AutomationValue {
    if reply["error"] != .null {
      let message = reply["error"]["message"].string ?? "The tool call failed"
      return ["content": [["type": "text", "text": .string(message)]], "structuredContent": ["error": reply["error"]], "isError": true]
    }
    var structured = reply.object ?? [:]
    let content = structured.removeValue(forKey: "content")?.array ?? []
    let isError = structured.removeValue(forKey: "isError")?.bool ?? false
    return ["content": .array(content), "structuredContent": .object(structured), "isError": .bool(isError)]
  }

  public static let listChangedNotification: AutomationValue = ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]
}
