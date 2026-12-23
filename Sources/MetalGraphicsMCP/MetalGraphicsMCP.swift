import Foundation
import MetalGraphicsAutomationProtocol

private typealias JSON = AutomationValue

/// A local stdio MCP server. stdout contains only JSON-RPC; app output goes to session logs.
@main
struct MetalGraphicsMCP {
  static func main() {
    // The relay an agent CLI starts to reach a Renderer turn's tools (see AgentToolBridge).
    if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
      AgentToolBridge.run()
      return
    }
    let server = Server()
    defer { server.shutdown() }
    while let line = readLine() {
      do {
        let request = try JSONDecoder().decode(JSON.self, from: Data(line.utf8))
        if let response = server.respond(request) { output(response) }
        for notification in server.takeNotifications() { output(notification) }
      } catch { output(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Invalid JSON"]]) }
    }
  }
  private static func output(_ value: JSON) {
    do {
      var data = try JSONEncoder().encode(value)
      data.append(10)
      FileHandle.standardOutput.write(data)
    } catch { FileHandle.standardError.write(Data("Unable to encode MCP response\n".utf8)) }
  }
}

private final class Server {
  private var initialized = false
  private var ready = false
  private let launcher = AutomationLauncher()
  /// The agent tools sessions offer (`agent.tools`), published as `<app>_<tool>`.
  private var publishing = AgentToolPublishing()
  private var toolsChanged = false
  /// Sessions whose `agent.tools` has been read.
  private var probed: Set<String> = []

  func respond(_ request: JSON) -> JSON? {
    let id = request["id"]
    guard let method = request["method"].string else { return failure(id, -32600, "Expected a JSON-RPC method") }
    if method == "notifications/initialized" { ready = initialized; return nil }
    if request.object?["id"] == nil { return nil }
    guard request["jsonrpc"].string == "2.0" else { return failure(id, -32600, "Expected JSON-RPC 2.0") }
    if method == "initialize" {
      initialized = true
      let requested = request["params"]["protocolVersion"].string ?? ""
      let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
      return result(id, ["protocolVersion": .string(supported.contains(requested) ? requested : "2025-11-25"),
                         "capabilities": ["tools": ["listChanged": true]],
                         "serverInfo": ["name": "MetalGraphicsMCP", "version": "1.0.0"],
                         "instructions": "Discover apps, choose a session and window, inspect before acting. Headless sessions use real offscreen Metal. Batch actions stop at the first error. Never retry a timed-out mutation without inspection."])
    }
    if method == "ping" { return result(id, [:]) }
    guard ready else { return failure(id, -32002, "Initialize and send notifications/initialized first") }
    if method == "tools/list" {
      pruneAgentTools()
      return result(id, ["tools": .array(Self.tools + publishing.listing(reserved: Self.names))])
    }
    guard method == "tools/call" else { return failure(id, -32601, "Unsupported method") }
    let name = request["params"]["name"].string ?? ""
    let arguments = request["params"]["arguments"]
    if !Self.names.contains(name) {
      pruneAgentTools()
      guard let route = publishing.route(name: name, arguments: arguments.object == nil ? [:] : arguments, reserved: Self.names) else {
        return failure(id, -32602, "Unknown tool \(name)")
      }
      return result(id, callAgentTool(route))
    }
    guard arguments.object != nil else { return failure(id, -32602, "Tool arguments must be an object") }
    do {
      let value = try call(name, arguments)
      var content: [JSON] = []
      var structured = value.object ?? ["value": value]
      if let image = structured.removeValue(forKey: "image")?.string {
        content.append(["type": "image", "data": .string(image), "mimeType": "image/png"])
      }
      let encoded = try JSONEncoder().encode(JSON.object(structured))
      content.insert(["type": "text", "text": .string(String(decoding: encoded, as: UTF8.self))], at: 0)
      return result(id, ["content": .array(content), "structuredContent": .object(structured), "isError": .bool(value["error"] != .null)])
    } catch {
      let error = (error as? AutomationError) ?? AutomationError("operation", error.localizedDescription)
      return result(id, ["content": [["type": "text", "text": .string(error.message)]], "structuredContent": ["error": error.value], "isError": true])
    }
  }

