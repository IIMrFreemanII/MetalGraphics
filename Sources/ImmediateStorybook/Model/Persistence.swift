import Foundation
import MetalGraphicsCore
import Synchronization

/// A string kept in storage as it is.
struct StoredText: RawRepresentable {
  var rawValue: String
}

/// What a window's `UISceneStorage` keeps for the Storybook: the canvas settings, the story
/// shown and each story's edited args (JSON, by arg name). Written on change only, never per
/// frame. The storage is one object that the window's thread and the main thread (commands) both
/// reach, so every access goes through one lock.
enum Persistence {
  enum Keys {
    static let selection = "ImmediateStorybook.selection"
    static let appearance = "ImmediateStorybook.appearance"
    static let background = "ImmediateStorybook.background"
    static let width = "ImmediateStorybook.width"
    static let zoom = "ImmediateStorybook.zoom"
    static let outline = "ImmediateStorybook.outline"
    static let mode = "ImmediateStorybook.mode"
    static let dock = "ImmediateStorybook.dock"
    static func args(_ id: StoryID) -> String { "ImmediateStorybook.args.\(id.rawValue)" }
  }

  private final class Box: @unchecked Sendable {
    let storage: UISceneStorage
    init(_ storage: UISceneStorage) { self.storage = storage }
  }

  private static let box = Mutex<Box?>(nil)

  static func attach(_ storage: UISceneStorage?) {
    self.box.withLock { $0 = storage.map(Box.init) }
  }

  static func text(_ key: String, default value: String = "") -> String {
    self.box.withLock { $0?.storage.value(key, default: StoredText(rawValue: value)).rawValue } ?? value
  }

  static func set(_ key: String, _ value: String) {
    self.box.withLock { $0?.storage.set(StoredText(rawValue: value), for: key) }
  }

  /// The args kept for `id`, by arg name.
  static func args(for id: StoryID) -> [String: StoredValue]? {
    let raw = self.text(Keys.args(id))
    guard !raw.isEmpty else { return nil }
    return try? JSONDecoder().decode([String: StoredValue].self, from: Data(raw.utf8))
  }

  static func setArgs(_ args: [String: StoredValue], for id: StoryID) {
    guard let data = try? JSONEncoder().encode(args) else { return }
    self.set(Keys.args(id), String(decoding: data, as: UTF8.self))
  }

  /// The dock layout kept, if one decodes.
  static func dock() -> DockLayout? {
    let raw = self.text(Keys.dock)
    guard !raw.isEmpty else { return nil }
    return try? JSONDecoder().decode(DockLayout.self, from: Data(raw.utf8))
  }

  static func setDock(_ layout: DockLayout) {
    guard let data = try? JSONEncoder().encode(layout) else { return }
    self.set(Keys.dock, String(decoding: data, as: UTF8.self))
  }

  static func clearArgs(for id: StoryID) {
    self.set(Keys.args(id), "")
  }
}
