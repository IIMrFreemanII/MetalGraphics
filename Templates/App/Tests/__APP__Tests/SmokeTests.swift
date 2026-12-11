import MetalGraphicsSmokeInProcess
import __APP__SmokeChecks
import Testing
@testable import __APP__

/// The smoke suite in memory: each check on a new copy of the app, through the automation host
/// MCP uses. `swift run __APP__Smoke --build` runs the same checks against the built app.
@Suite(.serialized) struct SmokeTests {
  @Test(arguments: __APP__Smoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async {
    await InProcessSmoke.run(check, of: __APP__Smoke.suite, app: __APP__App.automation)
  }
}
