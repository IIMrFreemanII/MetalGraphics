import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The surfaces group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI (`Sources/Storybook/Stories/ChromeStories.swift`). Overlays are
/// shown as their cards in place: the canvas is a specimen, not a window.
enum SurfaceStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .surfaces, "Help", summary: ".help(_:): a tooltip after the pointer rests on the element for 0.6 s; gone when it leaves.",
      source: "Sources/ImmediateUI/Widgets/Overlays.swift",
      args: HelpStory.args, stories: HelpStory.stories, render: HelpStory.render, snippet: HelpStory.snippet
    )
    builder.component(
      .surfaces, "Popover",
      summary: "A popover's card: glass, radius 10, a hairline and a shadow. .popover(isPresented:) shows one next to its anchor.",
      source: "Sources/ImmediateUI/Widgets/Surfaces.swift",
      args: PopoverStory.args, stories: PopoverStory.stories, render: PopoverStory.render, snippet: PopoverStory.snippet
    )
    builder.component(
      .surfaces, "Menu", summary: "A button that opens a menu of commands on menu glass; ↑ ↓ and Return choose, a click outside closes.",
      source: "Sources/ImmediateUI/Widgets/Overlays.swift",
      args: MenuStory.args, stories: MenuStory.stories, render: MenuStory.render, snippet: MenuStory.snippet
    )
    builder.component(
      .surfaces, "MenuPanel", web: "Menu",
      summary: "An open menu in place: items with checks and shortcuts, separators, a destructive and a disabled item.",
      source: "Sources/ImmediateUI/Widgets/Surfaces.swift",
      args: MenuPanelStory.args, stories: MenuPanelStory.stories, render: MenuPanelStory.render, snippet: MenuPanelStory.snippet
    )
    builder.component(
      .surfaces, "ContextMenu", summary: ".contextMenu { … }: a right click opens a menu under the element; a left click still taps.",
      source: "Sources/ImmediateUI/Widgets/Overlays.swift",
      args: ContextMenuStory.args, stories: ContextMenuStory.stories, render: ContextMenuStory.render,
      snippet: ContextMenuStory.snippet
    )
    builder.component(
      .surfaces, "Sheet",
      summary: "A sheet's card: title, content and actions on sheet glass, radius 12. In a .sheet, use SheetLayout for the same layout.",
      source: "Sources/ImmediateUI/Widgets/Surfaces.swift",
      args: SheetStory.args, stories: SheetStory.stories, render: SheetStory.render, snippet: SheetStory.snippet
    )
    builder.component(
      .surfaces, "Alert",
      summary: "An alert's card: title, message and actions. The first without a role is prominent; two sit side by side, cancel left; more stack, cancel last.",
      source: "Sources/ImmediateUI/Widgets/Surfaces.swift",
      args: AlertStory.args, stories: AlertStory.stories, render: AlertStory.render, snippet: AlertStory.snippet
    )
    builder.component(
      .surfaces, "ConfirmationDialog", summary: "Choices stacked at full width, with Cancel added when none is given.",
      source: "Sources/ImmediateUI/Widgets/Surfaces.swift",
      args: ConfirmationDialogStory.args, stories: ConfirmationDialogStory.stories, render: ConfirmationDialogStory.render,
      snippet: ConfirmationDialogStory.snippet
    )
    builder.component(
      .surfaces, "Tooltip", summary: "A small label on tooltip glass; multiline, a hover card of up to 420 points.",
      source: "Sources/ImmediateUI/Widgets/Surfaces.swift",
      args: TooltipStory.args, stories: TooltipStory.stories, render: TooltipStory.render, snippet: TooltipStory.snippet
    )
    builder.component(
      .surfaces, "Scrim", summary: "What dims a window behind a sheet or an alert.",
      source: "Sources/ImmediateUI/Widgets/Overlays.swift",
      args: ScrimStory.args, stories: ScrimStory.stories, render: ScrimStory.render, snippet: ScrimStory.snippet
    )
  }
}

// MARK: - Help

enum HelpStory {
  static let text = 0

  static let args: [ArgSpec] = [
    .text("text", "Build and run (⌘R)", "What the tooltip says."),
  ]

  static let stories: [StorySpec] = [StorySpec("On a button")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    // The element with its `.help` (the tooltip comes after a real 0.6 s rest), and the card it
    // shows, in place so the specimen is visible without waiting.
    let tip = ImText(args[text: text])
    ui.vstack(.spacing(ui.theme.spacing.sm).alignment(.topLeading)) {
      if ui.button("Run", .help(tip)) { env.action("run") }
      ui.tooltipCard(tip)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if ui.button(\"Run\", .help(\(swiftString(args[text: text])))) { run() }")
  }
}

// MARK: - Popover

enum PopoverStory {
  static let text = 0

  static let args: [ArgSpec] = [
    .text("text", "A popover points at what shows it.", "What it says."),
  ]

