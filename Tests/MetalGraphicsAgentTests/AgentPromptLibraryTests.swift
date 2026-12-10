import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// The saved-prompt library, its file, and the `chat.prompts`, `chat.savePrompt` and `chat.deletePrompt` commands.
@MainActor
final class AgentPromptLibraryTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("AgentPromptLibraryTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  func testSavedPromptsLoadInANewInstanceInOrder() {
    let library = AgentPromptLibrary(directory: directory)
    library.save(name: "B", text: "second")
    library.save(name: "A", text: "first")
    let again = AgentPromptLibrary(directory: directory)
    XCTAssertEqual(again.prompts, [AgentSavedPrompt(name: "B", text: "second"), AgentSavedPrompt(name: "A", text: "first")])
    XCTAssertEqual(again.snapshot, again.prompts)
  }

  func testAnExistingNameIsReplacedInPlace() {
    let library = AgentPromptLibrary(directory: directory)
    library.save(name: "One", text: "a")
    library.save(name: "Two", text: "b")
    library.save(name: " One ", text: " changed ")
    XCTAssertEqual(library.prompts.map(\.name), ["One", "Two"])
    XCTAssertEqual(library.prompts.first?.text, "changed")
  }

  func testAnEmptyNameIsTheFirstLineCutTo40Characters() {
    let library = AgentPromptLibrary(directory: directory)
    XCTAssertEqual(library.save(name: "  ", text: "Fix the toolbar\nthen the rest").name, "Fix the toolbar")
    let long = String(repeating: "x", count: 60)
    XCTAssertEqual(library.save(name: "", text: long).name, String(repeating: "x", count: 40))
  }

  func testAnEmptyTextIsRefused() {
    let library = AgentPromptLibrary(directory: directory)
    let result = library.save(name: "Empty", text: "  \n ")
    XCTAssertTrue(result.text.isEmpty)
    XCTAssertTrue(library.prompts.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("prompts.json").path))
  }

  func testDeleteRemovesAndPersists() {
    let library = AgentPromptLibrary(directory: directory)
    library.save(name: "A", text: "a")
    library.save(name: "B", text: "b")
    XCTAssertTrue(library.delete(name: "A"))
    XCTAssertFalse(library.delete(name: "A"))
    XCTAssertEqual(AgentPromptLibrary(directory: directory).prompts.map(\.name), ["B"])
  }

  func testACorruptFileLoadsEmptyAndTheNextSaveRepairsIt() throws {
    try Data("{ not json".utf8).write(to: directory.appendingPathComponent("prompts.json"))
    let library = AgentPromptLibrary(directory: directory)
    XCTAssertTrue(library.prompts.isEmpty)
    library.save(name: "Fresh", text: "text")
    XCTAssertEqual(AgentPromptLibrary(directory: directory).prompts.map(\.name), ["Fresh"])
  }

  func testWithoutAFolderThePromptsStayInMemory() {
    let library = AgentPromptLibrary(directory: nil)
    library.save(name: "A", text: "a")
    XCTAssertEqual(library.prompts.count, 1)
    XCTAssertTrue(AgentPromptLibrary(directory: nil).prompts.isEmpty)
  }

  func testEveryChatOfAStoreSharesOneLibraryAndItsFolder() {
    let store = AgentChatStore(directory: directory)
    let app = FakeApp()
    AgentTests.currentStore = store
    let session = AgentSession(store: store, host: app, environment: [:], transportFactory: { FakeClaude({ @Sendable agent in agent.finish() }) })
    session.prompts.save(name: "Shared", text: "hello")
    XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("prompts.json").path))
    XCTAssertEqual(AgentPromptLibrary(directory: store.directory).prompts.map(\.name), ["Shared"])
    store.select(store.newChat())
    XCTAssertEqual(session.prompts.prompts.map(\.name), ["Shared"])
  }

  func testTheThreeCommands() async throws {
    let store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    let session = AgentSession(store: store, host: FakeApp(), environment: [:], transportFactory: { FakeClaude({ @Sendable agent in agent.finish() }) })
    let commands = AgentAutomation.commands { session }
    func call(_ name: String, _ arguments: AutomationValue = [:]) async throws -> AutomationValue {
      try await XCTUnwrap(commands[name])(arguments)
    }
    var list = try await call("chat.prompts")
    XCTAssertEqual(list["prompts"].array?.count, 0)
    list = try await call("chat.savePrompt", ["text": "Make it red\nand round"])
    XCTAssertEqual(list["prompts"].array?.first?["name"].string, "Make it red")
    XCTAssertEqual(list["prompts"].array?.first?["text"].string, "Make it red\nand round")
    list = try await call("chat.savePrompt", ["name": "Round", "text": "Round the corners"])
    XCTAssertEqual(list["prompts"].array?.compactMap { $0["name"].string }, ["Make it red", "Round"])
    do {
      _ = try await call("chat.savePrompt", ["name": "No text"])
      XCTFail("a missing text is invalid")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_arguments") }
    list = try await call("chat.deletePrompt", ["name": "Round"])
    XCTAssertEqual(list["prompts"].array?.compactMap { $0["name"].string }, ["Make it red"])
    do {
      _ = try await call("chat.deletePrompt", ["name": "Nope"])
      XCTFail("an unknown name is invalid")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_arguments") }
  }
}
