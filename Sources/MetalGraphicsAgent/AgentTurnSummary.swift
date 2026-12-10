import Foundation
import MetalGraphicsAutomationProtocol

/// What a finished turn did, built by the app from facts (the checkpoint, tool records, the app's
/// rules), never from Claude's words: shown as the turn's summary card.
public struct AgentTurnSummary: Codable, Equatable, Sendable {
  public struct FileChange: Codable, Equatable, Sendable {
    public var path: String
    public var added: Int
    public var removed: Int
    public var created: Bool

    public init(path: String, added: Int, removed: Int, created: Bool) {
      self.path = path
      self.added = added
      self.removed = removed
      self.created = created
    }
  }

  public struct Check: Codable, Equatable, Sendable {
    public var tool: String
    public var title: String
    /// nil: a check that is looked at, not passed or failed.
    public var passed: Bool?
    public var detail: String
    public var callID: String?

    public init(tool: String, title: String, passed: Bool?, detail: String, callID: String? = nil) {
      self.tool = tool
      self.title = title
      self.passed = passed
      self.detail = detail
      self.callID = callID
    }
  }

  /// A check the app's rules expect for what changed.
  public struct Expected: Codable, Equatable, Sendable {
    public var tool: String
    public var title: String
    public var reason: String
    public var arguments: AutomationValue

    public init(tool: String, title: String, reason: String, arguments: AutomationValue = [:]) {
      self.tool = tool
      self.title = title
      self.reason = reason
      self.arguments = arguments
    }
  }

  public var files: [FileChange] = []
  public var items: [AgentReference] = []
  public var checks: [Check] = []
  public var unchecked: [Expected] = []
  /// Verify is running the missing checks.
  public var verifying = false

  public init(files: [FileChange] = [], items: [AgentReference] = [], checks: [Check] = [], unchecked: [Expected] = [], verifying: Bool = false) {
    self.files = files
    self.items = items
    self.checks = checks
    self.unchecked = unchecked
    self.verifying = verifying
  }

  public var isEmpty: Bool { files.isEmpty && items.isEmpty && checks.isEmpty && unchecked.isEmpty }

  /// Tools that count as checks, and their titles.
  public static let checkTitles: [String: String] = [
    "build": "Build", "run_tests": "Tests", "golden_compare": "Goldens", "parity_compare": "Immediate parity",
    "ui_audit": "Layout audit", "perf": "Idle and frame cost", "interactions_run": "Interactions",
    "canvas_capture": "Canvas capture", "render_view": "Render", "board_capture": "Board capture",
  ]

  /// Checks that are looked at, not passed or failed.
  public static let informational: Set<String> = ["canvas_capture", "render_view", "board_capture"]

  /// The items the turn's succeeded tools touched: not read-only tools, not checks. First seen first.
  public static func touchedItems(turn: AgentTurn, readOnlyTools: Set<String>) -> [AgentReference] {
    var seen = Set<AgentReference>()
    var items: [AgentReference] = []
    for tool in turn.tools where tool.status == .succeeded && !readOnlyTools.contains(tool.name) && checkTitles[tool.name] == nil {
      for reference in tool.touched where seen.insert(reference).inserted { items.append(reference) }
    }
    return items
  }

  /// The paths the turn changed: the checkpoint's files and the diffs' files.
  public static func changedFiles(turn: AgentTurn) -> [String] {
    var paths = Set((turn.checkpoint?.files ?? [:]).keys)
    for entry in turn.blocks { if case .diff(let diff) = entry.block { paths.insert(diff.file) } }
    return paths.sorted()
  }

  public static func build(turn: AgentTurn, readOnlyTools: Set<String>, expected: [Expected]) -> AgentTurnSummary {
    var summary = AgentTurnSummary()

    var files: [FileChange] = []
    var listed = Set<String>()
    for (path, snapshot) in (turn.checkpoint?.files ?? [:]).sorted(by: { $0.key < $1.key }) {
      let counts = lineCounts(old: snapshot.old, new: snapshot.new)
      files.append(FileChange(path: path, added: counts.added, removed: counts.removed, created: snapshot.old == nil))
      listed.insert(path)
    }
    var diffTotals: [String: (added: Int, removed: Int)] = [:]
    for entry in turn.blocks {
      guard case .diff(let diff) = entry.block, !listed.contains(diff.file) else { continue }
      let counts = lineCounts(old: diff.oldText, new: diff.newText)
      let total = diffTotals[diff.file] ?? (0, 0)
      diffTotals[diff.file] = (total.added + counts.added, total.removed + counts.removed)
    }
    for (path, total) in diffTotals {
      files.append(FileChange(path: path, added: total.added, removed: total.removed, created: false))
    }
    summary.files = files.filter { $0.added > 0 || $0.removed > 0 }.sorted { $0.path < $1.path }

    summary.items = touchedItems(turn: turn, readOnlyTools: readOnlyTools)

    for entry in turn.blocks {
      switch entry.block {
      case .tool(let record):
        guard let title = checkTitles[record.name], record.status == .succeeded || record.status == .failed else { continue }
        summary.checks.append(Check(tool: record.name, title: title,
                                    passed: informational.contains(record.name) ? nil : record.status == .succeeded,
                                    detail: record.summary, callID: record.callID))
      case .check(let record):
        let passedCount = record.items.filter(\.passed).count
        summary.checks.append(Check(tool: "check", title: record.title, passed: record.passed,
                                    detail: "\(passedCount)/\(record.items.count) passed", callID: record.callID))
      default: break
      }
    }

    let ran = Set(summary.checks.map(\.tool))
    summary.unchecked = expected.filter { !ran.contains($0.tool) }
    return summary
  }

  /// Lines added and removed between two texts (nil: no file).
  public static func lineCounts(old: String?, new: String?) -> (added: Int, removed: Int) {
    func lines(_ text: String) -> [Substring] { text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false) }
    switch (old, new) {
    case (nil, nil): return (0, 0)
    case (nil, let new?): return (lines(new).count, 0)
    case (let old?, nil): return (0, lines(old).count)
    case (let old?, let new?):
      if old == new { return (0, 0) }
      let oldLines = lines(old), newLines = lines(new)
      if oldLines.count > 5_000 || newLines.count > 5_000 {
        return (max(0, newLines.count - oldLines.count), max(0, oldLines.count - newLines.count))
      }
      var added = 0, removed = 0
      for change in newLines.difference(from: oldLines) {
        switch change {
        case .insert: added += 1
        case .remove: removed += 1
        }
      }
      return (added, removed)
    }
  }
}
