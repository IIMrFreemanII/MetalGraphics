import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke
import SmokeChecks

/// `swift run Smoke`: every app's smoke checks against the built apps, through MetalGraphicsMCP,
/// headless (or `--live`), the way an agent drives them. Exits 1 when a check fails. docs/Smoke.md.
let usage = """
  swift run Smoke [options]

    --app NAME        an app to check (repeatable; default: all): \(SmokeSuites.all.map(\.app).joined(separator: ", "))
    --check TEXT      only the checks whose name contains TEXT (the idle check, freshness and audit still run)
    --scenario PATH   one JSON scenario file (its app is its folder's name, or --app)
    --build           swift build first
    --live            real windows, with preferences of their own
    --watch [S]       live, one app at a time, each check and step printed as it runs and S seconds
                      (default 0.7) after each step, to watch what the checks do
    --strict          layout problems found by audit fail instead of warn
    --workers N       copies of each app checks are spread over (default 2)
    --jobs N          apps checked at once (default: all; 1 with --live)
    --fresh           a new copy of the app for every check, instead of restoring the first launch
    --no-batch        every step a request of its own (to compare with --profile)
    --profile         time by phase: launch, isolation, requests, frames
    --out DIR         where captures and failure files go (default: a temporary folder)
    --json            the results as JSON
  """

var apps: [String] = []
var options = SmokeOptions()
options.workers = 2
var scenario: URL?
var build = false, live = false, json = false, profile = false
var jobs = Int.max
var arguments = CommandLine.arguments.dropFirst()
@MainActor func value(_ flag: String) -> String {
  guard let next = arguments.popFirst() else { FileHandle.standardError.write(Data("\(flag) needs a value\n".utf8)); exit(2) }
  return next
}
while let argument = arguments.popFirst() {
  switch argument {
  case "--app": apps.append(value(argument))
  case "--check": options.filter = value(argument)
  case "--scenario": scenario = URL(fileURLWithPath: value(argument))
  case "--build": build = true
  case "--live": live = true
  case "--watch":
    live = true
    jobs = 1
    if let next = arguments.first, let seconds = Double(next) { arguments.removeFirst(); options.pace = seconds } else { options.pace = 0.7 }
    options.narrate = { line in print(line); fflush(stdout) }
  case "--strict": options.strict = true
  case "--workers": options.workers = max(1, Int(value(argument)) ?? 1)
  case "--jobs": jobs = max(1, Int(value(argument)) ?? 1)
  case "--fresh": options.fresh = true
  case "--no-batch": options.batching = false
  case "--profile": profile = true
  case "--out": options.output = URL(fileURLWithPath: value(argument), isDirectory: true)
  case "--json": json = true
  case "-h", "--help": print(usage); exit(0)
  default: FileHandle.standardError.write(Data("unknown option \(argument)\n\(usage)\n".utf8)); exit(2)
  }
}
// Real windows: one copy, and one app, at a time on the screen. Five live apps at once time out.
if live {
  options.workers = 1
  if jobs == Int.max { jobs = 1 }
}

let root = FileManager.default.fileExists(atPath: FileManager.default.currentDirectoryPath + "/Package.swift")
  ? URL(fileURLWithPath: FileManager.default.currentDirectoryPath) : SmokePaths.root
let products = root.appendingPathComponent(".build/debug")

var suites = SmokeSuites.all
if let scenario {
  let app = apps.first ?? scenario.deletingLastPathComponent().lastPathComponent
  guard let suite = suites.first(where: { $0.app == app }) else {
    FileHandle.standardError.write(Data("no app named \(app): put the file in Tests/SmokeScenarios/<App> or pass --app\n".utf8)); exit(2)
  }
  do {
    let check = try SmokeCheck(json: JSONDecoder().decode(AutomationValue.self, from: Data(contentsOf: scenario)))
    suites = [suite.only([check])]
  } catch {
    FileHandle.standardError.write(Data("\(scenario.path): \(error)\n".utf8)); exit(2)
  }
} else if !apps.isEmpty {
  let unknown = apps.filter { name in !suites.contains { $0.app == name } }
  if !unknown.isEmpty { FileHandle.standardError.write(Data("unknown app \(unknown.joined(separator: ", "))\n".utf8)); exit(2) }
  suites = suites.filter { apps.contains($0.app) }
}

