import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The Storybook's automation commands. Each runs the function the Story menu item or the
/// Controls panel runs, then returns `storybook.inspect`. Written on commands only; no per-frame cost.
@MainActor enum StorybookAutomation {
  static var commands: [String: AutomationHost.Command] {
    var commands: [String: AutomationHost.Command] = [
      "storybook.inspect": { _ in inspect() },
      "storybook.select": { a in
        guard let name = a["story"].string else { throw invalid("storybook.select needs story: a name or Component/Name.") }
        try select(name)
        return inspect()
      },
      "storybook.setMode": { a in
        switch a["mode"].string?.lowercased() {
        case "canvas": StorybookCommands.showCanvas()
        case "docs": StorybookCommands.showDocs()
        default: throw invalid("mode must be canvas or docs.")
        }
        return inspect()
      },
      "storybook.setAppearance": { a in
        guard let value = a["appearance"].string?.lowercased(), let appearance = appearances[value] else {
          throw invalid("appearance must be auto, light, dark or both.")
        }
        StorybookModel.shared.setAppearance(appearance)
        return inspect()
      },
      "storybook.zoom": { a in
        switch a["to"].string?.lowercased() {
        case "actual": StorybookCommands.actualSize()
        case "in": StorybookCommands.zoomIn()
        case "out": StorybookCommands.zoomOut()
        default: throw invalid("to must be actual, in or out.")
        }
        return inspect()
      },
      "storybook.setArg": { a in
        guard let name = a["name"].string else { throw invalid("storybook.setArg needs name and value.") }
        try setArg(name, a["value"])
        return inspect()
      },
      "storybook.showPanel": { a in
        guard let name = a["panel"].string?.lowercased(), StorybookDock.kindIDs.contains(name) else {
          throw invalid("panel must be one of \(StorybookDock.kindIDs.joined(separator: ", ")).")
        }
        StorybookCommands.showPanel(name)
        return inspect()
      },
      "storybook.highlight": { a in
        let uri = a["uri"].string ?? ""
        if uri.isEmpty {
          StorybookCanvasHighlight.shared.set(nil)
        } else {
          guard let reference = AgentReference.parse(uri), reference.kind == .canvas else {
            throw invalid("uri must be a mg://canvas/<Component>/<Story>/<path> reference, or empty to clear.")
          }
          StorybookCanvasHighlight.shared.set(reference)
        }
        return inspect()
      },
      // The inline edit in place, as its popover does: open on an item, send, accept or reject, close.
      "storybook.inlineEdit": { a in
        let edit = StorybookInlineEdit.shared
        switch a["action"].string ?? "open" {
        case "open":
          guard let uri = a["uri"].string, let reference = AgentReference.parse(uri) else {
            throw invalid("inlineEdit open needs uri: an mg:// reference.")
          }
          edit.open(reference)
          if let text = a["text"].string { try await edit.send(text) }
        case "send":
          guard let text = a["text"].string else { throw invalid("inlineEdit send needs text.") }
          try await edit.send(text)
        case "accept": try edit.resolve(accept: true)
        case "reject": try edit.resolve(accept: false)
        case "stop": edit.stop()
        case "openInChat": edit.openInChat()
        case "close": edit.open(nil)
        default: throw invalid("action must be open, send, accept, reject, stop, openInChat or close.")
        }
        return inspect()
      },
      "storybook.resetLayout": { _ in
        StorybookCommands.resetLayout()
        return inspect()
      },
      "storybook.replay": { _ in
        let model = StorybookModel.shared
        let group = StoryRegistry.catalog().component(model.selection.component)?.group
        guard group == .animation else {
          throw AutomationError("not_replayable", "\(model.selection.rawValue) is not an Animation story.")
        }
        StorybookCommands.replay()
        return ["replays": .number(Double(model.replays))]
      },
      "state.save": { try save($0) },
      "state.restore": { try restore($0) },
    ]
    let plain: [(String, @MainActor () -> Void)] = [
      ("next", StorybookCommands.nextStory), ("previous", StorybookCommands.previousStory),
      ("cycleAppearance", StorybookCommands.cycleAppearance), ("toggleOutline", StorybookCommands.toggleOutline),
      ("resetArgs", StorybookCommands.resetArgs), ("clearActions", StorybookCommands.clearActions),
    ]
    for (name, action) in plain { commands["storybook." + name] = { _ in action(); return inspect() } }
    commands.merge(ChartAutomation.commands) { mine, _ in mine }
    commands.merge(NodeGraphAutomation.commands) { mine, _ in mine }
    commands.merge(MediaAutomation.commands) { mine, _ in mine }
    commands.merge(TranscriptAutomation.commands) { mine, _ in mine }
    return commands
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  private static let appearances: [String: CanvasAppearance] = ["auto": .window, "light": .light, "dark": .dark, "both": .sideBySide]

  private static func appearanceName(_ a: CanvasAppearance) -> String { appearances.first { $0.value == a }!.key }

  static func inspect() -> AutomationValue {
    let model = StorybookModel.shared
    let catalog = StoryRegistry.catalog()
    let args = model.args.sorted { $0.key < $1.key }.map { ($0.key, value($0.value)) }
    return [
      "story": ["component": .string(model.selection.component), "name": .string(model.selection.story),
                "id": .string(model.selection.rawValue)],
      "stories": .array(catalog.allStories.map { .string($0.rawValue) }),
      "mode": .string(model.mode.rawValue.lowercased()),
      "appearance": .string(appearanceName(model.appearance)),
      "zoom": .number(model.zoom),
      "outline": .bool(model.outline),
      "args": .object(Dictionary(uniqueKeysWithValues: args)),
      "actions": .number(Double(model.actions.count)),
      "replays": .number(Double(model.replays)),
      "panels": .array(StorybookDock.openKinds().map { .string($0) }),
      "highlight": StorybookCanvasHighlight.shared.reference.map { .string($0.uri) } ?? .null,
      "inline": StorybookInlineEdit.shared.inspectValue,
    ]
  }

  static func value(_ v: StoryValue) -> AutomationValue {
    switch v {
    case .text(let s), .option(let s): .string(s)
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .date(let d): .string(ISO8601DateFormatter().string(from: d))
    case .color(let c): .array([.number(Double(c.x)), .number(Double(c.y)), .number(Double(c.z)), .number(Double(c.w))])
    }
  }

  /// `Component/Story`, or a story name when only one story has it.
  static func select(_ name: String) throws {
    let catalog = StoryRegistry.catalog()
    let all = catalog.allStories
    let found = StoryID(rawValue: name).flatMap { all.contains($0) ? $0 : nil }
      ?? all.first { $0.story.caseInsensitiveCompare(name) == .orderedSame }
    guard let id = found else {
      throw AutomationError("story_not_found", "No story named \(name).", details: ["stories": .array(all.map { .string($0.rawValue) })])
    }
    StorybookModel.shared.select(id, in: catalog)
  }

  /// The Controls panel's path: `StorybookModel.setArg`, with the value read as the arg's control does.
  static func setArg(_ name: String, _ raw: AutomationValue) throws {
    let model = StorybookModel.shared
    model.setArgFromOutside(name, try parseArg(name, raw, story: model.selection))
  }

  /// A value as the control of arg `name` of `story` reads it, checked and clamped; nothing is set.
  static func parseArg(_ name: String, _ raw: AutomationValue, story: StoryID) throws -> StoryValue {
    guard let (component, _) = StoryRegistry.catalog().find(story),
          let arg = component.argTypes.first(where: { $0.name == name }) else {
      throw invalid("The story has no arg named \(name).")
    }
    let parsed: StoryValue?
    switch arg.control {
    case .text, .lines: parsed = raw.string.map { .text($0) }
    case .bool: parsed = raw.bool.map { .bool($0) }
    case .number(let range, _): parsed = raw.number.map { .number(min(max($0, range.lowerBound), range.upperBound)) }
    case .options(let options): parsed = raw.string.flatMap { options.contains($0) ? .option($0) : nil }
    case .date: parsed = raw.string.flatMap { ISO8601DateFormatter().date(from: $0) }.map { .date($0) }
    case .color:
      let c = (raw.array ?? []).compactMap { $0.number.map(Float.init) }
      parsed = c.count == 4 ? .color(SIMD4(c[0], c[1], c[2], c[3])) : nil
    }
    guard let parsed else { throw invalid("value does not suit the control of \(name).") }
    return parsed
  }

  static func save(_ a: AutomationValue) throws -> AutomationValue {
    guard let folder = a["directory"].string, folder.hasPrefix("/") else { throw invalid("state.save needs an absolute directory.") }
    var state = inspect().object ?? [:]
    state["stories"] = nil
    state["actions"] = nil
    state["replays"] = nil
    state["highlight"] = nil
    state["inline"] = nil
    state["directory"] = .string(folder)
    return .object(state)
  }

  static func restore(_ a: AutomationValue) throws -> AutomationValue {
    let model = StorybookModel.shared
    if let id = a["story"]["id"].string { try select(id) }
    if let mode = a["mode"].string { if mode == "docs" { StorybookCommands.showDocs() } else { StorybookCommands.showCanvas() } }
    if let name = a["appearance"].string, let appearance = appearances[name] { model.setAppearance(appearance) }
    if let zoom = a["zoom"].number { model.setZoom(zoom) }
    if let outline = a["outline"].bool { model.setOutline(outline) }
    return inspect()
  }
}
