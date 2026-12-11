import Darwin
import Foundation
import MetalGraphicsAutomationProtocol

/// How one agent turn is launched.
public struct ClaudeLaunch: Sendable {
  public var executable: URL
  public var arguments: [String]
  public var environment: [String: String]
  public var directory: URL
  /// The turn's tool socket and token, for transports that call tools themselves (test fakes).
  public var toolSocket: String
  public var toolToken: String

  public init(executable: URL, arguments: [String], environment: [String: String], directory: URL, toolSocket: String, toolToken: String) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.directory = directory
    self.toolSocket = toolSocket
    self.toolToken = toolToken
  }
}

/// The agent process of one turn. Events and the exit arrive on a background queue.
public protocol AgentTransport: AnyObject, Sendable {
  func start(_ launch: ClaudeLaunch, events: @escaping @Sendable ([ClaudeEvent]) -> Void,
             exit: @escaping @Sendable (_ status: Int32, _ diagnostics: String) -> Void) throws
  /// Writes one stream-json message (a user message or a control request) to the agent's stdin.
  func send(_ message: AutomationValue)
  /// Asks the agent to stop the current step; it answers with an error result.
  func interrupt()
  /// Ends input: the agent exits after its current result.
  func closeInput()
  /// Stops the process now.
  func terminate()
}

public typealias AgentTransportFactory = @Sendable () -> any AgentTransport

/// How an app's turns run Claude Code: its tool server's name, the built-in tools it allows (each
/// approved by the app through its `approve` tool) and whether the project's settings load.
public struct AgentLaunchProfile: Sendable, Equatable {
  /// The MCP server name of the app's tools (`mcp__<toolServer>__<tool>`), e.g. "renderer".
  public var toolServer: String
  /// Claude Code's built-in tools to offer ("Read", "Edit", "Bash"…). Empty: none, and the CLI runs
  /// restricted (no command-running tools, no settings files).
  public var builtIns: [String]
  /// The package root, when the app loads the project's `CLAUDE.md` and skills and works on its
  /// files. Nil: isolated in the chat folder.
  public var projectRoot: URL?

  public init(toolServer: String, builtIns: [String] = [], projectRoot: URL? = nil) {
    self.toolServer = toolServer
    self.builtIns = builtIns
    self.projectRoot = projectRoot
  }

  /// The MCP name of one of the app's tools.
  public func qualified(_ tool: String) -> String { "mcp__\(toolServer)__\(tool)" }

  /// A tool name as the stream reports it, without the app's MCP prefix (built-ins unchanged).
  public func localName(_ name: String) -> String {
    let prefix = "mcp__\(toolServer)__"
    return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
  }

  /// The tool the CLI asks before running a built-in.
  public static let approveTool = "approve"
}

/// Builds Claude Code's command line for a turn.
public enum ClaudeCommand {
  /// The library's checkout when the app's folder is another one, else nil.
  static func libraryFolder(for profile: AgentLaunchProfile, library: URL? = AgentProjectRoot.library) -> URL? {
    guard let root = profile.projectRoot, let library, library.standardizedFileURL != root.standardizedFileURL else { return nil }
    return library
  }

  public static func arguments(profile: AgentLaunchProfile, session: UUID, resume: Bool, model: String?, effort: AgentEffort? = nil,
                               systemPrompt: String, mcpConfig: URL, tools: [String]) -> [String] {
    var result = [
      "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
      "--include-partial-messages",
    ]
    if profile.builtIns.isEmpty {
      // Restricted keeps the CLI's sign-in but drops its command-running tools and the user's
      // settings files; strict MCP config leaves only the app's tool server. (Safe mode would
      // drop that server too.)
      result += ["--restricted", "--tools", ""]
    } else {
      // Built-ins the app allows; each permission check goes to the app's approve tool, which the
      // model never sees. Reads inside the folder and read-only commands the CLI allows itself.
      result += ["--tools", profile.builtIns.joined(separator: ","),
                 "--permission-prompt-tool", profile.qualified(AgentLaunchProfile.approveTool)]
      // An app in a repository of its own: the library's checkout is readable too (its skills,
      // docs and sources, which the prompt names); edits there still ask, as outside the folder.
      if let library = libraryFolder(for: profile) { result += ["--add-dir", library.path] }
    }
    result += [
      "--strict-mcp-config", "--mcp-config", mcpConfig.path,
      "--allowedTools", tools.map(profile.qualified).joined(separator: ","),
      // No settings files: the project's CLAUDE.md and skills cost 6–7k tokens on every turn, so
      // the system prompt names them to read when needed (`AgentPrompts.repository`); hooks off.
      "--setting-sources", "",
      "--settings", "{\"disableAllHooks\":true}",
      "--disable-slash-commands",
    ]
    result += ["--permission-mode", profile.builtIns.isEmpty ? "dontAsk" : "default", "--system-prompt", systemPrompt]
    result += resume ? ["--resume", session.uuidString.lowercased()] : ["--session-id", session.uuidString.lowercased()]
    if let model, !model.isEmpty { result += ["--model", model] }
    if let effort { result += ["--effort", effort.rawValue] }
    return result
  }

