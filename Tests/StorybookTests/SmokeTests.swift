@testable import Storybook
import MetalGraphicsSmokeInProcess
import SmokeChecks
import Testing

/// The Storybook's smoke checks (`SmokeChecks.StorybookSmoke`) in memory: each a test case of its own,
/// on a new copy of the app, through the automation host MCP uses. `swift run Smoke` runs the
/// same checks against the built app.
@Suite(.serialized) struct SmokeTests {
  @Test(arguments: StorybookSmoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async {
    await InProcessSmoke.run(check, of: StorybookSmoke.suite, app: StorybookApp.automation)
  }
}
