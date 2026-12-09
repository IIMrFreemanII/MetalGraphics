import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The Navigation group's components, with the retained Storybook's component, story and arg
/// names (`Sources/Storybook/Stories/ChromeStories.swift`), drawn with ImmediateUI.
enum NavigationStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .navigation, "Sidebar", summary: "The sidebar column: 232 wide on the sidebar tint with a hairline, a title and links.",
      source: "Sources/ImmediateUI/Widgets/Navigation.swift",
      args: SidebarStory.args, stories: SidebarStory.stories, render: SidebarStory.render, snippet: SidebarStory.snippet
    )
    builder.component(
      .navigation, "SidebarLink", summary: "A sidebar's link: 26 tall, a glyph before its title, the selection's highlight.",
      source: "Sources/ImmediateUI/Widgets/Navigation.swift",
      args: SidebarLinkStory.args, stories: SidebarLinkStory.stories, render: SidebarLinkStory.render, snippet: SidebarLinkStory.snippet
    )
    builder.component(
      .navigation, "NavigationBar", summary: "A stack's bar: 38 tall, the title centred, a back button and toolbar items at the edges.",
      source: "Sources/ImmediateUI/Widgets/Navigation.swift",
      args: NavigationBarStory.args, stories: NavigationBarStory.stories, render: NavigationBarStory.render,
      snippet: NavigationBarStory.snippet
    )
    builder.component(
      .navigation, "Toolbar", summary: ".toolbar(leading:trailing:): a page's items in its stack's bar, beside the title.",
      source: "Sources/ImmediateUI/Widgets/Navigation.swift",
      args: ToolbarStory.args, stories: ToolbarStory.stories, render: ToolbarStory.render, snippet: ToolbarStory.snippet
    )
    builder.component(
      .navigation, "SidebarTitle", web: "Sidebar", summary: "The small heading over a sidebar's links.",
      source: "Sources/ImmediateUI/Widgets/Navigation.swift",
      args: SidebarTitleStory.args, stories: SidebarTitleStory.stories, render: SidebarTitleStory.render,
      snippet: SidebarTitleStory.snippet
    )
    builder.component(
      .navigation, "NavigationSplitView",
      summary: "A sidebar beside a detail column: value links select, the detail shows the selection's destination under a navigation bar.",
      source: "Sources/ImmediateUI/Widgets/NavigationStack.swift",
      args: SplitViewStory.args, stories: SplitViewStory.stories, render: SplitViewStory.render, snippet: SplitViewStory.snippet
    )
  }
}

/// The glyphs a story can put before a link: `ThemeIcon.allCases` made once.
enum NavigationIcons {
  static let all: [ThemeIcon] = ThemeIcon.allCases
  static let names: [String] = ["none"] + ThemeIcon.allCases.map { "\($0)" }

  /// The icon an `icon` options arg chose (index 0 is none).
  static func icon(_ option: Int) -> ThemeIcon? { option == 0 ? nil : all[option - 1] }
}

// MARK: - Sidebar

enum SidebarStory {
  static let title = 0, selection = 1

  static let args: [ArgSpec] = [
    .text("title", "Demos", "Its title."),
    .options("selection", ["Text", "Form", "Docking"], "Form", "The selected link: a binding."),
  ]

