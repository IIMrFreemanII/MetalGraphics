import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation

/// The agent's hands on the app's own interface: `ui_inspect`, `ui_act`, `ui_wait`, `ui_capture`
/// and `ui_audit`, on the operations automation offers (`AutomationHost.inProcess`), so a click
/// is the real input path a user's click takes and every action reports its `changes`.
///
/// What the agent may not touch (`Refusals`): its own chat panel and everything it presents
/// (approval and plan cards, the composer, the mode menu), the app's inline prompt, and menu items
/// that quit, close or hide, or that start the agent itself. A refused action is a message the
/// model reads, and nothing is sent.
public enum AgentUITools {
  public static let names = ["ui_inspect", "ui_act", "ui_wait", "ui_capture", "ui_audit", "perf", "profile_self"]

  /// What `ui_act` refuses.
  public struct Refusals: Sendable, Equatable {
    /// Element type names: the element, what is inside it and what it presented.
    public var inside: [String]
    /// Words of menu items a ⌘ or ⌃ key may not choose.
    public var menus: [String]

    public init(inside: [String], menus: [String] = Refusals.standardMenus) {
      self.inside = inside
      self.menus = menus
    }

    public static let standardMenus = ["Quit", "Close", "Hide", "Minimize", "Claude"]
    /// The chat panel and its cards: every app with the panel refuses at least these.
    public static let standard = Refusals(inside: ["ChatPanel"])

    var value: AutomationValue {
      ["inside": .array(inside.map(AutomationValue.string)), "menus": .array(menus.map(AutomationValue.string))]
    }
  }

  typealias S = AgentSchema

  private static let target: [String: AutomationValue] = [
    "element": ["type": "string", "description": "An element id from ui_inspect (\"e12\", in the window it named) or the graph (mg://element/<window>:e12)."],
    "label": ["type": "string", "description": "The element's label: its text, a field's prompt or an icon's tooltip."],
    "type": ["type": "string", "description": "Narrows a label to one type, e.g. ListRow or Button."],
    "within": ["type": "string", "description": "Picks one of several elements with the same label by the label beside it: the Delete in the row titled Milk is label Delete, within Milk."],
    "window": ["type": "string", "description": "A window id (default: the key window, or the element's)."],
  ]

  public static let definitions: [AgentToolDefinition] = [
    .init(name: "ui_inspect",
          description: "The app's interface as automation sees it: visible elements with id (\"e12\": short, within the window named at the top), type, label, value, selected/focused/enabled state, frame [x, y, w, h] in points and the actions they take; a control's own text and hit area are folded into it. Filter by label, labelContains, type or element (an id from here or an mg://element reference from the graph); limit (default 30). Use it to find what to click; the graph finds things across the app.",
          schema: S.object(target.merging(["labelContains": S.string, "limit": S.integer, "hidden": ["type": "boolean", "description": "Include elements out of view."]]) { a, _ in a }),
          effect: .readOnly),
    .init(name: "ui_act",
          description: "Act on the app's interface with real input, as a user would: action click (button: right for a context menu; count: 2 for a double click), hover, drag (to [x, y]), type (text, into the focused field or the target), key (key: return, escape, tab, up, a…, modifiers: [command, shift, option, control]) or scroll (delta [dx, dy]). Target an element (id), a label (with type), or a point [x, y]. Returns changes: what appeared, went away or changed, and focus. Refused inside the chat panel, its cards and the inline prompt, and for menu items that quit, close or start Claude.",
          schema: S.object(target.merging([
            "action": S.oneOf(["click", "hover", "drag", "type", "key", "scroll"]),
            "point": ["type": "array", "items": S.number, "minItems": 2, "maxItems": 2],
            "to": ["type": "array", "items": S.number, "minItems": 2, "maxItems": 2],
            "delta": ["type": "array", "items": S.number, "minItems": 2, "maxItems": 2],
            "button": S.oneOf(["left", "right"]), "count": S.integer,
            "text": S.string, "key": S.string, "modifiers": S.strings,
          ]) { a, _ in a }, required: ["action"]),
          effect: .view),
    .init(name: "ui_wait",
          description: "Wait until an element is present (label, labelContains, type or element; expected: {field: value} of its record, e.g. {\"selected\": true}), absent (absent: true), or the app is idle (idle: true). timeout seconds, at most 10 (default 3). Returns whether it held and what was last seen.",
          schema: S.object(target.merging(["labelContains": S.string, "expected": ["type": "object"], "absent": S.boolean, "idle": S.boolean, "timeout": S.number]) { a, _ in a }),
          effect: .readOnly),
    .init(name: "ui_capture",
          description: "A PNG of a window as it is on screen, or of one element (element or label, with margin points around it).",
          schema: S.object(target.merging(["margin": S.number]) { a, _ in a }), effect: .readOnly),
    .init(name: "perf",
          description: "How the app is running: leaves it alone for duration seconds (default 1, at most 5) and returns per window the frames, how many drew, mean and max milliseconds, slow frames (over 16.7 ms) and whether it is idle, plus the process's CPU. After a change, check that the app goes idle and draws nothing while nothing moves.",
          schema: S.object(["duration": S.number]), effect: .readOnly),
    ProfileSelfTool.definition,
    .init(name: "ui_audit",
          description: "Layout problems in the app's windows (or one window): overlapping controls, clipped text, hit targets too small to click, unlabelled controls. Each issue names the elements and their frames.",
          schema: S.object(["window": S.string]), effect: .readOnly),
  ]

