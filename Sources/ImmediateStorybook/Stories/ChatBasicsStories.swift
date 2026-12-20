import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

// MARK: - ChatMessage

enum ChatMessageStory {
  static let role = 0, title = 1, detail = 2, body = 3, dimmed = 4, streaming = 5, actions = 6

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ChatMessage",
      summary: "One turn of a conversation: a title row and content. A user turn sits on a bubble, an assistant's on the page, a system note is centred.",
      source: "Sources/ImmediateUI/Widgets/ChatBasics.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .options("role", ["user", "assistant", "system"], "assistant", "Who it is from."),
    .text("title", "Claude", "The header's title."),
    .text("detail", "", "A trailing note in the header; empty for none."),
    .text("body", "Done. The cube is red now.", "The message's text."),
    .bool("dimmed", false, "Half faded: a rewound turn."),
    .bool("streaming", false, "A reply with no text yet: three pulsing dots after the content."),
    .bool("actions", false, "Copy, Retry, Edit and Branch at the title row's end, shown while hovered."),
  ]

  /// The story's action buttons, in order, and what each logs.
  static let actionLabels: [ImText] = ["Copy", "Retry", "Edit", "Branch"]
  static let actionNames = ["copy", "retry", "edit", "branch"]

  static let stories: [StorySpec] = [
    StorySpec("Assistant"),
    StorySpec("User", [
      ("role", .option("user")), ("title", .text("You")), ("detail", .text("sent mid-turn")),
      ("body", .text("Make the cube red and move it left.")),
    ]),
    StorySpec("System", [("role", .option("system")), ("body", .text("Conversation compacted"))]),
    StorySpec("Rewound", [("dimmed", .bool(true))]),
    StorySpec("Streaming", [("streaming", .bool(true)), ("body", .text(""))]),
    StorySpec("Actions", [("actions", .bool(true))], play: [.hover("Claude"), .click("Copy"), .expectAction("copy")]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let kind: ChatMessageRole = switch args[option: role] {
    case 0: .user
    case 2: .system
    default: .assistant
    }
    let text = ImText(args[text: body])
    let empty = args[text: body].isEmpty
    let hasActions = args[bool: actions]
    ui.chatMessage(
      role: kind, title: ImText(args[text: title]), detail: ImText(args[text: detail]), dimmed: args[bool: dimmed],
      streaming: args[bool: streaming], .frame(width: 420)
    ) {
      if empty {
      } else if kind == .system {
        ui.text(text, role: .callout, color: .tertiaryLabel, .frame(maxWidth: .infinity, alignment: .center))
      } else {
        ui.text(text)
      }
    } actions: {
      guard hasActions else { return }
      for (i, label) in actionLabels.enumerated() {
        if ui.button(label, style: .borderless) { env.action(actionNames[i]) }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let kind = ["user", "assistant", "system"][args[option: role]]
    let streams = args[bool: streaming] ? ", streaming: true" : ""
    out.write("ui.chatMessage(role: .\(kind), title: \(swiftString(args[text: title]))\(streams)) {\n  ui.text(\(swiftString(args[text: body])))\n}")
    if args[bool: actions] {
      out.write(" actions: {\n  if ui.button(\"Copy\", style: .borderless) { copy() }\n  if ui.button(\"Retry\", style: .borderless) { retry() }\n}")
    }
  }
}

// MARK: - ThinkingBlock

enum ThinkingBlockStory {
  static let text = 0, streaming = 1, summary = 2, expanded = 3

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ThinkingBlock",
      summary: "The model's reasoning, folded under a row that says it is thinking, or for how long it did.",
      source: "Sources/ImmediateUI/Widgets/ChatBasics.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("text", "The cube is at the origin. Moving it left means a negative x, so I will set x to -2 and leave y and z.", "What it thought."),
    .bool("streaming", false, "Still thinking."),
    .text("summary", "Thought for 4 s \u{00B7} ~250 tokens", "The row once it is done."),
    .bool("expanded", true, "Open."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Open"),
    StorySpec("Streaming", [("streaming", .bool(true)), ("expanded", .bool(false))]),
    StorySpec(
      "Closed", [("expanded", .bool(false))],
      play: [.click("Thought for 4 s \u{00B7} ~250 tokens"), .expect("The cube is at the origin. Moving it left means a negative x, so I will set x to -2 and leave y and z.")]),
    StorySpec("Empty", [("text", .text(""))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var open = args[bool: expanded]
    if ui.thinkingBlock(
      ImText(args[text: text]), streaming: args[bool: streaming], summary: ImText(args[text: summary]), expanded: &open, .frame(width: 420))
    {
      args[bool: expanded] = open
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.thinkingBlock(\(swiftString(args[text: text])), streaming: \(args[bool: streaming]), summary: \(swiftString(args[text: summary])), expanded: &open)")
  }
}

// MARK: - ApprovalCard

enum ApprovalCardStory {
  static let title = 0, detail = 1, resolved = 2

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ApprovalCard",
      summary: "A request for permission with its three answers; once answered, the buttons give way to the answer.",
      source: "Sources/ImmediateUI/Widgets/ChatBasics.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("title", "Run a shell command?", "What is asked."),
    .text("detail", "xcodebuild -scheme Renderer build", "The details."),
    .options("resolved", ["none", "allowOnce", "allowForTurn", "deny"], "none", "The answer, once given."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Pending", play: [.click("Deny"), .expectAction("decision")]),
    StorySpec("Allowed", [("resolved", .option("allowOnce"))]),
    StorySpec("Allowed for the turn", [("resolved", .option("allowForTurn"))]),
    StorySpec("Denied", [("resolved", .option("deny"))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let answered: ApprovalAnswer? = switch args[option: resolved] {
    case 1: .allowOnce
    case 2: .allowForTurn
    case 3: .deny
    default: nil
    }
    if let answer = ui.approvalCard(title: ImText(args[text: title]), detail: ImText(args[text: detail]), resolved: answered, .frame(width: 460)) {
      switch answer {
      case .allowOnce: env.action("decision", "allowOnce")
      case .allowForTurn: env.action("decision", "allowForTurn")
      case .deny: env.action("decision", "deny")
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if let answer = ui.approvalCard(title: \(swiftString(args[text: title])), detail: \(swiftString(args[text: detail])), resolved: answered) {\n  agent.answer(answer)\n}")
  }
}

// MARK: - ChoiceCard

enum ChoiceCardStory {
  static let question = 0, options = 1, descriptions = 2, allowOther = 3, multiSelect = 4, resolved = 5

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ChoiceCard",
      summary: "A question from the agent with the answers it offers: pick one or several, or type your own, then Submit; once answered, the options give way to the answer.",
      source: "Sources/ImmediateUI/Widgets/ChatBasics.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("question", "Which style should Save use?", "What is asked."),
    .lines("options", "Bordered, Prominent, Destructive", "The answers, by commas (2 to 4)."),
    .bool("descriptions", false, "A line under each answer."),
    .bool("allowOther", false, "A field for an answer of the user's own."),
    .bool("multiSelect", false, "Several answers may be picked."),
    .options("resolved", ["none", "answered", "cancelled"], "none", "How it was settled."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Single choice", play: [.click("Prominent"), .click("Submit"), .expectAction("submit")]),
    StorySpec("Several, with descriptions", [
      ("multiSelect", .bool(true)), ("descriptions", .bool(true)), ("question", .text("Which styles should the toolbar offer?")),
    ]),
    StorySpec("Other answer", [
      ("allowOther", .bool(true)), ("question", .text("What should the button say?")), ("options", .text("Save, Save Changes")),
    ]),
    StorySpec("Answered", [("resolved", .option("answered"))]),
    StorySpec("Cancelled", [("resolved", .option("cancelled"))]),
  ]

  static let descriptionTexts: [ImText] = ["An outline on the page", "Filled with the accent", "Red, for what cannot be undone", "Greyed out"]

  /// What the card holds between frames: the picks, the Other field. They start afresh when the
  /// canvas moves to another revision (another story, other args) or app.
  nonisolated(unsafe) static var picked: UInt8 = 0
  nonisolated(unsafe) static var other = ""
  nonisolated(unsafe) static var stateRevision = -1
  nonisolated(unsafe) static var stateOwner = -1

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    if env.revision != stateRevision || env.replays.generation != stateOwner {
      stateRevision = env.revision
      stateOwner = env.replays.generation
      picked = 0
      other = ""
    }
    let list = args[text: options]
    let count = min(PickerStory.count(list), 4)
    let resolution: ImText? = switch args[option: resolved] {
    case 1: ImText("Answered: " + PickerStory.item(list, 0))
    case 2: "Cancelled"
    default: nil
    }
    let withDescriptions = args[bool: descriptions]
    let submitted = ui.choiceCard(
      ImText(args[text: question]), count: count, picked: &picked, other: &other, allowOther: args[bool: allowOther],
      multiSelect: args[bool: multiSelect], resolution: resolution, .frame(width: 460)
    ) { i in
      ChoiceEntry(ImText(PickerStory.item(list, i)), description: withDescriptions ? descriptionTexts[i % descriptionTexts.count] : .empty)
    }
    if submitted { env.action("submit") }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if ui.choiceCard(\(swiftString(args[text: question])), count: options.count, picked: &picked, other: &other\(args[bool: allowOther] ? ", allowOther: true" : "")\(args[bool: multiSelect] ? ", multiSelect: true" : ""), option: { options[$0] }) {\n  agent.answer(picked, other)\n}")
  }
}

// MARK: - InlinePrompt

enum InlinePromptStory {
  static let placeholder = 0, status = 1, state = 2

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "InlinePrompt",
      summary: "A small popover for editing in place with an agent: an instruction and Send, a spinner and Stop while it works, then the proposed change with Accept, Reject and Open in Chat.",
      source: "Sources/ImmediateUI/Widgets/ChatInline.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("placeholder", "Ask Claude to change this\u{2026}", "What the empty field says."),
    .text("status", "Reading Scene.metal", "What the agent is doing, while it runs."),
    .options("state", ["idle", "running", "diff", "values"], "idle", "Where the round trip is."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Idle"),
    StorySpec("Running", [("state", .option("running"))], play: [.click("Stop"), .expectAction("stop")]),
    StorySpec("Diff Proposal", [("state", .option("diff"))], play: [.click("Accept"), .expectAction("accept")]),
    StorySpec("Values Proposal", [("state", .option("values"))], play: [.click("Reject"), .expectAction("reject")]),
  ]

  /// What the field holds; the sample values.
  nonisolated(unsafe) static var instruction = ""
  static let rows: [(name: ImText, before: ImText, after: ImText)] = [
    ("color", "#808080", "#E03030"), ("position.x", "0", "-2"), ("roughness", "0.5", "0.2"),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let phase: InlinePromptPhase = switch args[option: state] {
    case 1: .running
    case 2: .diff
    case 3: .values
    default: .idle
    }
    let action = ui.inlinePrompt(
      "Inline prompt", text: &Self.instruction, placeholder: ImText(args[text: placeholder]), phase: phase,
      status: ImText(args[text: status]), diffTitle: "Scene.metal", diff: DiffViewStory.short, valuesTitle: "Cube",
      valueCount: Self.rows.count, .frame(width: 360)
    ) { i in
      InlineValueEntry(name: Self.rows[i].name, before: Self.rows[i].before, after: Self.rows[i].after)
    }
    switch action {
    case .send: env.action("send", Self.instruction)
    case .stop: env.action("stop")
    case .accept: env.action("accept")
    case .reject: env.action("reject")
    case .openInChat: env.action("open in chat")
    case nil: break
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("switch ui.inlinePrompt(\"edit\", text: &instruction, placeholder: \(swiftString(args[text: placeholder])), phase: phase) {\ncase .send: agent.edit(selection, instruction)\ncase .accept: apply()\ncase .reject: discard()\ndefault: break\n}")
  }
}

// MARK: - MentionPopup

enum MentionPopupStory {
  static let query = 0, selected = 1

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "MentionPopup",
      summary: "The @-autocomplete list: items grouped under small headers, one selected; the pointer selects, a click chooses.",
      source: "Sources/ImmediateUI/Widgets/ChatBasics.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("query", "", "Keeps the items whose label has this in it."),
    .number("selected", 0 ... 4, step: 1, 0, "The selected row."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Groups"),
    StorySpec("Second row", [("selected", .number(2))], play: [.click("Key Light"), .expectAction("chose")]),
    StorySpec("Filtered", [("query", .text("light"))]),
    StorySpec("No matches", [("query", .text("zzz"))]),
  ]

  static let labels = ["Cube", "Sphere", "Key Light", "Fill Light", "Scene.metal"]

  static let entries: [MentionEntry] = [
    MentionEntry(group: "Objects", letter: "O", hue: .orange, label: "Cube", detail: "Mesh"),
    MentionEntry(group: "Objects", letter: "O", hue: .orange, label: "Sphere", detail: "Mesh"),
    MentionEntry(group: "Lights", letter: "L", hue: .yellow, label: "Key Light", detail: "Directional"),
    MentionEntry(group: "Lights", letter: "L", hue: .yellow, label: "Fill Light", detail: "Point"),
    MentionEntry(group: "Shaders", letter: "S", hue: .indigo, label: "Scene.metal", detail: "Fragment"),
  ]

  /// The entries the `query` keeps, found when it changes and kept: the frame only reads them.
  nonisolated(unsafe) static var matchedQuery = ""
  nonisolated(unsafe) static var matched = [0, 1, 2, 3, 4]

  static func refresh(_ query: String) {
    guard query != matchedQuery else { return }
    matchedQuery = query
    let needle = query.lowercased()
    matched = labels.indices.filter { needle.isEmpty || labels[$0].lowercased().contains(needle) }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    refresh(args[text: query])
    let count = matched.count
    let shown = count > 0 ? Int(args[number: selected]) % count : 0
    var current = shown
    if let index = ui.mentionPopup(count: count, selected: &current, item: { entries[matched[$0]] }) {
      env.action("chose", labels[matched[index]])
    }
    if current != shown { args[number: selected] = Double(current) }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if let i = ui.mentionPopup(count: matches.count, selected: &selected, item: { matches[$0] }) {\n  insertChip(for: matches[i])\n}")
  }
}
