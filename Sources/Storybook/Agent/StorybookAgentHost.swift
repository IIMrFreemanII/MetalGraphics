import AppGraph
import CryptoKit
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// What the shared session needs from the Storybook: its profile, prompt and tools, the
/// `<context>` block, snapshots of its reference kinds, checkpoints (the story and its args),
/// and the kinds of change an inline edit can propose (`source`, `args`).
@MainActor
final class StorybookAgentHost: AgentSessionHost {
  weak var agent: StorybookAgent?

  var appName: String { "Storybook" }
  var launchProfile: AgentLaunchProfile { StorybookAgent.launchProfile }
  var systemPrompt: String { StorybookAgent.systemPrompt + AgentPrompts.shared }
  var catalog: AgentToolCatalog { StorybookAgentTools.catalog }
  var graph: AppGraphSession? { agent?.graph }

  private var model: StorybookModel { StorybookModel.shared }

  // MARK: - Turns

  func turnContext(chat: AgentChat, turn: AgentTurnInfo?) -> AutomationValue {
    ["mode": .string(chat.mode.rawValue), "turn": .number(Double(chat.nextTurnNumber)),
     "story": .string(model.selection.rawValue), "appearance": .string(model.appearance.rawValue.lowercased()),
     "storybookMode": .string(model.mode.rawValue.lowercased()),
     "catalogRevision": .number(Double(StorybookGraphProvider.catalogRevision(StoryRegistry.catalog())))]
  }

