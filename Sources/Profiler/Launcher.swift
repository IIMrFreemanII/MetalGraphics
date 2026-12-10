import Foundation

/// Builds a profiling build of one of the repository's apps and starts it. The session then waits
/// for the app to publish its socket and attaches.
struct Launcher: Sendable {
  struct Failure: Error, CustomStringConvertible {
    var description: String
  }

  /// Runs `executable arguments` in `directory` with `environment` added to the process's, calling
  /// `line` for each output line; returns the exit status. Replaceable, so tests build nothing.
  typealias Runner = @Sendable (_ arguments: [String], _ directory: URL, _ environment: [String: String], _ line: @escaping @Sendable (String) -> Void) throws -> Int32
  /// Starts a binary with `environment` added; returns its process id.
  typealias Starter = @Sendable (_ binary: URL, _ environment: [String: String]) throws -> Int32

  var run: Runner = Launcher.runProcess
  var start: Starter = Launcher.startProcess
  var root: @Sendable () -> URL? = Launcher.repositoryRoot

  /// The apps the sheet offers, and the SwiftPM product of each.
  static let apps = ["Editor", "Storybook", "Demo", "Renderer", "ImmediateStorybook", "BenchMetalGraphics"]

  /// The repository: `METALGRAPHICS_PROFILER_REPO`, else the first folder with a `Package.swift`
  /// above this executable, then above the current folder.
  static func repositoryRoot() -> URL? {
    if let path = ProcessInfo.processInfo.environment["METALGRAPHICS_PROFILER_REPO"] {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    var starts: [URL] = []
    if let executable = Bundle.main.executableURL { starts.append(executable.deletingLastPathComponent()) }
    starts.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
    for start in starts {
      var folder = start
      while folder.path != "/" {
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) { return folder }
        folder.deleteLastPathComponent()
      }
    }
    return nil
  }

  /// The build command the sheet shows.
  static func commandLine(app: String, configuration: String) -> String {
    "MG_PROFILER=1 swift build --scratch-path .build/profiler" + (configuration == "release" ? " -c release" : "") + " --product \(app)"
  }

  /// Builds `app` with profiling compiled in; returns the binary. `progress` gets the latest
  /// "[n/m] …" line of the build.
  func build(app: String, configuration: String, progress: @escaping @Sendable (String) -> Void) async throws -> URL {
    guard let root = self.root() else {
      throw Failure(description: "No MetalGraphics checkout found: set METALGRAPHICS_PROFILER_REPO.")
    }
    var arguments = ["/usr/bin/env", "MG_PROFILER=1", "swift", "build", "--scratch-path", root.appendingPathComponent(".build/profiler").path]
    if configuration == "release" { arguments += ["-c", "release"] }
    arguments += ["--product", app]
    let run = self.run
    let last = LastLines()
    let status = try await Task.detached {
      try run(arguments, root, [:]) { line in
        last.add(line)
        if line.hasPrefix("[") { progress(line) }
      }
    }.value
    guard status == 0 else {
      throw Failure(description: "Build of \(app) failed (\(status)): " + (last.errorLine ?? last.text))
    }
    return root.appendingPathComponent(".build/profiler/\(configuration)/\(app)")
  }

  /// Starts `binary` with the profiler on; returns its process id.
  func launch(_ binary: URL) throws -> Int32 {
    try self.start(binary, ["METALGRAPHICS_PROFILER": "1"])
  }

  /// What a launched app's environment keeps of the Profiler's: everything but the variables
  /// that make a process one particular automation session or agent tool bridge. A Profiler that
  /// MCP launched carries its session's mode and launch ID, which would make the app it
  /// launches a second, unsteppable headless process under the Profiler's identity. The
  /// isolation that comes with them (the preferences suite, the chat folder, the profiler's
  /// socket folder) is kept, so a launch from a test touches none of the user's data.
  static let identityKeys: Set<String> = ["METALGRAPHICS_AGENT_SOCKET", "METALGRAPHICS_AGENT_TOKEN", "METALGRAPHICS_AGENT_APP"]

  static func childEnvironment(_ parent: [String: String], adding added: [String: String]) -> [String: String] {
    parent.filter { key, _ in
      !key.hasPrefix("METALGRAPHICS_AUTOMATION_") && !Self.identityKeys.contains(key)
    }.merging(added) { $1 }
  }

  /// The last lines of a build's output, for its failure message.
  private final class LastLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { self.lock.withLock { self.lines.append(line); if self.lines.count > 40 { self.lines.removeFirst() } } }
    var errorLine: String? { self.lock.withLock { self.lines.last { $0.contains("error:") } } }
    var text: String { self.lock.withLock { self.lines.suffix(3).joined(separator: " ") } }
  }

  static func runProcess(_ arguments: [String], _ directory: URL, _ environment: [String: String], _ line: @escaping @Sendable (String) -> Void) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
    process.currentDirectoryURL = directory
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    var buffer = Data()
    while true {
      let chunk = pipe.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      buffer.append(chunk)
      // Progress lines end in a newline or a carriage return.
      while let end = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
        let text = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
        buffer.removeSubrange(buffer.startIndex...end)
        if !text.isEmpty { line(text) }
      }
    }
    if !buffer.isEmpty { line(String(decoding: buffer, as: UTF8.self)) }
    process.waitUntilExit()
    return process.terminationStatus
  }

  static func startProcess(_ binary: URL, _ environment: [String: String]) throws -> Int32 {
    let process = Process()
    process.executableURL = binary
    process.environment = childEnvironment(ProcessInfo.processInfo.environment, adding: environment)
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process.processIdentifier
  }
}
