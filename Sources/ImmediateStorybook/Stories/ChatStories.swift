import Foundation
import ImmediateUI
import MetalGraphicsCore

/// The chat group's components (the Renderer's agent chat), with the retained Storybook's
/// component, story and arg names, in its order.
enum ChatStories {
  static func register(_ builder: inout CatalogBuilder) {
    ChatMessageStory.register(&builder)
    MarkdownTextStory.register(&builder)
    ThinkingBlockStory.register(&builder)
    ToolCallCardStory.register(&builder)
    PlanChecklistStory.register(&builder)
    DiffViewStory.register(&builder)
    ApprovalCardStory.register(&builder)
    ChoiceCardStory.register(&builder)
    InlinePromptStory.register(&builder)
    ChatComposerStory.register(&builder)
    ReferenceChipStory.register(&builder)
    MentionPopupStory.register(&builder)
    ChatTranscriptStory.register(&builder)
  }
}

// MARK: - ChatTranscript

/// The retained story's transcript: turns of a user's question and the reply, pinned to the
/// bottom, the last reply streaming when asked to.
enum ChatTranscriptStory {
  static let turns = 0, streaming = 1, scrolledUp = 2

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "ChatTranscript",
      summary: "A chat's rows, built only near the view, pinned to the bottom while the user is there; Jump to latest when not; rows reached by id.",
      source: "Sources/ImmediateUI/Widgets/ChatTranscript.swift",
      args: args, stories: stories, render: render, snippet: snippet)
  }

  static let args: [ArgSpec] = [
    .number("turns", 2 ... 200, step: 1, 4, "How many rows."),
    .bool("streaming", false, "The last reply has no text yet: its dots."),
    .bool("scrolledUp", false, "Starts at the first row, not pinned: Jump to latest shows."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Pinned"),
    StorySpec("Streaming", [("streaming", .bool(true))]),
    StorySpec("Scrolled up", [("scrolledUp", .bool(true)), ("turns", .number(40))], play: [.click("Jump to latest"), .expectAction("pinned")]),
  ]

  static let questions: [ImText] = ["How do I make the cube red?", "And move it left?", "Can it spin?"]
  static let answers: [ImText] = [
    "Select it and set its colour to red in the inspector.",
    "Set its x to -2; y and z stay as they are.",
    "Add a rotation keyframe at 0 s and one at 2 s, a full turn apart.",
  ]

  /// Which story revision has been sent up already.
  nonisolated(unsafe) static var sentUp = -1

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let count = Int(args[number: turns])
    let streams = args[bool: streaming]
    if args[bool: scrolledUp], sentUp != env.revision {
      sentUp = env.revision
      ui.chatTranscriptScroll("story", toRow: 0)
    }
    let was = ui.chatTranscriptIsPinned("story")
    ui.box(.frame(width: 480, height: 360).background(.contentBackground)) {
      ui.chatTranscript("story", count: count) { i in
        let user = i % 2 == 0
        let n = (i / 2) % questions.count
        ui.chatMessage(role: user ? .user : .assistant, title: user ? "You" : "Claude", streaming: streams && i == count - 1) {
          if !(streams && i == count - 1) { ui.text(user ? questions[n] : answers[n]) }
        }
      }
    }
    let now = ui.chatTranscriptIsPinned("story")
    if now != was { env.action(now ? "pinned" : "unpinned") }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.chatTranscript(\"chat\", count: turns.count) { i in\n  ui.chatMessage(role: turns[i].role, title: turns[i].title) { ui.markdownText(documents[i]) }\n}")
  }
}