  static let stories: [StorySpec] = [StorySpec("Links", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let selected = args[option: selection]
    var chosen = selected
    // The column and its trailing hairline, as the retained `Sidebar` draws them.
    ui.hstack(.spacing(0).alignment(.topLeading)) {
      ui.sidebar(.frame(height: 240)) {
        ui.sidebarSection(ImText(args[text: title]))
        if ui.sidebarLink("Text", icon: .document, selected: selected == 0) { chosen = 0 }
        if ui.sidebarLink("Form", icon: .document, selected: selected == 1) { chosen = 1 }
        if ui.sidebarLink("Docking", icon: .document, selected: selected == 2) { chosen = 2 }
      }
      ui.divider(thickness: 0.5)
    }
    if chosen != selected { args[option: selection] = chosen }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.sidebar {\n  ui.sidebarSection(\(swiftString(args[text: title])))\n  if ui.sidebarLink(\"Form\", icon: .document, selected: page == .form) { page = .form }\n}")
  }
}

// MARK: - SidebarLink

enum SidebarLinkStory {
  static let title = 0, icon = 1, selected = 2

  static let args: [ArgSpec] = [
    .text("title", "Form", "Its title."),
    .options("icon", NavigationIcons.names, "document", "A glyph before it."),
    .bool("selected", true, "Highlighted."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Selected"),
    StorySpec("Plain", [("selected", .bool(false)), ("icon", .option("none"))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    // A sidebar's width less its two insets.
    if ui.sidebarLink(
      ImText(args[text: title]), icon: NavigationIcons.icon(args[option: icon]), selected: args[bool: selected], .frame(width: 212))
    {
      env.action("tapped")
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let name = NavigationIcons.icon(args[option: icon]).map { ", icon: .\($0)" } ?? ""
    out.write("if ui.sidebarLink(\(swiftString(args[text: title]))\(name), selected: \(args[bool: selected])) { open() }")
  }
}

// MARK: - NavigationBar

enum NavigationBarStory {
  static let title = 0, back = 1, trailing = 2

  static let args: [ArgSpec] = [
    .text("title", "Routes", "Its title."),
    .text("back", "Demos", "The page under it; empty for none."),
    .bool("trailing", true, "An item at the trailing edge."),
  ]

  static let stories: [StorySpec] = [StorySpec("With back", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let page = ImText(args[text: back])
    let hasBack = !args[text: back].isEmpty
    let hasTrailing = args[bool: trailing]
    ui.navigationBar(
      ImText(args[text: title]), .frame(width: 520),
      leading: {
        if hasBack {
          let go = ui.button(
            page, style: .borderless,
            content: {
              ui.icon(.chevronLeft, color: .accent)
              ui.text(page, color: .accent)
            })
          if go { env.action("back") }
        }
      },
      trailing: {
        if hasTrailing, ui.button("Add", style: .borderless) { env.action("add") }
      })
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.navigationBar(\(swiftString(args[text: title])), trailing: { if ui.button(\"Add\") { add() } })")
  }
}

// MARK: - Toolbar

enum ToolbarStory {
  static let title = 0

  static let args: [ArgSpec] = [.text("title", "Library", "The page's title.")]

  static let stories: [StorySpec] = [StorySpec("In a stack", layout: .fullscreen)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.vstack(.frame(maxWidth: .infinity).frame(height: 280)) {
      ui.navigationBar(
        ImText(args[text: title]),
        leading: { if ui.button("Edit", style: .borderless) { env.action("edit") } },
        trailing: { if ui.button("Add", style: .bordered) { env.action("add") } })
      ui.text("Page content", color: .secondaryLabel, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center))
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.navigationBar(\(swiftString(args[text: title])),\n  leading: { if ui.button(\"Edit\") { … } },\n  trailing: { if ui.button(\"Add\") { … } })")
  }
}

// MARK: - SidebarTitle

enum SidebarTitleStory {
  static let title = 0

  static let args: [ArgSpec] = [.text("title", "Demos", "What it says.")]

  static let stories: [StorySpec] = [StorySpec("With links", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.sidebar(.frame(height: 130)) {
      ui.sidebarSection(ImText(args[text: title]))
      ui.sidebarLink("Conditional", selected: false)
      ui.sidebarLink("Form", selected: true)
      ui.sidebarLink("Docking", selected: false)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.sidebarSection(\(swiftString(args[text: title])))")
  }
}

// MARK: - NavigationSplitView

enum SplitViewStory {
  /// The mailbox shown: -1 for none. A story with no args keeps its selection here.
  nonisolated(unsafe) static var mailbox = -1

  static let args: [ArgSpec] = []

  static let stories: [StorySpec] = [StorySpec("Mail", layout: .fullscreen)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let shown = mailbox
    ui.splitView(
      "mail", .frame(height: 360),
      sidebar: {
        ui.sidebarSection("Mailboxes")
        if ui.sidebarLink("Inbox", selected: shown == 0) { mailbox = 0 }
        if ui.sidebarLink("Sent", selected: shown == 1) { mailbox = 1 }
        if ui.sidebarLink("Archive", selected: shown == 2) { mailbox = 2 }
      },
      detail: {
        if shown < 0 {
          // The retained detail keeps its (untitled) bar over the placeholder.
          ui.navigationBar("")
          ui.text("Select a mailbox", color: .secondaryLabel, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center))
        } else {
          let name: ImText = shown == 0 ? "Inbox" : shown == 1 ? "Sent" : "Archive"
          ui.navigationBar(name)
          ui.text("No messages in \(name)", color: .secondaryLabel, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center))
        }
      })
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.splitView(\"mail\", sidebar: {\n  if ui.sidebarLink(\"Inbox\", selected: box == .inbox) { box = .inbox }\n}, detail: {\n  ui.text(\"Select a mailbox\")\n})")
  }
}
