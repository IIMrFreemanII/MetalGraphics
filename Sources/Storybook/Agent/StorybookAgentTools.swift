import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentCode
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The Storybook's agent tools: their definitions, and what each does. They call the functions
/// the Story menu and the panels call (`StorybookAutomation`, `StorybookModel`), so the agent
/// sees and changes what the user does.
enum StorybookAgentTools {
  typealias S = AgentSchema

  static let definitions: [AgentToolDefinition] = [
    .init(name: "story_select",
          description: "Show a story on the canvas: \"Component/Story\" (e.g. Button/Styles) or a story name when only one has it. Returns the story id.",
          schema: S.object(["story": S.string], required: ["story"]), effect: .view),
    .init(name: "story_inspect",
          description: "The shown story in exact values: its args with type, control, default and current value, the canvas mode, appearance and zoom, its layout and play steps, and the canvas's nodes (path, type, text, frame [x, y, w, h] relative to the story): by default those with a frame or text, tree: \"full\" for every wrapper too. Finding things is the graph's job; use this for the values.",
          schema: S.object(["tree": S.oneOf(["laid-out", "full"])]), effect: .readOnly),
    .init(name: "story_set_args",
          description: "Set args of the shown story as the Controls panel does: {values: {name: value}} (strings for text and options, numbers, booleans, [r,g,b,a] for colours, ISO dates), or {reset: true} for the story's own args.",
          schema: S.object(["values": ["type": "object"], "reset": S.boolean]), effect: .document),
    .init(name: "canvas_capture",
          description: "A PNG of the shown story as the golden tests crop it. appearance: light, dark or both (default: as the canvas shows it). node: a canvas path (from story_inspect or an mg://canvas reference) to outline in the picture.",
          schema: S.object(["appearance": S.oneOf(["light", "dark", "both"]), "node": S.string]), effect: .readOnly),
    .init(name: "golden_compare",
          description: "The shown story against its golden images, light and dark, by the method of ComponentGoldenTests: per appearance the share of differing pixels and the diff image. Only the first story of each component has goldens.",
          schema: S.object([:]), effect: .readOnly),
    .init(name: "parity_compare",
          description: "Compares the retained story with its ImmediateStorybook copy, same args and appearance, by the method of the golden tests: returns both images, the share of differing pixels (percent) and the differing regions. appearance: light (default), dark or both. story: \"Component/Story\" (default: the shown story). The first call starts a headless ImmediateStorybook (a few seconds); later calls reuse it.",
          schema: S.object(["appearance": S.oneOf(["light", "dark", "both"]), "story": S.string]), effect: .process),
    .init(name: "interactions_run",
          description: "Run the shown story's play function with real pointer events, as the Interactions panel does. One result per step: passed, or why it failed.",
          schema: S.object([:]), effect: .readOnly),
    .init(name: "design_reference",
          description: "A component's design reference: its DesignSystemWeb/meta.mjs entry (name, swift type, summary, props, jsx example) and the boards in DesignSystemWeb/boards that mention it. Default: the shown story's component.",
          schema: S.object(["component": S.string]), effect: .readOnly),
    .init(name: "theme_tokens",
          description: "The theme's tokens a component must draw with: colour roles and hues (light and dark), glass roles, radii, type, spacing and the chart palette.",
          schema: S.object([:]), effect: .readOnly),
    .init(name: "golden_update",
          description: "Re-record the shown story's goldens, light and dark, from the canvas as it is now. Always asks the user.",
          schema: S.object([:]), effect: .files, alwaysAsks: true),
    .init(name: "ref_read",
          description: "Read what an mg:// reference names now: a component, story, canvas node (with a crop), arg, golden (with its image), source lines, board, check or app event.",
          schema: S.object(["uri": S.string], required: ["uri"]), effect: .readOnly),
    .init(name: "record_play",
          description: "Turn this turn's ui_act clicks and hovers on the canvas into play steps for the shown story, with expectations for the args that now differ from the story's and for the newest action: Swift for the story's play: in both Storybooks. Propose the edit with it, so a behaviour you reproduced becomes an Interactions test. Check each step is on the canvas.",
          schema: S.object([:]), effect: .readOnly),
    .init(name: "app_relaunch",
          description: "Build Storybook and relaunch it after this turn, then continue this chat. Use it when a hot reload cannot apply the change (a new stored property, a new override in a non-final class, a new story in the catalog). Then end your turn.",
          schema: S.object(["reason": S.string], required: ["reason"]), effect: .process),
  ]

