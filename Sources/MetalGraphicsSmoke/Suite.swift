import Foundation
import MetalGraphicsAutomationProtocol

// MARK: - Builders

/// Steps written as a block: `for`, `if` and `switch` unroll when the scenario is built (they
/// cannot see a step's result: that is `Custom`'s job). A `Steps` fragment splices in.
@resultBuilder
public enum StepBuilder {
  public static func buildExpression(_ step: Step) -> [Step] { [step] }
  public static func buildExpression(_ steps: Steps) -> [Step] { steps.list }
  public static func buildExpression(_ steps: [Step]) -> [Step] { steps }
  public static func buildBlock(_ parts: [Step]...) -> [Step] { parts.flatMap { $0 } }
  public static func buildOptional(_ part: [Step]?) -> [Step] { part ?? [] }
  public static func buildEither(first: [Step]) -> [Step] { first }
  public static func buildEither(second: [Step]) -> [Step] { second }
  public static func buildArray(_ parts: [[Step]]) -> [Step] { parts.flatMap { $0 } }
  public static func buildLimitedAvailability(_ part: [Step]) -> [Step] { part }
}

/// A reusable run of steps, spliced into a scenario where it is written.
public struct Steps: Sendable {
  public let list: [Step]
  public init(@StepBuilder _ steps: () -> [Step]) { list = steps() }
}

@resultBuilder
public enum SuiteBuilder {
  public static func buildExpression(_ check: SmokeCheck) -> [SmokeCheck] { [check] }
  public static func buildExpression(_ checks: [SmokeCheck]) -> [SmokeCheck] { checks }
  public static func buildBlock(_ parts: [SmokeCheck]...) -> [SmokeCheck] { parts.flatMap { $0 } }
  public static func buildOptional(_ part: [SmokeCheck]?) -> [SmokeCheck] { part ?? [] }
  public static func buildEither(first: [SmokeCheck]) -> [SmokeCheck] { first }
  public static func buildEither(second: [SmokeCheck]) -> [SmokeCheck] { second }
  public static func buildArray(_ parts: [[SmokeCheck]]) -> [SmokeCheck] { parts.flatMap { $0 } }
  public static func buildLimitedAvailability(_ part: [SmokeCheck]) -> [SmokeCheck] { part }
}

// MARK: - Checks

/// What a check needs from the driver beyond the in-memory app.
public enum SmokeCapability: String, Sendable, Codable, CaseIterable {
  /// A real process: relaunch, logs, launch environment.
  case process
  /// Real windows on the screen.
  case live
}

/// How a scenario runs.
public enum SmokeTrait: Sendable, Equatable {
  /// Skipped by a driver without it (in memory has no `.process`).
  case needs(SmokeCapability)
  /// Starts from what the previous check left, on the same worker, instead of a fresh copy.
  case continuesFromPrevious
}

/// One named check of a suite: a scenario of steps, or plain Swift.
public struct SmokeCheck: Sendable {
  public enum Body: Sendable {
    case scenario([Step])
    case swift(@Sendable (SmokeSession) async throws -> Void)
  }
  public let name: String
  public let traits: [SmokeTrait]
  public let body: Body

  public var needs: Set<SmokeCapability> {
    Set(traits.compactMap { if case .needs(let capability) = $0 { capability } else { nil } })
  }
  public var continuesFromPrevious: Bool { traits.contains(.continuesFromPrevious) }

  /// The steps as JSON (`{"name": …, "steps": […]}`), for a file in `Tests/SmokeScenarios`.
  public var json: AutomationValue {
    get throws {
      guard case .scenario(let steps) = body else { throw SmokeFailure("“\(name)” is plain Swift") }
      var object: [String: AutomationValue] = ["name": .string(name), "steps": .array(try steps.map { try $0.json })]
      if !needs.isEmpty { object["needs"] = .array(needs.sorted { $0.rawValue < $1.rawValue }.map { .string($0.rawValue) }) }
      if continuesFromPrevious { object["continuesFromPrevious"] = true }
      return .object(object)
    }
  }

  public init(json: AutomationValue) throws {
    guard let name = json["name"].string, let steps = json["steps"].array else {
      throw SmokeFailure("a scenario file needs a name and steps")
    }
    var traits: [SmokeTrait] = (json["needs"].array ?? []).compactMap { $0.string.flatMap(SmokeCapability.init(rawValue:)).map(SmokeTrait.needs) }
    if json["continuesFromPrevious"].bool == true { traits.append(.continuesFromPrevious) }
    self.init(name: name, traits: traits, body: .scenario(try steps.map(Step.init(json:))))
  }

  init(name: String, traits: [SmokeTrait], body: Body) { self.name = name; self.traits = traits; self.body = body }
}

