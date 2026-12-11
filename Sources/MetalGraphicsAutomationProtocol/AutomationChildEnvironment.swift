import Foundation

/// The environment of an app another app launches (the Profiler's Build & Launch, the Agent app's
/// launch): everything but the variables that make a process one particular automation session or
/// agent tool bridge. A parent that MCP launched carries its session's mode and launch ID, which
/// would make the child a second, unsteppable headless process under the parent's identity,
/// serving neither windows nor an agent link. The isolation that comes with them (the preferences
/// suite, the chat folder) is kept, so a launch from a test touches none of the user's data.
public enum AutomationChildEnvironment {
  public static let identityKeys: Set<String> = ["METALGRAPHICS_AGENT_SOCKET", "METALGRAPHICS_AGENT_TOKEN", "METALGRAPHICS_AGENT_APP"]

  public static func of(_ parent: [String: String], adding added: [String: String] = [:]) -> [String: String] {
    parent.filter { key, _ in
      !key.hasPrefix("METALGRAPHICS_AUTOMATION_") && !identityKeys.contains(key)
    }.merging(added) { $1 }
  }
}