  static var catalog: AgentToolCatalog {
    AgentToolCatalog(definitions: definitions + AgentUITools.definitions + [AgentLogCapture.definition, StorybookBoards.definition] + AgentDevTools.definitions(defaultProduct: "Storybook")
                     + AgentCodeTools.definitions + AgentCoreTools.all,
                     relations: ["story_set_args": "edited", "golden_update": "edited"])
  }

  static func summary(_ tool: String, _ a: AutomationValue) -> String {
    switch tool {
    case "story_select": return a["story"].string ?? ""
    case "story_set_args": return a["reset"].bool == true ? "reset" : (a["values"].object?.keys.sorted().joined(separator: ", ") ?? "")
    case "canvas_capture": return [a["appearance"].string, a["node"].string].compactMap { $0 }.joined(separator: " · ")
    case "parity_compare": return [a["story"].string, a["appearance"].string].compactMap { $0 }.joined(separator: " · ")
    case "design_reference": return a["component"].string ?? "shown story"
    case "board_capture": return [a["board"].string, a["section"].string, a["appearance"].string].compactMap { $0 }.joined(separator: " · ")
    case "app_relaunch": return a["reason"].string ?? ""
    case "record_play": return "this turn's steps"
    case "ref_read": return a["uri"].string ?? ""
    default:
      return AgentUITools.summary(tool, a) ?? AgentLogCapture.summary(tool, a) ?? AgentDevTools.summary(tool, a) ?? AgentCodeTools.summary(tool, a)
        ?? AgentCoreTools.summary(tool, a) ?? ""
    }
  }

  /// Which suites `run_tests {affected: true}` runs for the files this chat edited: the "UI tests"
  /// table of CLAUDE.md, for the folders the Storybook's agent may write. Anchored, so
  /// `^StorybookTests\.` does not also run ImmediateStorybookTests (5½ minutes).
  static let testSelection = AgentTestSelection(rules: [
    .init("Sources/ImmediateUI/", ["^ImmediateUITests\\.", "^ImmediateStorybookTests\\."]),
    .init("Sources/ImmediateStorybook/", ["^ImmediateStorybookTests\\."]),
    .init("Sources/MetalGraphicsLib/", ["^MetalGraphicsLibTests\\.", "^StorybookTests\\."]),
    .init("Sources/Storybook/", ["^StorybookTests\\."]),
    .init("DesignSystemWeb/", ["ParityTests"]),
  ])

  /// What `ui_act` may not touch: the chat panel and its cards, and the canvas's inline prompt.
  static let uiRefusals = AgentUITools.Refusals(inside: ["ChatPanel", "InlineEditLayer"])

  static func approvalTitle(_ tool: String, _ a: AutomationValue = .null) -> String {
    if let title = AgentUITools.approvalTitle(tool, a) ?? AgentDevTools.approvalTitle(tool, a) { return title }
    return switch tool {
    case "story_select": "Show another story?"
    case "story_set_args": "Change the story's args?"
    case "golden_update": "Re-record the goldens?"
    case "app_relaunch": "Rebuild and relaunch Storybook?"
    default: "Allow \(tool)?"
    }
  }
}

// MARK: - Running