  public static func summary(_ tool: String, _ a: AutomationValue) -> String? {
    guard names.contains(tool) else { return nil }
    let target = a["label"].string ?? a["labelContains"].string ?? a["element"].string.map(elementID)
      ?? a["point"].array.map { "(\($0.compactMap(\.number).map { String(Int($0)) }.joined(separator: ", ")))" }
    switch tool {
    case "ui_act":
      let action = a["action"].string ?? "act"
      switch action {
      case "type": return "type \"\((a["text"].string ?? "").prefix(40))\"" + (target.map { " into \($0)" } ?? "")
      case "key": return ((a["modifiers"].array ?? []).compactMap(\.string) + [a["key"].string ?? "?"]).joined(separator: "+")
      default:
        let verb = action != "click" ? action : a["button"].string == "right" ? "right-click" : a["count"].number == 2 ? "double-click" : action
        return [verb, target].compactMap { $0 }.joined(separator: " ")
      }
    case "ui_wait":
      if a["idle"].bool == true { return "idle" }
      return (a["absent"].bool == true ? "until gone: " : "until ") + (target ?? "?")
    case "profile_self": return ProfileSelfTool.summary(tool, a)
    case "perf": return "\(a["duration"].number.map { String(format: "%g", $0) } ?? "1") s"
    default: return target ?? a["window"].string ?? "window"
    }
  }

  public static func approvalTitle(_ tool: String, _ a: AutomationValue) -> String? {
    tool == "ui_act" ? "Use the app's interface (\(summary(tool, a) ?? "act"))?" : nil
  }

  /// An element id from either spelling.
  static func elementID(_ text: String) -> String {
    text.hasPrefix("mg://element/") ? String(text.dropFirst("mg://element/".count)) : text
  }

  /// Runs a `ui_*` tool; nil for any other name. `execute` is the automation entry point
  /// (`AutomationHost.inProcess` in an app; tests pass their own).
  @MainActor
  public static func call(
    _ tool: String, _ a: AutomationValue, refusals: Refusals,
    execute: @MainActor (AutomationValue) async -> AutomationValue = { await AutomationHost.inProcess($0) }
  ) async -> AgentToolOutcome? {
    guard names.contains(tool) else { return nil }
    if let outcome = await ProfileSelfTool.call(tool, a) { return outcome }
    do {
      guard a == .null || a.object != nil else { throw AutomationError.invalid("Arguments must be an object.") }
      switch tool {
      case "ui_inspect": return try await inspect(a, execute)
      case "ui_act": return try await act(a, refusals, execute)
      case "ui_wait": return try await wait(a, execute)
      case "ui_capture": return try await capture(a, execute)
      case "perf": return try await perf(a, execute)
      default: return try await audit(a, execute)
      }
    } catch {
      return .text((error as? AutomationError)?.message ?? "\(error)", isError: true)
    }
  }

  // MARK: - Tools

