import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

// The chat group's cards and chips, with the retained Storybook's component, story and arg names
// (`Sources/Storybook/Stories/ChatStories.swift`), drawn with ImmediateUI.

/// A number as Swift writes it.
private func chatNumber(_ value: Double) -> String {
  value.rounded() == value ? "\(Int(value))" : "\(value)"
}

// MARK: - ReferenceChip

enum ReferenceChipStory {
  static let letter = 0, hue = 1, label = 2, state = 3, removable = 4

  static let hueNames = ThemeHue.allCases.map { "\($0)" }
  static let stateNames = ["normal", "renamed", "deleted"]

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ReferenceChip",
      summary: "A small inline chip naming one thing: its letter on a coloured tile and its name. It can be renamed, deleted, tapped or removed.",
      source: "Sources/ImmediateUI/Widgets/ChatCards.swift",
      args: Self.args, stories: Self.stories, render: Self.render, snippet: Self.snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("letter", "O", "The tile's letter."),
    .options("hue", hueNames, "orange", "The tile's colour."),
    .text("label", "Cube", "The name."),
    .options("state", stateNames, "normal", "Whether the thing is as it was."),
    .bool("removable", false, "A \u{2715} at the end."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Chips", layout: .padded),
    StorySpec("Renamed", [("state", .option("renamed"))]),
    StorySpec("Deleted", [("state", .option("deleted"))]),
    StorySpec(
      "Removable", [("removable", .bool(true))],
      play: [.click("Cube"), .expectAction("tapped")]),
  ]

  /// Logs what a click on a chip was.
  private static func report(_ event: ImmediateContext.ReferenceChipEvent?, _ env: StoryEnv) {
    switch event {
    case .tapped: env.action("tapped")
    case .removed: env.action("removed")
    case nil: break
    }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let state: ImmediateContext.ReferenceChipState
    switch args[option: Self.state] {
    case 1: state = .renamed(previous: "Box")
    case 2: state = .deleted(note: "Deleted in this turn")
    default: state = .normal
    }
    let removable = args[bool: Self.removable]
    let chipHue = ThemeHue.allCases[args[option: hue]]
    let plain = args[text: label] == "Cube" && args[option: Self.state] == 0 && !removable
    if plain {
      ui.hstack(.fill(.horizontal).spacing(8).alignment(.topLeading)) {
        report(ui.referenceChip(letter: ImText(args[text: letter]), hue: chipHue, label: "Cube"), env)
        report(ui.referenceChip(letter: "L", hue: .yellow, label: "Key Light"), env)
        report(ui.referenceChip(letter: "S", hue: .indigo, label: "Scene.metal:40-80"), env)
        report(ui.referenceChip(letter: "O", hue: .gray, label: "Old Sphere", state: .deleted(note: "Deleted in this turn")), env)
      }
    } else {
      report(
        ui.referenceChip(
          letter: ImText(args[text: letter]), hue: chipHue, label: ImText(args[text: label]), state: state, removable: removable),
        env)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write(
      "switch ui.referenceChip(letter: \(swiftString(args[text: letter])), hue: .\(hueNames[args[option: hue]]), label: \(swiftString(args[text: label]))) {\ncase .tapped: select(cube)\ncase .removed: detach(cube)\ncase nil: break\n}")
  }
}

// MARK: - ToolCallCard

enum ToolCallCardStory {
  static let name = 0, summary = 1, status = 2, duration = 3, chips = 4, expanded = 5

