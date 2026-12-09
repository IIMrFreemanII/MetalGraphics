import Foundation
import MetalGraphicsAutomationProtocol

/// What the app printed, for the agent's `app_logs`: stdout and stderr pass through a pipe into a
/// ring of the last 2,000 lines, timestamped, and on to where they went before, so the terminal
/// still shows them. Started once at launch (`start()`), never in tests; costs one pipe read per
/// write the app makes and nothing per frame.
public final class AgentLogCapture: @unchecked Sendable {
  public static let shared = AgentLogCapture()

  public struct Line: Sendable, Equatable {
    public var date: Date
    public var text: String
    /// "stdout" or "stderr".
    public var stream: String

    public init(date: Date, text: String, stream: String) {
      self.date = date
      self.text = text
      self.stream = stream
    }

    /// Whether the line reports an error, a warning, a failure or an assertion.
    public var isProblem: Bool {
      let lower = text.lowercased()
      return ["error", "warning", "fail", "assert", "fatal", "exception", "crash"].contains { lower.contains($0) }
    }
  }

  public let capacity: Int
  private let lock = NSLock()
  private var ring: [Line] = []
  private var partial: [String: String] = [:]
  private var lastCall: [UUID: Date] = [:]
  public private(set) var isCapturing = false
  private var readers: [Thread] = []

  public init(capacity: Int = 2_000) {
    self.capacity = capacity
    ring.reserveCapacity(capacity)
  }

  /// Puts stdout and stderr through pipes into the ring. Does nothing under XCTest or when
  /// already capturing.
  public func start() {
    guard !isCapturing, NSClassFromString("XCTestCase") == nil,
          ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
    isCapturing = true
    // Line-buffered, so a print reaches the pipe (and the terminal) when it ends its line.
    setvbuf(stdout, nil, _IOLBF, 0)
    for (descriptor, name) in [(STDOUT_FILENO, "stdout"), (STDERR_FILENO, "stderr")] {
      let original = dup(descriptor)
      var ends: [Int32] = [0, 0]
      guard original >= 0, pipe(&ends) == 0 else { continue }
      dup2(ends[1], descriptor)
      close(ends[1])
      let input = ends[0]
      let thread = Thread { [weak self] in
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
          let count = read(input, &buffer, buffer.count)
          if count <= 0 { break }
          _ = buffer.withUnsafeBytes { write(original, $0.baseAddress, count) }
          self?.append(String(decoding: buffer[0..<count], as: UTF8.self), stream: name)
        }
      }
      thread.name = "AgentLogCapture.\(name)"
      thread.stackSize = 256 * 1024
      thread.start()
      readers.append(thread)
    }
  }

  /// Adds text as the app wrote it: whole lines go into the ring, a trailing part waits for the
  /// rest of its line.
  public func append(_ text: String, stream: String = "stdout", date: Date = Date()) {
    lock.withLock {
      let joined = (partial[stream] ?? "") + text
      var parts = joined.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      partial[stream] = parts.removeLast()
      for part in parts where !part.isEmpty {
        ring.append(Line(date: date, text: String(part.prefix(2_000)), stream: stream))
      }
      if ring.count > capacity { ring.removeFirst(ring.count - capacity) }
    }
  }

  /// The lines since `date` (nil: all kept), only problems when `errors`, containing `search`,
  /// at most `limit`, newest last.
  public func lines(since date: Date?, errors: Bool = false, search: String? = nil, limit: Int = 100) -> [Line] {
    let all = lock.withLock { ring }
    let needle = search?.lowercased()
    let matching = all.filter { line in
      if let date, line.date < date { return false }
      if errors, !line.isProblem { return false }
      if let needle, !needle.isEmpty, !line.text.lowercased().contains(needle) { return false }
      return true
    }
    return Array(matching.suffix(max(1, min(limit, capacity))))
  }

  // MARK: - The tool

  public static let definition = AgentToolDefinition(
    name: "app_logs",
    description: "What the app printed to stdout and stderr (the last 2,000 lines are kept): since turn_start (default), last_call (since your previous app_logs) or all; errors: true keeps the lines naming an error, warning, failure or assertion; search filters by text; lines (default 100) caps the count. After a change, check that nothing new went wrong.",
    schema: AgentSchema.object(["since": AgentSchema.oneOf(["turn_start", "last_call", "all"]), "errors": AgentSchema.boolean,
                                "search": AgentSchema.string, "lines": AgentSchema.integer]),
    effect: .readOnly)

  public static func summary(_ tool: String, _ a: AutomationValue) -> String? {
    guard tool == definition.name else { return nil }
    return [a["since"].string ?? "turn_start", a["errors"].bool == true ? "errors" : nil, a["search"].string].compactMap { $0 }.joined(separator: " · ")
  }

  /// Runs `app_logs` for a chat whose turn began at `turnStart`; nil for any other name.
  public func call(_ tool: String, _ a: AutomationValue, chatID: UUID, turnStart: Date) -> AgentToolOutcome? {
    guard tool == Self.definition.name else { return nil }
    let now = Date()
    let since: Date?
    switch a["since"].string ?? "turn_start" {
    case "all": since = nil
    case "last_call": since = lock.withLock { lastCall[chatID] } ?? turnStart
    default: since = turnStart
    }
    lock.withLock { lastCall[chatID] = now }
    let limit = Int(a["lines"].number ?? 100)
    let found = lines(since: since, errors: a["errors"].bool == true, search: a["search"].string, limit: limit)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withTime, .withColonSeparatorInTime, .withFractionalSeconds]
    var text = found.map { "\(formatter.string(from: $0.date)) \($0.stream == "stderr" ? "! " : "")\($0.text)" }.joined(separator: "\n")
    if !isCapturing && found.isEmpty { text = "The app is not capturing its output (tests, or launched without the capture)." }
    else if found.isEmpty { text = "Nothing was printed\(since == nil ? "" : " since then")\(a["errors"].bool == true ? " that names a problem" : "")." }
    var outcome = AgentToolOutcome.text(text)
    outcome.summary = "\(found.count) line\(found.count == 1 ? "" : "s")"
    return outcome
  }
}