  /// The checks a turn that changed these files should have run (see `rules(changedFiles:)`).
  func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] {
    Self.rules(changedFiles: changedFiles)
  }

  // MARK: - Sweeps

  var sweepTemplates: [AgentSweepTemplate] {
    [
      AgentSweepTemplate(
        id: "stories-vs-boards", title: "Every story against its board",
        prompt: "For each story below: select it (story_select), capture its canvas (canvas_capture), and compare it with its design board (design_reference, board_capture). Report the differences in size, colour, type, radius and spacing.", batch: 5),
      AgentSweepTemplate(
        id: "goldens", title: "Every golden against its story",
        prompt: "For each story below, run golden_compare and report the stories whose canvas differs from its golden.", batch: 10),
      AgentSweepTemplate(
        id: "immediate-parity", title: "Immediate parity",
        prompt: "For each component below, run parity_compare on its stories and report the differences between the retained and the immediate version.", batch: 5),
    ]
  }

  func sweepItems(template id: String) -> [AgentReference] {
    let catalog = StoryRegistry.catalog()
    switch id {
    case "stories-vs-boards", "goldens":
      return catalog.components.flatMap { component in component.stories.map { AgentReference.story(component.name, $0.name) } }
    case "immediate-parity":
      return catalog.components.map { AgentReference.component($0.name) }
    default:
      return []
    }
  }

  /// The Storybook's rules: Swift sources want a build and the affected tests; the library and the
  /// stories want goldens; the immediate UI wants parity. Both compare tools act on the shown story.
  nonisolated static func rules(changedFiles: [String]) -> [AgentTurnSummary.Expected] {
    func changed(_ prefixes: String...) -> Bool { changedFiles.contains { file in prefixes.contains { file.hasPrefix($0) } } }
    var expected: [AgentTurnSummary.Expected] = []
    if changedFiles.contains(where: { $0.hasSuffix(".swift") && ($0.hasPrefix("Sources/") || $0.hasPrefix("Tests/")) }) {
      expected.append(.init(tool: "build", title: "Build", reason: "Swift sources changed", arguments: [:]))
      expected.append(.init(tool: "run_tests", title: "Tests", reason: "Swift sources changed", arguments: ["affected": true]))
    }
    if changed("Sources/MetalGraphicsLib/", "Sources/Storybook/Stories/") {
      expected.append(.init(tool: "golden_compare", title: "Goldens", reason: "a component's look may have changed", arguments: [:]))
    }
    if changed("Sources/ImmediateUI/", "Sources/ImmediateStorybook/") {
      expected.append(.init(tool: "parity_compare", title: "Immediate parity", reason: "the immediate UI changed", arguments: [:]))
    }
    return expected
  }

  func summary(_ tool: String, _ arguments: AutomationValue) -> String { StorybookAgentTools.summary(tool, arguments) }
  func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String { StorybookAgentTools.approvalTitle(tool, arguments) }

  /// The story and its args as the turn began, in a file of the chat's folder: what Rewind restores.
  func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint? {
    let state = StoryState(story: model.selection.rawValue, args: model.args)
    turn.appState = state
    guard let data = try? JSONEncoder().encode(state),
          let file = try? store.writeFile(chat: turn.chatID, data: data, extension: "json") else { return nil }
    return AgentCheckpoint(sceneFile: file)
  }

  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    guard let agent else { return .text("Storybook's agent is not running.", isError: true) }
    return await agent.callTool(tool, arguments: arguments, turn: turn)
  }

  func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {
    guard let agent, let data = agent.store.readFile(chat: chat.id, name: checkpoint.sceneFile),
          let state = try? JSONDecoder().decode(StoryState.self, from: data) else {
      throw AgentSession.SessionError.cannotRewind("This turn has no saved story to return to.")
    }
    try state.restore()
  }

  /// `state_snapshot`: the story, its args and the canvas's appearance.
  func captureState() throws -> AutomationValue {
    let state = StoryState(story: model.selection.rawValue, args: model.args)
    let data = try JSONEncoder().encode(state)
    var value = try JSONDecoder().decode(AutomationValue.self, from: data).object ?? [:]
    value["appearance"] = .string(model.appearance.rawValue)
    return .object(value)
  }

  func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws {
    var fields = state.object ?? [:]
    let appearance = fields.removeValue(forKey: "appearance")?.string.flatMap(CanvasAppearance.init(rawValue:))
    let story = try JSONDecoder().decode(StoryState.self, from: JSONEncoder().encode(AutomationValue.object(fields)))
    try story.restore()
    // Args the snapshot did not have go back to the story's own.
    for name in model.args.keys where story.args[name] == nil {
      if let (component, found) = StoryRegistry.catalog().find(model.selection), let value = component.args(for: found).values[name] {
        model.setArgFromOutside(name, value)
      }
    }
    if let appearance, appearance != model.appearance { model.setAppearance(appearance) }
  }

  struct StoryState: Codable {
    var story: String
    var args: [String: StoryValue]

    @MainActor func restore() throws {
      let model = StorybookModel.shared
      try StorybookAutomation.select(story)
      for (name, value) in args where model.args[name] != value { model.setArgFromOutside(name, value) }
    }
  }

  // MARK: - References

  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    let catalog = StoryRegistry.catalog()
    var image: Data?
    let value: AutomationValue
    let label: String
    let parts = reference.segments
    switch reference.kind {
    case .component:
      label = reference.id
      if let component = catalog.component(reference.id) {
        value = ["group": .string(component.group.rawValue), "summary": .string(component.summary), "source": .string(component.source),
                 "stories": .array(component.stories.map { .string($0.name) }), "web": component.webName.map { .string($0) } ?? .null]
      } else { value = ["missing": true] }
    case .story:
      label = reference.id
      if parts.count == 2, let (component, story) = catalog.find(StoryID(component: parts[0], story: parts[1])) {
        value = ["args": .array(agent?.argsValue(for: component.id(of: story), current: nil) ?? []),
                 "layout": .string("\(story.layout)"), "play": .array(story.play.map { .string($0.description) })]
      } else { value = ["missing": true] }
    case .canvas:
      label = parts.dropFirst(2).joined(separator: "/")
      let id = parts.count >= 2 ? StoryID(component: parts[0], story: parts[1]) : nil
      if let id, id == model.selection, parts.count > 2, let node = await StorybookCanvas.node(at: parts.dropFirst(2).joined(separator: "/")),
         let picture = await StorybookCanvas.capture(appearance: nil) {
        var fields: [String: AutomationValue] = ["type": .string(node.type), "path": .string(node.path)]
        if let text = node.label { fields["text"] = .string(text) }
        if let f = node.frame {
          fields["frame"] = ["x": .number(f.minX), "y": .number(f.minY), "width": .number(f.width), "height": .number(f.height)]
          if let rect = StorybookCanvas.nodeRect(node, in: picture) {
            image = StorybookCanvas.png(StorybookCanvas.cropped(picture, to: rect))
          }
        }
        value = .object(fields)
      } else {
        value = ["missing": true, "note": "Only the shown story's canvas can be read."]
      }
    case .arg:
      label = parts.last ?? reference.id
      if parts.count == 3, let (component, _) = catalog.find(StoryID(component: parts[0], story: parts[1])),
         let arg = component.argTypes.first(where: { $0.name == parts[2] }) {
        let id = StoryID(component: parts[0], story: parts[1])
        var fields: [String: AutomationValue] = ["type": .string(arg.typeName), "control": agent?.controlValue(arg.control) ?? .null,
                                                 "default": StorybookAutomation.value(arg.defaultValue)]
        if id == model.selection, let current = model.args[arg.name] { fields["current"] = StorybookAutomation.value(current) }
        value = .object(fields)
      } else { value = ["missing": true] }
    case .golden:
      label = parts.joined(separator: " ")
      if parts.count == 3, let root = StorybookAgent.sourceRoot,
         let url = StorybookGolden.url(StoryID(component: parts[0], story: parts[1]), appearance: parts[2], root: root),
         let data = try? Data(contentsOf: url) {
        image = data
        var fields: [String: AutomationValue] = ["file": .string(url.lastPathComponent)]
        if let last = agent?.lastGolden[parts[0] + "/" + parts[1]]?[parts[2]] {
          fields["lastComparison"] = ["status": .string(last.status.rawValue), "differingShare": .number(last.fraction), "detail": .string(last.detail)]
        }
        value = .object(fields)
      } else { value = ["missing": true, "note": "No golden image for this story and appearance."] }
    case .parity:
      label = reference.id
      if let last = StorybookParity.shared.results[reference.id] {
        var fields: [String: AutomationValue] = [
          "compared": true, "story": .string(last.story), "detail": .string(last.detail),
          "checked": .string(ISO8601DateFormatter().string(from: last.date)),
          "unit": "share is the percent of pixels that differ",
        ]
        for appearance in ["light", "dark"] {
          if last.sizeDiffered.contains(appearance) { fields[appearance] = "size differs" }
          else if let share = last.shares[appearance] { fields[appearance] = .number((share * 100).rounded() / 100) }
        }
        value = .object(fields)
        image = last.diff
      } else {
        value = ["compared": false]
      }
    case .source:
      label = reference.id + (reference.lines.map { ":\($0.lowerBound)-\($0.upperBound)" } ?? "")
      value = sourceValue(reference)
    case .board:
      label = reference.id
      let board = parts.last ?? reference.id
      var fields: [String: AutomationValue] = ["board": .string(board)]
      if let root = StorybookAgent.sourceRoot,
         FileManager.default.fileExists(atPath: root.appendingPathComponent("DesignSystemWeb/boards/\(board).html").path) {
        fields["file"] = .string("DesignSystemWeb/boards/\(board).html")
      }
      value = .object(fields)
    default:
      label = reference.uri
      value = ["unsupported": "Not a Storybook item."]
    }
    return (AgentReferenceSnapshot(reference: reference, label: label, snapshot: value), image)
  }

  private func sourceValue(_ reference: AgentReference) -> AutomationValue {
    guard let root = StorybookAgent.sourceRoot else { return ["missing": true, "note": "This build has no source tree."] }
    let gate = AgentPermissionGate(root: root, rules: StorybookAgent.builtInRules)
    guard let path = gate.relative(reference.id), let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else {
      return ["missing": true]
    }
    let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    var fields: [String: AutomationValue] = ["file": .string(path), "sha256": .string(hash)]
    if let lines = reference.lines {
      let all = text.components(separatedBy: "\n")
      let slice = all[max(lines.lowerBound - 1, 0)..<min(lines.upperBound, all.count)]
      fields["lines"] = .string("\(lines.lowerBound)-\(lines.upperBound)")
      fields["text"] = .string(String(slice.joined(separator: "\n").prefix(8_000)))
    }
    return .object(fields)
  }

  // MARK: - Inline changes

  func previewChange(kind: String, arguments: AutomationValue) throws -> AutomationValue {
    switch kind {
    case "source":
      let (file, text, new) = try sourceEdit(arguments)
      return ["file": .string(file), "old": .string(text), "new": .string(new)]
    case "args":
      let (id, values) = try argsChange(arguments)
      let current = model.selection == id ? model.args : (StoryRegistry.catalog().find(id).map { $0.0.args(for: $0.1).values } ?? [:])
      var before: [String: AutomationValue] = [:]
      var after: [String: AutomationValue] = [:]
      for (name, value) in values {
        before[name] = current[name].map(StorybookAutomation.value) ?? .null
        after[name] = StorybookAutomation.value(value)
      }
      return ["title": .string("Args of \(id.rawValue)"), "before": .object(before), "after": .object(after)]
    default:
      throw AutomationError("unsupported_change", "Storybook has source and args changes, not \(kind).")
    }
  }

  func applyChange(_ change: AgentChangeProposal) throws {
    switch change.kind {
    case "source":
      let (file, _, new) = try sourceEdit(change.arguments)
      guard let root = StorybookAgent.sourceRoot else { throw AutomationError("no_sources", "This build has no source tree.") }
      try new.write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
    case "args":
      let (id, values) = try argsChange(change.arguments)
      if model.selection != id { try StorybookAutomation.select(id.rawValue) }
      // The model has no undo stack; the change is made as the Controls panel makes it.
      for (name, value) in values.sorted(by: { $0.key < $1.key }) { model.setArgFromOutside(name, value) }
    default:
      throw AutomationError("unsupported_change", "Storybook has source and args changes, not \(change.kind).")
    }
  }

  /// A source change checked: the file (relative to the root, inside the folders the agent may
  /// change), its text now, and its text with the one occurrence of `old_string` replaced.
  private func sourceEdit(_ a: AutomationValue) throws -> (file: String, text: String, new: String) {
    guard let file = a["file"].string, let old = a["old_string"].string, let new = a["new_string"].string, !old.isEmpty else {
      throw AutomationError.invalid("A source change needs file, old_string and new_string.")
    }
    guard let root = StorybookAgent.sourceRoot else { throw AutomationError("no_sources", "This build has no source tree.") }
    let gate = AgentPermissionGate(root: root, rules: StorybookAgent.builtInRules)
    switch gate.check(tool: "Edit", input: ["file_path": .string(file)], mode: .auto, inline: false) {
    case .allow: break
    case .deny(let message): throw AutomationError("file_not_allowed", message)
    case .ask: throw AutomationError("file_not_allowed", "\(file) cannot be changed.")
    }
    guard let path = gate.relative(file) else { throw AutomationError("file_not_allowed", "\(file) is outside the project.") }
    guard let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else {
      throw AutomationError("file_not_found", "\(path) cannot be read.")
    }
    let count = text.components(separatedBy: old).count - 1
    guard count == 1 else {
      throw AutomationError("old_string_mismatch", count == 0 ? "old_string is not in \(path)." : "old_string occurs \(count) times in \(path); make it unique.")
    }
    return (path, text, text.replacingOccurrences(of: old, with: new))
  }

  private func argsChange(_ a: AutomationValue) throws -> (StoryID, [String: StoryValue]) {
    guard let story = a["story"].string, let id = StoryID(rawValue: story), StoryRegistry.catalog().find(id) != nil,
          let raw = a["values"].object, !raw.isEmpty else {
      throw AutomationError.invalid("An args change needs story (Component/Story) and values {name: value}.")
    }
    var parsed: [String: StoryValue] = [:]
    for (name, value) in raw { parsed[name] = try StorybookAutomation.parseArg(name, value, story: id) }
    return (id, parsed)
  }
}