  static let statusNames = ["running", "waiting", "succeeded", "failed", "denied", "cancelled"]

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ToolCallCard",
      summary: "One call to a tool: a status glyph, its name, a one-line summary and how long it took; chips and an image under it; arguments and result when opened.",
      source: "Sources/ImmediateUI/Widgets/ChatCards.swift",
      args: Self.args, stories: Self.stories, render: Self.render, snippet: Self.snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("name", "update_objects", "The tool."),
    .text("summary", "Cube \u{2192} red", "What it did, in a line."),
    .options("status", statusNames, "succeeded", "Where it is."),
    .number("duration", 0 ... 60, step: 0.1, 0.4, "Seconds; 0 hides it."),
    .bool("chips", true, "References under the header."),
    .bool("expanded", false, "Open."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Succeeded"),
    StorySpec(
      "Expanded", [("expanded", .bool(true))],
      play: [.click("update_objects"), .expectAction("expanded changed")]),
    StorySpec("Running", [("status", .option("running")), ("duration", .number(0)), ("chips", .bool(false))]),
    StorySpec("Waiting", [("status", .option("waiting")), ("duration", .number(0)), ("chips", .bool(false))]),
    StorySpec("Failed", [("status", .option("failed")), ("summary", .text("No object named Cubee"))]),
    StorySpec("Denied", [("status", .option("denied")), ("duration", .number(0))]),
    StorySpec("Cancelled", [("status", .option("cancelled")), ("duration", .number(0))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let status: ImmediateContext.ToolCallStatus
    switch args[option: Self.status] {
    case 0: status = .running
    case 1: status = .waiting
    case 3: status = .failed
    case 4: status = .denied
    case 5: status = .cancelled
    default: status = .succeeded
    }
    var open = args[bool: expanded]
    let seconds = args[float: duration]
    let showChips = args[bool: chips]
    let toggled = ui.toolCallCard(
      name: ImText(args[text: name]), summary: ImText(args[text: summary]), status: status, duration: seconds > 0 ? seconds : nil,
      expanded: &open, arguments: "{\n  \"id\": \"cube\",\n  \"color\": [1, 0, 0, 1]\n}",
      result: status == .succeeded ? "1 object updated" : nil, hasFooter: showChips, .frame(width: 460),
      footer: {
        _ = ui.referenceChip(letter: "O", hue: .orange, label: "Cube")
      })
    if toggled { args[bool: expanded] = open }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write(
      "if ui.toolCallCard(name: \(swiftString(args[text: name])), summary: \(swiftString(args[text: summary])), status: .\(statusNames[args[option: status]]),\n                   duration: \(chatNumber(args[number: duration])), expanded: &expanded, arguments: json) {\n  save(expanded)\n}")
  }
}

// MARK: - PlanChecklist

enum PlanChecklistStory {
  static let title = 0, done = 1

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "PlanChecklist",
      summary: "A plan the agent works through: a title, how many steps are done, and a row per step.",
      source: "Sources/ImmediateUI/Widgets/ChatCards.swift",
      args: Self.args, stories: Self.stories, render: Self.render, snippet: Self.snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("title", "Plan", "Its title."),
    .number("done", 0 ... 4, step: 1, 1, "How many steps are done; the next is in progress."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Default"), StorySpec("Done", [("done", .number(4))]), StorySpec("Not started", [("done", .number(0))]),
  ]

  /// Step `i`'s text: literals, so a frame builds nothing.
  private static func text(_ i: Int) -> ImText {
    switch i {
    case 0: "Read Scene.metal"
    case 1: "Add the shadow pass"
    case 2: "Rebuild the pipeline state"
    default: "Run the tests"
    }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let finished = Int(args[number: done])
    ui.planChecklist(title: ImText(args[text: title]), count: 4, .frame(width: 360)) { i in
      (Self.text(i), i < finished ? .completed : (i == finished ? .inProgress : .pending))
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write(
      "ui.planChecklist(title: \(swiftString(args[text: title])), count: steps.count) { i in\n  (ImText(steps[i].text), steps[i].state)\n}")
  }
}

// MARK: - ChatComposer

enum ChatComposerStory {
  static let text = 0, height = 1, running = 2, canSend = 3, attachments = 4, notice = 5, targeted = 6

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ChatComposer",
      summary: "The box a message is typed in: the app's editor at a height it sets, attachments, a notice, accessories, and Send, or Stop and Send while the agent runs.",
      source: "Sources/ImmediateUI/Widgets/ChatCards.swift",
      args: Self.args, stories: Self.stories, render: Self.render, snippet: Self.snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("text", "", "What the editor shows."),
    .number("height", 20 ... 160, step: 1, 20, "The editor's height."),
    .bool("running", false, "The agent is running: Stop shows."),
    .bool("canSend", true, "Send is enabled."),
    .bool("attachments", false, "A row of chips above the editor."),
    .text("notice", "", "A line above the editor; empty for none."),
    .bool("targeted", false, "A drop is over it."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Empty", [("canSend", .bool(false))]),
    StorySpec(
      "Typing",
      [("text", .text("Make the cube red and move it next to @Key Light")), ("height", .number(40))]),
    StorySpec("Running", [("running", .bool(true)), ("attachments", .bool(true))]),
    StorySpec("Drop target", [("targeted", .bool(true)), ("notice", .text("Drop to attach"))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let draft = args[text: text]
    let line = args[text: notice]
    let action = ui.chatComposer(
      "Message", editorHeight: args[float: height], running: args[bool: running], canSend: args[bool: canSend],
      targeted: args[bool: targeted], notice: line.isEmpty ? nil : ImText(line), hasAttachments: args[bool: attachments],
      .frame(width: 520),
      editor: {
        if draft.isEmpty {
          ui.text("Message the agent\u{2026}", color: .placeholder)
        } else {
          ui.text(ImText(draft))
        }
      },
      attachments: {
        _ = ui.referenceChip(letter: "O", hue: .orange, label: "Cube")
        _ = ui.referenceChip(letter: "L", hue: .yellow, label: "Key Light")
        _ = ui.referenceChip(letter: "S", hue: .indigo, label: "Scene.metal:40-80")
      },
      accessories: {
        if ui.pressable("Claude Sonnet", content: { ui.text("Claude Sonnet", lineLimit: 1) }).clicked { env.action("model menu") }
      })
    switch action {
    case .send: env.action("send")
    case .stop: env.action("stop")
    case nil: break
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write(
      "switch ui.chatComposer(\"Message\", editorHeight: \(chatNumber(args[number: height])), running: \(args[bool: running]), canSend: \(args[bool: canSend]),\n                       editor: { editor() }) {\ncase .send: send()\ncase .stop: stop()\ncase nil: break\n}")
  }
}
