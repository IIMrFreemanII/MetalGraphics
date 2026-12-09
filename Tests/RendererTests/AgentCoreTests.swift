import Foundation
import MetalGraphicsAutomation
@testable import Renderer
import XCTest

final class AgentReferenceTests: XCTestCase {
  func testURIsRoundTrip() {
    let id = UUID()
    let references: [AgentReference] = [
      .object(id), .light(id), .viewport("view 1"), .view(turn: 3, index: 2), .shader("Scene.metal"),
      .shader("Scene.metal", lines: 40...80), .shader("Scene.metal", lines: 12...12), .shaderError("Scene.metal", index: 2),
      .image("abc.png"), .render(turn: 1, index: 4), .turn(7), .tool(turn: 2, callID: "toolu_01AB"),
    ]
    for reference in references {
      XCTAssertEqual(AgentReference.parse(reference.uri), reference, reference.uri)
    }
    XCTAssertEqual(AgentReference.shader("Scene.metal", lines: 40...80).uri, "mg://shader/Scene.metal#L40-L80")
    XCTAssertEqual(AgentReference.parse("mg://shader/Scene.metal#L40-80")?.lines, 40...80)
  }

  func testMalformedAndForeignURIsAreRejected() {
    for text in ["mg://object/not-a-uuid", "https://example.com", "mg://planet/1", "mg://shader/../etc/passwd",
                 "mg://shader/Secrets.swift", "mg://turn/0", "mg://render/1", "mg://shader/Scene.metal#L80-L40", ""] {
      XCTAssertNil(AgentReference.parse(text), text)
    }
  }

  func testLinksAreFoundInMarkdown() {
    let id = UUID()
    let links = AgentReference.links(in: "Moved [Cube](mg://object/\(id.uuidString)) near [docs](https://x.y) and [t](mg://turn/2).")
    XCTAssertEqual(links.map(\.label), ["Cube", "t"])
    XCTAssertEqual(links.map(\.reference), [.object(id), .turn(2)])
  }

  func testChatTitlesDropLinkTargets() {
    XCTAssertEqual(AgentPrompts.title(for: "Make [Cube](mg://object/123) red"), "Make Cube red")
  }
}

final class ClaudeStreamDecoderTests: XCTestCase {
  func testRecordedSpikeLinesDecode() {
    let lines = [
      #"{"type":"system","subtype":"init","session_id":"s1","tools":["mcp__renderer__scene_inspect"],"mcp_servers":[{"name":"renderer","status":"connected"}]}"#,
      #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"mcp__renderer__scene_inspect","input":{}}}}"#,
      #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"mcp__renderer__scene_inspect","input":{"ids":["a"]}}]}}"#,
      #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":[{"type":"text","text":"ok"}]}]}}"#,
      #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}}"#,
      #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}}"#,
      #"{"type":"system","subtype":"thinking_tokens","estimated_tokens":249}"#,
      #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"The cube"}}}"#,
      #"{"type":"system","subtype":"api_retry","attempt":2,"error":"authentication_failed"}"#,
      #"{"type":"result","subtype":"success","is_error":false,"result":"done","total_cost_usd":0.5,"session_id":"s1"}"#,
    ]
    var decoder = ClaudeStreamDecoder()
    // Split across arbitrary byte boundaries.
    let bytes = Array((lines.joined(separator: "\n") + "\n").utf8)
    var events: [ClaudeEvent] = []
    for chunk in stride(from: 0, to: bytes.count, by: 37) {
      events += decoder.feed(bytes[chunk..<min(chunk + 37, bytes.count)])
    }
    XCTAssertEqual(events, [
      .initialized(sessionID: "s1", tools: ["mcp__renderer__scene_inspect"], toolsConnected: true),
      .blockStarted(index: 0, kind: .toolUse(id: "toolu_1", name: "mcp__renderer__scene_inspect")),
      .assistant(blocks: [.toolUse(id: "toolu_1", name: "mcp__renderer__scene_inspect", input: ["ids": ["a"]])]),
      .toolResult(toolUseID: "toolu_1", isError: false, text: "ok"),
      .blockStarted(index: 0, kind: .thinking),
      .thinkingDelta(index: 0, text: "hmm"),
      .thinkingTokens(249),
      .textDelta(index: 1, text: "The cube"),
      .retrying(attempt: 2, error: "authentication_failed"),
      .result(.init(subtype: "success", isError: false, text: "done", costUSD: 0.5, sessionID: "s1", errors: [])),
    ])
  }

