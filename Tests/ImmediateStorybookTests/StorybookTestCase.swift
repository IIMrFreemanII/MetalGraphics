@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import XCTest

/// The immediate Storybook, launched in memory for each test: its window in a `HeadlessApp`
/// with a fresh state, as a new process starts. The window is driven through the same
/// automation backend MCP uses, by label.
@MainActor
class StorybookTestCase: XCTestCase {
  private(set) var app: HeadlessApp!
  private(set) var backend: HeadlessAutomation!

  override func setUp() async throws {
    try await super.setUp()
    self.app = HeadlessApp(scenes: Scenes.all, screenSize: float2(1600, 1000))
    Scenes.resetForTesting()
    self.app.launch()
    self.backend = HeadlessAutomation(app: self.app)
    self.settle()
  }

  override func tearDown() async throws {
    self.app.close()
    self.app = nil
    self.backend = nil
    try await super.tearDown()
  }

  var window: HeadlessWindow { self.app.window(Scenes.main.id)! }

  func settle(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertNotNil(self.app.settle(), "the window never went idle", file: file, line: line)
  }

  /// Quits and relaunches the app: the window reopens from its storage.
  func relaunch() {
    self.app.relaunch { Scenes.resetForTesting() }
    self.backend = HeadlessAutomation(app: self.app)
    self.settle()
  }

  // MARK: By label

  @discardableResult
  func act(_ action: String, _ label: String, _ fields: [String: AutomationValue] = [:]) async throws -> AutomationValue {
    var request: [String: AutomationValue] = ["op": "act", "action": .string(action), "label": .string(label)]
    request.merge(fields) { _, new in new }
    let result = try await self.backend.execute(.object(request))
    self.settle()
    return result
  }

  func tap(_ label: String) async throws {
    try await self.act("click", label)
  }

  /// The items with this label, as automation lists them.
  func items(_ label: String) async -> [AutomationValue] {
    let result = try? await self.backend.execute(["op": "inspect", "label": .string(label)])
    return result?["elements"].array ?? []
  }

  func shows(_ label: String) async -> Bool {
    await !self.items(label).isEmpty
  }

  func expectShows(_ label: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async {
    let shown = await self.shows(label)
    XCTAssertTrue(shown, message.isEmpty ? "the window shows no \"\(label)\"" : message, file: file, line: line)
  }

  /// Every item the window lists.
  func allItems() async throws -> [AutomationValue] {
    try await self.backend.execute(["op": "inspect"])["elements"].array ?? []
  }

  func selection() -> StoryID { Store.read { $0.selection } }

  func call(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookAutomation.commands[name], name)
    let result = try await command(arguments)
    self.settle()
    return result
  }
}
