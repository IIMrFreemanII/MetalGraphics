import AppGraph
import Foundation
import MetalGraphicsAutomationProtocol

/// The app graph as automation commands, for any app that has a session:
/// `graph.query`, `graph.explain`, `graph.path`, `graph.report`, `graph.inspect`. Each returns
/// `{text, version, nodes: [{id, kind, label}]}`, `text` being what the in-app agent reads.
@MainActor public enum AppGraphCommands {
  /// `baseline`: the key a `graph.report` with `since` diffs against, if the app records one.
  public static func commands(_ session: @escaping @MainActor () -> AppGraphSession,
                              baseline: @escaping @MainActor () -> String? = { nil }) -> [String: AutomationHost.Command] {
    [
      "graph.query": { arguments in
        guard let query = arguments["query"].string, !query.isEmpty else {
          throw AutomationError("invalid_arguments", "graph.query needs query")
        }
        let kinds = Set((arguments["kinds"].array ?? []).compactMap(\.string))
        let result = await session().query(query, depth: Int(arguments["depth"].number ?? 2),
                                           budget: Int(arguments["budget"].number ?? 1500), kinds: kinds)
        return value(result, session: session())
      },
      "graph.explain": { arguments in
        guard let id = arguments["id"].string, !id.isEmpty else { throw AutomationError("invalid_arguments", "graph.explain needs id") }
        return value(await session().explain(id), session: session())
      },
      "graph.path": { arguments in
        guard let from = arguments["from"].string, let to = arguments["to"].string else {
          throw AutomationError("invalid_arguments", "graph.path needs from and to")
        }
        return value(await session().path(from: from, to: to), session: session())
      },
      "graph.report": { arguments in
        let key = arguments["since"].bool == true ? baseline() : nil
        let text = await session().report(since: key, budget: Int(arguments["budget"].number ?? 1500))
        return ["text": .string(text), "version": .number(Double(session().graph.version))]
      },
      "graph.inspect": { _ in
        let graph = await session().current()
        let kinds = graph.kindCounts().reduce(into: [String: AutomationValue]()) { $0[$1.kind] = .number(Double($1.count)) }
        let reads = session().contributions.reduce(into: [String: AutomationValue]()) { $0[$1.key] = .number(Double($1.value)) }
        return ["version": .number(Double(graph.version)), "nodes": .number(Double(graph.nodes.count)),
                "edges": .number(Double(graph.edges.count)), "kinds": .object(kinds),
                "providers": .array(session().providers.map { .string($0.key) }), "contributions": .object(reads)]
      },
    ]
  }

  static func value(_ result: AppGraphResult, session: AppGraphSession) -> AutomationValue {
    let graph = session.graph
    let nodes: [AutomationValue] = result.nodes.compactMap { i in
      guard i < graph.nodes.count else { return nil }
      let node = graph.nodes[i]
      return ["id": .string(node.id), "kind": .string(node.kind), "label": .string(node.label)]
    }
    return ["text": .string(result.text), "version": .number(Double(graph.version)), "nodes": .array(nodes)]
  }
}
