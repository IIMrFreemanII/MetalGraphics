import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering

/// Turns references into what the chat shows (labels, chip states, @ menu items) and what the
/// agent receives (snapshots at send, live reads). Reads the document, cameras and chat store;
/// changes nothing.
struct AgentReferenceResolver {
  let document: SceneDocument
  let cameras: RendererCameras
  let store: AgentChatStore

  init(document: SceneDocument = .shared, cameras: RendererCameras = .shared, store: AgentChatStore = .shared) {
    self.document = document
    self.cameras = cameras
    self.store = store
  }

  enum ChipState: Equatable {
    case normal
    case renamed(previous: String)
    /// The note says which turn deleted it, if one did.
    case deleted(note: String, turn: Int?)
  }

  struct Display: Equatable {
    var letter: String
    var hue: ThemeHue
    var label: String
    var state: ChipState
  }

  // MARK: - Display

  /// How a chip for `reference` looks now. `sentLabel` is the label it had when sent.
  func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String? = nil) -> Display {
    let kind = reference.kind
    func shown(_ label: String, letter: String = kind.letter) -> Display {
      let state: ChipState = sentLabel.map { $0 != label && !$0.isEmpty ? .renamed(previous: $0) : .normal } ?? .normal
      return Display(letter: letter, hue: kind.hue, label: label, state: state)
    }
    func missing(_ label: String, what: String) -> Display {
      let turn = chat.flatMap { deletingTurn(reference, in: $0) }
      let note = turn.map { "Deleted in turn \($0)" } ?? "\(what) is no longer in the scene"
      return Display(letter: kind.letter, hue: kind.hue, label: sentLabel ?? label, state: .deleted(note: note, turn: turn))
    }
    let state = document.snapshot
    switch kind {
    case .object:
      guard let object = state.scene.objects.first(where: { $0.id == reference.uuid }) else { return missing("Object", what: "This object") }
      return shown(object.name, letter: String(object.shape.rawValue.prefix(1)).uppercased())
    case .light:
      guard let light = state.scene.lights.first(where: { $0.id == reference.uuid }) else { return missing("Light", what: "This light") }
      return shown(light.name)
    case .viewport:
      let ids = cameras.ids
      guard let index = ids.firstIndex(of: reference.id) else {
        return Display(letter: kind.letter, hue: kind.hue, label: sentLabel ?? "Viewport", state: .deleted(note: "This viewport is closed", turn: nil))
      }
      return shown(ids.count == 1 ? "Viewport" : "Viewport \(index + 1)")
    case .view: return shown("View \(reference.turn ?? 0).\(reference.index ?? 0)")
    case .render:
      let title = chat?.turn(reference.turn ?? 0)?.renders.first { $0.index == reference.index }?.title
      return shown(title.map { "\($0) \(reference.turn ?? 0).\(reference.index ?? 0)" } ?? "Render \(reference.turn ?? 0).\(reference.index ?? 0)")
    case .turn: return shown("Turn \(reference.turn ?? 0)")
    case .tool:
      let name = chat?.turn(reference.turn ?? 0)?.tools.first { $0.callID == reference.id }?.name
      return shown("\(name ?? "Tool") · turn \(reference.turn ?? 0)")
    case .image: return shown(sentLabel ?? "Image")
    case .check, .event, .component, .story, .canvas, .arg, .golden, .parity, .source, .board:
      return shown(sentLabel ?? reference.uri)
    case .shader:
      if let index = reference.index { return Display(letter: "!", hue: .red, label: "\(reference.id) error \(index)", state: .normal) }
      if let lines = reference.lines {
        return shown(lines.count == 1 ? "\(reference.id):\(lines.lowerBound)" : "\(reference.id):\(lines.lowerBound)-\(lines.upperBound)")
      }
      return shown(reference.id)
    }
  }

  /// The turn whose tool call deleted the item, if one did.
  func deletingTurn(_ reference: AgentReference, in chat: AgentChat) -> Int? {
    for turn in chat.turns.reversed() where !turn.rewound {
      for tool in turn.tools where (tool.name == "delete_objects" || tool.name == "remove_light") && tool.touched.contains(reference) {
        return turn.number
      }
    }
    return nil
  }

  // MARK: - Snapshots at send

  /// What the agent receives about a reference with the message, and any image for it.
  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    let label = display(reference, chat: chat).label
    let state = document.snapshot
    var image: Data?
    let value: AutomationValue
    switch reference.kind {
    case .object:
      value = state.scene.objects.first { $0.id == reference.uuid }.map(AgentToolHost.objectValue) ?? ["deleted": true]
    case .light:
      value = state.scene.lights.first { $0.id == reference.uuid }.map(AgentToolHost.lightValue) ?? ["deleted": true]
    case .viewport:
      if let camera = cameras.snapshot(id: reference.id) {
        var fields = camera.object ?? [:]
        fields.removeValue(forKey: "registrationID")
        fields.removeValue(forKey: "cameraRevision")
        value = .object(fields)
        image = try? await AgentScenePreview.render(state.scene, camera)
      } else {
        value = ["closed": true]
      }
    case .view:
      value = renderRecord(reference, chat: chat).map { ["camera": $0.camera] } ?? ["missing": true]
    case .render:
      if let render = renderRecord(reference, chat: chat) {
        value = ["title": .string(render.title), "camera": render.camera]
        image = store.readFile(chat: chat.id, name: render.image)
      } else {
        value = ["missing": true]
      }
    case .image:
      value = ["attached": true]
      image = store.readFile(chat: chat.id, name: reference.id)
    case .turn:
      value = chat.turn(reference.turn ?? 0).map(turnValue) ?? ["missing": true]
    case .tool:
      value = toolRecord(reference, chat: chat).map(toolValue) ?? ["missing": true]
    case .shader:
      value = shaderValue(reference)
    case .check, .event, .component, .story, .canvas, .arg, .golden, .parity, .source, .board:
      value = ["unsupported": "Not a Renderer item."]
    }
    return (AgentReferenceSnapshot(reference: reference, label: label, snapshot: value), image)
  }

  // MARK: - Live reads (ref_read)

  @MainActor
  func read(_ reference: AgentReference, chat chatID: UUID, sent: AutomationValue?) async throws -> (value: AutomationValue, images: [Data]) {
    guard let chat = store.chat(chatID) else { throw AutomationError("chat_not_found", "The chat is gone.") }
    let state = document.snapshot
    switch reference.kind {
    case .object, .light:
      let now: AutomationValue? = reference.kind == .object
        ? state.scene.objects.first { $0.id == reference.uuid }.map(AgentToolHost.objectValue)
        : state.scene.lights.first { $0.id == reference.uuid }.map(AgentToolHost.lightValue)
      guard let now else {
        let turn = deletingTurn(reference, in: chat)
        return (["deleted": true, "deletedInTurn": turn.map { .number(Double($0)) } ?? .null, "atSend": sent ?? .null], [])
      }
      return (["now": now, "changedSinceSend": sent.map { Self.changes(from: $0, to: now) } ?? .null], [])
    case .viewport, .view, .render, .image:
      let (snapshot, image) = await self.snapshot(reference, chat: chat)
      return (snapshot.snapshot, image.map { [$0] } ?? [])
    case .turn:
      guard let turn = chat.turn(reference.turn ?? 0) else { throw AutomationError("not_found", "No such turn.") }
      return (turnValue(turn), [])
    case .tool:
      guard let tool = toolRecord(reference, chat: chat) else { throw AutomationError("not_found", "No such tool call.") }
      return (toolValue(tool), [])
    case .shader:
      return (shaderValue(reference), [])
    case .check, .event, .component, .story, .canvas, .arg, .golden, .parity, .source, .board:
      throw AutomationError("not_found", "\(reference.uri) is not a Renderer item.")
    }
  }

  /// The fields of `now` that differ from `then`, as {field: {then, now}}.
  static func changes(from then: AutomationValue, to now: AutomationValue) -> AutomationValue {
    var result: [String: AutomationValue] = [:]
    let old = then.object ?? [:], new = now.object ?? [:]
    for key in Set(old.keys).union(new.keys).sorted() where key != "uri" {
      let before = old[key] ?? .null, after = new[key] ?? .null
      if before != after { result[key] = ["atSend": before, "now": after] }
    }
    return .object(result)
  }

  private func renderRecord(_ reference: AgentReference, chat: AgentChat) -> AgentRenderRecord? {
    chat.turn(reference.turn ?? 0)?.renders.first { $0.index == reference.index }
  }

  private func toolRecord(_ reference: AgentReference, chat: AgentChat) -> AgentToolRecord? {
    chat.turn(reference.turn ?? 0)?.tools.first { $0.callID == reference.id }
  }

  private func turnValue(_ turn: AgentTurn) -> AutomationValue {
    ["number": .number(Double(turn.number)), "status": .string(turn.status.rawValue),
     "userMessage": .string(turn.message.text), "reply": .string(String(turn.replyText.prefix(4_000))),
     "rewound": .bool(turn.rewound), "undone": .bool(turn.undone),
     "toolCalls": .array(turn.tools.map { ["name": .string($0.name), "summary": .string($0.summary), "status": .string($0.status.rawValue),
                                           "uri": .string(AgentReference.tool(turn: turn.number, callID: $0.callID).uri)] })]
  }

  private func toolValue(_ tool: AgentToolRecord) -> AutomationValue {
    ["name": .string(tool.name), "arguments": tool.arguments, "status": .string(tool.status.rawValue),
     "result": tool.result.map { .string($0) } ?? .null, "touched": .array(tool.touched.map { .string($0.uri) })]
  }

  private func shaderValue(_ reference: AgentReference) -> AutomationValue {
    if let index = reference.index {
      let errors = AgentShaderErrors.shared.errors(reference.id)
      return errors.indices.contains(index - 1) ? ["error": .string(errors[index - 1])] : ["missing": "That compile error is no longer current."]
    }
    guard let url = AgentShaderFiles.url(reference.id), let text = try? String(contentsOf: url, encoding: .utf8) else {
      return ["unavailable": "Shader sources are available only in Debug builds run from the source tree."]
    }
    let lines = text.components(separatedBy: "\n")
    guard let range = reference.lines else {
      return ["file": .string(reference.id), "lines": .number(Double(lines.count))]
    }
    let start = min(range.lowerBound, lines.count), end = min(range.upperBound, lines.count, start + 399)
    let body = start > end ? "" : (start...end).map { "\($0)\t\(lines[$0 - 1])" }.joined(separator: "\n")
    return ["file": .string(reference.id), "range": .string("\(start)-\(end)"), "text": .string(body)]
  }

  // MARK: - The @ menu

  /// Items for `query` (the text after @), grouped by kind.
  func mentionItems(_ query: String, chat: AgentChat) -> [(item: MentionItem, reference: AgentReference)] {
    let state = document.snapshot
    let needle = query.lowercased()
    func matches(_ label: String) -> Bool { needle.isEmpty || Self.fuzzy(needle, in: label.lowercased()) }
    var result: [(MentionItem, AgentReference)] = []
    func add(_ reference: AgentReference, _ label: String, detail: String? = nil, letter: String? = nil) {
      guard matches(label), result.count < 60 else { return }
      result.append((MentionItem(id: reference.uri, group: reference.kind.groupTitle, letter: letter ?? reference.kind.letter,
                                 hue: reference.kind.hue, label: label, detail: detail), reference))
    }
    for object in state.scene.objects {
      add(.object(object.id), object.name, detail: object.shape.rawValue, letter: String(object.shape.rawValue.prefix(1)).uppercased())
    }
    for light in state.scene.lights { add(.light(light.id), light.name, detail: light.kind.rawValue) }
    let viewports = cameras.ids
    for (index, id) in viewports.enumerated() {
      add(.viewport(id), viewports.count == 1 ? "Viewport" : "Viewport \(index + 1)", detail: "current view")
    }
    // A line range typed after the file: "Scene.metal:40-80".
    let parts = query.split(separator: ":", maxSplits: 1)
    for file in AgentShaderFiles.names {
      if parts.count == 2, file.lowercased().hasPrefix(parts[0].lowercased()) {
        let bounds = parts[1].split(separator: "-").compactMap { Int($0) }
        if let first = bounds.first, first > 0 {
          let range = first...max(first, bounds.count > 1 ? bounds[1] : first)
          result.append((MentionItem(id: AgentReference.shader(file, lines: range).uri, group: "Shaders", letter: "M", hue: .purple,
                                     label: "\(file):\(range.lowerBound)-\(range.upperBound)", detail: "lines"),
                         .shader(file, lines: range)))
          continue
        }
      }
      add(.shader(file), file, detail: "type :40-80 for lines")
    }
    for turn in chat.turns.reversed() where !turn.rewound {
      for render in turn.renders.reversed() {
        add(.render(turn: turn.number, index: render.index), "\(render.title) \(turn.number).\(render.index)", detail: "render")
        add(.view(turn: turn.number, index: render.index), "View \(turn.number).\(render.index)", detail: "saved camera")
      }
    }
    for turn in chat.turns.reversed().prefix(20) where !turn.rewound {
      add(.turn(turn.number), "Turn \(turn.number)", detail: AgentPrompts.title(for: turn.message.text))
    }
    for turn in chat.turns.reversed().prefix(5) where !turn.rewound {
      for tool in turn.tools.reversed() {
        add(.tool(turn: turn.number, callID: tool.callID), "\(tool.name) · turn \(turn.number)", detail: tool.summary)
      }
    }
    return result
  }

  /// Every character of `needle` appears in `haystack` in order.
  static func fuzzy(_ needle: String, in haystack: String) -> Bool {
    var index = haystack.startIndex
    for character in needle {
      guard let found = haystack[index...].firstIndex(of: character) else { return false }
      index = haystack.index(after: found)
    }
    return true
  }
}