  public static func environment(base: [String: String]) -> [String: String] {
    var environment = base
    // A turn is its own CLI session, not a continuation of a parent Claude Code session.
    environment.removeValue(forKey: "CLAUDECODE")
    environment.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
    // A tool can wait for the user's approval.
    environment["MCP_TOOL_TIMEOUT"] = "3600000"
    environment["MAX_MCP_OUTPUT_TOKENS"] = "60000"
    return environment
  }

  /// The MCP config naming the bridge, written 0600 so the token is not on a command line.
  public static func mcpConfig(server: String, bridge: URL, socket: String, token: String) -> AutomationValue {
    let environment: [String: AutomationValue] = [
      AgentToolBridge.socketEnvironmentKey: .string(socket),
      AgentToolBridge.tokenEnvironmentKey: .string(token),
    ]
    let entry: [String: AutomationValue] = [
      "type": "stdio", "command": .string(bridge.path),
      "args": [.string(AgentToolBridge.commandLineFlag)], "env": .object(environment),
    ]
    return ["mcpServers": .object([server: .object(entry)])]
  }

  /// Claude Code's executable: an override, PATH, then the usual install folders.
  public static func locate(in environment: [String: String]) -> URL? {
    let files = FileManager.default
    func isExecutable(_ path: String) -> Bool {
      var directory: ObjCBool = false
      return path.hasPrefix("/") && files.fileExists(atPath: path, isDirectory: &directory)
        && !directory.boolValue && files.isExecutableFile(atPath: path)
    }
    if let override = environment["METALGRAPHICS_CLAUDE_EXECUTABLE"], !override.isEmpty {
      return isExecutable(override) ? URL(fileURLWithPath: override) : nil
    }
    var paths = (environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/claude" }
    paths += ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    paths += [".local/bin/claude", ".volta/bin/claude", ".npm-global/bin/claude", ".claude/local/claude"].map {
      files.homeDirectoryForCurrentUser.appendingPathComponent($0).path
    }
    return paths.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
  }

  /// The executable the CLI starts as the tool bridge: this app itself (it checks
  /// `AgentToolBridge.commandLineFlag` before starting its UI), or a sibling app or
  /// MetalGraphicsMCP when running inside a test bundle.
  public static func bridgeExecutable(environment: [String: String], appName: String) -> URL? {
    let files = FileManager.default
    if let override = environment["METALGRAPHICS_AGENT_BRIDGE"], !override.isEmpty,
       files.isExecutableFile(atPath: override) {
      return URL(fileURLWithPath: override)
    }
    if let main = Bundle.main.executableURL, main.lastPathComponent == appName { return main }
    var folders: [URL] = []
    if let main = Bundle.main.executableURL { folders.append(main.deletingLastPathComponent()) }
    // An .xctest bundle sits in the build folder beside the products.
    folders.append(Bundle.main.bundleURL.deletingLastPathComponent())
    for bundle in Bundle.allBundles where bundle.bundleURL.pathExtension == "xctest" {
      folders.append(bundle.bundleURL.deletingLastPathComponent())
    }
    for folder in folders {
      for name in [appName, "MetalGraphicsMCP"] {
        let url = folder.appendingPathComponent(name)
        if files.isExecutableFile(atPath: url.path) { return url }
      }
    }
    return nil
  }
}

/// Claude Code as a child process. Its stdin stays open for the turn so messages typed while it
/// runs reach it; the session closes it after the turn's result.
public final class ClaudeCLITransport: AgentTransport, @unchecked Sendable {
  public init() {}
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "MetalGraphics.ClaudeCLI", qos: .userInitiated)
  private let process = Process()
  private var input: FileHandle?
  private var stdoutSource: DispatchSourceRead?
  private var decoder = ClaudeStreamDecoder()
  private var diagnostics: URL?
  private var events: (@Sendable ([ClaudeEvent]) -> Void)?
  private var exited = false

