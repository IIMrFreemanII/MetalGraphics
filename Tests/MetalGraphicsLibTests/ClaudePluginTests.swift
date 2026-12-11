import Foundation
import XCTest

/// The Claude plugin in `ClaudePlugin/` (the skills and MCP server every app built on the library
/// gets; docs/ConsumerProjectsPlan.md). An app reads it with only the plugin folder copied and the
/// library's checkout beside it, so its files may name library paths only as `<MetalGraphics>/…`,
/// and those must exist.
final class ClaudePluginTests: XCTestCase {
  static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let plugin = root.appendingPathComponent("ClaudePlugin")

  /// An app's own folders, which plugin text may name bare.
  static let appPaths = ["MyApp", "<App>", "SmokeChecks", "SmokeScenarios"]

  func testManifestsAgree() throws {
    let manifest = try json(Self.plugin.appendingPathComponent(".claude-plugin/plugin.json"))
    let marketplace = try json(Self.root.appendingPathComponent(".claude-plugin/marketplace.json"))
    let entries = try XCTUnwrap(marketplace["plugins"] as? [[String: Any]])
    let entry = try XCTUnwrap(entries.first { $0["name"] as? String == manifest["name"] as? String })
    XCTAssertEqual(entry["source"] as? String, "./ClaudePlugin")
    XCTAssertEqual(entry["version"] as? String, manifest["version"] as? String, "marketplace and plugin.json versions")
    let servers = try json(Self.plugin.appendingPathComponent(".mcp.json"))["mcpServers"] as? [String: [String: Any]]
    let command = try XCTUnwrap(servers?["metalgraphics"]?["command"] as? String)
    let script = command.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: Self.plugin.path)
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: script), "\(command) is not an executable in the plugin")
  }

  func testSkillsAreNamedAfterTheirFolders() throws {
    for skill in try skillFolders() {
      let text = try String(contentsOf: skill.appendingPathComponent("SKILL.md"), encoding: .utf8)
      XCTAssertTrue(text.contains("\nname: \(skill.lastPathComponent)\n"), "\(skill.lastPathComponent)/SKILL.md names another skill")
    }
  }

  /// Every `<MetalGraphics>/path` a plugin file names exists in the library.
  func testLibraryPathsExist() throws {
    for file in try markdownFiles() {
      let text = try String(contentsOf: file, encoding: .utf8)
      for path in Set(Self.matches(#"`<MetalGraphics>/([A-Za-z0-9_./-]+?)`"#, in: text)) {
        XCTAssertTrue(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(path).path),
                      "\(relative(file)) names <MetalGraphics>/\(path), which does not exist")
      }
    }
  }

  /// A bare `Sources/…` in plugin text would be read against the app's own folder.
  func testNoBareLibraryPaths() throws {
    for file in try markdownFiles() {
      let text = try String(contentsOf: file, encoding: .utf8)
      let regex = try NSRegularExpression(pattern: #"`((?:Sources|Tests|docs|Tools|Examples|\.claude)/[^`]*)`"#)
      for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        guard let range = Range(match.range(at: 1), in: text), let whole = Range(match.range, in: text) else { continue }
        let path = String(text[range])
        // "the app's `docs/Automation.md`" names the app's own file.
        let before = text[text.index(whole.lowerBound, offsetBy: -min(8, text.distance(from: text.startIndex, to: whole.lowerBound)))..<whole.lowerBound]
        guard !Self.appPaths.contains(where: path.contains), !before.contains("app's") else { continue }
        XCTFail("\(relative(file)) names `\(path)` bare: write `<MetalGraphics>/\(path)` for the library's, or say it is the app's")
      }
    }
  }

  /// Relative links stay inside the plugin: nothing outside it is copied to an app.
  func testRelativeLinksResolveInsideThePlugin() throws {
    for file in try markdownFiles() {
      let text = try String(contentsOf: file, encoding: .utf8)
      for link in Self.matches(#"\]\(([^)#\s]+)(?:#[^)]*)?\)"#, in: text) where !link.contains("://") {
        let target = file.deletingLastPathComponent().appendingPathComponent(link).standardizedFileURL
        XCTAssertTrue(target.path.hasPrefix(Self.plugin.standardizedFileURL.path + "/"), "\(relative(file)) links outside the plugin: \(link)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path), "\(relative(file)) links to a missing \(link)")
      }
    }
  }

  /// The repository's own skill of the same name sends a session here first, so the two are read
  /// together and the plugin's stays the one source.
  func testRepositorySkillsPointAtThePlugin() throws {
    for skill in try skillFolders() {
      let name = skill.lastPathComponent
      let own = Self.root.appendingPathComponent(".claude/skills/\(name)/SKILL.md")
      guard FileManager.default.fileExists(atPath: own.path) else { continue }
      let text = try String(contentsOf: own, encoding: .utf8)
      XCTAssertTrue(text.contains("ClaudePlugin/skills/\(name)/SKILL.md"), ".claude/skills/\(name) does not point at the plugin's")
    }
  }

  // MARK: - Helpers

  private func skillFolders() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: Self.plugin.appendingPathComponent("skills"), includingPropertiesForKeys: nil)
      .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("SKILL.md").path) }
  }

  private func markdownFiles() throws -> [URL] {
    let files = FileManager.default.enumerator(at: Self.plugin, includingPropertiesForKeys: nil)
    var found: [URL] = []
    while let url = files?.nextObject() as? URL {
      if url.pathExtension == "md" { found.append(url) }
    }
    XCTAssertFalse(found.isEmpty)
    return found
  }

  private func relative(_ url: URL) -> String {
    String(url.standardizedFileURL.path.dropFirst(Self.root.standardizedFileURL.path.count + 1))
  }

  private func json(_ url: URL) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], url.path)
  }

  static func matches(_ pattern: String, in text: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern)
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      Range($0.range(at: 1), in: text).map { String(text[$0]) }
    }
  }
}
