import Foundation
import Synchronization

/// Values that outlive the element tree: a component reads its initial `@State` from here and
/// writes back when it changes, so it reopens where it was after the tree is rebuilt — by a hot
/// reload, or by a relaunch (it is backed by `UserDefaults`).
///
///     @State var selected: Tab = UIStorage.value("Tabs.selected", default: .home)
///     func select(_ tab: Tab) { self.selected = tab; UIStorage.set(tab, for: "Tabs.selected") }
///
/// One value per key for the whole app. For a window's own value, use its `WindowScene.storage`.
/// Scene storage also writes here so new windows can start with the last value used.
///
/// Read once per component creation and written on user actions — never per frame.
public enum UIStorage {
  private static let prefix = "UIStorage."
  /// Where the app keeps everything that outlives a launch: these values, dock layouts, the
  /// windows to reopen. `.standard`, unless the app was launched with
  /// `METALGRAPHICS_DEFAULTS_SUITE` (an automation session's own preferences); swapped for a
  /// private suite by tests.
  public package(set) nonisolated(unsafe) static var defaults: UserDefaults = AutomationPreferences.make()

  public static func value<T: RawRepresentable>(_ key: String, default value: T) -> T where T.RawValue == String {
    self.defaults.string(forKey: prefix + key).flatMap(T.init(rawValue:)) ?? value
  }

  public static func set<T: RawRepresentable>(_ value: T, for key: String) where T.RawValue == String {
    self.defaults.set(value.rawValue, forKey: prefix + key)
  }
}

/// Each window reopens with its own values after a hot reload or relaunch. A new window
/// starts from the values last used in any window.
///
///     @State var selected: Tab
///     init(scene: WindowScene) {
///       self.selected = scene.storage.value("Tabs.selected", default: .home)
///     }
///     func select(_ tab: Tab) { self.selected = tab; self.scene.storage.set(tab, for: "Tabs.selected") }
///
/// The host receives the values as a JSON string through `persist`, on the thread that set the
/// value. Pass that string to the next window's initializer to restore its values.
///
/// Safe to use from any thread: a window's thread sets its values, and so may the main thread
/// (an automation command, a menu item) at the same moment. Each read and write takes a lock;
/// they happen on user actions, never per frame.
public final class UISceneStorage: @unchecked Sendable {
  private struct State {
    var values: [String: String]
    var holdsChanges = false
  }

  private let state: Mutex<State>
  private let persist: (@Sendable (String) -> Void)?
  /// Suppresses saves of initial values while the first tree is being built.
  package var holdsChanges: Bool {
    get { self.state.withLock { $0.holdsChanges } }
    set { self.state.withLock { $0.holdsChanges = newValue } }
  }

  /// Whether a value this store lacks falls back to the one last set in any window, and a value
  /// set here becomes that. True for a window's scene storage; false for a dock panel's, whose
  /// values are its own: a new notes panel must not open with another one's text.
  private let sharesLastUsed: Bool

  /// `encoded`: what `encoded` returned in an earlier session, or "" for a new window.
  public init(restoring encoded: String = "", persist: (@Sendable (String) -> Void)? = nil, sharesLastUsed: Bool = true) {
    self.state = Mutex(State(values: Self.decode(encoded)))
    self.persist = persist
    self.sharesLastUsed = sharesLastUsed
  }

  /// Replaces every value with those `encoded` holds, without persisting them: they came from
  /// the persisted store. For values restored after the tree was built from the fallbacks.
  package func restore(from encoded: String) {
    let values = Self.decode(encoded)
    self.state.withLock { $0.values = values }
  }

  private static func decode(_ encoded: String) -> [String: String] {
    guard !encoded.isEmpty else { return [:] }
    return (try? JSONDecoder().decode([String: String].self, from: Data(encoded.utf8))) ?? [:]
  }

  /// This store's value; else, when it shares them, the value last set in any window; else `value`.
  public func value<T: RawRepresentable>(_ key: String, default value: T) -> T where T.RawValue == String {
    if let raw = self.state.withLock({ $0.values[key] }), let stored = T(rawValue: raw) {
      return stored
    }
    return self.sharesLastUsed ? UIStorage.value(key, default: value) : value
  }

  public func set<T: RawRepresentable>(_ value: T, for key: String) where T.RawValue == String {
    if self.sharesLastUsed {
      UIStorage.set(value, for: key)
    }
    // Saved under the lock, so two threads' saves reach the host in the order they were made.
    // `persist` must not use this storage.
    self.state.withLock { state in
      guard state.values[key] != value.rawValue else { return }
      state.values[key] = value.rawValue
      if !state.holdsChanges {
        self.persist?(Self.encode(state.values))
      }
    }
  }

  /// Every value, as the JSON string `init(restoring:)` reads.
  public var encoded: String {
    Self.encode(self.state.withLock { $0.values })
  }

  private static func encode(_ values: [String: String]) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(values) else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
}
