import Foundation
import MetalGraphicsLib
import simd

/// The `graph.*` commands every app with a `NodeGraph` serves: found by label in
/// `NodeGraphRegistry` (the newest when `graph` is left out) and run on the graph's own thread
/// through the paths its pointer and keys take, so an edit reaches the app's `onEdit` as the
/// user's would. Each returns `graph.inspect`.
@MainActor public enum NodeGraphAutomation {
  public static var commands: [String: AutomationHost.Command] {
    [
      "graph.list": { _ in ["graphs": .array(NodeGraphRegistry.shared.labels.map { .string($0) })] },
      "graph.inspect": { a in try await perform(a) { _ in nil } },
      "graph.select": { a in
        let nodes = Set((a["nodes"].array ?? []).compactMap(\.string))
        let link = try a["link"] == .null ? nil : Self.link(a["link"])
        let group = a["group"].string
        let add = a["add"].bool ?? false
        return try await perform(a) { g in
          if let group {
            guard g.groups.contains(where: { $0.id == group }) else { return .group(group) }
            g.select(group: group)
            return nil
          }
          if let missing = nodes.first(where: { id in !g.nodes.contains { $0.id == id } }) { return .node(missing) }
          g.select(nodes: add ? g.selection.nodes.union(nodes) : nodes, link: link)
          return nil
        }
      },
      "graph.viewport": { a in
        let zoom = a["zoom"].number.map(Float.init)
        let offset = try a["offset"] == .null ? nil : AutomationInspector.point(a["offset"])
        let center = try a["center"] == .null ? nil : AutomationInspector.point(a["center"])
        let fit = a["fit"]
        return try await perform(a) { g in
          if let center {
            if let zoom { g.setViewport(g.viewport.zoomed(to: zoom, around: g.hitSize * 0.5)) }
            g.centre(on: center)
          } else if fit.bool == true || fit.string == "all" {
            g.frame(nil)
          } else if fit.string == "selection" {
            g.frame(g.selection.nodes.isEmpty ? nil : g.selection.nodes)
          } else {
            var v = g.viewport
            if let zoom { v = v.zoomed(to: zoom, around: g.hitSize * 0.5) }
            if let offset { v.offset = offset }
            g.setViewport(v)
          }
          return nil
        }
      },
      "graph.move": { a in
        guard let object = a["nodes"].object, !object.isEmpty else {
          throw invalid("graph.move needs nodes: {id: [x, y]}, graph points of each card's top-left corner.")
        }
        var parsed: [String: SIMD2<Float>] = [:]
        for (id, value) in object { parsed[id] = try AutomationInspector.point(value) }
        let positions = parsed
        return try await perform(a) { g in
          if let missing = positions.keys.first(where: { id in !g.nodes.contains { $0.id == id } }) { return .node(missing) }
          g.move(positions)
          return nil
        }
      },
      "graph.connect": { a in
        let link = try Self.link(a)
        return try await perform(a) { g in g.connect(link) ? nil : .socket(link.description) }
      },
      "graph.disconnect": { a in
        guard let to = a["to"].string, let input = a["input"].number else {
          throw invalid("graph.disconnect needs to (a node id) and input (its index).")
        }
        return try await perform(a) { g in
          guard let link = g.links.first(where: { $0.toNode == to && $0.input == Int(input) }) else {
            return .socket("\(to).in[\(Int(input))]")
          }
          g.disconnect(link)
          return nil
        }
      },
      "graph.delete": { a in
        let nodes = Set((a["nodes"].array ?? []).compactMap(\.string))
        return try await perform(a) { g in
          if !nodes.isEmpty {
            if let missing = nodes.first(where: { id in !g.nodes.contains { $0.id == id } }) { return .node(missing) }
            g.select(nodes: nodes)
          }
          return g.deleteSelection() ? nil : .nothingSelected
        }
      },
      "graph.group": { a in
        let nodes = Set((a["nodes"].array ?? []).compactMap(\.string))
        return try await perform(a) { g in
          if !nodes.isEmpty {
            if let missing = nodes.first(where: { id in !g.nodes.contains { $0.id == id } }) { return .node(missing) }
            g.select(nodes: nodes)
          }
          return g.groupSelection() ? nil : .nothingSelected
        }
      },
      "graph.moveGroup": { a in
        guard let id = a["group"].string else { throw invalid("graph.moveGroup needs group (an id) and to ([x, y]).") }
        let to = try AutomationInspector.point(a["to"])
        return try await perform(a) { g in
          guard g.groups.contains(where: { $0.id == id }) else { return .group(id) }
          g.moveGroup(id, to: to)
          return nil
        }
      },
      "graph.resizeGroup": { a in
        guard let id = a["group"].string else { throw invalid("graph.resizeGroup needs group (an id) and size ([w, h]).") }
        let size = try AutomationInspector.point(a["size"])
        return try await perform(a) { g in
          guard g.groups.contains(where: { $0.id == id }) else { return .group(id) }
          g.resizeGroup(id, to: size)
          return nil
        }
      },
      "graph.collapse": { a in
        let nodes = Set((a["nodes"].array ?? []).compactMap(\.string))
        let collapsed = a["collapsed"].bool
        return try await perform(a) { g in
          if !nodes.isEmpty {
            if let missing = nodes.first(where: { id in !g.nodes.contains { $0.id == id } }) { return .node(missing) }
            g.select(nodes: nodes)
          }
          if let collapsed {
            guard g.nodes.contains(where: { g.selection.nodes.contains($0.id) && $0.content.collapses }) else {
              return .nothingSelected
            }
            g.setCollapsed(g.selection.nodes, collapsed)
            return nil
          }
          return g.toggleCollapseSelection() ? nil : .nothingSelected
        }
      },
      "graph.reroute": { a in
        guard let to = a["to"].string, let input = a["input"].number else {
          throw invalid("graph.reroute needs to (a node id) and input (its index): the link to split; at ([x, y]) is optional.")
        }
        let at = try a["at"] == .null ? nil : AutomationInspector.point(a["at"])
        return try await perform(a) { g in
          guard let link = g.links.first(where: { $0.toNode == to && $0.input == Int(input) }) else {
            return .socket("\(to).in[\(Int(input))]")
          }
          return g.insertReroute(into: link, at: at) ? nil : .socket(link.description)
        }
      },
      "graph.setValue": { a in
        guard let node = a["node"].string, let key = a["key"].string, let value = a["value"].string else {
          throw invalid("graph.setValue needs node (an id), key (a widget's key, or text for a note) and value.")
        }
        return try await perform(a) { g in
          guard g.nodes.contains(where: { $0.id == node }) else { return .node(node) }
          g.setValue(node: node, key: key, value: value)
          return nil
        }
      },
      "graph.edit": { a in
        guard let node = a["node"].string, let key = a["key"].string else {
          throw invalid("graph.edit needs node (an id) and key (a field widget's key, or text for a note).")
        }
        return try await perform(a) { g in
          guard g.nodes.contains(where: { $0.id == node }) else { return .node(node) }
          return g.beginEditing(node: node, key: key) ? nil : .socket("\(node).\(key)")
        }
      },
      "graph.menu": { a in
        let at = try a["at"] == .null ? nil : AutomationInspector.point(a["at"])
        let node = a["node"].string, group = a["group"].string
        let link = a["to"] == .null ? nil : try Self.link(a)
        return try await perform(a) { g in
          let target: NodeGraphMenuTarget
          var point = at ?? g.hitSize * 0.5
          if let node {
            guard let n = g.nodes.first(where: { $0.id == node }) else { return .node(node) }
            target = .node(node)
            if at == nil { point = g.viewport.toView(n.position + n.size * 0.5) }
          } else if let group {
            guard let found = g.groups.first(where: { $0.id == group }) else { return .group(group) }
            target = .group(group)
            if at == nil { point = g.viewport.toView(found.position + SIMD2(found.size.x * 0.5, 14)) }
          } else if let link {
            guard g.links.contains(link) else { return .socket(link.description) }
            target = .link(link)
          } else {
            target = .canvas
          }
          return g.openMenu(for: target, at: point) ? nil : .nothingSelected
        }
      },
      "graph.activate": { a in
        let node = a["node"].string
        let at = try a["at"] == .null ? nil : AutomationInspector.point(a["at"])
        return try await perform(a) { g in
          var point = at ?? .zero
          if let node {
            guard let n = g.nodes.first(where: { $0.id == node }) else { return .node(node) }
            if at == nil { point = n.position + n.size * 0.5 }
          }
          g.activate(node: node, at: point)
          return nil
        }
      },
    ]
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  /// A link from `from`/`output` to `to`/`input`.
  static func link(_ a: AutomationValue) throws -> NodeGraphLink {
    guard let from = a["from"].string, let output = a["output"].number, let to = a["to"].string,
          let input = a["input"].number else {
      throw invalid("A link needs from and to (node ids), output and input (socket indices).")
    }
    return NodeGraphLink(from: from, Int(output), to: to, Int(input))
  }

  enum Failure: Sendable {
    case node(String)
    case group(String)
    case socket(String)
    case nothingSelected
  }

  struct Snapshot: Sendable {
    let label: String
    let nodes: [NodeGraphNode]
    let links: [NodeGraphLink]
    let groups: [NodeGraphGroup]
    let selection: NodeGraphSelection
    let viewport: NodeGraphViewport
    let size: SIMD2<Float>
    let wireStyle: NodeWireStyle
    let summarized: Bool
    let minimap: SIMD4<Float>?
  }

  /// Runs `change` on the graph named by `graph` on its thread, then answers `graph.inspect`.
  static func perform(
    _ a: AutomationValue, _ change: @escaping @Sendable (NodeGraph) -> Failure?
  ) async throws -> AutomationValue {
    let label = a["graph"].string
    let failure = await NodeGraphRegistry.shared.perform(label) { g in change(g) }
    guard let failure else {
      throw AutomationError(
        "graph_not_found", label.map { "No node graph labelled \($0)." } ?? "No node graph is mounted.",
        details: ["graphs": .array(NodeGraphRegistry.shared.labels.map { .string($0) })]
      )
    }
    switch failure {
    case .node(let id)?: throw AutomationError("node_not_found", "The graph has no node \(id).")
    case .group(let id)?: throw AutomationError("group_not_found", "The graph has no group \(id).")
    case .socket(let name)?:
      throw AutomationError("socket_not_found", "No such link or sockets that accept each other: \(name).")
    case .nothingSelected?: throw AutomationError("nothing_selected", "Nothing that this acts on is selected.")
    case nil: break
    }
    await AutomationHost.settle()
    guard let snapshot = await NodeGraphRegistry.shared.perform(label, { g in
      Snapshot(
        label: g.label, nodes: g.nodes, links: g.links, groups: g.groups, selection: g.selection, viewport: g.viewport, size: g.hitSize,
        wireStyle: g.wireStyle, summarized: g.viewport.zoom < g.summaryZoom,
        minimap: g.showsMinimap ? g.minimap().map { SIMD4($0.origin.x, $0.origin.y, NodeGraphMinimap.size.x, NodeGraphMinimap.size.y) } : nil
      )
    }) else { throw AutomationError("graph_not_found", "The node graph went away.") }
    return value(snapshot)
  }

  static func point(_ p: SIMD2<Float>) -> AutomationValue { .array([.number(Double(p.x)), .number(Double(p.y))]) }

  static func value(_ link: NodeGraphLink) -> AutomationValue {
    ["from": .string(link.fromNode), "output": .number(Double(link.output)), "to": .string(link.toNode),
     "input": .number(Double(link.input))]
  }

  static func value(_ s: Snapshot) -> AutomationValue {
    let linked = Set(s.links.map(\.target))
    let nodes: [AutomationValue] = s.nodes.map { n in
      let sockets: (NodeGraphPort.Side, [NodeSocket]) -> AutomationValue = { side, list in
        .array(list.enumerated().map { i, socket in
          var v: [String: AutomationValue] = ["name": .string(socket.name), "type": socket.type.map(AutomationValue.string) ?? .null]
          if side == .input { v["linked"] = .bool(linked.contains(.input(n.id, i))) }
          return .object(v)
        })
      }
      var v: [String: AutomationValue] = [
        "id": .string(n.id), "title": .string(n.content.title), "position": point(n.position),
        "size": point(n.size), "selected": .bool(s.selection.nodes.contains(n.id)),
        "inputs": sockets(.input, n.content.inputs), "outputs": sockets(.output, n.content.outputs),
        "kind": .string(Self.kind(n.content.kind)), "collapsed": .bool(n.content.isCollapsed),
        "state": state(n.content.state),
      ]
      if n.content.kind == .note { v["text"] = .string(n.content.text) }
      if !n.content.widgets.isEmpty {
        v["widgets"] = .array(n.content.widgets.map { w in
          var o: [String: AutomationValue] = [
            "key": .string(w.key), "label": .string(w.label), "value": .string(w.value), "control": .string(Self.control(w.control)),
          ]
          if case .menu(let options) = w.control { o["options"] = .array(options.map { .string($0) }) }
          return .object(o)
        })
      }
      if let preview = n.content.preview {
        v["preview"] = [
          "placement": .string(preview.placement == .inside ? "inside" : "below"),
          "height": .number(Double(preview.height)), "image": .bool(preview.image != nil),
        ]
      }
      return .object(v)
    }
    return [
      "graph": .string(s.label),
      "nodes": .array(nodes),
      "links": .array(s.links.map(value)),
      "groups": .array(s.groups.map { group in
        [
          "id": .string(group.id), "title": .string(group.title), "position": point(group.position),
          "size": point(group.size), "hue": .string("\(group.hue)"), "selected": .bool(s.selection.group == group.id),
          "members": .array(NodeGraphGeometry.members(of: group, in: s.nodes).map { .string($0) }),
        ]
      }),
      "selection": [
        "nodes": .array(s.selection.nodes.sorted().map { .string($0) }),
        "link": s.selection.link.map(value) ?? .null,
        "group": s.selection.group.map(AutomationValue.string) ?? .null,
      ],
      "viewport": ["offset": point(s.viewport.offset), "zoom": .number(Double(s.viewport.zoom))],
      "size": point(s.size),
      "wireStyle": .string(s.wireStyle.rawValue),
      "detail": .string(s.summarized ? "title" : "full"),
      "minimap": s.minimap.map { m in
        ["shown": true, "bounds": .array([m.x, m.y, m.z, m.w].map { .number(Double($0)) })]
      } ?? ["shown": false],
    ]
  }

  static func kind(_ kind: NodeCardKind) -> String {
    switch kind {
    case .card: "card"
    case .reroute: "reroute"
    case .note: "note"
    }
  }

  static func control(_ control: NodeWidgetControl) -> String {
    switch control {
    case .none: "none"
    case .toggle: "toggle"
    case .field: "field"
    case .menu: "menu"
    }
  }

  /// A card's run state: nil, or its kind with the step, total, seconds or message.
  static func state(_ state: NodeCardState?) -> AutomationValue {
    switch state {
    case nil: .null
    case .queued?: ["kind": "queued"]
    case .running(let step, let total)?: ["kind": "running", "step": .number(Double(step)), "total": .number(Double(total))]
    case .cached?: ["kind": "cached"]
    case .done(let seconds)?: ["kind": "done", "seconds": .number(seconds)]
    case .failed(let message)?: ["kind": "failed", "message": .string(message)]
    }
  }
}
