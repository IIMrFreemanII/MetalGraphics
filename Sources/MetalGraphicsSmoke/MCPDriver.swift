import Foundation
import MetalGraphicsAutomationProtocol

/// Drives a built app through `MetalGraphicsMCP` over stdio, as an agent does: a server process
/// of its own (so drivers run in parallel), `launch`, then the contract's tools on the session.
/// Requests are synchronous JSON-RPC lines, made on a queue of the driver's own.
public final class MCPDriver: SmokeDriver, @unchecked Sendable {
  public let context: SmokeContext
  private let server: URL
  private let executable: @Sendable (String) -> URL
  private let queue = DispatchQueue(label: "MCPDriver")
  private var process: Process?
  private var input: FileHandle?
  private var output: FileHandle?
  private var buffer = Data()
  private var nextID = 0
  private var session: String?
  private var app = ""
  private var arguments: [String: AutomationValue] = [:]

  /// `server`: the built `MetalGraphicsMCP`. `executable`: an app's built binary by name.
  public init(server: URL, live: Bool = false, executable: @escaping @Sendable (String) -> URL) {
    self.server = server
    self.executable = executable
    self.context = SmokeContext(backend: .mcp, live: live, capabilities: live ? [.process, .live] : [.process])
  }

  public func launch(app: String, arguments: [String: AutomationValue]) async throws {
    self.app = app
    self.arguments = arguments
    try await onQueue {
      try self.startServer()
      try self.launchSession()
    }
  }

  public func call(_ tool: String, _ arguments: [String: AutomationValue]) async throws -> AutomationValue {
    try await onQueue {
      var arguments = arguments
      arguments["session"] = self.session.map(AutomationValue.string) ?? .null
      let result = try self.tool(tool, arguments)
      if tool == "relaunch", let session = result["session"].string { self.session = session }
      return result
    }
  }

  public func fresh() async throws {
    try await onQueue {
      if let session = self.session { _ = try? self.tool("session_close", ["session": .string(session)]) }
      self.session = nil
      try self.launchSession()
    }
  }

  public func tick() async { try? await Task.sleep(nanoseconds: 30_000_000) }

  public func close() async {
    try? await onQueue {
      if let session = self.session { _ = try? self.tool("session_close", ["session": .string(session)]) }
      self.session = nil
      try? self.input?.close()
      if let process = self.process {
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { process.terminate() }
      }
      self.process = nil
    }
  }

  // MARK: - On the queue

  private func launchSession() throws {
    var launch = arguments
    launch["executable"] = .string(executable(app).path)
    launch["mode"] = .string(context.live ? "live" : "headless")
    let result = try tool("launch", launch)
    if result["error"] != .null { throw SmokeFailure("launch \(app): \(SmokeSession.describe(error: result["error"]))") }
    guard let session = result["session"].string else { throw SmokeFailure("launch \(app) returned no session") }
    self.session = session
  }

  private func startServer() throws {
    guard process == nil else { return }
    guard FileManager.default.isExecutableFile(atPath: server.path) else {
      throw SmokeFailure("\(server.path) is missing: run with --build")
    }
    let process = Process()
    process.executableURL = server
    let stdin = Pipe(), stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    self.process = process
    input = stdin.fileHandleForWriting
    output = stdout.fileHandleForReading
    _ = try request("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "smoke", "version": "1"]])
    try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
  }

  /// A tool's structured result, its image put back as `image`, its error as `error`.
  private func tool(_ name: String, _ arguments: [String: AutomationValue]) throws -> AutomationValue {
    let response = try request("tools/call", ["name": .string(name), "arguments": .object(arguments)])
    var result = response["structuredContent"].object ?? [:]
    if let image = response["content"].array?.first(where: { $0["type"] == "image" })?["data"] { result["image"] = image }
    if response["isError"].bool == true, result["error"] == nil {
      let text = response["content"].array?.first?["text"].string ?? "error"
      result["error"] = ["code": "error", "message": .string(text)]
    }
    return .object(result)
  }

  private func request(_ method: String, _ params: AutomationValue) throws -> AutomationValue {
    nextID += 1
    let id = nextID
    try send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
    while true {
      let message = try readMessage()
      guard message["id"].number.map(Int.init) == id else { continue }
      if message["error"] != .null { throw SmokeFailure("\(method): \(message["error"]["message"].string ?? message["error"].compact)") }
      return message["result"]
    }
  }

  private func send(_ message: AutomationValue) throws {
    guard let input else { throw SmokeFailure("the MCP server is not running") }
    var data = try JSONEncoder().encode(message)
    data.append(10)
    try input.write(contentsOf: data)
  }

  private func readMessage() throws -> AutomationValue {
    guard let output else { throw SmokeFailure("the MCP server is not running") }
    while true {
      if let newline = buffer.firstIndex(of: 10) {
        let line = buffer[buffer.startIndex ..< newline]
        buffer.removeSubrange(buffer.startIndex ... newline)
        if line.isEmpty { continue }
        return try JSONDecoder().decode(AutomationValue.self, from: Data(line))
      }
      let chunk = output.availableData
      if chunk.isEmpty { throw SmokeFailure("the MCP server exited") }
      buffer.append(chunk)
    }
  }

  private func onQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try body() }) }
    }
  }
}
