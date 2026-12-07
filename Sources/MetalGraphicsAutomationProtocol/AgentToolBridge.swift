import Foundation

/// A stdio MCP server that relays an agent CLI's tool calls to the app that started it.
///
/// The app opens a private socket for one turn (`AutomationSocketServer(socketPath:handler:)`)
/// and names it, with a token, in the MCP config it gives the CLI. The CLI starts this bridge
/// as its MCP server; the bridge answers the MCP handshake itself and forwards `tools/list` and
/// `tools/call` to the app as `{"op": "tools"}` and `{"op": "call", "name", "arguments"}`, each
/// carrying the token. The app returns MCP content as is, so images pass straight through.
public enum AgentToolBridge {
  public static let socketEnvironmentKey = "METALGRAPHICS_AGENT_SOCKET"
  public static let tokenEnvironmentKey = "METALGRAPHICS_AGENT_TOKEN"
  /// The argument an app executable checks to run as the bridge instead of starting its UI.
  public static let commandLineFlag = "--agent-tool-bridge"

  /// Runs until `input` closes. Reads JSON-RPC lines from `input`, writes responses to `output`.
  public static func run(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    input: FileHandle = .standardInput, output: FileHandle = .standardOutput
  ) {
    let socket = environment[socketEnvironmentKey] ?? ""
    let token = environment[tokenEnvironmentKey] ?? ""
    var session = Session(socketPath: socket, token: token)
    var pending = Data()
    while true {
      let chunk = input.availableData
      if chunk.isEmpty { break }
      pending.append(chunk)
      while let newline = pending.firstIndex(of: 10) {
        let line = pending[pending.startIndex..<newline]
        pending.removeSubrange(pending.startIndex...newline)
        guard !line.allSatisfy({ $0 == 32 || $0 == 13 || $0 == 9 }) else { continue }
        let response: AutomationValue?
        if let request = try? JSONDecoder().decode(AutomationValue.self, from: line) {
          response = session.respond(to: request)
        } else {
          response = ["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Invalid JSON"]]
        }
        if let response, var data = try? JSONEncoder().encode(response) {
          data.append(10)
          output.write(data)
        }
      }
    }
  }

  /// The MCP side of the bridge, separate from the stdio loop so tests can drive it directly.
  public struct Session {
    let socketPath: String
    let token: String
    private var connection: AutomationConnection?

    public init(socketPath: String, token: String) {
      self.socketPath = socketPath
      self.token = token
    }

    public mutating func respond(to request: AutomationValue) -> AutomationValue? {
      let id = request["id"]
      guard let method = request["method"].string else { return failure(id, -32600, "Expected a JSON-RPC method") }
      // Notifications (no id) need no answer.
      if request.object?["id"] == nil { return nil }
      switch method {
      case "initialize":
        let requested = request["params"]["protocolVersion"].string ?? ""
        let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
        return result(id, [
          "protocolVersion": .string(supported.contains(requested) ? requested : "2025-11-25"),
          "capabilities": ["tools": [:]],
          "serverInfo": ["name": "renderer", "version": "1.0.0"],
        ])
      case "ping":
        return result(id, [:])
      case "tools/list":
        do {
          let reply = try call(["op": "tools"])
          return result(id, ["tools": reply["tools"]])
        } catch {
          return failure(id, -32603, Self.message(error))
        }
      case "tools/call":
        let name = request["params"]["name"].string ?? ""
        let arguments = request["params"]["arguments"]
        do {
          let reply = try call(["op": "call", "name": .string(name),
                                "arguments": arguments == .null ? [:] : arguments])
          if reply["content"].array != nil { return result(id, reply) }
          return result(id, ["content": [["type": "text", "text": "The app returned no result."]], "isError": true])
        } catch {
          return result(id, ["content": [["type": "text", "text": .string(Self.message(error))]], "isError": true])
        }
      default:
        return failure(id, -32601, "Unsupported method \(method)")
      }
    }

    private mutating func call(_ message: AutomationValue) throws -> AutomationValue {
      guard !socketPath.isEmpty else { throw AutomationError("disconnected", "The Renderer tool bridge has no socket.") }
      var fields = message.object ?? [:]
      fields["token"] = .string(token)
      if connection == nil {
        // A tool can wait for the user's approval, so the read has no deadline; the app
        // closing the socket ends it.
        connection = try AutomationConnection(path: socketPath, timeout: 0)
      }
      do {
        let reply = try connection!.call(.object(fields))
        if let error = reply["error"].object {
          throw AutomationError(error["code"]?.string ?? "error", error["message"]?.string ?? "The Renderer refused the call.")
        }
        return reply
      } catch let error as AutomationError where error.code == "disconnected" || error.code == "timeout" {
        connection = nil
        throw AutomationError(error.code, "Renderer is no longer reachable. The turn may have ended.")
      }
    }

    private static func message(_ error: Error) -> String {
      (error as? AutomationError)?.message ?? error.localizedDescription
    }

    private func result(_ id: AutomationValue, _ value: AutomationValue) -> AutomationValue {
      ["jsonrpc": "2.0", "id": id, "result": value]
    }

    private func failure(_ id: AutomationValue, _ code: Int, _ message: String) -> AutomationValue {
      ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
  }
}