  private func call(_ name: String, _ arguments: JSON) throws -> JSON {
    if name == "apps" { return ["apps": .array(AutomationDiscovery.sessions())] }
    if name == "launch" { return try launch(arguments) }
    guard let session = arguments["session"].string,
          let app = AutomationDiscovery.sessions().first(where: { $0["session"].string == session }) else {
      throw AutomationError("session", "Choose a current session from apps")
    }
    if name == "session_close" {
      try close(session, app: app)
      if let suite = app["preferences"].string { launcher.removePreferences(suite) }
      return ["closed": true]
    }
    if name == "logs" { return try launcher.logs(session, app: app, arguments) }
    if name == "relaunch" { return try relaunch(session, app: app, arguments) }
    guard let path = app["socket"].string else { throw AutomationError("session", "Session has no socket") }
    let connection = try launcher.connection(for: session, socket: path)
    // A live session first reached here (not launched by this server): read its agent tools once.
    if !probed.contains(session) { probeAgentTools(app) }
    var message = arguments.object ?? [:]
    message.removeValue(forKey: "session")
    message["op"] = .string(name)
    do {
      var response = try connection.call(.object(message))
      if name == "capture", let reference = arguments["reference"].string, let image = response["image"].string {
        let comparison = try compareImage(image, reference: reference, tolerance: arguments["tolerance"].number ?? 0)
        var result = response.object ?? [:]
        result["comparison"] = comparison
        if comparison["passed"].bool == false { result["error"] = AutomationError("image_mismatch", "Capture differs from reference", details: comparison).value }
        response = .object(result)
      }
      return response
    }
    catch { launcher.dropConnection(session); throw error }
  }

  /// Runs a published agent tool as its session's `agent.call` command.
  private func callAgentTool(_ route: AgentToolPublishing.Route) -> JSON {
    guard let app = AutomationDiscovery.sessions().first(where: { $0["session"].string == route.session }),
          let path = app["socket"].string else {
      return AgentToolPublishing.toolResult(reply: ["error": AutomationError("session", "The session of this tool is gone").value])
    }
    do {
      let connection = try launcher.connection(for: route.session, socket: path)
      do { return AgentToolPublishing.toolResult(reply: try connection.call(AgentToolPublishing.callRequest(route))) }
      catch { launcher.dropConnection(route.session); throw error }
    } catch {
      let error = (error as? AutomationError) ?? AutomationError("operation", error.localizedDescription)
      return AgentToolPublishing.toolResult(reply: ["error": error.value])
    }
  }

  // MARK: - Launch, shutdown and the agent tools of sessions

  private func launch(_ arguments: JSON) throws -> JSON {
    let value = try launcher.launch(arguments)
    probeAgentTools(value)
    return value
  }

  func shutdown() { launcher.shutdown() }

  private func relaunch(_ session: String, app: JSON, _ arguments: JSON) throws -> JSON {
    let value = try launcher.relaunch(session, app: app, arguments)
    if publishing.remove(session: session) { toolsChanged = true }
    probeAgentTools(value)
    return value
  }

  private func close(_ session: String, app: JSON) throws {
    try launcher.close(session, app: app)
    if publishing.remove(session: session) { toolsChanged = true }
  }

  /// Reads `agent.tools` of a session that just connected and publishes what it answers. An app
  /// without the command (it errors) publishes nothing.
  private func probeAgentTools(_ app: JSON) {
    guard let session = app["session"].string, let socket = app["socket"].string else { return }
    probed.insert(session)
    guard let connection = try? launcher.connection(for: session, socket: socket),
          let reply = try? connection.call(AgentToolPublishing.toolsRequest) else { return }
    if publishing.register(session: session, app: app["app"].string ?? "app", reply: reply) { toolsChanged = true }
  }

  /// Drops the tools of sessions that quit on their own.
  private func pruneAgentTools() {
    guard !publishing.offers.isEmpty else { return }
    let open = Set(AutomationDiscovery.sessions().compactMap { $0["session"].string })
    if !publishing.retain(sessions: open).isEmpty { toolsChanged = true }
  }

