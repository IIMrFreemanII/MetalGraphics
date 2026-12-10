import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import MetalGraphicsLib

/// The chat panel's hooks over the agent link: the app serves its `AgentPanelHost`'s chips,
/// opening and hovering items, @ candidates, empty state and item actions (`AgentPanelLink.serve`);
/// the Agent app's panel reads them through a `RemoteAgentPanelHost`. Like the session's hooks,
/// they are automation values on the link (`agent.panel.<hook>`).
public enum AgentPanelLink {
  /// Adds the panel hooks of `panel` to the app's link server.
  @MainActor
  public static func serve(_ panel: AgentPanelHost, on server: AgentLinkServer) {
    func chat(_ v: AutomationValue) -> AgentChat? { v == .null ? nil : try? AgentLinkWire.decode(AgentChat.self, v) }
    func reference(_ v: AutomationValue) throws -> AgentReference {
      guard let reference = v.string.flatMap(AgentReference.parse) else { throw AutomationError.invalid("uri must be an mg:// reference.") }
      return reference
    }
    func references(_ v: AutomationValue) -> [AgentReference] { (v.array ?? []).compactMap { $0.string.flatMap(AgentReference.parse) } }
    server.extra["agent.panel.display"] = { r in
      display(panel.display(try reference(r["uri"]), chat: chat(r["chat"]), sentLabel: r["sentLabel"].string))
    }
    server.extra["agent.panel.open"] = { r in
      panel.open(try reference(r["uri"]), chat: chat(r["chat"]))
      return true
    }
    server.extra["agent.panel.highlight"] = { r in
      panel.highlight(r["uri"].string.flatMap(AgentReference.parse))
      return true
    }
    server.extra["agent.panel.candidates"] = { r in
      guard let chat = chat(r["chat"]) else { throw AutomationError.invalid("candidates need the chat.") }
      return .array(panel.referenceCandidates(query: r["query"].string ?? "", chat: chat).prefix(50).map { candidate in
        let item = candidate.item
        return ["uri": .string(candidate.reference.uri), "id": .string(item.id), "group": .string(item.group), "letter": .string(item.letter),
                "hue": .number(Double(item.hue.rawValue)), "label": .string(item.label), "detail": item.detail.map(AutomationValue.string) ?? .null]
      })
    }
    server.extra["agent.panel.emptyContent"] = { _ in
      let content = panel.emptyContent()
      return ["title": .string(content.title), "detail": .string(content.detail), "prompts": .array(content.prompts.map(AutomationValue.string)),
              "caption": .string(content.caption)]
    }
    server.extra["agent.panel.actionTitles"] = { r in .array(panel.actionTitles(for: references(r["uris"])).map(AutomationValue.string)) }
    server.extra["agent.panel.performAction"] = { r in
      panel.performAction(r["title"].string ?? "", on: references(r["uris"]))
      return true
    }
    server.extra["agent.panel.pickHelp"] = { _ in panel.pickHelp.map(AutomationValue.string) ?? .null }
    // Items the app's Pick or Reference in Chat put in the composer, for the agent side's composer.
    server.extra["agent.panel.takeComposer"] = { _ in .array(AgentComposerInbox.shared.take().map { .string($0.uri) }) }
  }

  static func display(_ d: AgentChipDisplay) -> AutomationValue {
    var state: AutomationValue = "normal"
    switch d.state {
    case .normal: break
    case .renamed(let previous): state = ["renamed": .string(previous)]
    case .deleted(let note, let turn): state = ["deleted": .string(note), "turn": turn.map { .number(Double($0)) } ?? .null]
    }
    return ["letter": .string(d.letter), "hue": .number(Double(d.hue.rawValue)), "label": .string(d.label), "state": state]
  }

  static func display(from v: AutomationValue) -> AgentChipDisplay? {
    guard let letter = v["letter"].string, let label = v["label"].string else { return nil }
    var state = AgentChipState.normal
    if let previous = v["state"]["renamed"].string { state = .renamed(previous: previous) }
    else if let note = v["state"]["deleted"].string { state = .deleted(note: note, turn: v["state"]["turn"].number.map { Int($0) }) }
    return AgentChipDisplay(letter: letter, hue: ThemeHue(rawValue: Int(v["hue"].number ?? 0)) ?? .gray, label: label, state: state)
  }
}

/// The panel of an app in another process: the Agent app's own session and store, with the app's
/// chips, items, candidates and actions read over the link. A hook that cannot reach the app
/// answers as a plain chip would (its kind's letter and hue, the reference's label).
public final class RemoteAgentPanelHost: AgentPanelHost, @unchecked Sendable {
  @MainActor public let session: AgentSession
  public let store: AgentChatStore
  public let link: AgentLinkTransport

  @MainActor public init(session: AgentSession, link: AgentLinkTransport) {
    self.session = session
    self.store = session.store
    self.link = link
  }

  private func send(_ request: AutomationValue) -> AutomationValue? { try? link.send(request) }
  private func chat(_ chat: AgentChat?) -> AutomationValue { chat.map(AgentLinkWire.encode) ?? .null }

  public func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay {
    let request: AutomationValue = ["op": "agent.panel.display", "uri": .string(reference.uri), "chat": self.chat(chat),
                                    "sentLabel": sentLabel.map(AutomationValue.string) ?? .null]
    return send(request).flatMap(AgentPanelLink.display(from:))
      ?? AgentChipDisplay(letter: String(reference.kind.rawValue.prefix(1)).uppercased(), hue: reference.kind.hue, label: sentLabel ?? reference.id)
  }

  public func open(_ reference: AgentReference, chat: AgentChat?) {
    _ = send(["op": "agent.panel.open", "uri": .string(reference.uri), "chat": self.chat(chat)])
  }

  public func highlight(_ reference: AgentReference?) {
    _ = send(["op": "agent.panel.highlight", "uri": reference.map { .string($0.uri) } ?? .null])
  }

  public func referenceCandidates(query: String, chat: AgentChat) -> [AgentReferenceCandidate] {
    let reply = send(["op": "agent.panel.candidates", "query": .string(query), "chat": AgentLinkWire.encode(chat)])
    return (reply?.array ?? []).compactMap { v in
      guard let reference = v["uri"].string.flatMap(AgentReference.parse), let label = v["label"].string else { return nil }
      let item = MentionItem(id: v["id"].string ?? reference.uri, group: v["group"].string ?? "", letter: v["letter"].string ?? "?",
                             hue: ThemeHue(rawValue: Int(v["hue"].number ?? 0)) ?? .gray, label: label, detail: v["detail"].string)
      return AgentReferenceCandidate(item: item, reference: reference)
    }
  }

  public func emptyContent() -> AgentEmptyContent {
    guard let v = send(["op": "agent.panel.emptyContent"]), let title = v["title"].string else { return .generic }
    return AgentEmptyContent(title: title, detail: v["detail"].string ?? "", prompts: (v["prompts"].array ?? []).compactMap(\.string),
                             caption: v["caption"].string ?? "")
  }

  public var pickHelp: String? { send(["op": "agent.panel.pickHelp"])?.string }

  public func actionTitles(for references: [AgentReference]) -> [String] {
    (send(["op": "agent.panel.actionTitles", "uris": .array(references.map { .string($0.uri) })])?.array ?? []).compactMap(\.string)
  }

  public func performAction(_ title: String, on references: [AgentReference]) {
    _ = send(["op": "agent.panel.performAction", "title": .string(title), "uris": .array(references.map { .string($0.uri) })])
  }
}
