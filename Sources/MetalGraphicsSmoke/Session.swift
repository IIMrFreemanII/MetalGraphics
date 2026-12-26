import Foundation
import MetalGraphicsAutomationProtocol

/// One running copy of an app, reached through the automation contract's tools. `MCPDriver`
/// launches the built app through `MetalGraphicsMCP`; the in-process driver
/// (`MetalGraphicsSmokeInProcess`) serves a `HeadlessApp` in the test's own process.
public protocol SmokeDriver: AnyObject, Sendable {
  var context: SmokeContext { get }
  /// Starts the app with the suite's launch arguments.
  func launch(app: String, arguments: [String: AutomationValue]) async throws
  /// One contract tool (`act`, `command`, `wait`, `batch`, `inspect`, `capture`, `state`…) on the
  /// app's session. The result object, with any `error` left in it.
  func call(_ tool: String, _ arguments: [String: AutomationValue]) async throws -> AutomationValue
  /// A new copy of the app, as first launched.
  func fresh() async throws
  /// Lets time pass between polls: one frame of the app's own time in memory, a moment over MCP.
  func tick() async
  func close() async
}

/// What a check works through: the contract's tools as typed calls that throw `SmokeFailure`.
public final class SmokeSession: @unchecked Sendable {
  public let driver: any SmokeDriver
  /// The window actions go to when a step names none: the first window at launch.
  public private(set) var window: String?
  /// Requests made and the app's frames stepped, for `--profile`.
  var calls = 0, callSeconds = 0.0, framesStepped = 0.0
  private var lastFrames: Double?
  private var commandNames: Set<String>?
  var outputFolder: URL?

  public init(driver: any SmokeDriver) { self.driver = driver }

  public var context: SmokeContext { driver.context }

  /// The window to act in, after a launch, a fresh copy or a relaunch.
  func refreshWindow() async throws {
    window = try await windows().first?["id"].string
    commandNames = nil
  }

  // MARK: Raw calls

  /// The tool's result, `error` and all.
  public func attempt(_ tool: String, _ arguments: [String: AutomationValue] = [:]) async throws -> AutomationValue {
    let start = ProcessInfo.processInfo.systemUptime
    let result = try await driver.call(tool, arguments)
    calls += 1
    callSeconds += ProcessInfo.processInfo.systemUptime - start
    if let frames = result["frames"].number {
      if let lastFrames, frames >= lastFrames { framesStepped += frames - lastFrames }
      lastFrames = frames
    }
    return result
  }

  /// The tool's result; an `error` in it throws.
  @discardableResult
  public func call(_ tool: String, _ arguments: [String: AutomationValue] = [:]) async throws -> AutomationValue {
    let result = try await attempt(tool, arguments)
    if result["error"] != .null {
      let what = arguments["name"]?.string ?? arguments["action"]?.string ?? ""
      throw SmokeFailure("\(tool) \(what) failed: \(Self.describe(error: result["error"]))")
    }
    return result
  }

  static func describe(error: AutomationValue) -> String {
    let code = error["code"].string ?? "error"
    let message = error["message"].string ?? error.compact
    return "\(code): \(message)"
  }

  // MARK: Commands

  public func commands() async throws -> Set<String> {
    if let commandNames { return commandNames }
    let listed = try await call("command")["commands"].array ?? []
    let names = Set(listed.compactMap { $0.string ?? $0["name"].string })
    commandNames = names
    return names
  }

  /// A registered command's result.
  @discardableResult
  public func command(_ name: String, _ arguments: AutomationValue = [:]) async throws -> AutomationValue {
    try await call("command", ["name": .string(name), "arguments": arguments, "changes": false])
  }

  /// Runs one step on its own: `try await s(Run.scene.inspect())` is its result.
  @discardableResult
  public func callAsFunction(_ step: Step) async throws -> AutomationValue {
    var refs: [String: AutomationValue] = [:]
    return try await StepExecutor(session: self).perform(step, refs: &refs)
  }

  // MARK: Windows and elements

  public func windows() async throws -> [AutomationValue] { try await call("windows")["windows"].array ?? [] }

