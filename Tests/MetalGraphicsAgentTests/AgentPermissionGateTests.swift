import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

final class AgentPermissionGateTests: XCTestCase {
  private var root: URL!
  private var gate: AgentPermissionGate!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources/Storybook"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources/MetalGraphicsCore"), withIntermediateDirectories: true)
    try "x".write(to: root.appendingPathComponent("Sources/Storybook/A.swift"), atomically: true, encoding: .utf8)
    gate = AgentPermissionGate(root: root, rules: AgentBuiltInRules(
      writeFolders: ["Sources/Storybook", "Tests"],
      autoCommands: [#"swift build( --product [A-Za-z]+)?"#, #"swift test --filter [A-Za-z0-9_.|'"-]+"#],
      readOnlyCommands: [#"git (status|diff|log)( .*)?"#],
      alwaysAskCommands: [#"swift test"#, #"python3 Tools/bench/run\.py.*"#]))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func path(_ relative: String) -> AutomationValue { .string(root.appendingPathComponent(relative).path) }

  func testReadsAreAllowedInsideTheProjectOnly() {
    for mode in AgentMode.allCases {
      XCTAssertEqual(gate.check(tool: "Read", input: ["file_path": path("Sources/MetalGraphicsCore/X.swift")], mode: mode, inline: false), .allow)
      XCTAssertEqual(gate.check(tool: "Grep", input: ["pattern": "x"], mode: mode, inline: true), .allow, "No path: the working folder")
    }
    guard case .deny = gate.check(tool: "Read", input: ["file_path": "/etc/passwd"], mode: .auto, inline: false) else { return XCTFail() }
    guard case .deny = gate.check(tool: "Read", input: ["file_path": path("Sources/../../outside.txt")], mode: .auto, inline: false) else {
      return XCTFail("`..` must not escape the root")
    }
  }

  func testASymlinkInsideCannotPointOutside() throws {
    let link = root.appendingPathComponent("Sources/Storybook/escape")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: FileManager.default.temporaryDirectory)
    guard case .deny = gate.check(tool: "Edit", input: ["file_path": .string(link.appendingPathComponent("x.swift").path)], mode: .auto, inline: false) else {
      return XCTFail("A link out of the root is outside")
    }
  }

  func testEditsFollowTheModeAndTheAllowlist() {
    let inside: AutomationValue = ["file_path": path("Sources/Storybook/A.swift")]
    XCTAssertEqual(gate.check(tool: "Edit", input: inside, mode: .auto, inline: false), .allow)
    guard case .ask(_, let detail, let scope) = gate.check(tool: "Edit", input: inside, mode: .ask, inline: false) else { return XCTFail() }
    XCTAssertEqual(detail, "Edit: Sources/Storybook/A.swift")
    XCTAssertEqual(scope, "Edit:Sources/Storybook")
    XCTAssertEqual(gate.check(tool: "Edit", input: inside, mode: .ask, inline: false, allowedForTurn: [scope]), .allow)
    guard case .ask = gate.check(tool: "Write", input: inside, mode: .ask, inline: false, allowedForTurn: [scope]) else {
      return XCTFail("Allow for this turn covers that tool and folder only")
    }
    guard case .deny(let plan) = gate.check(tool: "Edit", input: inside, mode: .plan, inline: false) else { return XCTFail() }
    XCTAssertTrue(plan.contains("Plan mode"))
    guard case .deny(let inline) = gate.check(tool: "Write", input: inside, mode: .auto, inline: true) else { return XCTFail() }
    XCTAssertTrue(inline.contains("propose_change"))
    guard case .deny(let outside) = gate.check(tool: "Edit", input: ["file_path": path("Sources/MetalGraphicsCore/X.swift")], mode: .auto, inline: false) else {
      return XCTFail()
    }
    XCTAssertTrue(outside.contains("outside the folders"))
    // A new file in an allowlisted folder that does not exist yet.
    XCTAssertEqual(gate.check(tool: "Write", input: ["file_path": path("Tests/New/NewTests.swift")], mode: .auto, inline: false), .allow)
  }

  func testCommandsFollowTheCommandLists() {
    func check(_ command: String, _ mode: AgentMode, inline: Bool = false) -> AgentGateDecision {
      gate.check(tool: "Bash", input: ["command": .string(command)], mode: mode, inline: inline)
    }
    XCTAssertEqual(check("swift build --product Storybook", .auto), .allow)
    XCTAssertEqual(check("swift test --filter StorybookTests", .auto), .allow)
    XCTAssertEqual(check("git diff Sources", .plan), .allow)
    XCTAssertEqual(check("git status", .auto, inline: true), .allow)
    guard case .ask = check("swift test", .auto) else { return XCTFail("A full swift test always asks") }
    guard case .ask = check("python3 Tools/bench/run.py --matrix quick", .auto) else { return XCTFail("Benchmarks always ask") }
    guard case .ask = check("rm -rf .build", .auto) else { return XCTFail("Commands off the list ask in Auto") }
    guard case .ask = check("swift build && rm -rf /", .auto) else { return XCTFail("A chained command is not vouched for by a pattern") }
    XCTAssertEqual(check("swift test --filter 'A|B'", .auto), .allow, "A quoted | is part of the filter")
    guard case .ask = check("swift test --filter A|B", .auto) else { return XCTFail("An unquoted | is a pipe") }
    guard case .ask = check("swift test --filter \"$(rm x)\"", .auto) else { return XCTFail("Substitution in double quotes") }
    guard case .ask = check("swift build --product Storybook", .ask) else { return XCTFail("Ask mode asks for commands that are not read-only") }
    guard case .deny = check("swift build", .plan) else { return XCTFail("Plan mode runs read-only commands only") }
    guard case .deny = check("swift test", .plan) else { return XCTFail() }
    guard case .deny = check("swift build", .auto, inline: true) else { return XCTFail() }
    guard case .deny = gate.check(tool: "WebFetch", input: ["url": "https://example.com"], mode: .auto, inline: false) else {
      return XCTFail("Tools the app does not name are denied")
    }
  }

  /// Auto runs what agents run every turn: commands piped into filters, with output redirected to
  /// the terminal or nowhere. Only substitution, writing redirections, commands off every list and
  /// the always-ask ones still ask.
  func testAutoRunsPipelinesOfAllowedAndReadOnlyCommands() {
    func check(_ command: String, _ mode: AgentMode, inline: Bool = false) -> AgentGateDecision {
      gate.check(tool: "Bash", input: ["command": .string(command)], mode: mode, inline: inline)
    }
    for command in [
      "swift build --product Storybook 2>&1 | tail -3",
      "swift test --filter StorybookTests 2>&1 | grep -E 'error|failed' | head -20",
      "cd Sources && grep -rn ToggleChip . | wc -l",
      "ls -la Sources/Storybook/Stories",
      "find Sources -name '*.swift' | sort | head",
      "git log --oneline -5 && git diff --stat",
      "swift build 2>/dev/null; echo done",
      "cat Package.swift | sed -n '1,40p'",
    ] {
      XCTAssertEqual(check(command, .auto), .allow, command)
    }
    // Read-only pipelines run in every mode.
    XCTAssertEqual(check("grep -rn Foo Sources | head -20", .plan), .allow)
    XCTAssertEqual(check("ls -la | wc -l", .ask), .allow)
    XCTAssertEqual(check("git status 2>&1 | head", .auto, inline: true), .allow)
    for command in [
      "swift test 2>&1 | tail -5",                 // a full test run, piped, still asks
      "swift build > build.log",                   // writes a file
      "echo x >> Sources/Storybook/A.swift",
      "find Sources -name '*.tmp' -delete",        // find that deletes
      "find . -exec rm {} \\;",
      "swift build & sleep 1",                     // a background job
      "cat <<EOF\nx\nEOF",
      "ls $(rm x)",
      "awk '{print > \"out\"}' README.md",
      "rm -rf .build | tail",
    ] {
      guard case .ask = check(command, .auto) else { return XCTFail("asks in Auto: \(command)") }
    }
    guard case .deny = check("swift build 2>&1 | tail -3", .plan) else { return XCTFail("Plan mode runs read-only commands only") }
  }

  /// What an agent writes to measure or survey the code: read-only commands in `for` loops,
  /// `$(…)` and `xargs`. They run in every mode, even when they name the agent's own files (the
  /// in-app eval's build question was refused for mentioning `.claude` and `CLAUDE.md`). A value
  /// the gate cannot see never reaches a command an argument could make write.
  func testLoopsSubstitutionsAndXargsOfReadOnlyCommandsRunEvenOverTheAgentsFiles() {
    func check(_ command: String, _ mode: AgentMode) -> AgentGateDecision {
      gate.check(tool: "Bash", input: ["command": .string(command)], mode: mode, inline: false)
    }
    let measured = #"for d in Editor EditorCore MetalGraphicsAgent; do printf "%-24s files=%4s lines=%7s\n" $d $(find Sources/$d -name '*.swift' | wc -l) $(find Sources/$d -name '*.swift' -print0 | xargs -0 cat | wc -l); done; echo; find Sources/Editor -name '*.swift' -print0 | xargs -0 wc -l | sort -n | tail -12; echo; grep -rn -i "build time\|compile time" docs CLAUDE.md .claude/skills 2>/dev/null | grep -v node_modules | head -30"#
    for mode in AgentMode.allCases {
      XCTAssertEqual(check(measured, mode), .allow, "\(mode)")
      XCTAssertEqual(check("cat $(ls .claude/skills/*/SKILL.md | head -3)", mode), .allow, "\(mode)")
      XCTAssertEqual(check("grep -l Gate $(find Sources -name '*.swift') | wc -l", mode), .allow, "\(mode)")
      XCTAssertEqual(check(#"for f in CLAUDE.md AGENTS.md; do echo "== $f"; head -5 "$f"; done"#, mode), .allow, "\(mode)")
    }
    for command in [
      "find . $(echo -delete)",                         // a flag from a substitution
      "find . -name x $X",                              // a variable the gate cannot see
      "for f in -delete; do find . $f; done",           // a loop word that is a flag
      "for f in *; do cat $f; done",                    // a glob could name a file "-…"
      "for f in a b; do rm $f; done",
      "echo -delete | xargs find .",                    // xargs hands its input to find
      "ls | xargs rm",
      "for a in x; do for b in y; do ls; done; done",   // nested
      "for d in a b; do ls $d",                         // unclosed
      "sort $(cat files)",                              // sort -o writes
    ] {
      guard case .ask = check(command, .auto) else { return XCTFail("asks in Auto: \(command)") }
      guard case .deny = check(command, .plan) else { return XCTFail("denied in Plan: \(command)") }
    }
    // Writing the agent's own files is still refused, however the command is built.
    for command in ["for f in a b; do rm .claude/$f; done", "cp $(cat list) CLAUDE.md", "ls | xargs rm -rf .claude"] {
      guard case .deny(let message) = check(command, .auto) else { return XCTFail("denied: \(command)") }
      XCTAssertTrue(message.contains("read-only commands"), "the refusal says how to read them: \(message)")
    }
  }

  func testSegmentsUnrollLoopsAndStandForWhatTheyCannotSee() {
    let unseen = AgentPermissionGate.unseenValue
    XCTAssertEqual(AgentPermissionGate.segments("for d in A B; do wc -l Sources/$d; done"), ["wc -l Sources/A", "wc -l Sources/B"])
    XCTAssertEqual(AgentPermissionGate.segments("for d in A; do echo \"${d}\"; done"), ["echo \"A\""])
    XCTAssertEqual(AgentPermissionGate.segments("echo $(pwd | head -1)"), ["pwd", "head -1", "echo \(unseen)"])
    XCTAssertEqual(AgentPermissionGate.segments("echo '$HOME' $HOME"), ["echo '$HOME' \(unseen)"])
    XCTAssertNil(AgentPermissionGate.segments("echo $(rm x > y)"))
    XCTAssertNil(AgentPermissionGate.segments("for f in 'a b'; do ls; done"))
  }

  func testSegmentsSplitPipelinesAndDropHarmlessRedirections() {
    XCTAssertEqual(AgentPermissionGate.segments("swift build 2>&1 | tail -3"), ["swift build", "tail -3"])
    XCTAssertEqual(AgentPermissionGate.segments("a && b || c; d"), ["a", "b", "c", "d"])
    XCTAssertEqual(AgentPermissionGate.segments("grep 'a|b' x &>/dev/null"), ["grep 'a|b' x"])
    XCTAssertEqual(AgentPermissionGate.segments("echo \"a; b\""), ["echo \"a; b\""])
    XCTAssertNil(AgentPermissionGate.segments("echo `id`"))
    XCTAssertNil(AgentPermissionGate.segments("swift build > out.txt"))
    XCTAssertNil(AgentPermissionGate.segments("echo 'unclosed"))
  }

  /// The agent never changes its own code, tests or settings: not in Auto, not with approval, not
  /// through Bash. It may still read them.
  func testTheAgentsOwnCodeIsNeverWritable() throws {
    let rules = AgentBuiltInRules(writeFolders: ["Sources", "Tests"], autoCommands: [#"swift build"#, #"cp .*"#])
    let gate = AgentPermissionGate(root: root, rules: rules)
    func path(_ relative: String) -> AutomationValue { .string(root.appendingPathComponent(relative).path) }
    for file in ["Sources/MetalGraphicsAgent/AgentSession.swift", "Sources/MetalGraphicsAgentUI/ChatPanel.swift",
                 "Sources/Storybook/Agent/StorybookAgent.swift", "Sources/Renderer/Agent/AgentToolHost.swift",
                 "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ApprovalCard.swift", "Tests/MetalGraphicsAgentTests/X.swift",
                 "CLAUDE.md", ".claude/settings.json", "Package.swift"] {
      for mode in AgentMode.allCases {
        for tool in ["Edit", "Write"] {
          guard case .deny(let message) = gate.check(tool: tool, input: ["file_path": path(file)], mode: mode, inline: false,
                                                     allowedForTurn: ["\(tool):Sources", "\(tool):Tests"]) else {
            return XCTFail("\(tool) \(file) in \(mode) must be denied")
          }
          XCTAssertTrue(message.contains("its own code"), message)
        }
      }
      XCTAssertEqual(gate.check(tool: "Read", input: ["file_path": path(file)], mode: .plan, inline: false), .allow, "reading is fine")
    }
    XCTAssertEqual(gate.check(tool: "Edit", input: ["file_path": path("Sources/Storybook/Stories/X.swift")], mode: .auto, inline: false), .allow,
                   "the rest of the allowlist stays writable")
    guard case .deny = gate.check(tool: "Bash", input: ["command": "cp /tmp/x Sources/MetalGraphicsAgent/AgentSession.swift"], mode: .auto, inline: false) else {
      return XCTFail("a command that writes the agent's code is denied, even when it matches an auto command")
    }
    guard case .deny = gate.check(tool: "Bash", input: ["command": .string("rm -rf \(root.path)/Sources/Storybook/Agent")], mode: .ask, inline: false) else {
      return XCTFail("absolute paths count too")
    }
    XCTAssertEqual(gate.check(tool: "Bash", input: ["command": "grep -rn Session Sources/MetalGraphicsAgent | head"], mode: .auto, inline: false), .allow,
                   "read-only commands may read it")
    XCTAssertEqual(gate.check(tool: "Bash", input: ["command": "swift build"], mode: .auto, inline: false), .allow)
  }

  func testTheAnswerHasThePromptToolShape() {
    XCTAssertEqual(AgentPermissionGate.answer(true, input: ["a": 1]), ["behavior": "allow", "updatedInput": ["a": 1]])
    XCTAssertEqual(AgentPermissionGate.answer(false, input: [:], message: "no"), ["behavior": "deny", "message": "no"])
  }

  func testCommandLineForBuiltInsUsesThePromptToolAndNoSettingsFiles() {
    let profile = AgentLaunchProfile(toolServer: "storybook", builtIns: ["Read", "Edit"], projectRoot: root)
    let arguments = ClaudeCommand.arguments(profile: profile, session: UUID(), resume: false, model: nil, systemPrompt: "x",
                                            mcpConfig: URL(fileURLWithPath: "/tmp/m.json"), tools: ["story_select"])
    XCTAssertFalse(arguments.contains("--restricted"))
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--tools")! + 1], "Read,Edit")
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--permission-prompt-tool")! + 1], "mcp__storybook__approve")
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--setting-sources")! + 1], "", "CLAUDE.md and skills are named in the prompt, not loaded")
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--permission-mode")! + 1], "default")
    XCTAssertTrue(arguments.contains("mcp__storybook__story_select"))
    XCTAssertTrue(arguments.contains("--disable-slash-commands"))

    let isolated = ClaudeCommand.arguments(profile: AgentLaunchProfile(toolServer: "renderer"), session: UUID(), resume: true, model: "sonnet",
                                           systemPrompt: "x", mcpConfig: URL(fileURLWithPath: "/tmp/m.json"), tools: ["a"])
    XCTAssertTrue(isolated.contains("--restricted"))
    XCTAssertEqual(isolated[isolated.firstIndex(of: "--setting-sources")! + 1], "")
    XCTAssertEqual(isolated.last, "sonnet")

    let effort = ClaudeCommand.arguments(profile: AgentLaunchProfile(toolServer: "renderer"), session: UUID(), resume: false, model: "claude-opus-5-5",
                                         effort: .max, systemPrompt: "x", mcpConfig: URL(fileURLWithPath: "/tmp/m.json"), tools: ["a"])
    XCTAssertEqual(Array(effort.suffix(4)), ["--model", "claude-opus-5-5", "--effort", "max"])
  }
}

final class AgentReferenceKindsTests: XCTestCase {
  func testStorybookAndModuleURIsRoundTrip() {
    let references: [AgentReference] = [
      .component("Button"), .story("Button", "Primary Large"), .canvas("Button", "Primary", path: ["0", "2", "label:Save"]),
      .arg("Button", "Primary", "title"), .golden("ListRow", "Default", dark: true), .parity("ListRow"),
      .source("Sources/Storybook/Stories/ChatStories.swift", lines: 40...80), .source("Package.swift"),
      .board(canvas: "MetalGraphics Frosted Glass", board: "Inline prompt"), .check(turn: 3, index: 2), .event(7),
    ]
    for reference in references {
      XCTAssertEqual(AgentReference.parse(reference.uri), reference, reference.uri)
    }
    XCTAssertEqual(AgentReference.story("Button", "Primary Large").uri, "mg://story/Button/Primary%20Large")
    XCTAssertEqual(AgentReference.source("Sources/A.swift", lines: 4...4).uri, "mg://source/Sources/A.swift#L4")
    XCTAssertEqual(AgentReference.canvas("Button", "Primary", path: ["0", "1"]).segments, ["Button", "Primary", "0", "1"])
  }

  func testMalformedStorybookURIsAreRejected() {
    for bad in ["mg://story/Button", "mg://golden/Button/Primary/sepia", "mg://source/../etc/passwd", "mg://arg/Button/Primary",
                "mg://event/0", "mg://check/1", "mg://component/", "mg://board/OnlyOne"] {
      XCTAssertNil(AgentReference.parse(bad), bad)
    }
  }

  func testTheDecoderTreatsAnyAppServerAlike() {
    let line = #"{"type":"system","subtype":"init","session_id":"s","tools":[],"mcp_servers":[{"name":"storybook","status":"connected"}]}"#
    XCTAssertEqual(ClaudeStreamDecoder.decode(Data(line.utf8)), .initialized(sessionID: "s", tools: [], toolsConnected: true))
    let failed = #"{"type":"system","subtype":"init","session_id":"s","tools":[],"mcp_servers":[{"name":"storybook","status":"failed"}]}"#
    XCTAssertEqual(ClaudeStreamDecoder.decode(Data(failed.utf8)), .initialized(sessionID: "s", tools: [], toolsConnected: false))
  }

  func testCatalogRelations() {
    let catalog = AgentToolCatalog(definitions: [
      AgentToolDefinition(name: "story_select", description: "", schema: [:], effect: .view),
      AgentToolDefinition(name: "story_inspect", description: "", schema: [:], effect: .readOnly),
    ], relations: ["golden_update": "recorded"])
    XCTAssertEqual(catalog.relation("story_select"), "changed")
    XCTAssertEqual(catalog.relation("story_inspect"), "read")
    XCTAssertEqual(catalog.relation("golden_update"), "recorded")
    XCTAssertEqual(catalog.relation("Edit"), "edited")
    XCTAssertEqual(catalog.relation("Read"), "read")
  }
}