  /// The target fields of a request, with the window an element id names.
  private static func targeted(_ a: AutomationValue, into request: inout [String: AutomationValue]) {
    for key in ["label", "type", "within", "window"] where a[key] != .null { request[key] = a[key] }
    if let element = a["element"].string {
      var id = elementID(element)
      if isShortID(id), let window = a["window"].string ?? shortIDs.window(of: id) { id = window + ":" + id }
      request["element"] = .string(id)
      if a["window"] == .null, let range = id.range(of: ":e") { request["window"] = .string(String(id[..<range.lowerBound])) }
    }
  }

  private static func run(_ request: [String: AutomationValue], _ execute: @MainActor (AutomationValue) async -> AutomationValue) async throws -> AutomationValue {
    let result = await execute(.object(request))
    if result["error"] != .null {
      let error = result["error"]
      var message = error["message"].string ?? "The app refused the request."
      if let candidates = error["details"].array, error["code"].string == "ambiguous_element" {
        message += " Candidates: " + (AgentPrompts.encode(.array(candidates.prefix(8).map(compact))) ?? "")
      }
      throw AutomationError(error["code"].string ?? "operation_failed", message)
    }
    return result
  }

  /// An element record without what the model does not need.
  static func compact(_ record: AutomationValue) -> AutomationValue {
    var row: [String: AutomationValue] = ["id": record["id"], "type": record["type"]]
    if record["label"] != .null { row["label"] = record["label"] }
    if record["value"] != .null, record["value"] != record["label"] { row["value"] = record["value"] }
    if record["selected"] != .null { row["selected"] = record["selected"] }
    if record["focused"].bool == true { row["focused"] = true }
    if record["enabled"].bool == false { row["enabled"] = false }
    if record["visible"].bool == false { row["visible"] = false }
    let b = record["bounds"]
    if let x = b["x"].number, let y = b["y"].number, let w = b["width"].number, let h = b["height"].number {
      row["frame"] = .array([x, y, w, h].map { .number(($0 * 10).rounded() / 10) })
    }
    if let actions = record["actions"].array, !actions.isEmpty { row["actions"] = .array(actions) }
    return .object(row)
  }

  /// Element ids `ui_inspect` gave without their window ("e12"), to the window each belongs to,
  /// so `ui_act`, `ui_wait` and `ui_capture` take them back as they are.
  final class ShortIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [String: String] = [:]

    func window(of id: String) -> String? { lock.withLock { windows[id] } }

