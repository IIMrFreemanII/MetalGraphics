import Foundation
import MetalGraphicsLib
import simd

/// Wraps a story's element and runs `setup` once the tree is mounted: how a story applies what
/// the setters take (they need a context) to a component built from its args.
final class StoryMount : SingleChildElement {
  private let setup: (UIContext) -> Void

  init(_ element: UIElement, setup: @escaping (UIContext) -> Void) {
    self.setup = setup
    super.init()
    self.child = element
  }

  override func onMount(_ context: UIContext) {
    self.setup(context)
  }
}

enum ChatStories {
  static let all: [ComponentStories] = [
    chatMessage, markdownText, thinkingBlock, toolCallCard, planChecklist, diffView, approvalCard, choiceCard, inlinePrompt, chatComposer, referenceChip,
    mentionPopup, chatTranscript,
  ]

  static let sampleMarkdown = """
    # Plan
    I moved **Cube** next to [Key Light](ref:light) and set its `color` to *red*.

    - Updated [Cube](ref:cube)
    - Checked [Old Sphere](ref:gone)
      - nested note

    > Shaders compile on save.

    ```
    let shade = max(dot(n, l), 0.0);
    ```
    """

  /// A Swift block, highlighted, with the app's Run beside Copy.
  static let codeMarkdown = """
    Here is the shading:

    ```swift
    // Lambert, clamped
    let shade = max(dot(n, l), 0.0)
    print(shade)
    ```
    """

  /// A table, a task list, a rule, strikethrough and three levels of list.
  static let richMarkdown = """
    | Pass | Time | Budget |
    |:-----|:----:|-------:|
    | Layout | 0.4 ms | 1 ms |
    | Draw | 1.2 ms | 4 ms |

    - [x] Parse the reply
    - [ ] Highlight ~~every~~ the code blocks

    ---

    1. Layout
      - Stacks
        - Wrap
    """

  /// An image block, drawn by the app's attachment provider.
  static let imageMarkdown = """
    The render:

    ![A render of the cube](cube.png)
    """

