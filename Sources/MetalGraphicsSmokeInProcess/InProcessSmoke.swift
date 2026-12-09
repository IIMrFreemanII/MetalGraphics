import Foundation
import MetalGraphicsAutomation
import MetalGraphicsSmoke
import Testing

/// A suite's checks as Swift Testing cases, each on a new copy of the app in this process:
///
/// ```swift
/// @Suite struct SmokeTests {
///   @Test(arguments: RendererSmoke.suite.checkNames(for: .inProcess))
///   func smoke(_ check: String) async { await InProcessSmoke.run(check, of: RendererSmoke.suite, app: RendererApp.automation) }
/// }
/// ```
///
/// A failure is recorded as an issue whose comment is the step log; its capture and element tree
/// are attached to the result.
public enum InProcessSmoke {
  public static func run(
    _ check: String, of suite: SmokeSuite, app: @autoclosure @MainActor () -> AutomationApp,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    let automationApp = await MainActor.run { UncheckedApp(value: app()) }
    let output = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-" + UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let result = await SmokeLock.shared.run {
      await SmokeRunner.runOne(named: check, of: suite, driver: InProcessDriver(app: automationApp.value), output: output)
    }
    switch result.status {
    case .passed, .skipped: break
    case .failed:
      var comment = result.message ?? "failed"
      if !result.steps.isEmpty {
        comment += "\n" + result.steps.map { step in
          "  \(step.number == 0 ? " " : String(step.number)) \(step.passed ? "✓" : "✗") \(step.name)" + (step.note.map { " — \($0)" } ?? "")
        }.joined(separator: "\n")
      }
      Issue.record(Comment(rawValue: comment), sourceLocation: sourceLocation)
      for path in result.artifacts {
        if let data = FileManager.default.contents(atPath: path) {
          Attachment.record(data, named: URL(fileURLWithPath: path).lastPathComponent, sourceLocation: sourceLocation)
        }
      }
    }
  }
}

private struct UncheckedApp: @unchecked Sendable { let value: AutomationApp }