    func remember(_ id: String, in window: String) {
      lock.withLock {
        if windows.count > 4000 { windows.removeAll(keepingCapacity: true) }
        windows[id] = window
      }
    }
  }

  static let shortIDs = ShortIDs()

  public static func isShortID(_ id: String) -> Bool {
    id.count > 1 && id.first == "e" && id.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
  }

  /// `ui_inspect`'s rows: compact records with ids short within `window` and frames in whole
  /// points. A labelled element inside an earlier one with the same label (a row's hit area and
  /// its text, a field's placeholder) is folded into it, its actions added to the earlier's:
  /// automation lists all three, and the model needs one.
  static func inspectRows(_ elements: [AutomationValue], window: String?) -> [AutomationValue] {
    typealias Frame = (x: Double, y: Double, w: Double, h: Double)
    func inside(_ f: Frame, _ k: Frame) -> Bool {
      f.x >= k.x - 1 && f.y >= k.y - 1 && f.x + f.w <= k.x + k.w + 1 && f.y + f.h <= k.y + k.h + 1
    }
    var rows: [[String: AutomationValue]] = []
    var frames: [Frame?] = []
    for record in elements {
      guard var row = compact(record).object else { continue }
      let b = record["bounds"]
      var frame: Frame?
      if let x = b["x"].number, let y = b["y"].number, let w = b["width"].number, let h = b["height"].number {
        frame = (x, y, w, h)
        row["frame"] = .array([x, y, w, h].map { .number($0.rounded()) })
      }
      if let window, let id = row["id"]?.string, id.hasPrefix(window + ":") {
        let short = String(id.dropFirst(window.count + 1))
        row["id"] = .string(short)
        shortIDs.remember(short, in: window)
      }
      if let label = row["label"]?.string, let frame,
         let index = rows.indices.first(where: { rows[$0]["label"]?.string == label && frames[$0].map { inside(frame, $0) } == true }) {
        let have = rows[index]["actions"]?.array ?? []
        let added = (row["actions"]?.array ?? []).filter { !have.contains($0) }
        if !added.isEmpty { rows[index]["actions"] = .array(have + added) }
        for key in ["value", "selected", "focused"] where rows[index][key] == nil && row[key] != nil { rows[index][key] = row[key] }
        continue
      }
      rows.append(row)
      frames.append(frame)
    }
    return rows.map { .object($0) }
  }

  private static func inspect(_ a: AutomationValue, _ execute: @MainActor (AutomationValue) async -> AutomationValue) async throws -> AgentToolOutcome {
    let limit = max(1, min(Int(a["limit"].number ?? 30), 300))
    // Three records a control on average (the control, its hit area, its text) fold into one:
    // ask for enough to show `limit` after folding.
    var request: [String: AutomationValue] = ["op": "inspect", "limit": .number(Double(min(limit * 3, 900)))]
    if a["hidden"].bool != true { request["visible"] = true }
    targeted(a, into: &request)
    if a["labelContains"] != .null { request["labelContains"] = a["labelContains"] }
    // Without a type or id, the controls and labelled text, not the layout around them.
    if a["type"] == .null, a["element"] == .null { request["labelled"] = true }
    let result = try await run(request, execute)
    let elements = result["elements"].array ?? []
    let total = Int(result["total"].number ?? Double(elements.count))
    // The window the ids belong to: automation names it in each id, so it is said once here.
    let ids = elements.compactMap { record -> String? in
      guard let id = record["id"].string, let range = id.range(of: ":e") else { return nil }
      return String(id[..<range.lowerBound])
    }
    let window = result["window"].string ?? ids.first.flatMap { first in ids.allSatisfy { $0 == first } ? first : nil }
    let rows = inspectRows(elements, window: window)
    let shown = Array(rows.prefix(limit))
    // Folding is known only for what was fetched; the rest is counted as automation lists it.
    let count = total - (elements.count - rows.count)
    var value: [String: AutomationValue] = ["window": window.map { .string($0) } ?? .null, "count": .number(Double(count)), "elements": .array(shown)]
    if count > shown.count { value["truncated"] = .string("\(count - shown.count) more: narrow with label, labelContains or type") }
    var outcome = AgentToolOutcome.json(.object(value))
    outcome.summary = "\(count) element\(count == 1 ? "" : "s")"
    return outcome
  }

  private static func act(_ a: AutomationValue, _ refusals: Refusals, _ execute: @MainActor (AutomationValue) async -> AutomationValue) async throws -> AgentToolOutcome {
    guard let action = a["action"].string else { throw AutomationError.invalid("action is required.") }
    var request: [String: AutomationValue] = ["op": "act", "refuse": refusals.value]
    targeted(a, into: &request)
    if a["point"] != .null { request["point"] = a["point"] }
    switch action {
    case "click":
      request["action"] = "click"
      if a["button"].string == "right" { request["button"] = "right" }
      if a["count"] != .null { request["count"] = a["count"] }
      if a["modifiers"] != .null { request["modifiers"] = a["modifiers"] }
    case "hover": request["action"] = "pointer"
    case "drag":
      guard a["to"] != .null else { throw AutomationError.invalid("drag needs to: [x, y].") }
      request["action"] = "drag"; request["to"] = a["to"]
    case "type":
      guard let text = a["text"].string else { throw AutomationError.invalid("type needs text.") }
      request["action"] = "type"; request["text"] = .string(text)
    case "key":
      guard a["key"].string != nil else { throw AutomationError.invalid("key needs key.") }
      request["action"] = "key"; request["key"] = a["key"]
      if a["modifiers"] != .null { request["modifiers"] = a["modifiers"] }
    case "scroll":
      guard a["delta"] != .null else { throw AutomationError.invalid("scroll needs delta: [dx, dy].") }
      request["action"] = "scroll"; request["delta"] = a["delta"]
    default: throw AutomationError.invalid("action must be click, hover, drag, type, key or scroll.")
    }
    if ["click", "hover", "drag", "scroll"].contains(action), request["point"] == nil, request["element"] == nil, request["label"] == nil {
      throw AutomationError.invalid("\(action) needs a target: element, label or point.")
    }
    // The target's label for the card, when the agent named it by id.
    var named = a
    if a["label"] == .null, let id = request["element"] {
      let found = await execute(["op": "inspect", "element": id, "window": request["window"] ?? .null, "limit": 1])
      if let label = found["elements"].array?.first?["label"], label != .null { named = merged(a, ["label": label]) }
    }
    let result = try await run(request, execute)
    var value: [String: AutomationValue] = ["done": true]
    if result["menu"] != .null { value["menu"] = result["menu"] }
    if result["changes"] != .null { value["changes"] = result["changes"] }
    if result["settled"].bool == false { value["settled"] = false }
    var outcome = AgentToolOutcome.json(.object(value))
    outcome.summary = summary("ui_act", named)
    return outcome
  }

  private static func merged(_ a: AutomationValue, _ extra: [String: AutomationValue]) -> AutomationValue {
    .object((a.object ?? [:]).merging(extra) { _, new in new })
  }

  private static func wait(_ a: AutomationValue, _ execute: @MainActor (AutomationValue) async -> AutomationValue) async throws -> AgentToolOutcome {
    let timeout = a["timeout"].number ?? 3
    guard timeout.isFinite, timeout >= 0, timeout <= 10 else { throw AutomationError.invalid("timeout must be between 0 and 10 seconds.") }
    var request: [String: AutomationValue] = ["op": "wait", "timeout": .number(timeout)]
    targeted(a, into: &request)
    for key in ["labelContains", "expected", "absent", "idle"] where a[key] != .null { request[key] = a[key] }
    let result = await execute(.object(request))
    if result["error"]["code"].string == "wait_timeout" {
      return .json(["satisfied": false, "seconds": .number(timeout), "observed": result["error"]["details"]["observed"]])
    }
    if result["error"] != .null { return .text(result["error"]["message"].string ?? "The wait failed.", isError: true) }
    var observed = result["observed"]
    if observed["id"] != .null { observed = compact(observed) }
    return .json(["satisfied": true, "seconds": result["seconds"], "observed": observed])
  }

  private static func capture(_ a: AutomationValue, _ execute: @MainActor (AutomationValue) async -> AutomationValue) async throws -> AgentToolOutcome {
    var request: [String: AutomationValue] = ["op": "capture"]
    targeted(a, into: &request)
    if a["margin"] != .null { request["margin"] = a["margin"] }
    let result = try await run(request, execute)
    guard let base64 = result["image"].string, let png = Data(base64Encoded: base64) else {
      throw AutomationError("capture_failed", "The app returned no image.")
    }
    let size = "\(Int(result["width"].number ?? 0))×\(Int(result["height"].number ?? 0)) px"
    var outcome = AgentToolOutcome.image(png, text: "Captured \(summary("ui_capture", a) ?? "window"), \(size).")
    outcome.summary = summary("ui_capture", a)
    return outcome
  }

  private static func perf(_ a: AutomationValue, _ execute: @MainActor (AutomationValue) async -> AutomationValue) async throws -> AgentToolOutcome {
    let duration = a["duration"].number ?? 1
    guard duration.isFinite, duration >= 0, duration <= 5 else { throw AutomationError.invalid("duration must be between 0 and 5 seconds.") }
    let result = try await run(["op": "perf", "duration": .number(duration)], execute)
    var windows: [AutomationValue] = []
    for window in result["windows"].array ?? [] {
      var row: [String: AutomationValue] = ["window": window["id"], "scene": window["scene"]]
      for key in ["frames", "drawn", "meanMilliseconds", "maxMilliseconds", "slow", "idle", "paused"] where window[key] != .null { row[key] = window[key] }
      windows.append(.object(row))
    }
    var value: [String: AutomationValue] = ["idle": result["idle"], "seconds": .number(duration), "windows": .array(windows)]
    if result["process"] != .null { value["process"] = result["process"] }
    var outcome = AgentToolOutcome.json(.object(value))
    let cpu = result["process"]["cpuPercent"].number.map { " · \($0)% CPU" } ?? ""
    outcome.summary = (result["idle"].bool == true ? "idle" : "busy") + cpu
    return outcome
  }

  private static func audit(_ a: AutomationValue, _ execute: @MainActor (AutomationValue) async -> AutomationValue) async throws -> AgentToolOutcome {
    var request: [String: AutomationValue] = ["op": "audit"]
    if a["window"] != .null { request["window"] = a["window"] }
    let result = try await run(request, execute)
    var outcome = AgentToolOutcome.json(result)
    let count = result["issues"].array?.count ?? 0
    outcome.summary = "\(count) issue\(count == 1 ? "" : "s")"
    return outcome
  }
}