  /// The stories' image provider: a tinted card the size the image would be, named by its source.
  final class ImageProvider : TextAttachmentProvider, @unchecked Sendable {
    static let shared = ImageProvider()
    func makeElement(for id: TextAttachmentID, source: String?) -> UIElement {
      Text(source ?? "").font(Theme.current.typography.callout).foregroundColor(.secondaryLabel)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.hue(.indigo).withAlpha(0.18), in: .rect(cornerRadius: Theme.current.radii.md))
    }
    func size(for id: TextAttachmentID, source: String?, maxWidth: Float) -> float2 {
      float2(min(240, maxWidth), 135)
    }
  }

  static func linkStyle(_ url: URL) -> MarkdownLinkStyle? {
    switch url.path {
    case "cube": MarkdownLinkStyle(hue: .orange, help: "Object Cube")
    case "light": MarkdownLinkStyle(hue: .yellow, help: "Light Key Light")
    case "gone": MarkdownLinkStyle(hue: .gray, isStruck: true, help: "Deleted in this turn")
    default: nil
    }
  }

  static func chips() -> [UIElement] {
    [
      ReferenceChip(letter: "O", hue: .orange, label: "Cube"),
      ReferenceChip(letter: "L", hue: .yellow, label: "Key Light"),
      ReferenceChip(letter: "S", hue: .indigo, label: "Scene.metal:40-80"),
    ]
  }

  // MARK: ChatMessage

  static let chatMessage = ComponentStories(
    .chat, "ChatMessage", summary: "One turn of a conversation: a title row and content. A user turn sits on a bubble, an assistant's on the page, a system note is centred.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChatMessage.swift",
    args: [
      ArgType("role", .options(["user", "assistant", "system"]), .option("assistant"), "Who it is from."),
      ArgType("title", .text, .text("Claude"), "The header's title."),
      ArgType("detail", .text, .text(""), "A trailing note in the header; empty for none."),
      ArgType("body", .text, .text("Done. The cube is red now."), "The message's text."),
      ArgType("dimmed", .bool, .bool(false), "Half faded: a rewound turn."),
      ArgType("streaming", .bool, .bool(false), "A reply with no text yet: three pulsing dots after the content."),
      ArgType("actions", .bool, .bool(false), "Copy, Retry, Edit and Branch at the title row's end, shown while hovered."),
    ],
    stories: [
      Story("Assistant"),
      Story("User", ["role": .option("user"), "title": .text("You"), "detail": .text("sent mid-turn"), "body": .text("Make the cube red and move it left.")]),
      Story("System", ["role": .option("system"), "body": .text("Conversation compacted")]),
      Story("Rewound", ["dimmed": .bool(true)]),
      Story("Streaming", ["streaming": .bool(true), "body": .text("")]),
      Story("Actions", ["actions": .bool(true)], play: [.hover("Claude"), .click("Copy"), .expectAction("copy")]),
    ],
    render: { args, context in
      let role: ChatRole = switch args.option("role") {
      case "user": .user
      case "system": .system
      default: .assistant
      }
      let detail = args.string("detail")
      let body = args.string("body")
      let actions: [UIElement] = args.bool("actions")
        ? ["Copy", "Retry", "Edit", "Branch"].map { title in
          Button(title, action: context.action(title.lowercased())).buttonStyle(.borderless)
        }
        : []
      let message = ChatMessage(
        role: role, title: args.string("title"), detail: detail.isEmpty ? nil : detail, isStreaming: args.bool("streaming")
      ) {
        body.isEmpty ? [] : [Text(body).font(Theme.current.typography.body)]
      } actions: {
        actions
      }
      return StoryMount(message.frame(width: 420)) { context in message.setDimmed(args.bool("dimmed"), context) }
    },
    snippet: { args in
      let streams = args.bool("streaming") ? ", isStreaming: true" : ""
      var code = "ChatMessage(role: .\(args.option("role")), title: \(swiftString(args.string("title")))\(streams)) {\n  Text(\(swiftString(args.string("body"))))\n}"
      if args.bool("actions") {
        code += " actions: {\n  Button(\"Copy\") { copy() }.buttonStyle(.borderless)\n  Button(\"Retry\") { retry() }.buttonStyle(.borderless)\n}"
      }
      return code
    }
  )

  // MARK: MarkdownText

  static let markdownText = ComponentStories(
    .chat, "MarkdownText", summary: "Markdown: paragraphs, headings, three levels of lists and task lists, highlighted code with Copy and the app's actions, tables, rules, images, quotes, bold, italic, strikethrough, `code` and links. Links answer taps and hovers, and the app styles them.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/MarkdownText.swift",
    args: [
      ArgType("markdown", .text, .text(sampleMarkdown), "The source."),
    ],
    stories: [
      Story("Reply", layout: .padded),
      Story("Streaming", layout: .padded, ["markdown": .text("Working on it: **bol")]),
      Story("Links", layout: .padded, ["markdown": .text("Open [Cube](ref:cube), [Key Light](ref:light) or [Old Sphere](ref:gone).")],
            play: [.hover("Cube"), .click("Cube"), .expectAction("link tapped")]),
      Story("Code", layout: .padded, ["markdown": .text(codeMarkdown)],
            play: [.click("Copy"), .expectAction("code copied"), .click("Run"), .expectAction("run")]),
      Story("Rich", layout: .padded, ["markdown": .text(richMarkdown)]),
      Story("Image", layout: .padded, ["markdown": .text(imageMarkdown)]),
    ],
    render: { args, context in
      let text = MarkdownText(args.string("markdown"))
      text.attachments = ImageProvider.shared
      let run = context.action("run")
      text.codeActions = { _ in [Button("Run", action: run).buttonStyle(.borderless)] }
      let copied = context.action("code copied", MarkdownCodeBlock.self)
      text.onCopyCode = { copied($0) }
      text.linkStyle = ChatStories.linkStyle
      let tapped = context.action("link tapped", URL.self)
      text.onLinkTap = { tapped($0) }
      let hovered = context.action("link hovered", URL?.self)
      text.onLinkHover = { hovered($0) }
      return text.frame(width: 420)
    },
    snippet: { args in
      "let text = MarkdownText(\(swiftString(args.string("markdown").components(separatedBy: "\n").first ?? "")))\ntext.onLinkTap = { url in select(url) }"
    }
  )

  // MARK: ThinkingBlock

  static let thinkingBlock = ComponentStories(
    .chat, "ThinkingBlock", summary: "The model's reasoning, folded under a row that says it is thinking, or for how long it did.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ThinkingBlock.swift",
    args: [
      ArgType("text", .text, .text("The cube is at the origin. Moving it left means a negative x, so I will set x to -2 and leave y and z."), "What it thought."),
      ArgType("streaming", .bool, .bool(false), "Still thinking."),
      ArgType("summary", .text, .text("Thought for 4 s \u{00B7} ~250 tokens"), "The row once it is done."),
      ArgType("expanded", .bool, .bool(true), "Open."),
    ],
    stories: [
      Story("Open"),
      Story("Streaming", ["streaming": .bool(true), "expanded": .bool(false)]),
      Story("Closed", ["expanded": .bool(false)], play: [.click("Thought for 4 s \u{00B7} ~250 tokens"), .expect("The cube is at the origin")]),
      Story("Empty", ["text": .text("")]),
    ],
    render: { args, _ in
      let block = ThinkingBlock(text: args.string("text"), isStreaming: args.bool("streaming"), summary: args.string("summary"))
      return StoryMount(block.frame(width: 420)) { context in block.setIsExpanded(args.bool("expanded"), context) }
    },
    snippet: { args in
      "ThinkingBlock(text: \(swiftString(args.string("text"))), isStreaming: \(args.bool("streaming")))"
    }
  )

  // MARK: ToolCallCard

  static let toolCallCard = ComponentStories(
    .chat, "ToolCallCard", summary: "One call to a tool: a status glyph, its name, a one-line summary and how long it took; chips and an image under it; arguments and result when opened.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ToolCallCard.swift",
    args: [
      ArgType("name", .text, .text("update_objects"), "The tool."),
      ArgType("summary", .text, .text("Cube \u{2192} red"), "What it did, in a line."),
      ArgType("status", .options(["running", "waiting", "succeeded", "failed", "denied", "cancelled"]), .option("succeeded"), "Where it is."),
      ArgType("duration", .number(0 ... 60, step: 0.1), .number(0.4), "Seconds; 0 hides it."),
      ArgType("chips", .bool, .bool(true), "References under the header."),
      ArgType("expanded", .bool, .bool(false), "Open."),
    ],
    stories: [
      Story("Succeeded"),
      Story("Expanded", ["expanded": .bool(true)], play: [.click("update_objects"), .expectAction("expanded changed")]),
      Story("Running", ["status": .option("running"), "duration": .number(0), "chips": .bool(false)]),
      Story("Waiting", ["status": .option("waiting"), "duration": .number(0), "chips": .bool(false)]),
      Story("Failed", ["status": .option("failed"), "summary": .text("No object named Cubee")]),
      Story("Denied", ["status": .option("denied"), "duration": .number(0)]),
      Story("Cancelled", ["status": .option("cancelled"), "duration": .number(0)]),
    ],
    render: { args, context in
      let status: ToolCallStatus = switch args.option("status") {
      case "running": .running
      case "waiting": .waiting
      case "failed": .failed
      case "denied": .denied
      case "cancelled": .cancelled
      default: .succeeded
      }
      let card = ToolCallCard(name: args.string("name"), summary: args.string("summary"), status: status)
      let changed = context.action("expanded changed", Bool.self)
      card.onExpandedChange = { changed($0) }
      return StoryMount(card.frame(width: 460)) { ui in
        card.setDuration(args.number("duration") > 0 ? args.number("duration") : nil, ui)
        card.setDetail(
          arguments: "{\n  \"id\": \"cube\",\n  \"color\": [1, 0, 0, 1]\n}", result: status == .succeeded ? "1 object updated" : nil, ui
        )
        if args.bool("chips") { card.setFooter([ReferenceChip(letter: "O", hue: .orange, label: "Cube")], ui) }
        card.setIsExpanded(args.bool("expanded"), ui)
      }
    },
    snippet: { args in
      "let card = ToolCallCard(name: \(swiftString(args.string("name"))), summary: \(swiftString(args.string("summary"))), status: .\(args.option("status")))\ncard.setDuration(\(swiftNumber(args.number("duration"))), context)"
    }
  )

  // MARK: PlanChecklist

  static let planChecklist = ComponentStories(
    .chat, "PlanChecklist", summary: "A plan the agent works through: a title, how many steps are done, and a row per step.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/PlanChecklist.swift",
    args: [
      ArgType("title", .text, .text("Plan"), "Its title."),
      ArgType("done", .number(0 ... 4, step: 1), .number(1), "How many steps are done; the next is in progress."),
    ],
    stories: [Story("Default"), Story("Done", ["done": .number(4)]), Story("Not started", ["done": .number(0)])],
    render: { args, _ in
      let steps = ["Read Scene.metal", "Add the shadow pass", "Rebuild the pipeline state", "Run the tests"]
      let done = Int(args.number("done"))
      let items = steps.enumerated().map { index, text in
        PlanItem(text, status: index < done ? .completed : (index == done ? .inProgress : .pending))
      }
      return PlanChecklist(title: args.string("title"), items: items).frame(width: 360)
    },
    snippet: { args in
      "PlanChecklist(title: \(swiftString(args.string("title"))), items: [\n  PlanItem(\"Read Scene.metal\", status: .completed),\n  PlanItem(\"Add the shadow pass\", status: .inProgress),\n  PlanItem(\"Run the tests\"),\n])"
    }
  )

  // MARK: DiffView

  static let diffOld = """
    float4 shade(float3 n, float3 l) {
      float d = dot(n, l);
      float4 color = float4(d, d, d, 1);
      return color;
    }
    """

  static let diffNew = """
    float4 shade(float3 n, float3 l, float shadow) {
      float d = max(dot(n, l), 0.0);
      float4 color = float4(d, d, d, 1);
      color.rgb *= shadow;
      return color;
    }
    """

  static let diffView = ComponentStories(
    .chat, "DiffView", summary: "A unified diff as a card: line numbers, a marker, and a green or red wash; long diffs fold behind a button.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/DiffView.swift",
    args: [
      ArgType("title", .text, .text("Scene.metal"), "The file."),
      ArgType("long", .bool, .bool(false), "A diff longer than its limit."),
      ArgType("revert", .bool, .bool(true), "A Revert button in the header."),
    ],
    stories: [Story("Default"), Story("Folded", ["long": .bool(true)])],
    render: { args, context in
      let long = args.bool("long")
      let old = long ? (0 ..< 30).map { "let value\($0) = \($0)" }.joined(separator: "\n") : diffOld
      let new = long ? (0 ..< 30).map { "let value\($0) = \($0 + 1)" }.joined(separator: "\n") : diffNew
      let view = DiffView(title: args.string("title"), lines: DiffLine.lines(old: old, new: new), maxVisibleLines: long ? 12 : 40)
      return StoryMount(view.frame(width: 520)) { ui in
        if args.bool("revert") {
          view.setActions([Button("Revert", action: context.action("reverted")).buttonStyle(.bordered)], ui)
        }
      }
    },
    snippet: { args in
      "DiffView(title: \(swiftString(args.string("title"))), lines: DiffLine.lines(old: before, new: after))"
    }
  )

  // MARK: ApprovalCard

  static let approvalCard = ComponentStories(
    .chat, "ApprovalCard", summary: "A request for permission with its three answers; once answered, the buttons give way to the answer.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ApprovalCard.swift",
    args: [
      ArgType("title", .text, .text("Run a shell command?"), "What is asked."),
      ArgType("detail", .text, .text("xcodebuild -scheme Renderer build"), "The details."),
      ArgType("resolved", .options(["none", "allowOnce", "allowForTurn", "deny"]), .option("none"), "The answer, once given."),
    ],
    stories: [
      Story("Pending", play: [.click("Deny"), .expectAction("decision")]),
      Story("Allowed", ["resolved": .option("allowOnce")]),
      Story("Allowed for the turn", ["resolved": .option("allowForTurn")]),
      Story("Denied", ["resolved": .option("deny")]),
    ],
    render: { args, context in
      let decided = context.action("decision", ApprovalDecision.self)
      let card = ApprovalCard(title: args.string("title"), detail: args.string("detail")) { decided($0) }
      let resolved: ApprovalDecision? = switch args.option("resolved") {
      case "allowOnce": .allowOnce
      case "allowForTurn": .allowForTurn
      case "deny": .deny
      default: nil
      }
      return StoryMount(card.frame(width: 460)) { ui in card.setResolved(resolved, ui) }
    },
    snippet: { args in
      "ApprovalCard(title: \(swiftString(args.string("title"))), detail: \(swiftString(args.string("detail")))) { decision in\n  agent.answer(decision)\n}"
    }
  )

  // MARK: ChoiceCard

  /// The lines under the sample options, in order.
  static let choiceDescriptions = ["An outline on the page", "Filled with the accent", "Red, for what cannot be undone", "Greyed out"]

  static let choiceCard = ComponentStories(
    .chat, "ChoiceCard",
    summary: "A question from the agent with the answers it offers: pick one or several, or type your own, then Submit; once answered, the options give way to the answer.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChoiceCard.swift",
    args: [
      ArgType("question", .text, .text("Which style should Save use?"), "What is asked."),
      ArgType("options", .lines, .text("Bordered, Prominent, Destructive"), "The answers, by commas (2 to 4)."),
      ArgType("descriptions", .bool, .bool(false), "A line under each answer."),
      ArgType("allowOther", .bool, .bool(false), "A field for an answer of the user's own."),
      ArgType("multiSelect", .bool, .bool(false), "Several answers may be picked."),
      ArgType("resolved", .options(["none", "answered", "cancelled"]), .option("none"), "How it was settled."),
    ],
    stories: [
      Story("Single choice", play: [.click("Prominent"), .click("Submit"), .expectAction("submit")]),
      Story("Several, with descriptions", ["multiSelect": .bool(true), "descriptions": .bool(true),
                                           "question": .text("Which styles should the toolbar offer?")]),
      Story("Other answer", ["allowOther": .bool(true), "question": .text("What should the button say?"),
                             "options": .text("Save, Save Changes")]),
      Story("Answered", ["resolved": .option("answered")]),
      Story("Cancelled", ["resolved": .option("cancelled")]),
    ],
    render: { args, context in
      let submitted = context.action("submit", ChoiceAnswer.self)
      let labels = Array(args.lines("options").prefix(4))
      let options = labels.enumerated().map { index, label in
        ChoiceOption(label, description: args.bool("descriptions") ? choiceDescriptions[index % choiceDescriptions.count] : nil)
      }
      let card = ChoiceCard(question: args.string("question"), options: options, allowOther: args.bool("allowOther"),
                            multiSelect: args.bool("multiSelect")) { submitted($0) }
      let resolution: ChoiceResolution? = switch args.option("resolved") {
      case "answered": .answered(ChoiceAnswer(choices: Array(labels.prefix(1))))
      case "cancelled": .cancelled
      default: nil
      }
      return StoryMount(card.frame(width: 460)) { ui in card.setResolved(resolution, ui) }
    },
    snippet: { args in
      let options = args.lines("options").prefix(4).map { "ChoiceOption(\(swiftString($0)))" }.joined(separator: ", ")
      var extra = ""
      if args.bool("allowOther") { extra += ", allowOther: true" }
      if args.bool("multiSelect") { extra += ", multiSelect: true" }
      return "ChoiceCard(question: \(swiftString(args.string("question"))), options: [\(options)]\(extra)) { answer in\n  agent.answer(answer)\n}"
    }
  )

  // MARK: InlinePrompt

  static let inlinePrompt = ComponentStories(
    .chat, "InlinePrompt",
    summary: "A small popover for editing in place with an agent: an instruction and Send, a spinner and Stop while it works, then the proposed change with Accept, Reject and Open in Chat.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/InlinePrompt.swift",
    args: [
      ArgType("placeholder", .text, .text("Ask Claude to change this\u{2026}"), "What the empty field says."),
      ArgType("status", .text, .text("Reading Scene.metal"), "What the agent is doing, while it runs."),
      ArgType("state", .options(["idle", "running", "diff", "values"]), .option("idle"), "Where the round trip is."),
    ],
    stories: [
      Story("Idle"),
      Story("Running", ["state": .option("running")], play: [.click("Stop"), .expectAction("stop")]),
      Story("Diff Proposal", ["state": .option("diff")], play: [.click("Accept"), .expectAction("accept")]),
      Story("Values Proposal", ["state": .option("values")], play: [.click("Reject"), .expectAction("reject")]),
    ],
    render: { args, context in
      let state: InlinePromptState = switch args.option("state") {
      case "running": .running(status: args.string("status").isEmpty ? nil : args.string("status"))
      case "diff": .proposal(.diff(file: "Scene.metal", old: diffOld, new: diffNew))
      case "values": .proposal(.values(title: "Cube", rows: [
        InlineValueRow(name: "color", before: "#808080", after: "#E03030"),
        InlineValueRow(name: "position.x", before: "0", after: "-2"),
        InlineValueRow(name: "roughness", before: "0.5", after: "0.2"),
      ]))
      default: .idle
      }
      let prompt = InlinePrompt(
        placeholder: args.string("placeholder"), state: state, onSend: context.action("send", String.self),
        onStop: context.action("stop"), onAccept: context.action("accept"), onReject: context.action("reject"),
        onOpenInChat: context.action("open in chat"))
      return StoryMount(prompt.frame(width: 360)) { ui in prompt.setState(state, ui) }
    },
    snippet: { args in
      "InlinePrompt(placeholder: \(swiftString(args.string("placeholder"))), onSend: { instruction in\n  agent.edit(selection, instruction)\n}, onAccept: { apply() }, onReject: { discard() })"
    }
  )

  // MARK: ChatComposer

  static let chatComposer = ComponentStories(
    .chat, "ChatComposer", summary: "The box a message is typed in: the app's editor at a height it sets, attachments, a notice, accessories, and Send, or Stop and Send while the agent runs.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChatComposer.swift",
    args: [
      ArgType("text", .text, .text(""), "What the editor shows."),
      ArgType("height", .number(20 ... 160, step: 1), .number(20), "The editor's height."),
      ArgType("running", .bool, .bool(false), "The agent is running: Stop shows."),
      ArgType("canSend", .bool, .bool(true), "Send is enabled."),
      ArgType("attachments", .bool, .bool(false), "A row of chips above the editor."),
      ArgType("notice", .text, .text(""), "A line above the editor; empty for none."),
      ArgType("targeted", .bool, .bool(false), "A drop is over it."),
    ],
    stories: [
      Story("Empty", ["canSend": .bool(false)]),
      Story("Typing", ["text": .text("Make the cube red and move it next to @Key Light"), "height": .number(40)]),
      Story("Running", ["running": .bool(true), "attachments": .bool(true)]),
      Story("Drop target", ["targeted": .bool(true), "notice": .text("Drop to attach")]),
    ],
    render: { args, context in
      let text = args.string("text")
      let editor = text.isEmpty
        ? Text("Message the agent\u{2026}").font(Theme.current.typography.body).foregroundColor(.placeholder)
        : Text(text).font(Theme.current.typography.body)
      let model = Button("Claude Sonnet", action: context.action("model menu")).buttonStyle(.plain)
      let composer = ChatComposer(editor: editor, accessories: [model], onSend: context.action("send"), onStop: context.action("stop"))
      return StoryMount(composer.frame(width: 520)) { ui in
        composer.setEditorHeight(args.float("height"), ui)
        composer.setRunning(args.bool("running"), ui)
        composer.setCanSend(args.bool("canSend"), ui)
        composer.setTargeted(args.bool("targeted"), ui)
        composer.setNotice(args.string("notice").isEmpty ? nil : args.string("notice"), ui)
        composer.setAttachments(args.bool("attachments") ? ChatStories.chips() : [], ui)
      }
    },
    snippet: { args in
      "let composer = ChatComposer(editor: editor, onSend: { send() }, onStop: { stop() })\ncomposer.setRunning(\(args.bool("running")), context)\ncomposer.setCanSend(\(args.bool("canSend")), context)"
    }
  )

  // MARK: ReferenceChip

  static let referenceChip = ComponentStories(
    .chat, "ReferenceChip", summary: "A small inline chip naming one thing: its letter on a coloured tile and its name. It can be renamed, deleted, tapped or removed.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ReferenceChip.swift",
    args: [
      ArgType("letter", .text, .text("O"), "The tile's letter."),
      ArgType("hue", .options(hueNames), .option("orange"), "The tile's colour."),
      ArgType("label", .text, .text("Cube"), "The name."),
      ArgType("state", .options(["normal", "renamed", "deleted"]), .option("normal"), "Whether the thing is as it was."),
      ArgType("removable", .bool, .bool(false), "A \u{2715} at the end."),
    ],
    stories: [
      Story("Chips", layout: .padded),
      Story("Renamed", ["state": .option("renamed")]),
      Story("Deleted", ["state": .option("deleted")]),
      Story("Removable", ["removable": .bool(true)], play: [.click("Cube"), .expectAction("tapped")]),
    ],
    render: { args, context in
      let state: ReferenceChipState = switch args.option("state") {
      case "renamed": .renamed(previous: "Box")
      case "deleted": .deleted(note: "Deleted in this turn")
      default: .normal
      }
      let hue = ThemeHue.allCases.first { "\($0)" == args.option("hue") } ?? .orange
      let chip = ReferenceChip(letter: args.string("letter"), hue: hue, label: args.string("label"), state: state)
      chip.onTap = context.action("tapped")
      if args.bool("removable") { chip.onRemove = context.action("removed") }
      guard args.string("label") == "Cube", args.option("state") == "normal", !args.bool("removable") else { return chip }
      return HStack(spacing: 8) {
        chip
        ReferenceChip(letter: "L", hue: .yellow, label: "Key Light")
        ReferenceChip(letter: "S", hue: .indigo, label: "Scene.metal:40-80")
        ReferenceChip(letter: "O", hue: .gray, label: "Old Sphere", state: .deleted(note: "Deleted in this turn"))
      }
    },
    snippet: { args in
      "let chip = ReferenceChip(letter: \(swiftString(args.string("letter"))), hue: .\(args.option("hue")), label: \(swiftString(args.string("label"))))\nchip.onTap = { select(cube) }"
    }
  )

  // MARK: MentionPopup

  static let mentionItems = [
    MentionItem(id: "cube", group: "Objects", letter: "O", hue: .orange, label: "Cube", detail: "Mesh"),
    MentionItem(id: "sphere", group: "Objects", letter: "O", hue: .orange, label: "Sphere", detail: "Mesh"),
    MentionItem(id: "key", group: "Lights", letter: "L", hue: .yellow, label: "Key Light", detail: "Directional"),
    MentionItem(id: "fill", group: "Lights", letter: "L", hue: .yellow, label: "Fill Light", detail: "Point"),
    MentionItem(id: "scene", group: "Shaders", letter: "S", hue: .indigo, label: "Scene.metal", detail: "Fragment"),
  ]

  static let mentionPopup = ComponentStories(
    .chat, "MentionPopup", summary: "The @-autocomplete list: items grouped under small headers, one selected; the pointer selects, a click chooses.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/MentionPopup.swift",
    args: [
      ArgType("query", .text, .text(""), "Keeps the items whose label has this in it."),
      ArgType("selected", .number(0 ... 4, step: 1), .number(0), "The selected row."),
    ],
    stories: [
      Story("Groups"),
      Story("Second row", ["selected": .number(2)], play: [.click("Key Light"), .expectAction("chose")]),
      Story("Filtered", ["query": .text("light")]),
      Story("No matches", ["query": .text("zzz")]),
    ],
    render: { args, context in
      let query = args.string("query").lowercased()
      let items = mentionItems.filter { query.isEmpty || $0.label.lowercased().contains(query) }
      let chose = context.action("chose", String.self)
      let popup = MentionPopup(items: items) { chose($0.label) }
      return StoryMount(popup) { ui in popup.moveSelection(by: Int(args.number("selected")), ui) }
    },
    snippet: { _ in
      "let popup = MentionPopup(items: matches) { item in insertChip(for: item) }\npopup.moveSelection(by: 1, context)\npopup.chooseSelected()"
    }
  )

  // MARK: ChatTranscript

  /// One turn of the transcript story.
  struct StoryTurn : Identifiable {
    let id: Int
  }

  static let transcriptQuestions = ["How do I make the cube red?", "And move it left?", "Can it spin?"]
  static let transcriptAnswers = [
    "Select it and set its colour to red in the inspector.",
    "Set its x to -2; y and z stay as they are.",
    "Add a rotation keyframe at 0 s and one at 2 s, a full turn apart.",
  ]

  static let chatTranscript = ComponentStories(
    .chat, "ChatTranscript", summary: "A chat's rows, built only near the view, pinned to the bottom while the user is there; Jump to latest when not; rows reached by id.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChatTranscript.swift",
    args: [
      ArgType("turns", .number(2 ... 200, step: 1), .number(4), "How many rows."),
      ArgType("streaming", .bool, .bool(false), "The last reply has no text yet: its dots."),
      ArgType("scrolledUp", .bool, .bool(false), "Starts at the first row, not pinned: Jump to latest shows."),
    ],
    stories: [
      Story("Pinned"),
      Story("Streaming", ["streaming": .bool(true)]),
      Story("Scrolled up", ["scrolledUp": .bool(true), "turns": .number(40)], play: [.click("Jump to latest"), .expectAction("pinned")]),
    ],
    render: { args, context in
      let count = Int(args.number("turns"))
      let streams = args.bool("streaming")
      let transcript = ChatTranscript("Story transcript", items: (0..<count).map(StoryTurn.init)) { turn in
        let user = turn.id % 2 == 0
        let n = (turn.id / 2) % transcriptQuestions.count
        let last = streams && turn.id == count - 1
        return ChatMessage(role: user ? .user : .assistant, title: user ? "You" : "Claude", isStreaming: last) {
          last ? [] : [Text(user ? transcriptQuestions[n] : transcriptAnswers[n]).font(Theme.current.typography.body)]
        }
      }
      let pinned = context.action("pinned")
      let unpinned = context.action("unpinned")
      transcript.onPinnedChange = { $0 ? pinned() : unpinned() }
      let framed = transcript.frame(width: 480, height: 360).background(.contentBackground)
      return StoryMount(framed) { context in
        if args.bool("scrolledUp") { transcript.scrollToRow(at: 0, context) }
      }
    },
    snippet: { _ in
      "ChatTranscript(items: self.turns) { turn in\n  ChatMessage(role: turn.role, title: turn.title) { MarkdownText(turn.text) }\n}"
    }
  )
}