  /// `notifications/tools/list_changed`, once, when the set of published tools changed.
  func takeNotifications() -> [JSON] {
    defer { toolsChanged = false }
    return toolsChanged ? [AgentToolPublishing.listChangedNotification] : []
  }

  private func result(_ id: JSON, _ value: JSON) -> JSON { ["jsonrpc": "2.0", "id": id, "result": value] }
  private func failure(_ id: JSON, _ code: Int, _ message: String) -> JSON { ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]] }

  private static let names = Set(["apps", "launch", "relaunch", "session_close", "logs", "windows", "inspect", "act", "batch", "capture", "step", "assert", "command", "native", "window", "wait", "audit", "perf", "state"])
  private static var tools: [JSON] {
    let string: JSON = ["type": "string"]
    let number: JSON = ["type": "number"]
    let point: JSON = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
    let common: [String: JSON] = ["session": string, "window": string]
    func tool(_ name: String, _ description: String, _ properties: [String: JSON], required: [String] = ["session"]) -> JSON {
      ["name": .string(name), "description": .string(description), "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(required.map(JSON.string))]]
    }
    func props(_ extra: [String: JSON]) -> [String: JSON] { common.merging(extra) { _, new in new } }
    let boolean: JSON = ["type": "boolean"]
    let object: JSON = ["type": "object"]
    // What every mutating tool takes: `changes` (default on) reports what the action did to the
    // windows; `until` waits for a condition after it.
    let effects: [String: JSON] = ["changes": boolean, "until": object]
    let condition: [String: JSON] = ["label": string, "labelContains": string, "within": string, "type": string, "element": string, "expected": object, "absent": boolean, "command": string, "arguments": object, "idle": boolean, "timeout": number]
    let action: [String: JSON] = ["action": string, "element": string, "label": string, "type": string, "within": string, "point": point, "to": point, "text": string, "key": string, "button": ["type": "string", "enum": ["left", "right", "middle"]], "modifiers": ["type": "array", "items": string], "count": number, "steps": number, "settleFrames": number, "delta": point, "amount": number, "wait": ["type": "string", "enum": ["input", "gpu"]], "menu": boolean].merging(effects) { _, new in new }
    return [
      tool("apps", "Discover enabled local applications and session IDs.", [:], required: []),
      tool("launch", "Launch a built application with automation enabled. Headless is the default and uses offscreen Metal. Preferences (dock layout, viewport options, windows) and Renderer chats are the session's own unless preferences is user (live only). build: true runs swift build for the product first. hotReload: true reloads saved Swift files and shaders in the running app, no relaunch (with build: true, built for it by xcodebuild; logs say when a save is in, or its compile error). state: a folder state save wrote, restored at launch. persist: true keeps it running after this server exits. Returns session, temporary directory and log.", ["executable": string, "mode": ["type": "string", "enum": ["headless", "live"]], "width": number, "height": number, "scale": number, "theme": string, "directory": string, "preferences": ["type": "string", "enum": ["isolated", "user"]], "build": boolean, "hotReload": boolean, "state": string, "persist": boolean], required: ["executable"]),
      tool("relaunch", "Rebuild the session's app (build: false skips), save its state (state: false skips), quit it and launch the new build the same way with that state restored: windows, dock layout, preferences and the app's own state (Renderer: scene, selection, cameras). A failed build returns the compiler errors and leaves the session running. Returns the new session.", props(["build": boolean, "state": boolean])),
      tool("session_close", "Close an app process launched through MCP, and remove its preferences. Attached user sessions remain user-owned.", common),
      tool("logs", "The app's stdout and stderr since the last call (all: true from the start), the latest lines (default 100). errors: true keeps lines naming an error, warning or failure; search keeps those containing it.", props(["lines": number, "errors": boolean, "search": string, "all": boolean])),
      tool("windows", "List windows and their stable instance IDs.", common),
      tool("inspect", "Inspect live controls. Filter by label, role/type, element, or within (the label beside it: a row's title). Returns bounded structured elements with IDs, bounds and values; use IDs to disambiguate.", props(["label": string, "within": string, "element": string, "type": string, "role": string, "limit": number, "visible": ["type": "boolean"]])),
      tool("act", "Send actual input. action click, type, key, drag, scroll, swipe, pinch, smartZoom, pointer, mouseDown, mouseUp, keyDown or keyUp. Target an element ID, exact label (type narrows it; within: the label beside it, such as its row's title, picks one of several) or point. A press by ID or label lands on the target, scrolled clear if need be, or fails with element_covered, naming what is on top. Click/drag accept button and modifiers, scroll modifiers (⌘ held to zoom a canvas); held mouse/key input must be released. Drag uses to; typing uses text; key uses key and modifiers (a ⌘/⌃ key runs its menu item unless menu: false); scroll uses delta. On a trackpad: swipe moves two fingers by delta (points, y down) with modifiers held, pinch takes amount (positive: fingers apart, 1 doubles), smartZoom is a two-finger double tap. Coordinates are window points. Returns changes: the elements added, removed or changed, focus, windows opened or closed (changes: false skips). until: a wait condition to hold afterwards. Headless held inputs default to zero settle frames; use step to advance time.", props(action)),
      tool("batch", "Execute actions in order, stopping at the first failure. Each item is a full request with op and optional window (and its own until). Returns completed results, the failing index, and the changes of the whole batch.", props(["actions": ["type": "array", "items": ["type": "object"]]]).merging(effects) { _, new in new }),
      tool("wait", "Wait until a condition holds, polling (headless: advancing one frame per poll) up to timeout seconds (5). Element: label, labelContains, type or element, with expected fields, or absent: true. Command: command and arguments with expected fields of its result by dotted path ({\"running\": false}). idle: true for nothing left to draw. Fails with the last observation.", props(condition)),
      tool("audit", "Find layout problems as text: truncated text, controls clipped by the window, controls partly overlapping, hit areas under minTarget (12 pt), controls with no label an agent could use. kinds filters them. All windows unless window is given.", props(["kinds": ["type": "array", "items": string], "minTarget": number, "limit": number])),
      tool("perf", "Frames since the last perf per window (count, drawn, mean and max ms, slow over 16.7 ms, idle) and the process's CPU time and percent. duration: seconds to leave the app alone first (headless: its own clock), to check it goes idle and draws nothing.", props(["duration": number])),
      tool("state", "action save: the windows, preferences (dock layout, UI storage) and the app's own state (state.save command; Renderer: scene, selection, cameras) into a folder (path, or a new one in the session folder); returns path. action restore with path: puts them back in this session (preferences only in isolated sessions; only: app for the app's part). Launch or relaunch with state restores everything at launch.", props(["action": ["type": "string", "enum": ["save", "restore"]], "path": string, "only": string])),
      tool("capture", "Return a rendered window or element PNG as MCP image content. Optional reference absolute path compares decoded pixels with tolerance 0...255 per channel.", props(["element": string, "label": string, "within": string, "reference": string, "tolerance": number])),
      tool("step", "Headless only. Advance deterministic time by dt seconds and frames, or settle with maxFrames.", props(["dt": number, "frames": number, "maxFrames": number, "settle": ["type": "boolean"]])),
      tool("assert", "Assert inspected element fields. Supply element or label and expected object. A mismatch returns an error with observed state.", props(["element": string, "label": string, "within": string, "expected": ["type": "object"]])),
      tool("command", "Call a registered app command by name with arguments, returning its result and the changes it made to the windows (changes: false skips); until waits for a condition after it. Omit name to discover available commands.", props(["name": string, "arguments": ["type": "object"]].merging(effects) { _, new in new })),
      tool("native", "AppKit menus and dialogs, live and headless. action menus, menu, dialogs or dialog. menus lists every item (separators: true lists separators too, in place; refresh: true reads each menu as opening it would, its delegate's titles and validated states); menu uses path; dialog uses path and response accept/cancel.", props(["action": string, "path": string, "response": string, "dialog": string, "separators": boolean, "refresh": boolean].merging(effects) { _, new in new })),
      tool("window", "Manage a window. action open, activate, resize or close. Open uses a registered scene ID; resize uses size in points.", props(["action": string, "size": point, "scene": string]))
    ]
  }
}
