import Foundation
import MetalGraphicsAutomation
import MetalGraphicsCore

/// The Storybook's automation commands, the same contract as the retained Storybook's
/// (`Sources/Storybook/StorybookAutomation.swift`). Each runs the function the Story menu item or
/// the Controls panel runs, then returns `storybook.inspect`. Written on commands only.
@MainActor enum StorybookAutomation {
  static var commands: [String: AutomationHost.Command] {
    var commands: [String: AutomationHost.Command] = [
      "storybook.inspect": { _ in inspect() },
      "storybook.canvasFrame": { _ in
        guard let r = Store.read({ $0.canvasArea }) else {
          throw AutomationError("canvas_not_shown", "The canvas panel is not laid out (Docs mode, closed or in another window).")
        }
        var frame: [String: AutomationValue] = ["x": .number(Double(r.x)), "y": .number(Double(r.y)), "width": .number(Double(r.z)), "height": .number(Double(r.w))]
        // The story itself, inside the canvas: what a capture is cropped to, as the retained
        // Storybook crops its own.
        if let story = Store.read({ $0.storyRect }) {
          frame["story"] = ["x": .number(Double(story.x)), "y": .number(Double(story.y)),
                            "width": .number(Double(story.z)), "height": .number(Double(story.w))]
        }
        return .object(frame)
      },
      "storybook.select": { a in
        guard let name = a["story"].string else { throw invalid("storybook.select needs story: a name or Component/Name.") }
        try select(name)
        return inspect()
      },
      "storybook.setMode": { a in
        switch a["mode"].string?.lowercased() {
        case "canvas": StoryCommands.showCanvas()
        case "docs": StoryCommands.showDocs()
        default: throw invalid("mode must be canvas or docs.")
        }
        return inspect()
      },
      "storybook.setAppearance": { a in
        guard let value = a["appearance"].string?.lowercased(), let index = StorybookState.appearances.firstIndex(of: value) else {
          throw invalid("appearance must be auto, light, dark or both.")
        }
        Store.edit { $0.setAppearance(index) }
        return inspect()
      },
      "storybook.setBackground": { a in
        guard let value = a["background"].string?.lowercased(), let index = StorybookState.backgrounds.firstIndex(of: value) else {
          throw invalid("background must be content, grouped, window, card or wallpaper.")
        }
        Store.edit { $0.setBackground(index) }
        return inspect()
      },
      "storybook.setWidth": { a in
        guard let value = a["width"].string?.lowercased() ?? a["width"].number.map({ String(Int($0)) }),
          let index = StorybookState.widths.firstIndex(of: value)
        else { throw invalid("width must be fit, 320, 480, 600, 800 or 1024.") }
        Store.edit { $0.setWidth(index) }
        return inspect()
      },
      "storybook.zoom": { a in
        switch a["to"].string?.lowercased() {
        case "actual": StoryCommands.actualSize()
        case "in": StoryCommands.zoomIn()
        case "out": StoryCommands.zoomOut()
        default: throw invalid("to must be actual, in or out.")
        }
        return inspect()
      },
      "storybook.setArg": { a in
        guard let name = a["name"].string else { throw invalid("storybook.setArg needs name and value.") }
        try setArg(name, a["value"])
        return inspect()
      },
      "storybook.play": { _ in try await play() },
      "storybook.showPanel": { a in
        guard let name = a["panel"].string?.lowercased(), StoryDock.ids.contains(name) else {
          throw invalid("panel must be one of \(StoryDock.ids.joined(separator: ", ")).")
        }
        StoryCommands.showPanel(name)
        return inspect()
      },
      "storybook.resetLayout": { _ in
        StoryCommands.resetLayout()
        return inspect()
      },
      "storybook.replay": { _ in
        let group = Store.read { Catalog.shared.components[$0.component].group }
        guard group == .animation else {
          throw AutomationError("not_replayable", "\(Store.read { $0.selection.rawValue }) is not an Animation story.")
        }
        let replays = Store.edit { s -> Int in
          s.replay()
          return s.replays
        }
        return ["replays": .number(Double(replays))]
      },
      "state.save": { try save($0) },
      "state.restore": { try restore($0) },
    ]
    let plain: [(String, @MainActor () -> Void)] = [
      ("next", StoryCommands.nextStory), ("previous", StoryCommands.previousStory),
      ("cycleAppearance", StoryCommands.cycleAppearance), ("toggleOutline", StoryCommands.toggleOutline),
      ("resetArgs", StoryCommands.resetArgs), ("clearActions", StoryCommands.clearActions),
    ]
    for (name, action) in plain { commands["storybook." + name] = { _ in action(); return inspect() } }
    commands.merge(ChartAutomation.commands) { mine, _ in mine }
    return commands
  }