  static let stories: [StorySpec] = [StorySpec("Card")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.popoverCard { ui.text(ImText(args[text: text]), .padding(2)) }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if ui.button(\"Info\") { showing.toggle() }\n")
    out.write("ui.popover(\"info\", isPresented: showing, onDismiss: { showing = false }) {\n")
    out.write("  ui.text(\(swiftString(args[text: text])))\n}")
  }
}

// MARK: - Menu

enum MenuStory {
  static let title = 0, selection = 1

  static let args: [ArgSpec] = [
    .text("title", "Sort", "The button's title."),
    .options("selection", ["Name", "Date", "Size"], "Name", "The checked item: a binding."),
  ]

  static let stories: [StorySpec] = [StorySpec("Sort")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let current = args[option: selection]
    var chosen = current
    ui.menu(ImText(args[text: title])) {
      if ui.menuItem("Name", checked: current == 0) { chosen = 0 }
      if ui.menuItem("Date", checked: current == 1) { chosen = 1 }
      if ui.menuItem("Size", checked: current == 2) { chosen = 2 }
      ui.menuDivider()
      if ui.menuItem("Reverse Order", shortcut: "⌘R") { env.action("reverse") }
    }
    if chosen != current { args[option: selection] = chosen }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.menu(\(swiftString(args[text: title]))) {\n")
    out.write("  if ui.menuItem(\"Name\", checked: sort == .name) { sort = .name }\n")
    out.write("  if ui.menuItem(\"Date\", checked: sort == .date) { sort = .date }\n")
    out.write("  ui.menuDivider()\n  if ui.menuItem(\"Reverse Order\", shortcut: \"⌘R\") { reverse() }\n}")
  }
}

// MARK: - MenuPanel

enum MenuPanelStory {
  static let minimap = 0, width = 1

  static let args: [ArgSpec] = [
    .bool("minimap", true, "The checked item: a binding."),
    .number("width", 140 ... 320, step: 10, 220, "Its width."),
  ]

  static let stories: [StorySpec] = [StorySpec("Edit")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let shown = args[bool: minimap]
    var flipped = false
    ui.menuPanel(width: args[float: width]) {
      if ui.menuItem("Cut", shortcut: "⌘X") { env.action("cut") }
      if ui.menuItem("Copy", shortcut: "⌘C") { env.action("copy") }
      if ui.menuItem("Paste", shortcut: "⌘V") { env.action("paste") }
      ui.menuDivider()
      if ui.menuItem("Show Minimap", checked: shown) { flipped = true }
      ui.menuDivider()
      if ui.menuItem("Delete", role: .destructive) { env.action("delete") }
      ui.menuItem("Rename…", .disabled())
    }
    if flipped { args[bool: minimap] = !shown }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.menuPanel {\n  if ui.menuItem(\"Cut\", shortcut: \"⌘X\") { cut() }\n  ui.menuDivider()\n")
    out.write("  if ui.menuItem(\"Delete\", role: .destructive) { delete() }\n}")
  }
}

// MARK: - ContextMenu

enum ContextMenuStory {
  static let args: [ArgSpec] = []

  static let stories: [StorySpec] = [StorySpec("On a row")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let row = ui.listRow("Right-click me", .frame(width: 260)) {
      ui.icon(.document, color: .hue(.orange))
    }
    if row.clicked { env.action("tapped") }
    ui.contextMenu("row menu") {
      if ui.menuItem("Open") { env.action("open") }
      if ui.menuItem("Rename…") { env.action("rename") }
      ui.menuDivider()
      if ui.menuItem("Move to Trash", role: .destructive) { env.action("trash") }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.listRow(\"Right-click me\")\n")
    out.write("ui.contextMenu(\"row menu\") {\n  if ui.menuItem(\"Open\") { open() }\n  ui.menuDivider()\n")
    out.write("  if ui.menuItem(\"Move to Trash\", role: .destructive) { trash() }\n}")
  }
}

// MARK: - Sheet

enum SheetStory {
  static let title = 0, width = 1

  static let args: [ArgSpec] = [
    .text("title", "Go to Line", "Its title."),
    .number("width", 240 ... 560, step: 20, 320, "Its width."),
  ]

  static let stories: [StorySpec] = [StorySpec("Go to line")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var line = "12"
    ui.sheetCard(title: ImText(args[text: title]), width: args[float: width]) {
      ui.textField("Line", text: &line, prompt: "Line, or line:column")
    } actions: {
      if ui.button("Cancel", role: .cancel) { env.action("cancel") }
      if ui.button("Go", style: .borderedProminent) { env.action("go") }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.sheet(\"goto\", isPresented: goingToLine, onDismiss: { goingToLine = false }) {\n")
    out.write("  // title \(swiftString(args[text: title])) over a text field, then Cancel and Go\n")
    out.write("  ui.sheetCard(title: \(swiftString(args[text: title]))) {\n    ui.textField(\"Line\", text: &line, prompt: \"Line\")\n  } actions: {\n")
    out.write("    if ui.button(\"Cancel\", role: .cancel) { … }\n    if ui.button(\"Go\", style: .borderedProminent) { … }\n  }\n}")
  }
}

// MARK: - Alert

enum AlertStory {
  static let title = 0, message = 1, actions = 2, layout = 3

