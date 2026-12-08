import Foundation

/// The preferences of an app launched for automation, kept apart from the user's.
///
/// `METALGRAPHICS_DEFAULTS_SUITE` names a `UserDefaults` suite the app reads and writes in
/// place of its own domain, so a session neither sees nor changes the user's dock layout,
/// viewport options or windows. `METALGRAPHICS_AUTOMATION_STATE` names a state folder an
/// earlier session saved (`state save`): its `defaults.plist` seeds the suite before anything
/// reads it, so the app comes back with the saved layout and windows.
package enum AutomationPreferences {
  package static let suiteVariable = "METALGRAPHICS_DEFAULTS_SUITE"
  package static let stateVariable = "METALGRAPHICS_AUTOMATION_STATE"

  /// The suite's name, or nil when the app uses its own domain.
  package static var suiteName: String? {
    guard let name = ProcessInfo.processInfo.environment[suiteVariable], !name.isEmpty else { return nil }
    return name
  }

  /// The name of the persistent domain `UIStorage.defaults` writes to.
  package static var domainName: String {
    suiteName ?? Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
  }

  static package func make() -> UserDefaults {
    guard let name = suiteName, let defaults = UserDefaults(suiteName: name) else { return .standard }
    if let state = ProcessInfo.processInfo.environment[stateVariable], !state.isEmpty,
       let saved = NSDictionary(contentsOf: URL(fileURLWithPath: state).appendingPathComponent("defaults.plist")) as? [String: Any] {
      defaults.setPersistentDomain(saved, forName: name)
    }
    // Windows are reopened on relaunch whatever the user's “close windows when quitting”.
    defaults.set(true, forKey: "NSQuitAlwaysKeepsWindows")
    return defaults
  }
}
