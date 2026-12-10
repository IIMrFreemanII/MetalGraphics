import EditorCore
import Foundation
import MetalGraphicsAgent
@testable import MetalGraphicsAgentCode
import MetalGraphicsAutomationProtocol
import XCTest

/// The `code_*` tools against a fake language service over a temporary package: a symbol found
/// on its line, files opened (and sent again when they change), definitions and references as
/// source references with their lines, hovers, diagnostics, and files outside the package refused.
final class AgentCodeToolsTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("code-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources/Kit"), withIntermediateDirectories: true)
    try "struct Greeter {\n  func greet() -> String { name }\n  let name = \"Ada\"\n}\n".write(
      to: root.appendingPathComponent("Sources/Kit/Greeter.swift"), atomically: true, encoding: .utf8)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

  private func json(_ outcome: AgentToolOutcome?) throws -> AutomationValue {
    try JSONDecoder().decode(AutomationValue.self, from: Data(try XCTUnwrap(outcome).recordText.utf8))
  }

  func testPositionsComeFromALineAndASymbolOrColumn() throws {
    let text = "let x = names\nfunc greet(name: String) { name }\n"
    XCTAssertEqual(try AgentCodeTools.position(["line": 2, "symbol": "name"], in: text), LSPPosition(line: 1, character: 11), "a whole word, not inside names")
    XCTAssertEqual(try AgentCodeTools.position(["line": 2, "column": 6], in: text), LSPPosition(line: 1, character: 5))
    XCTAssertEqual(try AgentCodeTools.position(["symbol": "greet"], in: text), LSPPosition(line: 1, character: 5))
    XCTAssertThrowsError(try AgentCodeTools.position(["line": 9, "column": 1], in: text))
    XCTAssertThrowsError(try AgentCodeTools.position(["line": 1, "symbol": "greet"], in: text))
  }

  func testDefinitionAndReferencesComeBackAsSourceReferences() async throws {
    let fake = FakeService()
    let path = root.appendingPathComponent("Sources/Kit/Greeter.swift").resolvingSymlinksInPath().path
    fake.locations = [LSPLocation(uri: LSPURI.uri(path), range: LSPRange(start: LSPPosition(line: 2, character: 6), end: LSPPosition(line: 2, character: 10)))]
    let tools = AgentCodeTools(root: root) { _, _ in fake }
    let definition = try json(await tools.call("code_definition", ["file": "Sources/Kit/Greeter.swift", "line": 2, "symbol": "name"]))
    let first = try XCTUnwrap(definition["locations"].array?.first)
    XCTAssertEqual(first["file"], "Sources/Kit/Greeter.swift")
    XCTAssertEqual(first["line"], 3)
    XCTAssertEqual(first["text"], "let name = \"Ada\"")
    XCTAssertEqual(first["uri"], "mg://source/Sources/Kit/Greeter.swift#L3")
    XCTAssertEqual(fake.asked.last?.position, LSPPosition(line: 1, character: 27))
    XCTAssertEqual(fake.openedVersions, [1])

    _ = await tools.call("code_references", ["file": "Sources/Kit/Greeter.swift", "symbol": "Greeter"])
    XCTAssertEqual(fake.asked.last?.method, "references")
    XCTAssertEqual(fake.openedVersions, [1], "an unchanged file is not sent again")
    try "struct Greeter {}\n".write(to: root.appendingPathComponent("Sources/Kit/Greeter.swift"), atomically: true, encoding: .utf8)
    _ = await tools.call("code_hover", ["file": "Sources/Kit/Greeter.swift", "symbol": "Greeter"])
    XCTAssertEqual(fake.replacedVersions, [2], "a changed file is sent again")
  }

  func testEmptyAnswersSayToBuildAndHoversAreText() async throws {
    let fake = FakeService()
    fake.hover = "struct Greeter"
    let tools = AgentCodeTools(root: root) { _, _ in fake }
    let none = try json(await tools.call("code_references", ["file": "Sources/Kit/Greeter.swift", "symbol": "greet"]))
    XCTAssertEqual(none["count"], 0)
    XCTAssertTrue(none["note"].string?.contains("build") == true)
    let hover = await tools.call("code_hover", ["file": "Sources/Kit/Greeter.swift", "symbol": "Greeter"])
    XCTAssertEqual(hover?.recordText, "struct Greeter")
  }

  func testDiagnosticsWaitForTheServerToPublish() async throws {
    let fake = FakeService()
    fake.publishOnOpen = [LSPDiagnostic(range: LSPRange(start: LSPPosition(line: 1, character: 2), end: LSPPosition(line: 1, character: 3)),
                                        severity: .error, message: "cannot find 'x' in scope")]
    let tools = AgentCodeTools(root: root) { _, _ in fake }
    let result = try json(await tools.call("code_diagnostics", ["file": "Sources/Kit/Greeter.swift"]))
    let first = try XCTUnwrap(result["diagnostics"].array?.first)
    XCTAssertEqual(first["line"], 2)
    XCTAssertEqual(first["severity"], "error")
    XCTAssertEqual(first["uri"], "mg://source/Sources/Kit/Greeter.swift#L2")
  }

  func testFilesOutsideThePackageAreRefused() async {
    let tools = AgentCodeTools(root: root) { _, _ in FakeService() }
    let outside = await tools.call("code_hover", ["file": "../../etc/hosts", "line": 1, "column": 1])
    XCTAssertEqual(outside?.isError, true)
    XCTAssertTrue(outside?.recordText.contains("outside") == true)
    let missing = await tools.call("code_hover", ["file": "Sources/Nope.swift", "line": 1, "column": 1])
    XCTAssertEqual(missing?.isError, true)
    let other = await tools.call("ui_inspect", [:])
    XCTAssertNil(other)
  }
}

/// Answers at once, and records what it was asked.
private final class FakeService: LanguageService, @unchecked Sendable {
  var locations: [LSPLocation] = []
  var hover: String?
  var publishOnOpen: [LSPDiagnostic]?
  var asked: [(method: String, position: LSPPosition)] = []
  var openedVersions: [Int] = []
  var replacedVersions: [Int] = []
  var onDiagnostics: (@Sendable (String, Int?, [LSPDiagnostic]) -> Void)?
  var onLog: (@Sendable (String) -> Void)?
  var isAlive: Bool { true }

  func open(path: String, text: String, version: Int) {
    openedVersions.append(version)
    if let publishOnOpen { let handler = onDiagnostics; DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { handler?(path, version, publishOnOpen) } }
  }
  func change(path: String, version: Int, edits: [LSPTextEdit]) {}
  func replace(path: String, version: Int, text: String) { replacedVersions.append(version) }
  func save(path: String) {}
  func close(path: String) {}
  func completion(path: String, at position: LSPPosition, reply: @escaping @Sendable ([LSPCompletionItem]) -> Void) -> Int { reply([]); return 0 }
  func hover(path: String, at position: LSPPosition, reply: @escaping @Sendable (String?) -> Void) {
    asked.append(("hover", position)); reply(hover)
  }
  func definition(path: String, at position: LSPPosition, reply: @escaping @Sendable ([LSPLocation]) -> Void) {
    asked.append(("definition", position)); reply(locations)
  }
  func references(path: String, at position: LSPPosition, includeDeclaration: Bool, reply: @escaping @Sendable ([LSPLocation]) -> Void) {
    asked.append(("references", position)); reply(locations)
  }
  func cancel(_ request: Int) {}
  func shutdown() {}
}
