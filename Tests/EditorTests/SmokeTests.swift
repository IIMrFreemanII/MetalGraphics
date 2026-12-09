@testable import Editor
import MetalGraphicsSmokeInProcess
import SmokeChecks
import Testing

/// The Editor's smoke checks (`SmokeChecks.EditorSmoke`) in memory: each a test case of its own,
/// on a new copy of the app, through the automation host MCP uses. `swift run Smoke` runs the
/// same checks against the built app.
@Suite(.serialized) struct SmokeTests {
  @Test(arguments: EditorSmoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async {
    await InProcessSmoke.run(check, of: EditorSmoke.suite, app: EditorApp.automation)
  }
}