extension StorybookAgent {
  func callTool(_ tool: String, arguments a: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    do {
      switch tool {
      case "story_select": return try select(a)
      case "story_inspect": return await inspect(full: a["tree"].string == "full")
      case "story_set_args": return try setArgs(a)
      case "canvas_capture": return try await capture(a, turn: turn)
      case "golden_compare": return await compareGoldens()
      case "parity_compare": return try await parityCompare(a)
      case "interactions_run": return await runInteractions()
      case "design_reference": return designReference(a)
      case "theme_tokens": return .json(StorybookDesignInfo.themeTokens())
      case "golden_update": return try await updateGoldens(turn: turn)
      case "app_relaunch": return relaunchRequest(a, turn: turn)
      case "ref_read":
        guard let uri = a["uri"].string, let reference = AgentReference.parse(uri) else {
          throw AutomationError.invalid("uri must be an mg:// reference.")
        }
        let chat = store.chat(turn.chatID) ?? store.selectedChat
        let (snapshot, image) = await host.snapshot(reference, chat: chat)
        let text = AgentPrompts.encode(["uri": .string(uri), "label": .string(snapshot.label), "now": snapshot.snapshot]) ?? "{}"
        return image.map { AgentToolOutcome.image($0, text: text) } ?? .text(text)
      case "code_definition", "code_references", "code_hover", "code_diagnostics":
        guard let code = Self.codeTools else {
          return .text("This Storybook has no project folder, so no code navigation.", isError: true)
        }
        return await code.call(tool, a) ?? .text("Unknown tool \(tool).", isError: true)
      case "record_play": return recordPlay(turn: turn)
      case "board_capture": return try await StorybookBoards.shared.capture(a, root: Self.sourceRoot)
      case "app_logs":
        return AgentLogCapture.shared.call(tool, a, chatID: turn.chatID, turnStart: turn.started) ?? .text("Unknown tool \(tool).", isError: true)
      case "build", "run_tests":
        guard let root = StorybookAgent.launchProfile.projectRoot else {
          return .text("This Storybook has no project folder: builds and tests need a debug build run from the package.", isError: true)
        }
        let edited = store.chat(turn.chatID)?.editedFiles ?? []
        let outcome = await AgentDevTools.call(tool, a, root: root, defaultProduct: "Storybook", selection: StorybookAgentTools.testSelection,
                                               edited: edited, turn: turn) ?? .text("Unknown tool \(tool).", isError: true)
        // A failure stays on the chat for a later turn (this one has the result already).
        if outcome.isError, !turn.isStopping {
          session.post(kind: tool == "build" ? "build_failed" : "tests_failed",
                       title: tool == "build" ? "Build failed" : "Tests failed",
                       detail: String(outcome.recordText.prefix(1_500)), toRunningTurn: false)
        }
        return outcome
      default:
        if let outcome = await AgentUITools.call(tool, a, refusals: StorybookAgentTools.uiRefusals) { return outcome }
        return .text("Unknown tool \(tool).", isError: true)
      }
    } catch {
      return .text((error as? AutomationError)?.message ?? "\(error)", isError: true)
    }
  }

  private var model: StorybookModel { StorybookModel.shared }

  /// The code navigation tools on the project root, made on the first call (sourcekit-lsp starts
  /// then, not at launch).
  static let codeTools: AgentCodeTools? = sourceRoot.map { AgentCodeTools(root: $0) }

