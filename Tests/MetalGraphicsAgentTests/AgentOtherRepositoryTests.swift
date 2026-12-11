import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// An app in a repository of its own, beside the library (docs/ConsumerProjectsPlan.md, phase 6):
/// the agent finds its package, reads the library's plugin skills and sources but never changes
/// the library, and refuses an app built against another link protocol.
final class AgentOtherRepositoryTests: XCTestCase {
  private var app: URL!
  private var library: URL!

  override func setUpWithError() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("agent-other-\(UUID().uuidString)", isDirectory: true)
    app = base.appendingPathComponent("MyApp", isDirectory: true)
    library = base.appendingPathComponent("MetalGraphics", isDirectory: true)
    let skill = library.appendingPathComponent("ClaudePlugin/skills/ui-authoring")
    for folder in [app.appendingPathComponent("Sources/MyApp"), skill, library.appendingPathComponent("Sources/MetalGraphicsAgent")] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try "// swift-tools-version: 6.3".write(to: app.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
    try "---\nname: ui-authoring\ndescription: How UI is written. Use before writing any view.\n---\n"
      .write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    addTeardownBlock { try? FileManager.default.removeItem(at: base) }
  }

  func testThePackageIsTheNearestFolderWithAManifest() {
    let file = app.appendingPathComponent("Sources/MyApp/App.swift").path
    XCTAssertEqual(AgentProjectRoot.package(containing: file)?.standardizedFileURL, app.standardizedFileURL)
    XCTAssertNotNil(AgentProjectRoot.library, "the tests run from a checkout")
    XCTAssertNotNil(AgentProjectRoot.pluginSkills)
  }

  func testThePromptNamesTheLibrarysSkillsForAnAppElsewhere() {
    let prompt = AgentPrompts.repository(root: app, library: library)
    XCTAssertTrue(prompt.contains("ClaudePlugin/skills/<name>/SKILL.md"), prompt)
    XCTAssertTrue(prompt.contains("  - ui-authoring: Use before writing any view."), prompt)
    XCTAssertTrue(prompt.contains("`<MetalGraphics>` is \(library.path)"), prompt)
    XCTAssertEqual(AgentPrompts.repository(root: library, library: library).contains("library's skills"), false,
                   "the library's own sessions list its .claude/skills only")
  }

  func testTheLibraryIsReadableNeverWritable() {
    let gate = AgentPermissionGate(root: app, rules: AgentBuiltInRules(writeFolders: ["Sources"]), library: library)
    let inLibrary = library.appendingPathComponent("ClaudePlugin/skills/ui-authoring/SKILL.md").path
    XCTAssertEqual(gate.check(tool: "Read", input: ["file_path": .string(inLibrary)], mode: .auto, inline: false), .allow)
    guard case .deny(let message) = gate.check(tool: "Edit", input: ["file_path": .string(inLibrary)], mode: .auto, inline: false) else {
      return XCTFail("an edit in the library is refused")
    }
    XCTAssertTrue(message.contains("MetalGraphics library"), message)
    XCTAssertEqual(gate.check(tool: "Read", input: ["file_path": "/etc/hosts"], mode: .auto, inline: false),
                   .deny("/etc/hosts is outside the project. Read only inside \(gate.root.path) and the library at \(gate.library!.path)."))
    let command = "rm -rf \(library.appendingPathComponent("Sources/MetalGraphicsAgent").path)"
    guard case .deny = gate.check(tool: "Bash", input: ["command": .string(command)], mode: .auto, inline: false) else {
      return XCTFail("a command naming the agent's own code in the library is refused")
    }
  }

  func testTheLibraryIsNoExtraRootInItsOwnRepository() {
    XCTAssertNil(AgentPermissionGate(root: library, rules: .none, library: library).library)
  }

  func testClaudeCodeCanReadTheLibraryFromAnAppElsewhere() {
    let profile = AgentLaunchProfile(toolServer: "myapp", projectRoot: app)
    XCTAssertEqual(ClaudeCommand.libraryFolder(for: profile, library: library), library)
    XCTAssertNil(ClaudeCommand.libraryFolder(for: AgentLaunchProfile(toolServer: "lib", projectRoot: library), library: library))
  }

  func testAnAppOnAnotherLinkProtocolIsRefused() {
    XCTAssertNoThrow(try RemoteAppHost.checkProtocol(["appName": "MyApp", "protocol": .number(Double(AgentLinkWire.protocolVersion))]))
    XCTAssertThrowsError(try RemoteAppHost.checkProtocol(["appName": "MyApp"])) { error in
      XCTAssertEqual((error as? AutomationError)?.code, "protocol_mismatch")
      XCTAssertTrue("\(error)".contains("MyApp was built against another MetalGraphics"), "\(error)")
    }
    XCTAssertThrowsError(try RemoteAppHost.checkProtocol(["appName": "MyApp", "protocol": .number(Double(AgentLinkWire.protocolVersion + 1))]))
  }
}
