import Foundation
import MetalGraphicsSmoke

/// Where the repository's JSON scenarios are: `Tests/SmokeScenarios/<App>`, found from this
/// file's own path, so the runner and the tests read the same files.
public enum SmokePaths {
  public static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  public static func scenarios(_ app: String) -> URL {
    root.appendingPathComponent("Tests/SmokeScenarios/" + app, isDirectory: true)
  }
}

/// Every app's suite, by name.
public enum SmokeSuites {
  public static var all: [SmokeSuite] {
    [RendererSmoke.suite, EditorSmoke.suite, DemoSmoke.suite, StorybookSmoke.suite, ImmediateStorybookSmoke.suite, AgentAppSmoke.suite, ProfilerSmoke.suite]
  }
}
