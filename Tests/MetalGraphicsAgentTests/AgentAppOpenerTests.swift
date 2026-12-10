import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// Opening the Agent app for an app with none attached, and the link's queue that asks for it.
@MainActor
final class AgentAppOpenerTests: XCTestCase {
  private struct Started: Equatable {
    var executable: String
    var arguments: [String]
    var folder: String
    var app: String?
  }
  private var requests: [(String, AutomationValue)] = []
  private var started: [Started] = []
  private var agentApp: String?
  private var built = false
  private var clock = Date(timeIntervalSince1970: 1_000)
  private let root = URL(fileURLWithPath: "/tmp/mg-root", isDirectory: true)

  override func setUp() async throws {
    AgentAppOpener.resetForTesting()
    var environment = AgentAppOpener.Environment()
    environment.findAgentApp = { [unowned self] in self.agentApp }
    environment.request = { [unowned self] socket, request in self.requests.append((socket, request)) }
    environment.start = { [unowned self] executable, arguments, folder, variables in
      self.started.append(Started(executable: executable, arguments: arguments, folder: folder.path,
                                  app: variables["METALGRAPHICS_AGENT_APP"]))
    }
    environment.fileExists = { [unowned self] _ in self.built }
    environment.now = { [unowned self] in self.clock }
    AgentAppOpener.environment = environment
  }

  override func tearDown() async throws { AgentAppOpener.resetForTesting() }

  func testARunningAgentAppIsAskedToConnect() {
    agentApp = "/tmp/agent.sock"
    XCTAssertTrue(AgentAppOpener.open(app: "Storybook", sourceRoot: root))
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.0, "/tmp/agent.sock")
    XCTAssertEqual(requests.first?.1["op"].string, "agent.connectTo")
    XCTAssertEqual(requests.first?.1["app"].string, "Storybook")
    XCTAssertEqual(started, [])
  }

  func testWithNoneItStartsTheBuiltExecutable() {
    built = true
    XCTAssertTrue(AgentAppOpener.open(app: "Renderer", sourceRoot: root))
    XCTAssertEqual(started, [Started(executable: "/tmp/mg-root/.build/debug/Agent", arguments: [], folder: "/tmp/mg-root", app: "Renderer")])
    XCTAssertEqual(requests.count, 0)
  }

  func testWithNoExecutableItBuildsAndRunsIt() {
    XCTAssertTrue(AgentAppOpener.open(app: "Storybook", sourceRoot: root))
    XCTAssertEqual(started, [Started(executable: "/usr/bin/env", arguments: ["swift", "run", "Agent"], folder: "/tmp/mg-root", app: "Storybook")])
  }

  func testASecondCallWithin30SecondsStartsNothing() {
    XCTAssertTrue(AgentAppOpener.open(app: "Storybook", sourceRoot: root))
    clock.addTimeInterval(10)
    XCTAssertTrue(AgentAppOpener.open(app: "Storybook", sourceRoot: root))
    XCTAssertEqual(started.count, 1)
    clock.addTimeInterval(25)
    XCTAssertTrue(AgentAppOpener.open(app: "Storybook", sourceRoot: root))
    XCTAssertEqual(started.count, 2, "after 30 s it starts another")
  }

  func testWithNoSourceRootAndNoAgentAppItCannotOpen() {
    XCTAssertFalse(AgentAppOpener.open(app: "Storybook", sourceRoot: nil))
    XCTAssertEqual(started, [])
  }

  // MARK: - The link's queue

  private func server() -> AgentLinkServer {
    AgentLinkServer(host: FakeApp(), store: AgentChatStore(directory: nil))
  }

  func testAnUnservedLinkQueuesNothingAndDoesNotOpen() {
    let link = server()
    var calls = 0
    link.openAgentApp = { calls += 1; return true }
    XCTAssertFalse(link.forward(text: "Explain", mode: .ask, references: []))
    XCTAssertEqual(calls, 0)
  }

  func testAServedLinkOpensTheAgentAppAndKeepsTheMessageForIt() async throws {
    let link = server()
    link.servesForTesting = true
    var calls = 0
    link.openAgentApp = { calls += 1; return true }
    XCTAssertTrue(link.forward(text: "Explain", mode: .ask, references: []))
    XCTAssertEqual(calls, 1)
    let taken = await link.handle(["op": "agent.inbox.take", "afterEvent": 0])
    XCTAssertEqual(taken["messages"].array?.first?["text"].string, "Explain")
  }

  func testAnOpenerThatCannotOpenQueuesNothing() {
    let link = server()
    link.servesForTesting = true
    link.openAgentApp = { false }
    XCTAssertFalse(link.forward(text: "Explain", mode: nil, references: []))
  }

  func testEventsOnlyLeavesTheMessagesForTheNextTake() async throws {
    let link = server()
    link.servesForTesting = true
    link.openAgentApp = { true }
    XCTAssertTrue(link.forward(text: "Explain", mode: nil, references: []))
    let first = await link.handle(["op": "agent.inbox.take", "afterEvent": 0, "eventsOnly": true])
    XCTAssertEqual(first["messages"].array?.count, 0)
    let second = await link.handle(["op": "agent.inbox.take", "afterEvent": 0])
    XCTAssertEqual(second["messages"].array?.first?["text"].string, "Explain")
  }

  func testTheQueueKeepsTheNewest50() async throws {
    let link = server()
    link.servesForTesting = true
    link.openAgentApp = { true }
    for i in 0..<60 { link.queue(["kind": "message", "text": .string("m\(i)")]) }
    let taken = await link.handle(["op": "agent.inbox.take", "afterEvent": 0])
    let texts = (taken["messages"].array ?? []).compactMap { $0["text"].string }
    XCTAssertEqual(texts.count, 50)
    XCTAssertEqual(texts.first, "m10")
  }
}