  func testAnUnterminatedLastLineIsDecodedOnFinish() {
    var decoder = ClaudeStreamDecoder()
    XCTAssertEqual(decoder.feed(Array(#"{"type":"result","subtype":"success","is_error":false}"#.utf8)), [])
    XCTAssertEqual(decoder.finish().count, 1)
  }

  func testCommandLineKeepsOnlyTheRendererTools() {
    let arguments = ClaudeCommand.arguments(session: UUID(), resume: true, model: "sonnet", systemPrompt: "x",
                                            mcpConfig: URL(fileURLWithPath: "/tmp/m.json"), tools: ["scene_inspect", "select"])
    XCTAssertTrue(arguments.contains("--restricted"))
    XCTAssertFalse(arguments.contains("--safe-mode"), "Safe mode drops the --mcp-config server")
    XCTAssertTrue(arguments.contains("mcp__renderer__scene_inspect,mcp__renderer__select"))
    XCTAssertTrue(arguments.contains("--resume"))
    XCTAssertEqual(arguments.last, "sonnet")
    let environment = ClaudeCommand.environment(base: ["CLAUDECODE": "1", "PATH": "/bin"])
    XCTAssertNil(environment["CLAUDECODE"])
    XCTAssertEqual(environment["PATH"], "/bin")
  }
}

final class AgentToolBridgeTests: XCTestCase {
  func testTheBridgeAnswersMCPAndRelaysCallsWithItsToken() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("mgb-\(UUID().uuidString.prefix(6)).sock").path
    let server = try AutomationSocketServer(socketPath: path) { request in
      guard request["token"] == "secret" else { return ["error": ["code": "denied", "message": "bad token"]] }
      switch request["op"].string {
      case "tools": return ["tools": [["name": "echo", "inputSchema": ["type": "object"]]]]
      default: return ["content": [["type": "text", "text": request["arguments"]["say"]]], "isError": false]
      }
    }
    defer { server.stop() }
    var session = AgentToolBridge.Session(socketPath: path, token: "secret")
    let initialize = session.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
    XCTAssertEqual(initialize?["result"]["protocolVersion"], "2025-06-18")
    XCTAssertNil(session.respond(to: ["jsonrpc": "2.0", "method": "notifications/initialized"]))
    let list = session.respond(to: ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
    XCTAssertEqual(list?["result"]["tools"].array?.first?["name"], "echo")
    let call = session.respond(to: ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "echo", "arguments": ["say": "hi"]]])
    XCTAssertEqual(call?["result"]["content"].array?.first?["text"], "hi")

    var intruder = AgentToolBridge.Session(socketPath: path, token: "guess")
    let refused = intruder.respond(to: ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "echo", "arguments": [:]]])
    XCTAssertEqual(refused?["result"]["isError"], true)
  }
}

final class AgentToolHostStaticTests: XCTestCase {
  func testEveryToolHasAnObjectSchemaAndAUniqueName() {
    let names = AgentToolHost.names
    XCTAssertEqual(Set(names).count, names.count)
    for tool in AgentToolHost.definitions {
      XCTAssertEqual(tool.schema["type"], "object", tool.name)
      XCTAssertFalse(tool.description.isEmpty, tool.name)
    }
  }

  func testTheUIToolsAreOfferedAndRefuseTheChatPanel() {
    for name in AgentUITools.names { XCTAssertNotNil(AgentToolHost.catalog.definition(name), name) }
    XCTAssertEqual(AgentToolHost.catalog.definition("ui_act")?.effect, .view)
    XCTAssertTrue(AgentToolHost.uiRefusals.inside.contains("ChatPanel"))
  }

  func testCompileErrorsAndChangedLines() {
    let errors = AgentToolHost.compileErrors("program_source:12:5: error: use of undeclared identifier 'x'\nnote: something")
    XCTAssertEqual(errors, ["line 12:5: use of undeclared identifier 'x'"])
    XCTAssertEqual(AgentToolHost.changedLines(old: "a\nb\nc\nd", new: "a\nB\nC\nd"), 2...3)
    XCTAssertEqual(AgentToolHost.changedLines(old: "a\nb", new: "a\nx\nb"), 2...2)
  }
}
