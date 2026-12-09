import AppGraph
import Foundation
import MetalGraphicsAutomationProtocol

/// The app events of this run: numbered from 1, the newest 50 kept for the graph
/// (`mg://event/<n>`) and `chat.events`. Delivery to a turn is `AgentSession.post`'s.
@MainActor
public final class AgentEventInbox {
  public private(set) var recent: [AgentEventRecord] = []
  private var nextID = 1
  /// Bumped on every new event, for graph stamps.
  public private(set) var revision = 0

  public init() {}

  func add(kind: String, title: String, detail: String, subject: AgentReference?) -> AgentEventRecord {
    let event = AgentEventRecord(id: nextID, kind: kind, title: title, detail: detail, subject: subject)
    nextID += 1
    revision += 1
    recent.append(event)
    if recent.count > 50 { recent.removeFirst(recent.count - 50) }
    return event
  }

  public func event(_ id: Int) -> AgentEventRecord? { recent.first { $0.id == id } }
}

/// The app graph's events: the newest app events with what they were about.
@MainActor
public final class AgentEventGraphProvider: AppGraphProvider {
  public let key = "events"
  private let inbox: AgentEventInbox

  public init(inbox: AgentEventInbox) {
    self.inbox = inbox
  }

  public func stamp() async -> AppGraphStamp? { AppGraphStamp(inbox.revision) }

  public func contribute(into builder: inout AppGraphBuilder) async {
    for event in inbox.recent.suffix(20) {
      let id = event.reference.uri
      builder.node(id, kind: "event", label: event.title, group: "events", attributes: [
        ("event", event.kind), ("detail", AppGraphText.clip(event.detail, 200)),
      ])
      if let subject = event.subject {
        builder.tombstone(subject.uri, kind: subject.kind.rawValue, label: subject.id)
        builder.edge(id, subject.uri, "about")
      }
    }
    if let last = inbox.recent.last {
      builder.summary("events: \(inbox.recent.count) this run · last \(last.kind): \(AppGraphText.clip(last.title, 60))")
    }
  }
}

/// What an app writes before it relaunches mid-chat, and reads after: which chat to continue.
public struct AgentResumeRecord: Codable, Equatable, Sendable {
  public var chatID: UUID
  public var reason: String
  /// Relaunches in this chain of turns, the new one included.
  public var relaunches: Int
  public var date: Date

  public init(chatID: UUID, reason: String, relaunches: Int = 1, date: Date = Date()) {
    self.chatID = chatID
    self.reason = reason
    self.relaunches = relaunches
    self.date = date
  }

  public static let fileName = "agent-resume.json"

  public func write(to folder: URL) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try encoder.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
  }

  /// Reads and removes the record, so it resumes once.
  public static func take(from folder: URL) -> AgentResumeRecord? {
    let url = folder.appendingPathComponent(fileName)
    guard let data = try? Data(contentsOf: url) else { return nil }
    try? FileManager.default.removeItem(at: url)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(Self.self, from: data)
  }
}
