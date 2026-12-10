import Foundation
import MetalGraphicsAutomationProtocol

/// Runs an app's inline edits in the agent's own session, on the agent side of the link (the
/// Agent app). While attached, the app's inline prompt queues its instruction, its Accept or
/// Reject and its Stop (`agent.inbox.take` items of kind `inline`, `inlineResolve`, `inlineStop`,
/// each with the edit's `id`); `handle` runs them, and `sync` sends the edit's state back
/// (`agent.inline.update`: running with the status, the proposal with its change, accepted,
/// rejected, or idle when the turn ended without one), only when it changed. Accepting applies
/// the change through the remote host, so the app applies it as one undo step.
@MainActor
public final class AgentInlineRelay {
  public let session: AgentSession
  public let link: AgentLinkTransport
  private var edits: [String: (chat: UUID?, last: AutomationValue?)] = [:]

  public init(session: AgentSession, link: AgentLinkTransport) {
    self.session = session
    self.link = link
  }

  /// The edits running now, by the app's id.
  public var editIDs: [String] { edits.keys.sorted() }

  /// Runs one queued inline item; false for any other kind.
  @discardableResult
  public func handle(_ item: AutomationValue) async -> Bool {
    guard let id = item["id"].string else { return false }
    switch item["kind"].string {
    case "inline":
      guard let reference = item["uri"].string.flatMap(AgentReference.parse), let text = item["text"].string else { return true }
      edits[id] = (nil, nil)
      do {
        let chat = try await session.startInline(text: text, reference: reference)
        edits[id] = (chat, nil)
      } catch {
        edits[id] = nil
        await push(["id": .string(id), "state": "failed", "message": .string((error as? AutomationError)?.message ?? "\(error)")])
      }
    case "inlineResolve":
      guard let chat = edits[id]?.chat, let pending = session.pendingChange(chat: chat) else { return true }
      do { try session.resolveChange(pending.change.id, accept: item["accept"].bool ?? false, chat: chat) }
      catch { await push(["id": .string(id), "state": "failed", "message": .string((error as? AutomationError)?.message ?? "\(error)")]) }
    case "inlineStop":
      if let chat = edits[id]?.chat, session.runningChatID == chat { session.stop() }
    default:
      return false
    }
    await sync()
    return true
  }

  /// Sends each edit's state to the app when it changed; forgets the edits that are answered.
  public func sync() async {
    for (id, edit) in edits {
      guard let chat = edit.chat else { continue }
      let state = state(chat: chat, id: id)
      guard state != edit.last else { continue }
      edits[id]?.last = state
      await push(state)
      if ["accepted", "rejected"].contains(state["state"].string) { edits[id] = nil }
    }
  }

  /// The edit's state from its hidden chat, as the app's own inline edit reads it.
  func state(chat: UUID, id: String) -> AutomationValue {
    var value: [String: AutomationValue] = ["id": .string(id)]
    if session.runningChatID == chat {
      value["state"] = "running"
      value["status"] = session.status.map(AutomationValue.string) ?? .null
    } else if let pending = session.pendingChange(chat: chat) {
      value["state"] = "proposal"
      value["change"] = AgentLinkWire.encode(pending.change)
    } else if let last = session.store.chat(chat)?.turns.last?.changes.last, last.state != .pending {
      value["state"] = .string(last.state == .accepted ? "accepted" : "rejected")
    } else if session.store.chat(chat)?.turns.last?.status.isTerminal == true {
      value["state"] = "idle"
    } else {
      value["state"] = "running"
    }
    return .object(value)
  }

  private func push(_ state: AutomationValue) async {
    var request = state.object ?? [:]
    request["op"] = "agent.inline.update"
    _ = try? await link.sendAsync(.object(request))
  }
}
