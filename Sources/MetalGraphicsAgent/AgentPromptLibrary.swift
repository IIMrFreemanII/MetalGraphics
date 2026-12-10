import Foundation

/// A prompt the user saved to use again: typed as `/name` in the composer.
public struct AgentSavedPrompt: Codable, Equatable, Sendable {
  public var name: String
  public var text: String

  public init(name: String, text: String) {
    self.name = name
    self.text = text
  }
}

/// The user's saved prompts, in `prompts.json` beside the chats (one file per app's store); in memory
/// without a folder. Every chat of a store shares one library (`AgentSession.prompts`).
///
/// Mutated on the main actor. A window thread reads `snapshot`, a copy kept under a lock.
@MainActor
public final class AgentPromptLibrary {
  public static let fileName = "prompts.json"

  private let file: URL?
  public private(set) var prompts: [AgentSavedPrompt] {
    didSet { mirror.set(prompts) }
  }
  private let mirror = PromptMirror()

  /// The prompts as of the last change, readable from any thread.
  public nonisolated var snapshot: [AgentSavedPrompt] { mirror.get() }

  public init(directory: URL?) {
    file = directory?.appendingPathComponent(Self.fileName)
    var loaded: [AgentSavedPrompt] = []
    if let file, let data = try? Data(contentsOf: file), let decoded = try? JSONDecoder().decode([AgentSavedPrompt].self, from: data) {
      loaded = decoded
    }
    prompts = loaded
    mirror.set(loaded)
  }

  /// Saves `text` under `name`, replacing the prompt of that name in place. A blank name is the text's
  /// first line, cut to 40 characters. A blank text saves nothing and returns the unchanged prompt.
  @discardableResult
  public func save(name: String, text: String) -> AgentSavedPrompt {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return AgentSavedPrompt(name: name, text: text) }
    if name.isEmpty {
      let line = text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? text
      name = String(line.prefix(40)).trimmingCharacters(in: .whitespaces)
    }
    let prompt = AgentSavedPrompt(name: name, text: text)
    if let index = prompts.firstIndex(where: { $0.name == name }) {
      prompts[index] = prompt
    } else {
      prompts.append(prompt)
    }
    write()
    return prompt
  }

  /// Removes the prompt of that name; false when there is none.
  public func delete(name: String) -> Bool {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let index = prompts.firstIndex(where: { $0.name == name }) else { return false }
    prompts.remove(at: index)
    write()
    return true
  }

  private func write() {
    guard let file else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(prompts) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }
}

/// The library's prompts under a lock, for readers off the main actor.
private final class PromptMirror: @unchecked Sendable {
  private let lock = NSLock()
  private var value: [AgentSavedPrompt] = []

  func get() -> [AgentSavedPrompt] {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func set(_ new: [AgentSavedPrompt]) {
    lock.lock()
    value = new
    lock.unlock()
  }
}
