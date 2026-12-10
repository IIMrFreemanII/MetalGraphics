import MetalGraphicsSmoke
import MetalGraphicsSmokeInProcess
import SmokeChecks
import Testing

@testable import Profiler

/// The Profiler's smoke checks, in memory.
@Suite(.serialized) struct ProfilerSmokeTests {
  @Test(arguments: ProfilerSmoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async {
    await InProcessSmoke.run(check, of: ProfilerSmoke.suite, app: ProfilerApp.automation)
  }
}