  /// Real input: `act("click", label: "Lights")`.
  @discardableResult
  public func act(_ action: String, label: String? = nil, window: String? = nil, _ fields: [String: AutomationValue] = [:]) async throws -> AutomationValue {
    var arguments = fields
    arguments["action"] = .string(action)
    if let label { arguments["label"] = .string(label) }
    arguments["window"] = (window ?? self.window).map(AutomationValue.string) ?? .null
    if arguments["changes"] == nil { arguments["changes"] = false }
    return try await call("act", arguments)
  }

  /// Visible and hidden elements matching the query, in `window` or the default one.
  public func elements(label: String? = nil, type: String? = nil, window: String? = nil) async throws -> [AutomationValue] {
    var query: [String: AutomationValue] = ["limit": 1000]
    if let label { query["label"] = .string(label) }
    if let type { query["type"] = .string(type) }
    query["window"] = (window ?? self.window).map(AutomationValue.string) ?? .null
    return try await call("inspect", query)["elements"].array ?? []
  }

  /// Whether a visible element has this label.
  public func shows(_ label: String, window: String? = nil) async throws -> Bool {
    try await elements(label: label, window: window).contains { $0["visible"].bool ?? true }
  }

  /// The `value` of the element with this label (and type): a picker's title, a well's colour.
  public func value(of label: String, type: String? = nil, window: String? = nil) async throws -> AutomationValue {
    try await elements(label: label, type: type, window: window).first?["value"] ?? .null
  }

  public func native(_ action: String, _ fields: [String: AutomationValue] = [:]) async throws -> AutomationValue {
    var arguments = fields
    arguments["action"] = .string(action)
    return try await call("native", arguments)
  }

  public func perf(duration: Double) async throws -> AutomationValue { try await call("perf", ["duration": .number(duration)]) }

  /// Polls `read` until it equals `wanted`, for `timeout` seconds (`Patience`).
  public func eventually<T: Equatable & Sendable>(
    _ message: String, timeout: Double = 2, equals wanted: T, _ read: () async throws -> T
  ) async throws {
    var patience = Patience(timeout, context)
    var last: T
    repeat {
      last = try await read()
      if last == wanted { return }
      await patience.tick(driver)
    } while !patience.isOver
    throw SmokeFailure("\(message): still \(last), expected \(wanted)")
  }

  /// A PNG of the window, checked to be a real image and kept in the output folder.
  @discardableResult
  public func capture(_ name: String, window: String? = nil) async throws -> URL? {
    let result = try await call("capture", ["window": (window ?? self.window).map(AutomationValue.string) ?? .null])
    guard let base64 = result["image"].string, let png = Data(base64Encoded: base64) else { throw SmokeFailure("capture returned no image") }
    try expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), "capture is not a PNG")
    let width = png.count >= 24 ? png[16 ..< 20].reduce(0) { $0 << 8 | Int($1) } : 0
    let height = png.count >= 24 ? png[20 ..< 24].reduce(0) { $0 << 8 | Int($1) } : 0
    try expect(width >= 300 && height >= 200, "capture is \(width)×\(height)")
    try expect(png.count > 4000, "capture is \(png.count) bytes: blank?")
    guard let outputFolder else { return nil }
    let url = outputFolder.appendingPathComponent(Self.fileName(name) + ".png")
    try png.write(to: url)
    return url
  }

  static func fileName(_ text: String) -> String {
    String(text.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" })
  }
}

/// How long a check waits for something. In memory the frames of the app's own time go by far faster than a second takes, and what the app works
/// out in the background needs real time: there it waits until both are over.
struct Patience {
  private let timeout: Double, inMemory: Bool
  private let start = ProcessInfo.processInfo.systemUptime
  private var ticks = 0

  init(_ timeout: Double, _ context: SmokeContext) {
    self.timeout = timeout
    inMemory = context.backend == .inProcess
  }

  private var appIsOver: Bool { !inMemory || Double(ticks) / 60 >= timeout }
  var isOver: Bool { appIsOver && ProcessInfo.processInfo.systemUptime - start >= timeout }

  /// Lets a frame go by. When the app's own time is over, it leaves the processor to the work in the background between them.
  mutating func tick(_ driver: any SmokeDriver) async {
    if inMemory, appIsOver { try? await Task.sleep(nanoseconds: 2_000_000) }
    await driver.tick()
    ticks += 1
  }
}
