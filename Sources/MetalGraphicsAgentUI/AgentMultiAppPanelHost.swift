import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// The panel of a chat that can use several apps (the Agent app): its own app's `RemoteAgentPanelHost`, plus the panels
/// of the apps the chat attaches. A reference carries its app (`reference.app`; nil is the chat's own), and every hook
/// goes to that app's panel with the app dropped, so each app sees the bare URIs it knows.
public final class AgentMultiAppPanelHost: AgentPanelHost, @unchecked Sendable {
  public let primary: RemoteAgentPanelHost
  /// The attached apps' panels by app name, for the chat running or selected now. Read on any thread.
  private let others: @Sendable () -> [String: RemoteAgentPanelHost]
  /// The other connected apps' names. Read on the window thread.
  private let attachable: @Sendable () -> [String]
  public let observers = ModelObservers()
  /// What the Agent app supplies for the connection's sweeps (the templates are read on the window thread).
  public struct SweepControls: Sendable {
    public var templates: @Sendable () -> [(id: String, title: String)]
    public var start: @MainActor @Sendable (String) throws -> Void
    public var pause: @MainActor @Sendable (UUID) -> Void
    public var resume: @MainActor @Sendable (UUID) -> Void
    public var cancel: @MainActor @Sendable (UUID) -> Void

    public init(templates: @escaping @Sendable () -> [(id: String, title: String)],
                start: @escaping @MainActor @Sendable (String) throws -> Void,
                pause: @escaping @MainActor @Sendable (UUID) -> Void, resume: @escaping @MainActor @Sendable (UUID) -> Void,
                cancel: @escaping @MainActor @Sendable (UUID) -> Void) {
      self.templates = templates
      self.start = start
      self.pause = pause
      self.resume = resume
      self.cancel = cancel
    }
  }
  /// Set by the Agent app once the connection's sweeper exists; nil: no sweeps.
  public var sweeps: SweepControls?

  public var sweepTemplates: [(id: String, title: String)] { sweeps?.templates() ?? [] }
  @MainActor public func startSweep(template: String) throws { try sweeps?.start(template) }
  @MainActor public func pauseSweep(_ id: UUID) { sweeps?.pause(id) }
  @MainActor public func resumeSweep(_ id: UUID) { sweeps?.resume(id) }
  @MainActor public func cancelSweep(_ id: UUID) { sweeps?.cancel(id) }

  @MainActor public var session: AgentSession { primary.session }
  public var store: AgentChatStore { primary.store }
  public var changes: ModelObservers? { observers }

  public init(primary: RemoteAgentPanelHost, others: @escaping @Sendable () -> [String: RemoteAgentPanelHost],
              attachable: @escaping @Sendable () -> [String]) {
    self.primary = primary
    self.others = others
    self.attachable = attachable
  }

  private func target(_ reference: AgentReference) -> RemoteAgentPanelHost {
    guard let app = reference.app, let other = others()[app] else { return primary }
    return other
  }

  public func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay {
    target(reference).display(reference.withApp(nil), chat: chat, sentLabel: sentLabel)
  }

  public func open(_ reference: AgentReference, chat: AgentChat?) {
    target(reference).open(reference.withApp(nil), chat: chat)
  }

  public func highlight(_ reference: AgentReference?) {
    guard let reference else { primary.highlight(nil); others().values.forEach { $0.highlight(nil) }; return }
    target(reference).highlight(reference.withApp(nil))
  }

  public func referenceCandidates(query: String, chat: AgentChat) -> [AgentReferenceCandidate] {
    var result = primary.referenceCandidates(query: query, chat: chat)
    let attached = others()
    for app in attached.keys.sorted() where chat.attached.contains(app) {
      for var candidate in attached[app]!.referenceCandidates(query: query, chat: chat) {
        candidate.reference = candidate.reference.withApp(app)
        candidate.item.group = "\(app) · " + candidate.item.group
        candidate.item.id = candidate.reference.uri
        result.append(candidate)
      }
    }
    return result
  }

  public func emptyContent() -> AgentEmptyContent { primary.emptyContent() }
  public var pickHelp: String? { primary.pickHelp }

  /// The host that answers actions for these items: the primary for untagged ones, an app's when every item carries it.
  private func actionTarget(_ references: [AgentReference]) -> RemoteAgentPanelHost? {
    let apps = Set(references.map(\.app))
    guard apps.count == 1, let app = apps.first else { return references.isEmpty ? primary : nil }
    guard let app else { return primary }
    return others()[app]
  }

  public func actionTitles(for references: [AgentReference]) -> [String] {
    actionTarget(references)?.actionTitles(for: references.map { $0.withApp(nil) }) ?? []
  }

  public func performAction(_ title: String, on references: [AgentReference]) {
    actionTarget(references)?.performAction(title, on: references.map { $0.withApp(nil) })
  }

  public var attachableApps: [String] { attachable() }

  public func setAttached(_ app: String, _ on: Bool, chat: UUID) {
    Task { @MainActor [primary] in
      primary.session.store.update(chat) { chat in
        var apps = chat.attached.filter { $0 != app }
        if on { apps.append(app) }
        chat.attachedApps = apps.isEmpty ? nil : apps
      }
    }
  }
}
