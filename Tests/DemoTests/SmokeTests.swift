@testable import Demo
import MetalGraphicsSmokeInProcess
import SmokeChecks
import Testing

/// The Demo's smoke checks (`SmokeChecks.DemoSmoke`) in memory: each a test case of its own,
/// on a new copy of the app, through the automation host MCP uses. `swift run Smoke` runs the
/// same checks against the built app.
@Suite(.serialized) struct SmokeTests {
  @Test(arguments: DemoSmoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async {
    await InProcessSmoke.run(check, of: DemoSmoke.suite, app: DemoApp.automation)
  }
}