/// A scenario: steps run in order, each waiting for the one before; the first failure stops it.
public func Scenario(_ name: String, _ traits: SmokeTrait..., @StepBuilder steps: () -> [Step]) -> SmokeCheck {
  SmokeCheck(name: name, traits: traits, body: .scenario(steps()))
}

/// A check in plain Swift, through the session.
public func Check(_ name: String, _ traits: SmokeTrait..., body: @escaping @Sendable (SmokeSession) async throws -> Void) -> SmokeCheck {
  SmokeCheck(name: name, traits: traits, body: .swift(body))
}

// MARK: - Suite

/// How a check starts from the first launch over MCP.
public enum SmokeIsolation: String, Sendable {
  /// `state.restore` of the first launch's saved state: milliseconds.
  case restore
  /// A new copy of the app: for an app whose session-only state (logs, counters, open groups) a
  /// saved state deliberately leaves out. A relaunch per check.
  case fresh
}

/// Where a suite runs, known when its checks are built (`ctx.live`).
public struct SmokeContext: Sendable {
  public enum Backend: String, Sendable, Codable { case inProcess = "in memory", mcp = "MCP" }
  public var backend: Backend
  public var live: Bool
  public var capabilities: Set<SmokeCapability>
  public init(backend: Backend, live: Bool = false, capabilities: Set<SmokeCapability>) {
    self.backend = backend; self.live = live; self.capabilities = capabilities
  }
  public static let inProcess = SmokeContext(backend: .inProcess, capabilities: [])
}

/// An app's smoke checks: its launch size, its checks and scenarios (Swift, and the JSON files
/// in `scenarios`), and the commands whose results a fresh copy must reproduce.
public struct SmokeSuite: Sendable {
  public let app: String
  public let launch: [String: AutomationValue]
  /// A folder of `*.json` scenarios, loaded after the Swift checks.
  public let scenarios: URL?
  /// `*.inspect`-style commands (no arguments) the freshness check compares; empty: every
  /// registered `*.inspect` that answers without arguments.
  public let stateCommands: [String]
  /// How each check starts from the first launch over MCP. In memory it is always a new copy.
  public let isolation: SmokeIsolation
  let build: @Sendable (SmokeContext) -> [SmokeCheck]

  public init(
    _ app: String, width: Double? = nil, height: Double? = nil, scenarios: URL? = nil, stateCommands: [String] = [],
    isolation: SmokeIsolation = .restore, @SuiteBuilder _ build: @escaping @Sendable (SmokeContext) -> [SmokeCheck]
  ) {
    self.app = app
    var launch: [String: AutomationValue] = [:]
    if let width { launch["width"] = .number(width) }
    if let height { launch["height"] = .number(height) }
    self.launch = launch
    self.scenarios = scenarios
    self.stateCommands = stateCommands
    self.isolation = isolation
    self.build = build
  }

  /// The Swift checks and the JSON scenarios, in order. A JSON file that does not parse becomes
  /// a failing check, not a crash.
  public func checks(for context: SmokeContext) -> [SmokeCheck] {
    var checks = build(context)
    if let scenarios, let files = try? FileManager.default.contentsOfDirectory(at: scenarios, includingPropertiesForKeys: nil) {
      for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        do {
          let value = try JSONDecoder().decode(AutomationValue.self, from: Data(contentsOf: file))
          checks.append(try SmokeCheck(json: value))
        } catch {
          let message = "\(file.lastPathComponent): \(error)"
          checks.append(Check(file.deletingPathExtension().lastPathComponent) { _ in throw SmokeFailure(message) })
        }
      }
    }
    return checks
  }

  /// The same app, launch and state commands, with only these checks (`--scenario`).
  public func only(_ checks: [SmokeCheck]) -> SmokeSuite {
    SmokeSuite(app: app, launch: launch, scenarios: nil, stateCommands: stateCommands, isolation: isolation) { _ in checks }
  }

  private init(
    app: String, launch: [String: AutomationValue], scenarios: URL?, stateCommands: [String], isolation: SmokeIsolation,
    build: @escaping @Sendable (SmokeContext) -> [SmokeCheck]
  ) {
    self.app = app; self.launch = launch; self.scenarios = scenarios; self.stateCommands = stateCommands
    self.isolation = isolation; self.build = build
  }

  /// Every check name a run reports, built-ins included, for a parameterized test.
  public func checkNames(for context: SmokeContext) -> [String] {
    [SmokeRunner.idleCheck] + checks(for: context).filter { $0.needs.isSubset(of: context.capabilities) }.map(\.name)
      + [SmokeRunner.freshnessCheck, SmokeRunner.auditCheck]
  }
}
