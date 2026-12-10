import Foundation
import MetalGraphicsAutomationProtocol

/// An inline action an app registers: shown in the context menus of items of its kinds and in
/// the command palette. Choosing it continues the selected chat (or starts one) with the items
/// attached, in its mode — or opens an inline edit when `inline` is set.
public struct AgentAction: Sendable, Identifiable {
  public var id: String { title }
  public let title: String
  public let kinds: Set<AgentReferenceKind>
  public let mode: AgentMode?
  /// An inline edit in place: the user types the instruction; `prompt` is not used.
  public let inline: Bool
  public let prompt: @Sendable ([AgentReference]) -> String

  public init(_ title: String, kinds: Set<AgentReferenceKind>, mode: AgentMode? = nil, inline: Bool = false,
              prompt: @escaping @Sendable ([AgentReference]) -> String = { _ in "" }) {
    self.title = title
    self.kinds = kinds
    self.mode = mode
    self.inline = inline
    self.prompt = prompt
  }

  /// A chip label for a reference inside a prompt: `[Primary](mg://story/Button/Primary)`.
  public static func link(_ reference: AgentReference) -> String {
    let label = reference.segments.last.flatMap { $0.isEmpty ? nil : $0 } ?? reference.kind.rawValue
    return "[\(label)](\(reference.uri))"
  }
}

/// An app's agent actions, and running one.
@MainActor
public final class AgentActions {
  public private(set) var actions: [AgentAction] = []
  /// Called when an action needs the chat panel in front (the UI shows it).
  public var showChat: (() -> Void)?
  /// Called when an inline action is chosen: the UI opens the inline prompt on the reference.
  public var openInline: ((AgentReference) -> Void)?
  /// Sends an action's prompt to an agent in another process instead (the agent link, while
  /// attached): returns true when it took it.
  public var forward: (@MainActor (_ text: String, _ mode: AgentMode?, _ references: [AgentReference]) -> Bool)?

  public init(_ actions: [AgentAction] = []) {
    self.actions = actions
  }

  public func register(_ action: AgentAction) {
    actions.removeAll { $0.title == action.title }
    actions.append(action)
  }

  /// The actions for items of these kinds (all of them must match).
  public func actions(for references: [AgentReference]) -> [AgentAction] {
    guard !references.isEmpty else { return [] }
    return actions.filter { action in references.allSatisfy { action.kinds.contains($0.kind) } }
  }

  /// Runs an action: sends its prompt with the items attached to the selected chat (a new one when
  /// another chat's turn is running), in the action's mode. Inline actions open the inline prompt.
  public func perform(_ action: AgentAction, on references: [AgentReference], session: AgentSession) async throws {
    guard !references.isEmpty, actions(for: references).contains(where: { $0.title == action.title }) else {
      throw AutomationError.invalid("\(action.title) does not apply to \(references.map(\.uri).joined(separator: ", ")).")
    }
    if action.inline {
      openInline?(references[0])
      return
    }
    // An agent in another process drives the app: the prompt goes to it.
    if let forward, forward(action.prompt(references), action.mode, references) { return }
    let store = session.store
    var chatID = store.selectedChatID
    if let running = session.runningChatID, running != chatID { chatID = store.newChat() }
    if let mode = action.mode { session.setMode(mode, chat: chatID) }
    showChat?()
    try await session.send(.init(text: action.prompt(references), references: references), chat: chatID)
  }

  /// `agent.actions {uris?}` and `agent.act {title, uris}`.
  public func commands(_ session: @escaping @MainActor () -> AgentSession) -> [String: AgentAutomation.Command] {
    [
      "agent.actions": { [unowned self] a in
        let references = try Self.references(a, required: false)
        let list = references.isEmpty ? actions : actions(for: references)
        return ["actions": .array(list.map { action in
          ["title": .string(action.title), "kinds": .array(action.kinds.map(\.rawValue).sorted().map { .string($0) }),
           "mode": action.mode.map { .string($0.rawValue) } ?? .null, "inline": .bool(action.inline)]
        })]
      },
      "agent.act": { [unowned self] a in
        guard let title = a["title"].string, let action = actions.first(where: { $0.title == title }) else {
          throw AutomationError.invalid("title must name one of agent.actions.")
        }
        let references = try Self.references(a, required: true)
        try await perform(action, on: references, session: session())
        return AgentAutomation.inspect(session().store.chat(session().runningChatID ?? session().store.selectedChatID) ?? session().store.selectedChat,
                                       controller: session())
      },
    ]
  }

  private static func references(_ a: AutomationValue, required: Bool) throws -> [AgentReference] {
    let values = a["uris"].array ?? []
    if required, values.isEmpty { throw AutomationError.invalid("uris must list the items, as mg:// URIs.") }
    return try values.map { value in
      guard let uri = value.string, let reference = AgentReference.parse(uri) else { throw AutomationError.invalid("uris must be mg:// URIs.") }
      return reference
    }
  }
}