if build {
  FileHandle.standardError.write(Data("building…\n".utf8))
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["swift", "build"]
  process.currentDirectoryURL = root
  let pipe = Pipe()
  process.standardOutput = pipe
  process.standardError = pipe
  try process.run()
  let output = pipe.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  if process.terminationStatus != 0 {
    FileHandle.standardError.write(output.suffix(6000))
    FileHandle.standardError.write(Data("swift build failed\n".utf8)); exit(1)
  }
}
for name in ["MetalGraphicsMCP"] + suites.map(\.app) where !FileManager.default.isExecutableFile(atPath: products.appendingPathComponent(name).path) {
  FileHandle.standardError.write(Data("\(products.appendingPathComponent(name).path) is missing: run with --build\n".utf8)); exit(1)
}
let output = options.output ?? FileManager.default.temporaryDirectory.appendingPathComponent("smoke-" + UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
options.output = output

let started = ProcessInfo.processInfo.systemUptime
let runOptions = options
let runSuites = suites
let isLive = live
let server = products.appendingPathComponent("MetalGraphicsMCP")
let reports: [SuiteReport] = await withTaskGroup(of: (Int, SuiteReport).self) { group in
  var results: [(Int, SuiteReport)] = []
  var next = 0
  func add(_ index: Int) {
    let suite = runSuites[index]
    group.addTask {
      (index, await SmokeRunner.run(suite, options: runOptions) {
        MCPDriver(server: server, live: isLive) { products.appendingPathComponent($0) }
      })
    }
  }
  while next < min(jobs, runSuites.count) { add(next); next += 1 }
  for await result in group {
    results.append(result)
    if next < runSuites.count { add(next); next += 1 }
  }
  return results.sorted { $0.0 < $1.0 }.map(\.1)
}
let elapsed = ProcessInfo.processInfo.systemUptime - started

if json {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  FileHandle.standardOutput.write(try encoder.encode(reports))
  print()
} else {
  func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }
  for report in reports {
    print("\n\(report.app) (\(live ? "live" : "headless"), \(report.backend.rawValue), \(report.workers) worker\(report.workers == 1 ? "" : "s"))")
    for result in report.results {
      switch result.status {
      case .passed: print("  ✓ \(result.name) (\(Int(result.milliseconds)) ms)")
      case .skipped: print("  – \(result.name): \(result.message ?? "skipped")")
      case .failed:
        print("  ✗ \(result.name): \(result.message ?? "failed")")
        for step in result.steps {
          print("      \(step.number == 0 ? " " : String(step.number)) \(step.passed ? "✓" : "✗") \(step.name) (\(Int(step.milliseconds)) ms\(step.note.map { ", \($0)" } ?? ""))")
        }
        for artifact in result.artifacts { print("      kept: \(artifact)") }
      }
    }
    if !report.auditProblems.isEmpty {
      print("  \(runOptions.strict ? "✗" : "!") audit: \(report.auditProblems.count) layout problem(s):")
      for line in report.auditProblems.prefix(12) { print("      \(line)") }
    }
    for line in report.auditNotes.prefix(6) { print("  i \(line)") }
    if profile {
      let p = report.profile
      print("  profile: launch \(seconds(p.launchSeconds)), isolation \(seconds(p.isolationSeconds)) (\(p.isolations)), "
        + "\(p.requests) requests \(seconds(p.requestSeconds)), \(Int(p.framesStepped)) frames, suite \(seconds(report.seconds))")
    }
  }
  let failures = reports.reduce(0) { $0 + $1.failures }
  let warnings = runOptions.strict ? 0 : reports.filter { !$0.auditProblems.isEmpty }.count
  print("\n\(failures > 0 ? "FAILED" : "passed"): \(failures) failure(s), \(warnings) warning(s) in \(seconds(elapsed)). Output: \(output.path)")
}
exit(reports.contains { $0.failures > 0 } ? 1 : 0)
