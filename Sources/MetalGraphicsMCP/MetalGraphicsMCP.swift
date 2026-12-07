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
  private var connections: [String: AutomationConnection] = [:]
  private var owned: [String: Process] = [:]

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
                         "capabilities": ["tools": [:]],
                         "serverInfo": ["name": "MetalGraphicsMCP", "version": "1.0.0"],
                         "instructions": "Discover apps, choose a session and window, inspect before acting. Headless sessions use real offscreen Metal. Batch actions stop at the first error. Never retry a timed-out mutation without inspection."])
    }
    if method == "ping" { return result(id, [:]) }
    guard ready else { return failure(id, -32002, "Initialize and send notifications/initialized first") }
    if method == "tools/list" { return result(id, ["tools": .array(Self.tools)]) }
    guard method == "tools/call" else { return failure(id, -32601, "Unsupported method") }
    let name = request["params"]["name"].string ?? ""
    guard Self.names.contains(name) else { return failure(id, -32602, "Unknown tool \(name)") }
    let arguments = request["params"]["arguments"]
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
      guard let process = owned[session] else {
        throw AutomationError("ownership", "This server only terminates sessions it launched. Use the app's window close action for an attached app.")
      }
      if app["mode"].string == "headless", let path = app["socket"].string {
        let connection = try AutomationConnection(path: path, timeout: 5)
        _ = try connection.call(["op": "close"])
      }
      process.terminate()
      let until = Date().addingTimeInterval(3)
      while process.isRunning && Date() < until { Thread.sleep(forTimeInterval: 0.02) }
      guard !process.isRunning else { throw AutomationError("close_pending", "The app is still running; inspect its dialogs before continuing") }
      owned.removeValue(forKey: session)
      connections.removeValue(forKey: session)
      cleanup(session)
      return ["closed": true]
    }
    guard let path = app["socket"].string else { throw AutomationError("session", "Session has no socket") }
    let connection: AutomationConnection
    if let existing = connections[session] { connection = existing }
    else { connection = try AutomationConnection(path: path); connections[session] = connection }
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
    catch { connections.removeValue(forKey: session); throw error }
  }

  private func launch(_ arguments: JSON) throws -> JSON {
    guard let path = arguments["executable"].string, path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else {
      throw AutomationError("executable", "Supply the absolute path of a built executable")
    }
    let mode = arguments["mode"].string ?? "headless"
    guard ["live", "headless"].contains(mode) else { throw AutomationError("mode", "Mode must be live or headless") }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MetalGraphicsMCP-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let logURL = directory.appendingPathComponent("app.log")
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    let log = try FileHandle(forWritingTo: logURL)
    defer { try? log.close() }
    let launchID = UUID().uuidString
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.currentDirectoryURL = arguments["directory"].string.map { URL(fileURLWithPath: $0) } ?? directory
    var environment = ProcessInfo.processInfo.environment
    environment["METALGRAPHICS_AUTOMATION_MODE"] = mode
    environment["METALGRAPHICS_AUTOMATION_LAUNCH_ID"] = launchID
    environment["METALGRAPHICS_AUTOMATION_TEMP"] = directory.path
    for key in ["width", "height", "scale"] {
      if let value = arguments[key].number {
        guard value.isFinite, value > 0, value <= (key == "scale" ? 4 : 8192) else { throw AutomationError("size", "Invalid \(key)") }
        environment["METALGRAPHICS_AUTOMATION_" + key.uppercased()] = String(value)
      }
    }
    if let theme = arguments["theme"].string {
      guard ["light", "dark"].contains(theme) else { throw AutomationError("theme", "Theme must be light or dark") }
      environment["METALGRAPHICS_AUTOMATION_THEME"] = theme
    }
    process.environment = environment
    process.standardOutput = log
    process.standardError = log
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline && process.isRunning {
      if let metadata = AutomationDiscovery.sessions().first(where: { $0["launchID"].string == launchID }), let session = metadata["session"].string {
        guard let socket = metadata["socket"].string,
              let connection = try? AutomationConnection(path: socket, timeout: 5),
              let state = try? connection.call(["op": "windows"]),
              let windows = state["windows"].array, !windows.isEmpty else {
          Thread.sleep(forTimeInterval: 0.025)
          continue
        }
        connections[session] = connection
        owned[session] = process
        var value = metadata.object ?? [:]
        value["directory"] = .string(directory.path)
        value["log"] = .string(logURL.path)
        return .object(value)
      }
      Thread.sleep(forTimeInterval: 0.025)
    }
    if process.isRunning { process.terminate() }
    let logText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    throw AutomationError("launch", "App did not publish an automation session", details: ["log": .string(logURL.path), "output": .string(String(logText.suffix(6000)))])
  }

  func shutdown() {
    for (session, process) in owned {
      if process.isRunning {
        if let app = AutomationDiscovery.sessions().first(where: { $0["session"].string == session }),
           app["mode"].string == "headless", let path = app["socket"].string,
           let connection = try? AutomationConnection(path: path, timeout: 2) {
          _ = try? connection.call(["op": "close"])
        }
        process.terminate()
      }
      if !process.isRunning { cleanup(session) }
    }
  }
  private func cleanup(_ session: String) {
    // Temporary documents are retained for inspection. Only the discovery entries are removed.
    let directory = AutomationDiscovery.directory
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(session + ".json"))
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(session + ".sock"))
  }
  private func result(_ id: JSON, _ value: JSON) -> JSON { ["jsonrpc": "2.0", "id": id, "result": value] }
  private func failure(_ id: JSON, _ code: Int, _ message: String) -> JSON { ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]] }

  private static let names = Set(["apps", "launch", "session_close", "windows", "inspect", "act", "batch", "capture", "step", "assert", "command", "native", "window"])
  private static var tools: [JSON] {
    let string: JSON = ["type": "string"]
    let number: JSON = ["type": "number"]
    let point: JSON = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
    let common: [String: JSON] = ["session": string, "window": string]
    func tool(_ name: String, _ description: String, _ properties: [String: JSON], required: [String] = ["session"]) -> JSON {
      ["name": .string(name), "description": .string(description), "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(required.map(JSON.string))]]
    }
    func props(_ extra: [String: JSON]) -> [String: JSON] { common.merging(extra) { _, new in new } }
    let action: [String: JSON] = ["action": string, "element": string, "label": string, "point": point, "to": point, "text": string, "key": string, "button": ["type": "string", "enum": ["left", "right", "middle"]], "modifiers": ["type": "array", "items": string], "steps": number, "settleFrames": number, "delta": point, "wait": ["type": "string", "enum": ["input", "gpu"]]]
    return [
      tool("apps", "Discover enabled local applications and session IDs.", [:], required: []),
      tool("launch", "Launch a built application with automation enabled. Headless is the default and uses isolated preferences and offscreen Metal. Returns session, temporary directory and log.", ["executable": string, "mode": ["type": "string", "enum": ["headless", "live"]], "width": number, "height": number, "scale": number, "theme": string, "directory": string], required: ["executable"]),
      tool("session_close", "Close an app process launched by this MCP server. Attached user sessions remain user-owned.", common),
      tool("windows", "List windows and their stable instance IDs.", common),
      tool("inspect", "Inspect live controls. Filter by label, role/type or element. Returns bounded structured elements with IDs, bounds and values; use IDs to disambiguate.", props(["label": string, "element": string, "type": string, "role": string, "limit": number, "visible": ["type": "boolean"]])),
      tool("act", "Send actual input. action click, type, key, drag, scroll, pointer, mouseDown, mouseUp, keyDown or keyUp. Target an element ID, exact label or point. Click/drag accept button and modifiers; held mouse/key input must be released. Drag uses to; typing uses text; key uses key and modifiers; scroll uses delta. Coordinates are window points. Headless held inputs default to zero settle frames; use step to advance time.", props(action)),
      tool("batch", "Execute actions in order, stopping at the first failure. Each item is a full request with op and optional window. Returns completed results and the failing index.", props(["actions": ["type": "array", "items": ["type": "object"]]])),
      tool("capture", "Return a rendered window or element PNG as MCP image content. Optional reference absolute path compares decoded pixels with tolerance 0...255 per channel.", props(["element": string, "label": string, "reference": string, "tolerance": number])),
      tool("step", "Headless only. Advance deterministic time by dt seconds and frames, or settle with maxFrames.", props(["dt": number, "frames": number, "maxFrames": number, "settle": ["type": "boolean"]])),
      tool("assert", "Assert inspected element fields. Supply element or label and expected object. A mismatch returns an error with observed state.", props(["element": string, "label": string, "expected": ["type": "object"]])),
      tool("command", "Call a registered app command by name with arguments. Omit name to discover available commands.", props(["name": string, "arguments": ["type": "object"]])),
      tool("native", "Live AppKit menus and dialogs. action menus, menu, dialogs or dialog. menu uses path; dialog uses path and response accept/cancel.", props(["action": string, "path": string, "response": string, "dialog": string])),
      tool("window", "Manage a window. action open, activate, resize or close. Open uses a registered scene ID; resize uses size in points.", props(["action": string, "size": point, "scene": string]))
    ]
  }
}