  /// Runs the shown story's play function and returns how every step went. Headless: the app is
  /// stepped until the run ends. Live: waits up to 5 seconds.
  static func play() async throws -> AutomationValue {
    guard Store.edit({ Player.start(&$0) }) else { throw invalid("The shown story has no play function.") }
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    repeat {
      await AutomationHost.settle()
    } while Store.read({ $0.play.running }) && ProcessInfo.processInfo.systemUptime < deadline
    return Store.read { s in
      [
        "story": .string(s.selection.rawValue),
        "steps": .number(Double(s.play.results.count)),
        "finished": .bool(!s.play.running),
        "passed": .bool(s.play.passed),
        "results": .array(s.play.results.map { .string($0) }),
      ]
    }
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  static func inspect() -> AutomationValue {
    Store.read { s in
      let catalog = Catalog.shared
      let first = Int(catalog.components[s.component].args.start)
      var args: [String: AutomationValue] = [:]
      for i in 0 ..< s.args.values.count { args[catalog.argNames[first + i]] = value(s.args, component: s.component, index: i) }
      return [
        "story": ["component": .string(s.selection.component), "name": .string(s.selection.story), "id": .string(s.selection.rawValue)],
        "stories": .array(catalog.allStories.map { .string($0.rawValue) }),
        "mode": .string(StorybookState.modes[Int(s.mode)]),
        "appearance": .string(StorybookState.appearances[Int(s.appearance)]),
        "background": .string(StorybookState.backgrounds[Int(s.background)]),
        "width": .string(StorybookState.widths[Int(s.width)]),
        "zoom": .number(s.zoom),
        "outline": .bool(s.outline),
        "args": .object(args),
        "actions": .number(Double(s.actions.count)),
        "replays": .number(Double(s.replays)),
        "panels": .array(StoryDock.openPanels().map { .string($0) }),
        "inspector": .number(Double(s.inspector.count)),
        "play": .array(s.play.story == s.story ? s.play.results.map { .string($0) } : []),
      ]
    }
  }

  private static func value(_ args: StoryArgs, component: Int, index: Int) -> AutomationValue {
    let catalog = Catalog.shared
    switch catalog.stored(args, component: component, index: index) {
    case .text(let s), .option(let s): return .string(s)
    case .bool(let b): return .bool(b)
    case .number(let n): return .number(n)
    case .date(let d): return .string(ISO8601DateFormatter().string(from: Date(timeIntervalSinceReferenceDate: d)))
    case .color(let c): return .array(c.map { .number(Double($0)) })
    }
  }

  /// `Component/Story`, or a story name when only one story has it.
  static func select(_ name: String) throws {
    let all = Catalog.shared.allStories
    let found = StoryID(rawValue: name).flatMap { all.contains($0) ? $0 : nil }
      ?? all.first { $0.story.caseInsensitiveCompare(name) == .orderedSame }
    guard let id = found else {
      throw AutomationError("story_not_found", "No story named \(name).", details: ["stories": .array(all.map { .string($0.rawValue) })])
    }
    Store.edit { $0.select(id) }
  }

  /// The Controls panel's path: the args set, the story started afresh, read as the arg's
  /// control reads a value.
  static func setArg(_ name: String, _ raw: AutomationValue) throws {
    let catalog = Catalog.shared
    let target: (component: Int, first: Int, index: Int)? = Store.read { s in
      let first = Int(catalog.components[s.component].args.start)
      guard let i = catalog.components[s.component].args.range.first(where: { catalog.argNames[$0] == name }) else { return nil }
      return (s.component, first, i - first)
    }
    guard let target else { throw invalid("The story has no arg named \(name).") }
    let type = catalog.argTypes[target.first + target.index]
    var text: String?
    let value: ArgValue?
    switch type.control {
    case .text, .lines:
      text = raw.string
      value = nil
    case .bool: value = raw.bool.map { .bool($0) }
    case .number(let lo, let hi, _): value = raw.number.map { .number(min(max($0, Double(lo)), Double(hi))) }
    case .options(let range):
      value = raw.string.flatMap { catalog.optionNames[range.range].firstIndex(of: $0) }.map { .option($0 - Int(range.start)) }
    case .date: value = raw.string.flatMap { ISO8601DateFormatter().date(from: $0) }.map { .date($0) }
    case .color:
      let c = (raw.array ?? []).compactMap { $0.number.map(Float.init) }
      value = c.count == 4 ? .color(float4(c[0], c[1], c[2], c[3])) : nil
    }
    switch type.control {
    case .text, .lines:
      guard let text else { throw invalid("value does not suit the control of \(name).") }
      Store.edit { s in s.setArg(target.index, s.args.values[target.index], text: text) }
    default:
      guard let value else { throw invalid("value does not suit the control of \(name).") }
      Store.edit { $0.setArg(target.index, value) }
    }
  }

  static func save(_ a: AutomationValue) throws -> AutomationValue {
    guard let folder = a["directory"].string, folder.hasPrefix("/") else { throw invalid("state.save needs an absolute directory.") }
    var state = inspect().object ?? [:]
    state["stories"] = nil
    state["actions"] = nil
    state["replays"] = nil
    state["directory"] = .string(folder)
    return .object(state)
  }

  static func restore(_ a: AutomationValue) throws -> AutomationValue {
    if let id = a["story"]["id"].string { try select(id) }
    if let mode = a["mode"].string { if mode == "docs" { StoryCommands.showDocs() } else { StoryCommands.showCanvas() } }
    if let name = a["appearance"].string, let index = StorybookState.appearances.firstIndex(of: name) {
      Store.edit { $0.setAppearance(index) }
    }
    if let name = a["background"].string, let index = StorybookState.backgrounds.firstIndex(of: name) {
      Store.edit { $0.setBackground(index) }
    }
    if let name = a["width"].string, let index = StorybookState.widths.firstIndex(of: name) {
      Store.edit { $0.setWidth(index) }
    }
    if let zoom = a["zoom"].number { Store.edit { $0.setZoom(zoom) } }
    if let outline = a["outline"].bool { Store.edit { $0.setOutline(outline) } }
    return inspect()
  }
}