  /// `record_play`: this turn's clicks and hovers by label, then what they left behind.
  func recordPlay(turn: AgentTurnInfo) -> AgentToolOutcome {
    let tools = store.chat(turn.chatID)?.turns.first { $0.id == turn.turnID }?.tools ?? []
    var steps: [String] = []
    var skipped: [String] = []
    for record in tools where record.name == "ui_act" && record.status == .succeeded {
      let a = record.arguments
      let action = a["action"].string ?? ""
      // The card's summary names the target by label ("click Save"), when the agent used an id.
      let fromSummary = record.summary.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init)
      guard ["click", "hover"].contains(action), a["button"].string != "right",
            let label = a["label"].string ?? fromSummary, !label.contains(":e") else {
        skipped.append(record.summary.isEmpty ? action : record.summary)
        continue
      }
      steps.append(action == "click" ? ".click(\(swiftString(label)))" : ".hover(\(swiftString(label)))")
    }
    let id = model.selection
    if let (component, story) = StoryRegistry.catalog().find(id) {
      let defaults = component.args(for: story).values
      for name in model.args.keys.sorted() {
        guard let value = model.args[name], defaults[name] != value else { continue }
        if let literal = Self.literal(value) { steps.append(".expectArg(\(swiftString(name)), \(literal))") }
        else { skipped.append("arg \(name) (a date or colour: check it by hand)") }
      }
    }
    if let action = model.actions.last { steps.append(".expectAction(\(swiftString(action.name)))") }
    let swift = "play: [" + steps.joined(separator: ", ") + "]"
    var value: [String: AutomationValue] = ["story": .string(id.rawValue), "steps": .array(steps.map(AutomationValue.string)),
                                            "retained": .string("Story(\(swiftString(id.story)), \(swift))"),
                                            "immediate": .string("StorySpec(\(swiftString(id.story)), \(swift))")]
    if !skipped.isEmpty { value["skipped"] = .array(skipped.map(AutomationValue.string)) }
    if steps.isEmpty { value["note"] = "No clicks or hovers by label in this turn, and nothing changed: use ui_act on the canvas first." }
    var outcome = AgentToolOutcome.json(.object(value))
    outcome.summary = "\(steps.count) step\(steps.count == 1 ? "" : "s")"
    outcome.touched = [.story(id.component, id.story)]
    return outcome
  }

  /// A story value as Swift, as a play step writes it; nil for dates and colours.
  static func literal(_ value: StoryValue) -> String? {
    switch value {
    case .text(let text): ".text(\(swiftString(text)))"
    case .bool(let flag): ".bool(\(flag))"
    case .number(let number): ".number(\(number.rounded() == number ? String(Int(number)) : String(number)))"
    case .option(let option): ".option(\(swiftString(option)))"
    case .date, .color: nil
    }
  }

  func select(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let name = a["story"].string else { throw AutomationError.invalid("story is required.") }
    try StorybookAutomation.select(name)
    let id = model.selection
    var outcome = AgentToolOutcome.json(["story": .string(id.rawValue)])
    outcome.touched = [.story(id.component, id.story)]
    outcome.summary = id.rawValue
    return outcome
  }

  func controlValue(_ control: ControlKind) -> AutomationValue {
    switch control {
    case .text: ["kind": "text"]
    case .lines: ["kind": "lines", "note": "items separated by commas"]
    case .bool: ["kind": "bool"]
    case .number(let range, let step): ["kind": "number", "min": .number(range.lowerBound), "max": .number(range.upperBound), "step": .number(step)]
    case .options(let options): ["kind": "options", "options": .array(options.map { .string($0) })]
    case .date: ["kind": "date", "note": "ISO 8601"]
    case .color: ["kind": "color", "note": "[r, g, b, a]"]
    }
  }

  func argsValue(for id: StoryID, current: [String: StoryValue]?) -> [AutomationValue] {
    guard let (component, story) = StoryRegistry.catalog().find(id) else { return [] }
    let defaults = component.args(for: story).values
    return component.argTypes.map { arg in
      var item: [String: AutomationValue] = [
        "name": .string(arg.name), "type": .string(arg.typeName), "control": controlValue(arg.control),
        "default": StorybookAutomation.value(defaults[arg.name] ?? arg.defaultValue), "summary": .string(arg.summary),
      ]
      if let current, let value = current[arg.name] { item["current"] = StorybookAutomation.value(value) }
      return .object(item)
    }
  }

  /// The shown story's values. Its canvas nodes are those laid out (with a frame) or holding
  /// text unless `full`: the wrappers between them (borders, clips, empty frames) are most of
  /// the tree and tell the model nothing; the paths still say where each node sits.
  func inspect(full: Bool = false) async -> AgentToolOutcome {
    let id = model.selection
    let catalog = StoryRegistry.catalog()
    guard let (component, story) = catalog.find(id) else { return .text("No story is shown.", isError: true) }
    let all = await StorybookCanvas.tree()
    let tree = full ? all : all.filter { $0.frame != nil || $0.label != nil }
    let shown = tree.prefix(150)
    var value: [String: AutomationValue] = [
      "story": .string(id.rawValue), "component": .string(component.name), "group": .string(component.group.rawValue),
      "layout": .string("\(story.layout)"), "source": .string(component.source),
      "play": .array(story.play.map { .string($0.description) }),
      "args": .array(argsValue(for: id, current: model.args)),
      "mode": .string(model.mode.rawValue.lowercased()), "appearance": .string(model.appearance.rawValue.lowercased()),
      "zoom": .number(model.zoom),
      "canvas": .array(shown.map { node in
        var item: [String: AutomationValue] = ["path": .string(node.path), "type": .string(node.type)]
        if let label = node.label { item["text"] = .string(label) }
        if let f = node.frame {
          item["frame"] = .array([f.minX, f.minY, f.width, f.height].map { .number((Double($0) * 10).rounded() / 10) })
        }
        return .object(item)
      }),
    ]
    if tree.count > shown.count { value["canvasTruncated"] = .number(Double(tree.count)) }
    if tree.isEmpty { value["canvasNote"] = "The canvas is not laid out (Docs mode, or no window)." }
    var outcome = AgentToolOutcome.json(.object(value))
    outcome.touched = [.story(id.component, id.story)]
    return outcome
  }

  func setArgs(_ a: AutomationValue) throws -> AgentToolOutcome {
    let id = model.selection
    if a["reset"].bool == true {
      StorybookCommands.resetArgs()
    } else {
      guard let values = a["values"].object, !values.isEmpty else {
        throw AutomationError.invalid("story_set_args needs values {name: value} or reset: true.")
      }
      // Every value is read before any is set, so a bad one changes nothing.
      let parsed = try values.sorted { $0.key < $1.key }.map { ($0.key, try StorybookAutomation.parseArg($0.key, $0.value, story: id)) }
      for (name, value) in parsed { model.setArgFromOutside(name, value) }
    }
    var outcome = AgentToolOutcome.json(["story": .string(id.rawValue),
                                         "args": .object(Dictionary(uniqueKeysWithValues: model.args.map { ($0.key, StorybookAutomation.value($0.value)) }))])
    outcome.touched = (a["values"].object?.keys.sorted() ?? []).map { .arg(id.component, id.story, $0) }
    return outcome
  }

  private func appearances(_ name: String?) throws -> [(String, CanvasAppearance?)] {
    switch name {
    case nil: return [(model.appearance.rawValue.lowercased(), nil)]
    case "light"?: return [("light", .light)]
    case "dark"?: return [("dark", .dark)]
    case "both"?: return [("light", .light), ("dark", .dark)]
    default: throw AutomationError.invalid("appearance must be light, dark or both.")
    }
  }

  func capture(_ a: AutomationValue, turn: AgentTurnInfo) async throws -> AgentToolOutcome {
    let id = model.selection
    let shots = try appearances(a["appearance"].string)
    var node: CanvasNode?
    if let path = a["node"].string {
      guard let found = await StorybookCanvas.node(at: path) else {
        throw AutomationError("node_not_found", "No canvas node at \(path). story_inspect lists the paths.")
      }
      node = found
    }
    var content: [AutomationValue] = []
    var pngs: [Data] = []
    for (name, appearance) in shots {
      guard let picture = await StorybookCanvas.capture(appearance: appearance) else {
        throw AutomationError("capture_unavailable", "The canvas could not be captured (Docs mode, or no window).")
      }
      var image = picture.image
      if let node, let rect = StorybookCanvas.nodeRect(node, in: picture) { image = StorybookCanvas.outlined(picture, rect) }
      guard let png = StorybookCanvas.png(image) else { throw AutomationError("capture_failed", "PNG encoding failed.") }
      let label = "\(id.rawValue), \(name)\(node.map { ", node \($0.path) outlined" } ?? ""), \(image.width)x\(image.height)px"
      content.append(["type": "text", "text": .string(label)])
      content.append(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"])
      pngs.append(png)
    }
    var outcome = AgentToolOutcome(content: content)
    if let first = pngs.first {
      outcome.render = (png: first, before: nil, title: id.rawValue, camera: ["appearance": .string(shots[0].0)], index: turn.nextImage())
    }
    outcome.touched = [.story(id.component, id.story)]
    return outcome
  }

  func compareGoldens() async -> AgentToolOutcome {
    let id = model.selection
    guard let root = Self.sourceRoot else {
      return .text("Goldens are in the source tree, which this build does not have.", isError: true)
    }
    guard StorybookGolden.hasGolden(id, root: root) else {
      let first = StoryRegistry.catalog().component(id.component)?.stories.first?.name ?? "the first story"
      return .text("\(id.rawValue) has no golden: ComponentGoldenTests records only the first story of each component (\(id.component)/\(first)).")
    }
    guard StorybookGoldenReference.isAtGoldenGeometry else { return await compareGoldensInReference(id) }
    var results: [StorybookGolden.Result] = []
    for appearance in ["light", "dark"] {
      results.append(await StorybookGolden.compare(id, appearance: appearance, root: root))
    }
    lastGolden[id.rawValue] = Dictionary(uniqueKeysWithValues: results.map { ($0.appearance, $0) })
    let items = results.map { AgentCheckRecord.Item(title: $0.appearance, passed: $0.passed, detail: "\($0.status.rawValue): \($0.detail)") }
    let passed = results.allSatisfy(\.passed)
    var outcome = AgentToolOutcome.json(["story": .string(id.rawValue), "passed": .bool(passed),
                                         "results": .array(results.map { r in
                                           ["appearance": .string(r.appearance), "status": .string(r.status.rawValue),
                                            "differingShare": .number(r.fraction), "worstChannelDelta": .number(Double(r.worst)),
                                            "detail": .string(r.detail)]
                                         })])
    outcome.check = (title: "Golden: \(id.rawValue)", items: items, images: results.compactMap { $0.diff ?? $0.current },
                     subject: .story(id.component, id.story))
    outcome.touched = [.story(id.component, id.story)]
    checked("Golden mismatch: \(id.rawValue)", story: id, passed: passed,
            detail: results.filter { !$0.passed }.map { "\($0.appearance): \($0.detail)" }.joined(separator: "\n"))
    return outcome
  }

  /// The text of an `agent.call` reply.
  static func text(of reply: AutomationValue) -> String {
    (reply["content"].array ?? []).compactMap { $0["text"].string }.joined(separator: "\n")
  }

  /// `golden_compare` in a window of the golden tests' geometry (this one is another size).
  private func compareGoldensInReference(_ id: StoryID) async -> AgentToolOutcome {
    let reply: AutomationValue
    do {
      reply = try await StorybookGoldenReference.shared.call("golden_compare", story: id, args: model.args)
    } catch {
      return .text("The golden reference Storybook could not compare: \((error as? AutomationError)?.message ?? "\(error)")", isError: true)
    }
    let text = Self.text(of: reply)
    guard let value = try? JSONDecoder().decode(AutomationValue.self, from: Data(text.utf8)), value["results"].array != nil else {
      return .text(text, isError: reply["isError"].bool ?? false)
    }
    let results = value["results"].array ?? []
    let items = results.map { r in
      AgentCheckRecord.Item(title: r["appearance"].string ?? "?", passed: r["status"].string == "match",
                            detail: "\(r["status"].string ?? ""): \(r["detail"].string ?? "")")
    }
    let passed = value["passed"].bool ?? false
    var fields = value.object ?? [:]
    fields["comparedIn"] = .string("a headless Storybook of the golden tests' window (\(Int(StorybookGoldenReference.windowSize.width))×\(Int(StorybookGoldenReference.windowSize.height)) at 2×)")
    var outcome = AgentToolOutcome.json(.object(fields))
    outcome.check = (title: "Golden: \(id.rawValue)", items: items, images: [], subject: .story(id.component, id.story))
    outcome.touched = [.story(id.component, id.story)]
    checked("Golden mismatch: \(id.rawValue)", story: id, passed: passed,
            detail: items.filter { !$0.passed }.map { "\($0.title): \($0.detail ?? "")" }.joined(separator: "\n"))
    return outcome
  }

  func runInteractions() async -> AgentToolOutcome {
    let id = model.selection
    guard let (_, story) = StoryRegistry.catalog().find(id) else { return .text("No story is shown.", isError: true) }
    guard !story.play.isEmpty else { return .text("\(id.rawValue) has no play function.") }
    guard let context = StoryPlayer.windowContext else {
      return .text("There is no Storybook window to play in.", isError: true)
    }
    let steps = story.play
    nonisolated(unsafe) let windowContext = context
    _ = await StorybookCanvas.onWindow { _ in StoryPlayer.shared.run(steps, windowContext) }
    if let app = StorybookCanvas.headlessApp {
      app.advance(Double(steps.count + 2) * StoryPlayer.stepDelay)
    } else {
      let deadline = Date().addingTimeInterval(Double(steps.count + 2) * StoryPlayer.stepDelay + 5)
      while Date() < deadline {
        let results = model.playResults
        if results.count == steps.count, results.allSatisfy({ $0 == "pass" }) || results.contains(where: { $0 != "pass" && !$0.isEmpty }) { break }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
    }
    let results = model.playResults
    var items: [AgentCheckRecord.Item] = []
    for (index, step) in steps.enumerated() {
      let result = results.indices.contains(index) ? results[index] : ""
      items.append(.init(title: step.description, passed: result == "pass",
                         detail: result == "pass" ? nil : (result.isEmpty ? "not run" : result)))
    }
    let passed = items.allSatisfy(\.passed)
    var outcome = AgentToolOutcome.json(["story": .string(id.rawValue), "passed": .bool(passed),
                                         "steps": .array(items.map { ["step": .string($0.title), "passed": .bool($0.passed),
                                                                      "detail": $0.detail.map { .string($0) } ?? .null] })])
    outcome.check = (title: "Interactions: \(id.rawValue)", items: items, images: [], subject: .story(id.component, id.story))
    outcome.touched = [.story(id.component, id.story)]
    let firstFailure = items.first { !$0.passed }
    checked("Interaction failed: \(id.rawValue)", story: id, passed: passed,
            detail: "\(firstFailure?.title ?? ""): \(firstFailure?.detail ?? "")")
    return outcome
  }

  func designReference(_ a: AutomationValue) -> AgentToolOutcome {
    let catalog = StoryRegistry.catalog()
    let name = a["component"].string ?? model.selection.component
    guard let component = catalog.component(name) else {
      return .text("No component named \(name).", isError: true)
    }
    var outcome = AgentToolOutcome.json(StorybookDesignInfo.reference(component: component.name, web: component.webName, root: Self.sourceRoot))
    outcome.touched = [.component(component.name)]
    return outcome
  }

  func updateGoldens(turn: AgentTurnInfo) async throws -> AgentToolOutcome {
    let id = model.selection
    guard let root = Self.sourceRoot else { throw AutomationError("no_sources", "Goldens are in the source tree, which this build does not have.") }
    if !StorybookGoldenReference.isAtGoldenGeometry {
      // Recorded where the tests compare them: a window of the tests' size and scale.
      let reply = try await StorybookGoldenReference.shared.call("golden_update", story: id, args: model.args)
      if reply["isError"].bool == true { throw AutomationError("golden_update", Self.text(of: reply)) }
      lastGolden[id.rawValue] = nil
      checkRevision += 1
      var outcome = AgentToolOutcome.text(Self.text(of: reply))
      outcome.touched = [.story(id.component, id.story)]
      return outcome
    }
    var files: [String] = []
    for appearance in ["light", "dark"] {
      files.append(try await StorybookGolden.record(id, appearance: appearance, root: root))
    }
    lastGolden[id.rawValue] = nil
    checkRevision += 1
    var outcome = AgentToolOutcome.json(["story": .string(id.rawValue), "recorded": .array(files.map { .string($0) })])
    outcome.touched = [.story(id.component, id.story)]
    return outcome
  }

  func relaunchRequest(_ a: AutomationValue, turn: AgentTurnInfo) -> AgentToolOutcome {
    let reason = a["reason"].string ?? "relaunch"
    if let problem = session.requestRelaunch(reason: reason, turn: turn) {
      return .text(problem, isError: true)
    }
    return .text("Relaunching after this turn; end your turn now.")
  }
}
