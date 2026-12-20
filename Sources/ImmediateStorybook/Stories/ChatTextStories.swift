import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The chat group's text components: `MarkdownText` and `DiffView`, with the retained Storybook's
/// component, story and arg names, drawn with ImmediateUI.

// MARK: - MarkdownText

enum MarkdownTextStory {
  static let markdown = 0

  static let args: [ArgSpec] = [
    .text(
      "markdown",
      """
      # Plan
      I moved **Cube** next to [Key Light](ref:light) and set its `color` to *red*.

      - Updated [Cube](ref:cube)
      - Checked [Old Sphere](ref:gone)
        - nested note

      > Shaders compile on save.

      ```
      let shade = max(dot(n, l), 0.0);
      ```
      """, "The source."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Reply", layout: .padded),
    StorySpec("Streaming", layout: .padded, [("markdown", .text("Working on it: **bol"))]),
    StorySpec(
      "Links", layout: .padded, [("markdown", .text("Open [Cube](ref:cube), [Key Light](ref:light) or [Old Sphere](ref:gone)."))],
      play: [.hover("Cube"), .click("Cube"), .expectAction("link tapped")]),
    StorySpec("Code", layout: .padded, [("markdown", .text("""
      Here is the shading:

      ```swift
      // Lambert, clamped
      let shade = max(dot(n, l), 0.0)
      print(shade)
      ```
      """))],
      play: [.click("Copy"), .expectAction("code copied"), .click("Run"), .expectAction("run")]),
    StorySpec("Rich", layout: .padded, [("markdown", .text("""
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
      """))]),
    StorySpec("Image", layout: .padded, [("markdown", .text("""
      The render:

      ![A render of the cube](cube.png)
      """))]),
  ]

  /// How the app styles its links: the retained story's `linkStyle`.
  static func linkLook(_ url: URL) -> MarkdownLinkLook? {
    switch url.path {
    case "cube": MarkdownLinkLook(hue: .orange, help: "Object Cube")
    case "light": MarkdownLinkLook(hue: .yellow, help: "Light Key Light")
    case "gone": MarkdownLinkLook(hue: .gray, isStruck: true, help: "Deleted in this turn")
    default: nil
    }
  }

  /// The document, made once; `setText` takes the arg each frame and parses only when it changed.
  nonisolated(unsafe) static let document = MarkdownDocument(linkLook: MarkdownTextStory.linkLook)

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let document = Self.document
    document.setText(args[text: markdown])
    let event = ui.markdownText(document, .frame(width: 420)) { _ in
      if ui.button("Run", style: .borderless) { env.action("run") }
    } image: { _, source in
      // The retained story's provider: a tinted card the size the image would be, named by its source.
      ui.box(.frame(width: 240, height: 135).background(.hue(.indigo).withAlpha(0.18)).cornerRadius(ui.theme.radii.md)) {
        ui.text(source, role: .callout, color: .secondaryLabel)
      }
    }
    switch event {
    case .tapped(let link)?: env.action("link tapped", document.url(ofLink: link).absoluteString)
    case .hovered(let link)?: env.action("link hovered", link.map { document.url(ofLink: $0).absoluteString } ?? "nil")
    case .copiedCode(let index)?: env.action("code copied", "\(index)")
    case nil: break
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let first = args[text: markdown].components(separatedBy: "\n").first ?? ""
    out.write("let document = MarkdownDocument(\(swiftString(first)))\nif case .tapped(let link)? = ui.markdownText(document) { select(document.url(ofLink: link)) }")
  }

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "MarkdownText",
      summary: "Markdown: paragraphs, headings, three levels of lists and task lists, highlighted code with Copy and the app's actions, tables, rules, images, quotes, bold, italic, strikethrough, `code` and links. Links answer taps and hovers, and the app styles them.",
      source: "Sources/ImmediateUI/Widgets/ChatText.swift",
      args: args, stories: stories, render: render, snippet: snippet)
  }
}

// MARK: - DiffView

enum DiffViewStory {
  static let title = 0, long = 1, revert = 2

  static let args: [ArgSpec] = [
    .text("title", "Scene.metal", "The file."),
    .bool("long", false, "A diff longer than its limit."),
    .bool("revert", true, "A Revert button in the header."),
  ]

  static let stories: [StorySpec] = [StorySpec("Default"), StorySpec("Folded", [("long", .bool(true))])]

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

  /// The two diffs, parsed once.
  nonisolated(unsafe) static let short = DiffDocument(old: diffOld, new: diffNew)
  nonisolated(unsafe) static let folded = DiffDocument(
    old: (0..<30).map { "let value\($0) = \($0)" }.joined(separator: "\n"),
    new: (0..<30).map { "let value\($0) = \($0 + 1)" }.joined(separator: "\n"))

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let isLong = args[bool: long]
    let showsRevert = args[bool: revert]
    ui.diffView(
      "diff", title: ImText(args[text: title]), document: isLong ? Self.folded : Self.short, maxVisibleLines: isLong ? 12 : 40,
      .frame(width: 520)
    ) {
      if showsRevert, ui.button("Revert") { env.action("reverted") }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.diffView(\"diff\", title: \(swiftString(args[text: title])), document: DiffDocument(old: before, new: after))")
  }

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .chat, "DiffView",
      summary: "A unified diff as a card: line numbers, a marker, and a green or red wash; long diffs fold behind a button.",
      source: "Sources/ImmediateUI/Widgets/ChatText.swift",
      args: args, stories: stories, render: render, snippet: snippet)
  }
}