  static let args: [ArgSpec] = [
    .text("title", "Delete “Notes”?", "Its title."),
    .text("message", "This can’t be undone.", "Under the title."),
    .options("actions", ["two", "three"], "two", "How many actions."),
    .options("layout", ["automatic", "row", "stack"], "automatic", "Side by side or stacked."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Two actions"),
    StorySpec("Three actions", [
      ("title", .text("Save changes to “Greeter.swift”?")),
      ("message", .text("Your changes will be lost if you don’t save them.")), ("actions", .option("three")),
    ]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let three = args[option: actions] == 1
    let alertLayout: ImmediateContext.AlertLayout
    switch args[option: layout] {
    case 1: alertLayout = .row
    case 2: alertLayout = .stack
    default: alertLayout = .automatic
    }
    let count = three ? 3 : 2
    let stacked = alertLayout == .stack || (alertLayout == .automatic && count > 2)
    ui.alertCard(ImText(args[text: title]), message: ImText(args[text: message]), layout: alertLayout, actionCount: count) {
      let wide = Style.fill(.horizontal)
      if three {
        // Save, Don't Save, Cancel; side by side the cancel goes first.
        if !stacked, ui.button("Cancel", role: .cancel, wide) { env.action("cancel") }
        if ui.button("Save", style: .borderedProminent, wide) { env.action("save") }
        if ui.button("Don’t Save", role: .destructive, wide) { env.action("don't save") }
        if stacked, ui.button("Cancel", role: .cancel, wide) { env.action("cancel") }
      } else {
        // Cancel, Delete; stacked the cancel goes last.
        if !stacked, ui.button("Cancel", role: .cancel, wide) { env.action("cancel") }
        if ui.button("Delete", role: .destructive, wide) { env.action("delete") }
        if stacked, ui.button("Cancel", role: .cancel, wide) { env.action("cancel") }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.alert(\(swiftString(args[text: title])), message: \(swiftString(args[text: message])), isPresented: confirming,\n")
    out.write("         onDismiss: { confirming = false }) {\n  if ui.button(\"Cancel\", role: .cancel) { confirming = false }\n")
    out.write("  if ui.button(\"Delete\", role: .destructive) { delete() }\n}")
  }
}

// MARK: - ConfirmationDialog

enum ConfirmationDialogStory {
  static let title = 0, titleVisible = 1

  static let args: [ArgSpec] = [
    .text("title", "Discard the draft?", "Its title."),
    .bool("titleVisible", true, "Whether the title shows."),
  ]

  static let stories: [StorySpec] = [StorySpec("Discard")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.confirmationDialogCard(
      ImText(args[text: title]), message: "You can’t undo this.", titleVisible: args[bool: titleVisible]
    ) {
      let wide = Style.fill(.horizontal)
      if ui.button("Discard Draft", role: .destructive, wide) { env.action("discard") }
      if ui.button("Save Draft", style: .borderedProminent, wide) { env.action("save") }
      if ui.button("Cancel", role: .cancel, wide) { env.action("cancel") }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.alert(\(swiftString(args[text: title])), message: \"You can’t undo this.\", isPresented: asking,\n")
    out.write("         onDismiss: { asking = false }) {\n  if ui.button(\"Discard Draft\", role: .destructive) { discard() }\n}")
  }
}

// MARK: - Tooltip

enum TooltipStory {
  static let text = 0, multiline = 1

  static let args: [ArgSpec] = [
    .text("text", "Build and run (⌘R)", "What it says."),
    .bool("multiline", false, "A hover card: several lines, wrapped at 420."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("One line"),
    StorySpec("Hover card", [
      ("text", .text("let greeting: String\nThe text to print, made by a Greeter from its name.")), ("multiline", .bool(true)),
    ]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let value = args[text: text]
    // A typed "\n" stands for a line break: the field is one line.
    if value.utf8.contains(0x5C) {
      ui.tooltipCard(ImText(value.replacingOccurrences(of: "\\n", with: "\n")), multiline: args[bool: multiline])
    } else {
      ui.tooltipCard(ImText(value), multiline: args[bool: multiline])
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.tooltipCard(\(swiftString(args[text: text]))\(args[bool: multiline] ? ", multiline: true" : ""))")
  }
}

// MARK: - Scrim

enum ScrimStory {
  static let args: [ArgSpec] = []

  static let stories: [StorySpec] = [StorySpec("Over content", layout: .fullscreen)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.zstack(.fill()) {
      ui.vstack(.spacing(8).padding(24).fill().alignment(.topLeading)) {
        ui.text("Content under the scrim", role: .headline)
        ui.text("A sheet or an alert dims what is behind it.", color: .secondaryLabel)
      }
      // The window's scrim, and a sheet's card on it.
      ui.box(Style().fill().background(.scrim)) {
        ui.box(Style().padding(40).background(.card).cornerRadius(ui.theme.radii.xl)) {
          ui.text("Sheet")
        }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.sheet(\"sheet\", isPresented: showing, onDismiss: { showing = false }) {\n  sheetContent()\n}")
  }
}