  public func start(_ launch: ClaudeLaunch, events: @escaping @Sendable ([ClaudeEvent]) -> Void,
             exit: @escaping @Sendable (Int32, String) -> Void) throws {
    self.events = events
    let stdin = Pipe()
    let stdout = Pipe()
    let diagnostics = FileManager.default.temporaryDirectory.appendingPathComponent("metalgraphics-claude-\(UUID().uuidString).log")
    FileManager.default.createFile(atPath: diagnostics.path, contents: nil, attributes: [.posixPermissions: 0o600])
    self.diagnostics = diagnostics
    let stderr = try FileHandle(forWritingTo: diagnostics)
    let reader = stdout.fileHandleForReading
    let descriptor = reader.fileDescriptor
    _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
    source.setEventHandler { [weak self] in self?.drain(descriptor) }
    source.setCancelHandler { try? reader.close() }
    stdoutSource = source
    source.activate()

    process.executableURL = launch.executable
    process.arguments = launch.arguments
    process.environment = launch.environment
    process.currentDirectoryURL = launch.directory
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = stderr
    process.terminationHandler = { [weak self] process in
      guard let self else { return }
      self.queue.async {
        if self.stdoutSource != nil { self.drain(descriptor, final: true) }
        try? stderr.close()
        let status = process.terminationStatus
        let tail = self.diagnosticsTail()
        if let diagnostics = self.diagnostics { try? FileManager.default.removeItem(at: diagnostics) }
        self.lock.withLock { self.exited = true; self.input = nil }
        exit(status, tail)
      }
    }
    lock.withLock { input = stdin.fileHandleForWriting }
    // Writing to a closed pipe must not kill the app.
    signal(SIGPIPE, SIG_IGN)
    try process.run()
  }

  private func drain(_ descriptor: Int32, final: Bool = false) {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var batch: [ClaudeEvent] = []
    while true {
      let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
      if count > 0 {
        batch += decoder.feed(buffer[0..<count])
        continue
      }
      if count == -1, errno == EINTR { continue }
      if count == 0 || final {
        batch += decoder.finish()
        stdoutSource?.cancel()
        stdoutSource = nil
      }
      break
    }
    if !batch.isEmpty { events?(batch) }
  }

  public func send(_ message: AutomationValue) {
    guard var data = try? JSONEncoder().encode(message) else { return }
    data.append(10)
    queue.async { [self] in
      guard let input = lock.withLock({ exited ? nil : input }) else { return }
      try? input.write(contentsOf: data)
    }
  }

  public func interrupt() {
    send(["type": "control_request", "request_id": .string(UUID().uuidString),
          "request": ["subtype": "interrupt"]])
  }

  public func closeInput() {
    queue.async { [self] in
      let handle = lock.withLock { () -> FileHandle? in
        let handle = input
        input = nil
        return handle
      }
      try? handle?.close()
    }
  }

  public func terminate() {
    closeInput()
    guard process.isRunning else { return }
    process.terminate()
    let process = self.process
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
  }

  private func diagnosticsTail() -> String {
    guard let diagnostics, let file = try? FileHandle(forReadingFrom: diagnostics) else { return "" }
    defer { try? file.close() }
    guard let size = try? file.seekToEnd() else { return "" }
    try? file.seek(toOffset: size > 4096 ? size - 4096 : 0)
    guard let data = try? file.read(upToCount: 4096) else { return "" }
    return String(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).suffix(1500))
  }
}
