import Foundation

/// One task.
public struct TaskItem: Identifiable, Equatable, Codable, Sendable {
  public let id: Int
  public var title: String

  public init(id: Int, title: String) {
    self.id = id
    self.title = title
  }
}

/// The app's data and its rules: Foundation only, so it is tested in milliseconds without UI.
/// Every surface (the buttons, the automation commands) edits it through the same methods.
public struct TaskList: Equatable, Codable, Sendable {
  public private(set) var items: [TaskItem] = []
  /// Advances on every edit, so a reader can tell the list changed.
  public private(set) var revision = 0
  private var nextID = 1

  public enum Failure: Error, Equatable {
    case emptyTitle
    case notFound(Int)
  }

  public init() {}

  /// Adds a task with `title` (trimmed), at the end.
  @discardableResult
  public mutating func add(_ title: String) throws -> TaskItem {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw Failure.emptyTitle }
    let item = TaskItem(id: nextID, title: trimmed)
    nextID += 1
    items.append(item)
    revision += 1
    return item
  }

  /// Removes the task with `id`.
  public mutating func remove(id: Int) throws {
    guard let index = items.firstIndex(where: { $0.id == id }) else { throw Failure.notFound(id) }
    items.remove(at: index)
    revision += 1
  }
}
