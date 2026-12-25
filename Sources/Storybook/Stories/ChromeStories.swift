import AppKit
import Foundation
import MetalGraphicsLib
import simd

enum SurfaceStories {
  static let all: [ComponentStories] = [popover, menu, menuPanel, menuSections, contextMenu, sheet, alert, confirmationDialog, tooltip, help, scrim]

  static let help = ComponentStories(
    .surfaces, "Help", summary: ".help(_:): a tooltip after the pointer rests on the element for 0.6 s; gone when it leaves.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Tooltip.swift",
    args: [ArgType("text", .text, .text("Build and run (⌘R)"), "What the tooltip says.")],
    stories: [Story("On a button")],
    render: { args, context in
      Button("Run", action: context.action("run")).buttonStyle(.bordered).help(args.string("text"))
    },
    snippet: { args in "Button(\"Run\") { run() }\n  .help(\(swiftString(args.string("text"))))" }
  )

  static let popover = ComponentStories(
    .surfaces, "Popover", summary: "A popover's card: glass, radius 10, a hairline and a shadow. .popover(isPresented:) shows one next to its anchor.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Surfaces.swift",
    args: [ArgType("text", .text, .text("A popover points at what shows it."), "What it says.")],
    stories: [Story("Card")],
    render: { args, _ in Popover { Text(args.string("text")).padding(14) } },
    snippet: { args in "Button(\"Info\") { showing = true }\n  .popover(isPresented: $showing) {\n    Text(\(swiftString(args.string("text")))).padding(14)\n  }" }
  )

  static let menu = ComponentStories(
    .surfaces, "Menu", summary: "A button that opens a menu of commands on menu glass; ↑ ↓ and Return choose, a click outside closes.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Menu.swift",
    args: [
      ArgType("title", .text, .text("Sort"), "The button's title."),
      ArgType("selection", .options(["Name", "Date", "Size"]), .option("Name"), "The checked item: a binding."),
    ],
    stories: [Story("Sort")],
    render: { args, context in
      Menu(args.string("title")) {
        MenuItem("Name", checked: args.option("selection") == "Name") { context.option("selection").wrappedValue = "Name" }
        MenuItem("Date", checked: args.option("selection") == "Date") { context.option("selection").wrappedValue = "Date" }
        MenuItem("Size", checked: args.option("selection") == "Size") { context.option("selection").wrappedValue = "Size" }
        MenuSeparator()
        MenuItem("Reverse Order", shortcut: "⌘R", action: context.action("reverse"))
      }
    },
    snippet: { args in
      "Menu(\(swiftString(args.string("title")))) {\n  MenuItem(\"Name\", checked: sort == .name) { sort = .name }\n  MenuItem(\"Date\", checked: sort == .date) { sort = .date }\n  MenuSeparator()\n  MenuItem(\"Reverse Order\", shortcut: \"⌘R\") { reverse() }\n}"
    }
  )

  static let menuPanel = ComponentStories(
    .surfaces, "MenuPanel", web: "Menu", summary: "An open menu in place: items with checks and shortcuts, separators, a destructive and a disabled item.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Menu.swift",
    args: [
      ArgType("minimap", .bool, .bool(true), "The checked item: a binding."),
      ArgType("width", .number(140 ... 320, step: 10), .number(220), "Its width."),
    ],
    stories: [Story("Edit")],
    render: { args, context in
      MenuPanel(width: args.float("width")) {
        MenuItem("Cut", shortcut: "⌘X", action: context.action("cut"))
        MenuItem("Copy", shortcut: "⌘C", action: context.action("copy"))
        MenuItem("Paste", shortcut: "⌘V", action: context.action("paste"))
        MenuSeparator()
        MenuItem("Show Minimap", checked: args.bool("minimap")) { context.bool("minimap").wrappedValue.toggle() }
        MenuSeparator()
        MenuItem("Delete", role: .destructive, action: context.action("delete"))
        MenuItem("Rename…", disabled: true)
      }
    },
    snippet: { _ in "MenuPanel {\n  MenuItem(\"Cut\", shortcut: \"⌘X\") { cut() }\n  MenuSeparator()\n  MenuItem(\"Delete\", role: .destructive) { delete() }\n}" }
  )

  static let menuSections = ComponentStories(
    .surfaces, "MenuSections", summary: "Section headers over a menu's groups, and submenus: an item with a chevron that opens a second panel beside it after a short rest, or on a click.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Menu.swift",
    args: [
      ArgType("host", .options(["panel", "pop-up button", "context menu"]), .option("panel"), "Where the menu is shown."),
      ArgType("search", .bool, .bool(false), "A search field at the top, which looks through the submenus too."),
    ],
    stories: [
      Story("Panel"),
      Story("Pop-up button", ["host": .option("pop-up button")]),
      Story("Context menu", ["host": .option("context menu")]),
      Story("Search", ["search": .bool(true)]),
    ],
    render: { args, context in
      @UIElementBuilder func items() -> [UIElement] {
        if args.bool("search") {
          MenuSearch()
        }
        MenuSectionHeader("Add")
        Submenu("Mesh") {
          MenuItem("Cube", action: context.action("cube"))
          MenuItem("Sphere", action: context.action("sphere"))
          MenuItem("Plane", action: context.action("plane"))
        }
        MenuItem("Light", action: context.action("light"))
        MenuSeparator()
        MenuSectionHeader("Edit")
        MenuItem("Duplicate", shortcut: "⌘D", action: context.action("duplicate"))
        MenuItem("Delete", role: .destructive, action: context.action("delete"))
      }
      switch args.option("host") {
      case "pop-up button":
        return Menu("Scene", items: items)
      case "context menu":
        return ListRow("Right-click me", content: { Image(icon: .document).foregroundColor(.hue(.orange)) })
          .contextMenu(items).frame(width: 260)
      default:
        return MenuPanel(items: items)
      }
    },
    snippet: { _ in
      "MenuPanel {\n  MenuSectionHeader(\"Add\")\n  Submenu(\"Mesh\") {\n    MenuItem(\"Cube\") { add(.cube) }\n  }\n  MenuSeparator()\n  MenuSectionHeader(\"Edit\")\n  MenuItem(\"Delete\", role: .destructive) { delete() }\n}"
    }
  )

  static let contextMenu = ComponentStories(
    .surfaces, "ContextMenu", summary: ".contextMenu { … }: a right click opens a menu under the element; a left click still taps.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Menu.swift",
    args: [],
    stories: [Story("On a row")],
    render: { _, context in
      ListRow("Right-click me", action: context.action("tapped"), content: { Image(icon: .document).foregroundColor(.hue(.orange)) })
        .contextMenu {
          MenuItem("Open", action: context.action("open"))
          MenuItem("Rename…", action: context.action("rename"))
          MenuSeparator()
          MenuItem("Move to Trash", role: .destructive, action: context.action("trash"))
        }
        .frame(width: 260)
    },
    snippet: { _ in "row.contextMenu {\n  MenuItem(\"Open\") { open() }\n  MenuSeparator()\n  MenuItem(\"Move to Trash\", role: .destructive) { trash() }\n}" }
  )

  static let sheet = ComponentStories(
    .surfaces, "Sheet", summary: "A sheet's card: title, content and actions on sheet glass, radius 12. In a .sheet, use SheetLayout for the same layout.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Surfaces.swift",
    args: [
      ArgType("title", .text, .text("Go to Line"), "Its title."),
      ArgType("width", .number(240 ... 560, step: 20), .number(320), "Its width."),
    ],
    stories: [Story("Go to line")],
    render: { args, context in
      Sheet(title: args.string("title"), width: args.float("width")) {
        TextField("", text: .constant("12"), prompt: "Line, or line:column")
      } actions: {
        Button("Cancel", role: .cancel, action: context.action("cancel"))
        Button("Go", action: context.action("go")).buttonStyle(.borderedProminent)
      }
    },
    snippet: { args in
      ".sheet(isPresented: $goingToLine) {\n  SheetLayout(title: \(swiftString(args.string("title")))) {\n    TextField(\"\", text: $line, prompt: \"Line\")\n  } actions: {\n    Button(\"Cancel\", role: .cancel) { … }\n    Button(\"Go\") { … }.buttonStyle(.borderedProminent)\n  }\n}"
    }
  )

  static let alert = ComponentStories(
    .surfaces, "Alert", summary: "An alert's card: title, message and actions. The first without a role is prominent; two sit side by side, cancel left; more stack, cancel last.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Surfaces.swift",
    args: [
      ArgType("title", .text, .text("Delete “Notes”?"), "Its title."),
      ArgType("message", .text, .text("This can’t be undone."), "Under the title."),
      ArgType("actions", .options(["two", "three"]), .option("two"), "How many actions."),
      ArgType("layout", .options(["automatic", "row", "stack"]), .option("automatic"), "Side by side or stacked."),
    ],
    stories: [Story("Two actions"), Story("Three actions", ["title": .text("Save changes to “Greeter.swift”?"), "message": .text("Your changes will be lost if you don’t save them."), "actions": .option("three")])],
    render: { args, context in
      let layout: AlertLayout = switch args.option("layout") {
      case "row": .row
      case "stack": .stack
      default: .automatic
      }
      if args.option("actions") == "three" {
        return Alert(args.string("title"), message: args.string("message"), layout: layout) {
          Button("Save", action: context.action("save"))
          Button("Don’t Save", role: .destructive, action: context.action("don't save"))
          Button("Cancel", role: .cancel, action: context.action("cancel"))
        }
      }
      return Alert(args.string("title"), message: args.string("message"), layout: layout) {
        Button("Cancel", role: .cancel, action: context.action("cancel"))
        Button("Delete", role: .destructive, action: context.action("delete"))
      }
    },
    snippet: { args in
      ".alert(\(swiftString(args.string("title"))), isPresented: $confirming) {\n  Button(\"Cancel\", role: .cancel) {}\n  Button(\"Delete\", role: .destructive) { delete() }\n} message: {\n  Text(\(swiftString(args.string("message"))))\n}"
    }
  )

  static let confirmationDialog = ComponentStories(
    .surfaces, "ConfirmationDialog", summary: "Choices stacked at full width, with Cancel added when none is given.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Surfaces.swift",
    args: [
      ArgType("title", .text, .text("Discard the draft?"), "Its title."),
      ArgType("titleVisible", .bool, .bool(true), "Whether the title shows."),
    ],
    stories: [Story("Discard")],
    render: { args, context in
      ConfirmationDialog(args.string("title"), message: "You can’t undo this.", titleVisible: args.bool("titleVisible")) {
        Button("Discard Draft", role: .destructive, action: context.action("discard"))
        Button("Save Draft", action: context.action("save"))
      }
    },
    snippet: { args in ".confirmationDialog(\(swiftString(args.string("title"))), isPresented: $asking, titleVisibility: .\(args.bool("titleVisible") ? "visible" : "hidden")) {\n  Button(\"Discard Draft\", role: .destructive) { discard() }\n}" }
  )

  static let tooltip = ComponentStories(
    .surfaces, "Tooltip", summary: "A small label on tooltip glass; multiline, a hover card of up to 420 points.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Tooltip.swift",
    args: [
      ArgType("text", .text, .text("Build and run (⌘R)"), "What it says."),
      ArgType("multiline", .bool, .bool(false), "A hover card: several lines, wrapped at 420."),
    ],
    stories: [
      Story("One line"),
      Story("Hover card", ["text": .text("let greeting: String\nThe text to print, made by a Greeter from its name."), "multiline": .bool(true)]),
    ],
    render: { args, _ in Tooltip(args.string("text").replacingOccurrences(of: "\\n", with: "\n"), multiline: args.bool("multiline")) },
    snippet: { args in "Tooltip(\(swiftString(args.string("text")))\(args.bool("multiline") ? ", multiline: true" : ""))" }
  )

  static let scrim = ComponentStories(
    .surfaces, "Scrim", summary: "What dims a window behind a sheet or an alert.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Presentation/Surfaces.swift",
    args: [],
    stories: [Story("Over content", layout: .fullscreen)],
    render: { _, _ in
      ZStack {
        VStack(alignment: .leading, spacing: 8) {
          Text("Content under the scrim").font(.system(size: 15, weight: .semibold))
          Text("A sheet or an alert dims what is behind it.").foregroundColor(.secondaryLabel)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        Scrim {
          Text("Sheet").padding(40).background(.card, in: .rect(cornerRadius: 12))
        }
      }
    },
    snippet: { _ in "Scrim {\n  sheetContent\n}" }
  )
}

enum NavigationStories {
  static let all: [ComponentStories] = [sidebar, sidebarTitle, sidebarLink, navigationBar, splitView, toolbar]

  static let sidebar = ComponentStories(
    .navigation, "Sidebar", summary: "The sidebar column: 232 wide on the sidebar tint with a hairline, a title and links.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Navigation/NavigationSplitView.swift",
    args: [
      ArgType("title", .text, .text("Demos"), "Its title."),
      ArgType("selection", .options(["Text", "Form", "Docking"]), .option("Form"), "The selected link: a binding."),
    ],
    stories: [Story("Links", layout: .padded)],
    render: { args, context in
      let links: [UIElement] = ["Text", "Form", "Docking"].map { name in
        SidebarLink(name, icon: .document, selected: args.option("selection") == name) { context.option("selection").wrappedValue = name }
      }
      return Sidebar(title: args.string("title"), content: { () -> [UIElement] in return links }).frame(height: 240)
    },
    snippet: { args in "Sidebar(title: \(swiftString(args.string("title")))) {\n  SidebarLink(\"Form\", icon: .document, selected: page == .form) { page = .form }\n}" }
  )

  static let sidebarLink = ComponentStories(
    .navigation, "SidebarLink", summary: "A sidebar's link: 26 tall, a glyph before its title, the selection's highlight.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Navigation/Sidebar.swift",
    args: [
      ArgType("title", .text, .text("Form"), "Its title."),
      ArgType("icon", .options(["none"] + iconNames), .option("document"), "A glyph before it."),
      ArgType("selected", .bool, .bool(true), "Highlighted."),
    ],
    stories: [Story("Selected"), Story("Plain", ["selected": .bool(false), "icon": .option("none")])],
    render: { args, context in
      SidebarLink(
        args.string("title"), icon: ThemeIcon.allCases.first { "\($0)" == args.option("icon") }, selected: args.bool("selected"),
        action: context.action("tapped")
      )
      .frame(width: NavigationMetrics.sidebarWidth - 2 * NavigationMetrics.sidebarInset)
    },
    snippet: { args in "SidebarLink(\(swiftString(args.string("title")))\(args.option("icon") == "none" ? "" : ", icon: .\(args.option("icon"))"), selected: \(args.bool("selected"))) { open() }" }
  )

  static let navigationBar = ComponentStories(
    .navigation, "NavigationBar", summary: "A stack's bar: 38 tall, the title centred, a back button and toolbar items at the edges.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Navigation/Sidebar.swift",
    args: [
      ArgType("title", .text, .text("Routes"), "Its title."),
      ArgType("back", .text, .text("Demos"), "The page under it; empty for none."),
      ArgType("trailing", .bool, .bool(true), "An item at the trailing edge."),
    ],
    stories: [Story("With back", layout: .padded)],
    render: { args, context in
      NavigationBar(args.string("title"), back: args.string("back").isEmpty ? nil : args.string("back"), leading: { () -> [UIElement] in
        return []
      }, trailing: { () -> [UIElement] in
        return args.bool("trailing") ? [Button("Add", action: context.action("add"))] : []
      })
      .frame(width: 520)
    },
    snippet: { args in "Text(\"…\")\n  .navigationTitle(\(swiftString(args.string("title"))))\n  .toolbar(trailing: { Button(\"Add\") { add() } })" }
  )

  static let toolbar = ComponentStories(
    .navigation, "Toolbar", summary: ".toolbar(leading:trailing:): a page's items in its stack's bar, beside the title.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Navigation/NavigationDestination.swift",
    args: [ArgType("title", .text, .text("Library"), "The page's title.")],
    stories: [Story("In a stack", layout: .fullscreen)],
    render: { args, context in
      NavigationStack {
        Text("Page content").foregroundColor(.secondaryLabel)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .navigationTitle(args.string("title"))
          .toolbar {
            Button("Edit", action: context.action("edit"))
          } trailing: {
            Button("Add", action: context.action("add")).buttonStyle(.bordered)
          }
      }
      .frame(height: 280)
    },
    snippet: { args in "content\n  .navigationTitle(\(swiftString(args.string("title"))))\n  .toolbar {\n    Button(\"Edit\") { … }\n  } trailing: {\n    Button(\"Add\") { … }\n  }" }
  )

  static let sidebarTitle = ComponentStories(
    .navigation, "SidebarTitle", web: "Sidebar", summary: "The small heading over a sidebar's links.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Navigation/Sidebar.swift",
    args: [ArgType("title", .text, .text("Demos"), "What it says.")],
    stories: [Story("With links", layout: .padded)],
    render: { args, _ in
      VStack(alignment: .leading, spacing: 0) {
        SidebarTitle(args.string("title"))
        ListRow("Conditional", height: NavigationMetrics.sidebarRowHeight, margin: 0)
        ListRow("Form", selected: true, height: NavigationMetrics.sidebarRowHeight, margin: 0)
        ListRow("Docking", height: NavigationMetrics.sidebarRowHeight, margin: 0)
      }
      .padding(Inset(vertical: 8, horizontal: NavigationMetrics.sidebarInset))
      .frame(width: NavigationMetrics.sidebarWidth, alignment: .leading)
      .background(.sidebarTint)
    },
    snippet: { args in "SidebarTitle(\(swiftString(args.string("title"))))" }
  )

  enum Mailbox : String, Hashable, CaseIterable { case inbox = "Inbox", sent = "Sent", archive = "Archive" }

  static let splitView = ComponentStories(
    .navigation, "NavigationSplitView", summary: "A sidebar beside a detail column: value links select, the detail shows the selection's destination under a navigation bar.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Navigation/NavigationSplitView.swift",
    args: [],
    stories: [Story("Mail", layout: .fullscreen)],
    render: { _, _ in
      NavigationSplitView {
        SidebarTitle("Mailboxes")
        NavigationLink("Inbox", value: Mailbox.inbox)
        NavigationLink("Sent", value: Mailbox.sent)
        NavigationLink("Archive", value: Mailbox.archive)
          .navigationDestination(for: Mailbox.self) { box in
            Text("No messages in \(box.rawValue)")
              .foregroundColor(.secondaryLabel)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .navigationTitle(box.rawValue)
          }
      } detail: {
        Text("Select a mailbox").foregroundColor(.secondaryLabel)
      }
      .frame(height: 360)
    },
    snippet: { _ in
      "NavigationSplitView {\n  NavigationLink(\"Inbox\", value: Mailbox.inbox)\n    .navigationDestination(for: Mailbox.self) { box in MailboxView(box) }\n} detail: {\n  Text(\"Select a mailbox\")\n}"
    }
  )
}

enum DockingStories {
  static let all: [ComponentStories] = [dockTabBar, dockTab, floatingPanel, dropMarkers, dropPreview, dockGap, dockArea, dockRail]

  static let dockTabBar = ComponentStories(
    .docking, "DockTabBar", summary: "A dock group's tabs on their bar: panel style (30, pills 22) or document style (40, pills 28, a hairline).",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [
      ArgType("style", .options(["panel", "document"]), .option("document"), "Panel or document tabs."),
      ArgType("selection", .number(0 ... 2, step: 1), .number(0), "The shown tab: a binding."),
      ArgType("edited", .bool, .bool(true), "The first document has unsaved changes."),
      ArgType("onSidebar", .bool, .bool(false), "On the sidebar tint."),
    ],
    stories: [
      Story("Documents", layout: .padded),
      Story("Panels", layout: .padded, ["style": .option("panel"), "selection": .number(1)]),
    ],
    render: { args, context in
      let document = args.option("style") == "document"
      let tabs: [DockTabBar.Tab] = document
        ? [.init("Greeter.swift", icon: .document, iconColor: .hue(.orange), isEdited: args.bool("edited")),
           .init("main.swift", icon: .document, iconColor: .hue(.orange)), .init("README.md", icon: .document, iconColor: .hue(.blue))]
        : [.init("Outline"), .init("Problems", badge: 2), .init("Console")]
      return DockTabBar(
        tabs: tabs, style: document ? .document : .panel, selection: Int(args.number("selection")), onSidebar: args.bool("onSidebar"),
        onSelect: { index in context.number("selection").wrappedValue = Double(index) }, onClose: context.action("close", Int.self)
      )
      .frame(width: 560)
    },
    snippet: { args in "DockArea(space, host: \"main\")  // DockPanelKind(..., tabStyle: .\(args.option("style")))" }
  )

  static let dockTab = ComponentStories(
    .docking, "DockTab", summary: "One tab: an icon, the title, an unsaved dot or a count, and a cross on hover.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [
      ArgType("title", .text, .text("Greeter.swift"), "Its title."),
      ArgType("selected", .bool, .bool(true), "The shown tab."),
      ArgType("style", .options(["panel", "document"]), .option("document"), "Its style."),
      ArgType("isEdited", .bool, .bool(false), "An unsaved dot."),
      ArgType("badge", .number(0 ... 99, step: 1), .number(0), "A count."),
    ],
    stories: [Story("Document"), Story("Edited", ["isEdited": .bool(true)]), Story("Count", ["title": .text("Problems"), "style": .option("panel"), "badge": .number(3)])],
    render: { args, context in
      let document = args.option("style") == "document"
      return DockTab(
        args.string("title"), selected: args.bool("selected"), style: document ? .document : .panel,
        icon: document ? .document : nil, iconColor: .hue(.orange), isEdited: args.bool("isEdited"), badge: Int(args.number("badge")),
        onSelect: context.action("select"), onClose: context.action("close")
      )
    },
    snippet: { args in "panel.setEdited(\(args.bool("isEdited")))\npanel.setBadge(\(Int(args.number("badge"))))" }
  )

  static let floatingPanel = ComponentStories(
    .docking, "FloatingPanel", summary: "A card floating over docked content: floating panel glass, radius 7, the float shadow; a grip strip when it holds several panels.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [ArgType("grip", .bool, .bool(true), "The grip strip on top.")],
    stories: [Story("With grip"), Story("Single", ["grip": .bool(false)])],
    render: { args, _ in
      ZStack {
        Image("wallpaper", bundle: .module).resizable().scaledToFill().frame(width: 360, height: 220).clipped()
        FloatingPanel(grip: args.bool("grip")) {
          DockTabBar(tabs: [.init("Inspector"), .init("Notes")])
          Text("Floating over the workspace.").foregroundColor(.secondaryLabel).padding(12)
        }
        .frame(width: 240, height: 140)
      }
      .cornerRadius(8)
    },
    snippet: { args in "FloatingPanel(grip: \(args.bool("grip"))) {\n  content\n}" }
  )

  static let dropMarkers = ComponentStories(
    .docking, "DropMarkers", summary: "Where a dragged panel can dock: five markers, the hovered one on the accent.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [ArgType("hovered", .options(["none"] + DockZone.allCases.map(\.rawValue)), .option("right"), "The zone under the pointer.")],
    stories: [Story("Right"), Story("None", ["hovered": .option("none")])],
    render: { args, _ in DropMarkers(hovered: DockZone(rawValue: args.option("hovered"))) },
    snippet: { args in "DropMarkers(hovered: \(args.option("hovered") == "none" ? "nil" : "." + args.option("hovered")))" }
  )

  static let dropPreview = ComponentStories(
    .docking, "DropPreview", summary: "Where the dragged panels would go: an accent tint with a 2 pt edge.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [],
    stories: [Story("Right half")],
    render: { _, _ in
      HStack(spacing: 0) {
        Text("Editor").foregroundColor(.secondaryLabel).frame(width: 180, height: 140)
        DropPreview().frame(width: 180, height: 140)
      }
      .background(.contentBackground)
      .border(.separator, width: 0.5)
    },
    snippet: { _ in "DropPreview()" }
  )

  static let dockGap = ComponentStories(
    .docking, "DockGap", summary: "The 1 pt line between two docked panes.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [ArgType("vertical", .bool, .bool(true), "Between panes side by side, or one over the other.")],
    stories: [Story("Between panes")],
    render: { args, _ in
      let pane = { (title: String) -> UIElement in
        Text(title).foregroundColor(.secondaryLabel).frame(width: 140, height: 90).background(.contentBackground)
      }
      if args.bool("vertical") {
        return HStack(spacing: 0) { pane("Outline"); DockGap(vertical: true).frame(height: 90); pane("Editor") }
      }
      return VStack(spacing: 0) { pane("Editor"); DockGap(vertical: false).frame(width: 140); pane("Console") }
    },
    snippet: { args in "DockGap(vertical: \(args.bool("vertical")))" }
  )

  static let dockArea = ComponentStories(
    .docking, "DockArea", summary: "Panels that dock, split, tab and float: drag a tab to see the markers.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockArea.swift",
    args: [],
    stories: [Story("Workspace", layout: .fullscreen)],
    render: { _, _ in DockArea(StoryDockSample.space, host: "main").frame(height: 380) },
    snippet: { _ in "DockSpace(name: \"workspace\", kinds: [DockPanelKind(\"notes\", title: \"Notes\") { _ in Notes() }]) { … }\nDockArea(space, host: \"main\")" }
  )
}

extension DockingStories {
  static let dockRail = ComponentStories(
    .docking, "DockRail",
    summary: "A tab group as an icon rail: a 40 pt column of tiles, the shown panel beside it; click the shown tile to collapse to the column.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockRail.swift",
    args: [ArgType("collapsed", .bool, .bool(false), "The rail group folded to its column.")],
    stories: [Story("Open"), Story("Collapsed", ["collapsed": .bool(true)])],
    render: { args, _ in
      StoryDockRailSample.space.setCollapsed(args.bool("collapsed"), group: StoryDockRailSample.railGroup)
      return DockArea(StoryDockRailSample.space, host: "main").frame(height: 260)
    },
    snippet: { _ in "DockPanelKind(\"outliner\", title: \"Outliner\", tabStyle: .rail, tabIcon: { _ in (.layers, .secondaryLabel) }) { _ in … }\nspace.setCollapsed(true, group: group)" }
  )
}

/// A rail group of three panels beside a pill group, for the DockRail story: not saved.
enum StoryDockRailSample {
  static let railGroup = "story.rail"

  nonisolated(unsafe) static let space = DockSpace(
    name: "storybook.rail",
    kinds: [
      DockPanelKind("outliner", title: "Outliner", tabStyle: .rail, tabIcon: { _ in (.layers, .secondaryLabel) }) { _ in
        VStack(alignment: .leading, spacing: 0) {
          Text("Outliner").font(.system(size: 12, weight: .semibold)).padding(Inset(vertical: 8, horizontal: 12))
          ListRow("Cube", content: { KindBadge("C", color: KindBadge.color(forLetter: "C")) })
          ListRow("Sphere", content: { KindBadge("S", color: KindBadge.color(forLetter: "S")) })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      },
      DockPanelKind("inspector", title: "Inspector", tabStyle: .rail, tabIcon: { _ in (.inspector, .secondaryLabel) }) { _ in
        Text("Inspector").font(.system(size: 12, weight: .semibold)).padding(12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      },
      DockPanelKind("lights", title: "Lights", tabStyle: .rail, tabIcon: { _ in (.sun, .secondaryLabel) }) { _ in
        Text("Lights").font(.system(size: 12, weight: .semibold)).padding(12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      },
      DockPanelKind("console", title: "Console") { _ in
        Text("Build complete!").font(.system(size: 12, design: .monospaced)).foregroundColor(.secondaryLabel).padding(12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      },
    ],
    persists: false
  ) {
    var layout = DockLayout()
    let outliner = layout.addPanel(kind: "outliner", title: "Outliner")
    let inspector = layout.addPanel(kind: "inspector", title: "Inspector")
    let lights = layout.addPanel(kind: "lights", title: "Lights")
    let console = layout.addPanel(kind: "console", title: "Console")
    layout.hosts = [
      DockHost(id: "main", root: .row([
        .tabs(DockTabs(id: railGroup, panels: [outliner, inspector, lights], selected: outliner)),
        .group([console]),
      ], fractions: [0.5, 0.5])),
    ]
    return layout
  }
}

/// A small workspace for the DockArea story: its layout is its own, not saved.
enum StoryDockSample {
  nonisolated(unsafe) static let space = DockSpace(
    name: "storybook.sample",
    kinds: [
      DockPanelKind("outline", title: "Outline", background: .sidebarTint) { _ in
        VStack(alignment: .leading, spacing: 0) {
          ListRow("Greeter", content: { KindBadge("S", color: KindBadge.color(forLetter: "S")) })
          ListRow("name", indent: 14, content: { KindBadge("P", color: KindBadge.color(forLetter: "P")) })
        }
        .padding(Inset(vertical: 6))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      },
      DockPanelKind("file", title: "File", tabStyle: .document, tabIcon: { _ in (.document, .hue(.orange)) }) { _ in
        Text("struct Greeter { … }").font(.system(size: 12.5, design: .monospaced)).padding(12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      },
      DockPanelKind("console", title: "Console") { _ in
        Text("Build complete!").font(.system(size: 12, design: .monospaced)).foregroundColor(.secondaryLabel).padding(12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      },
    ],
    persists: false
  ) {
    var layout = DockLayout()
    let outline = layout.addPanel(kind: "outline", title: "Outline")
    let greeter = layout.addPanel(kind: "file", title: "Greeter.swift")
    let main = layout.addPanel(kind: "file", title: "main.swift")
    let console = layout.addPanel(kind: "console", title: "Console")
    layout.hosts = [
      DockHost(id: "main", root: .row([
        .group([outline]),
        .column([.group([greeter, main]), .group([console])], fractions: [0.65, 0.35]),
      ], fractions: [0.3, 0.7])),
    ]
    return layout
  }
}

enum WindowStories {
  static let all: [ComponentStories] = [trafficLights, titleBar, window, nativeView]

  static let trafficLights = ComponentStories(
    .window, "TrafficLights", summary: "Close, minimise and zoom: 12 pt dots 20 apart, glyphs on hover, grey when the window is not key.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [
      ArgType("inactive", .bool, .bool(false), "Grey, in a window that is not key."),
      ArgType("glyphs", .bool, .bool(false), "Show the glyphs, as on hover."),
    ],
    stories: [Story("Active"), Story("Hover", ["glyphs": .bool(true)]), Story("Inactive", ["inactive": .bool(true)])],
    render: { args, context in
      TrafficLights(inactive: args.bool("inactive"), onClose: context.action("close"), onMinimize: context.action("minimize"), onZoom: context.action("zoom"))
        .showsGlyphs(args.bool("glyphs"))
    },
    snippet: { args in "TrafficLights(inactive: \(args.bool("inactive")), onClose: { … }, onMinimize: { … }, onZoom: { … })" }
  )

  static let titleBar = ComponentStories(
    .window, "TitleBar", summary: "A floating panel's or a dock window's own bar: 28 tall, the lights and a centred title.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Docking/DockChrome.swift",
    args: [ArgType("title", .text, .text("Notes"), "Its title.")],
    stories: [Story("Default", layout: .padded)],
    render: { args, _ in TitleBar(args.string("title")).frame(width: 420) },
    snippet: { args in "TitleBar(\(swiftString(args.string("title"))))" }
  )

  static let window = ComponentStories(
    .window, "Window", summary: "A window's frame as the canvas draws it: a sidebar under the traffic lights, a unified toolbar, and the content. The real one is an NSWindow with chrome: .translucent.",
    source: "Sources/MetalGraphicsCore/Window/AppScene.swift",
    args: [ArgType("title", .text, .text("Editor"), "The toolbar's title.")],
    stories: [Story("Translucent", layout: .padded)],
    render: { args, context in
      HStack(alignment: .top, spacing: 0) {
        Sidebar {
          // The title bar's row, where the traffic lights sit.
          Spacer().frame(height: TitleBarInsets.standard.top)
          SidebarLink("Sources", icon: .folder, selected: true)
          SidebarLink("Greeter.swift", icon: .document)
          SidebarLink("main.swift", icon: .document)
        }
        .frame(height: 300)
        .overlay(alignment: .topLeading) { TrafficLights().padding(Inset(left: 12, top: 18)) }
        VStack(spacing: 0) {
          // In the window's title bar row it is 52 tall, past the traffic lights; here, in a page, 38.
          WindowToolbar {
            HStack(spacing: 8) {
              Text(args.string("title")).font(Theme.current.typography.headline)
              Spacer()
              Button("Run", action: context.action("run")).buttonStyle(.bordered)
            }
          }
          Text("Content").foregroundColor(.secondaryLabel).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 420, height: 300)
        .background(.contentBackground)
      }
      .clipShape(.rect(cornerRadius: 10))
      .border(.separator, width: 0.5, in: .rect(cornerRadius: 10))
    },
    snippet: { args in
      "RetainedScene(\"Editor\", id: \"main\", chrome: .translucent) { scene in Root(scene: scene) }\n"
        + "// At the top of Root's body:\nWindowToolbar {\n  HStack(spacing: 8) {\n    Text(\(swiftString(args.string("title")))).font(Theme.current.typography.headline)\n    Spacer()\n    Button(\"Run\") { run() }.buttonStyle(.bordered)\n  }\n}"
    }
  )

  static let nativeView = ComponentStories(
    .window, "NativeView", summary: "An AppKit view in the tree (a web view, a PDF, a terminal): laid out like an element, cut to the clip around it, faded with it, hidden when not drawn. It draws above the tree, and a scroll over it is the view's.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Renderable/NativeView.swift",
    args: [
      ArgType("scrolled", .bool, .bool(false), "Inside a scroll view, between rows: scroll it past the edge to see the view cut."),
      ArgType("opacity", .number(0 ... 1, step: 0.1), .number(1), "The opacity above it: the view fades with the tree."),
    ],
    stories: [
      Story("Default", layout: .centered),
      Story("In a scroll view", layout: .centered, ["scrolled": .bool(true)]),
      Story("Faded", layout: .centered, ["opacity": .number(0.5)]),
    ],
    render: { args, _ in
      // Outlined: a headless frame (a golden) draws the place, not the AppKit view.
      let view = NativeView(NativeStoryViews.calendar).frame(width: 260, height: 160)
        .border(.separator, width: 0.5).opacity(Float(args.number("opacity")))
      guard args.bool("scrolled") else { return view }
      return ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 8) {
          Text("Row 1")
          Text("Row 2")
          Text("Row 3")
          view
          Text("Row 4")
          Text("Row 5")
          Text("Row 6")
        }
        .padding(Inset(all: 8))
      }
      .frame(width: 300, height: 200)
      .border(.separator, width: 0.5)
    },
    snippet: { args in
      "let host = NativeViewHost(label: \"Calendar\") { NSDatePicker() }\nNativeView(host).frame(width: 260, height: 160)" + (args.number("opacity") < 1 ? ".opacity(\(args.number("opacity")))" : "")
    }
  )
}

/// The AppKit view the NativeView stories show: one host for the Storybook's life, its view made
/// on the main thread the first time a story shows it.
enum NativeStoryViews {
  static let calendar = NativeViewHost(label: "Calendar", idealSize: CGSize(width: 260, height: 160)) {
    let picker = NSDatePicker()
    picker.datePickerStyle = .clockAndCalendar
    picker.datePickerElements = .yearMonthDay
    picker.dateValue = Date(timeIntervalSinceReferenceDate: 788_918_400)  // 1 January 2026
    return picker
  }
}

enum EditorStories {
  static let all: [ComponentStories] = [codeEditor, findBar, completionList, statusBar, nodeCard, nodeGraph]

  static let sampleCode = """
  struct Greeter {
    var name: String

    var greeting: String { "Hello, \\(name)!" }
  }

  let greeting = Greeter(name: "World").greeting
  print(greeting)
  """

  static let codeEditor = ComponentStories(
    .editor, "CodeEditor", web: "CodeEditor", summary: "TextEditor: styled, editable code with line numbers, the current line, brackets and search matches, in the theme's editor colours.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/TextEditor/View/TextEditor.swift",
    args: [
      ArgType("lineNumbers", .bool, .bool(true), "The gutter's numbers."),
      ArgType("search", .text, .text("greeting"), "Matches highlighted."),
      ArgType("editable", .bool, .bool(true), "Whether it takes typing."),
    ],
    stories: [Story("Swift", layout: .padded)],
    render: { args, _ in
      TextEditor(document: TextDocument(EditorStories.sampleCode))
        .styler(SwiftStyler())
        .lineNumbers(args.bool("lineNumbers"))
        .bracketMatching(true)
        .searchQuery(args.string("search"))
        .editable(args.bool("editable"))
        .frame(width: 560, height: 200)
        .border(.separator, width: 0.5, in: .rect(cornerRadius: 6))
    },
    snippet: { args in
      "TextEditor(document: document)\n  .styler(SwiftStyler())\n  .lineNumbers(\(args.bool("lineNumbers")))\n  .searchQuery(\(swiftString(args.string("search"))))"
    }
  )

  /// The sockets of the story's cards, as a graph editor would wire them.
  private static let checkpoint = NodeCardContent(
    title: "Load Checkpoint", hue: .purple,
    outputs: [NodeSocket("model", hue: .purple), NodeSocket("clip", hue: .purple), NodeSocket("vae", hue: .purple)],
    widgets: [NodeWidget("checkpoint", "sdxl_base_1.0")], width: 220)
  private static let encode = NodeCardContent(
    title: "CLIP Text Encode", hue: .orange,
    inputs: [NodeSocket("clip", hue: .purple), NodeSocket("text", hue: .mint, linked: false)],
    outputs: [NodeSocket("cond", hue: .orange)], status: "14.2s · cached", width: 220)
  private static func sampler(selected: Bool) -> NodeCardContent {
    NodeCardContent(
      title: "KSampler", hue: .indigo,
      inputs: [
        NodeSocket("model", hue: .purple), NodeSocket("positive", hue: .orange),
        NodeSocket("negative", hue: .orange, linked: false), NodeSocket("latent", hue: .pink, linked: false),
      ],
      outputs: [NodeSocket("latent", hue: .pink)],
      widgets: [NodeWidget("seed", "4821"), NodeWidget("steps", "20"), NodeWidget("cfg", "7.0"), NodeWidget("sampler", "euler")],
      isSelected: selected)
  }
  private static let samplerOrigin = float2(290, 20)
  private static let encodeOrigin = float2(0, 160)

  static let nodeCard = ComponentStories(
    .editor, "NodeCard", summary: "A node of a graph editor: a header with the category hue's tile, title and status, a row per socket pair (filled dot when linked, a ring when not), and widget rows. Wires are horizontal-tangent cubics in the socket's hue.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Graph/NodeCard.swift",
    args: [
      ArgType("selected", .bool, .bool(true), "Rings the sampler in the accent, under the float shadow."),
      ArgType("state", .options(["none", "queued", "running", "cached", "done", "failed"]), .option("none"), "The sampler's run state: its ring and header badge."),
      ArgType("collapsed", .bool, .bool(false), "The sampler collapsed to its header, one dot at each end."),
    ],
    stories: [
      Story("Graph", layout: .padded),
      Story("Running", layout: .padded, ["state": .option("running"), "selected": .bool(false)]),
      Story("Failed", layout: .padded, ["state": .option("failed"), "selected": .bool(false)]),
      Story("Collapsed", layout: .padded, ["collapsed": .bool(true)]),
    ],
    render: { args, _ in
      var sampler = EditorStories.sampler(selected: args.bool("selected"))
      sampler.isCollapsed = args.bool("collapsed")
      sampler.state = switch args.option("state") {
      case "queued": .queued
      case "running": .running(step: 12, total: 20)
      case "cached": .cached
      case "done": .done(seconds: 4.2)
      case "failed": .failed("Out of memory")
      default: nil
      }
      if sampler.state != nil { sampler.status = nil }
      let wires = NodeWires([
        (EditorStories.checkpoint.outputs[0].hue, NodeCardMetrics.outputSocket(0, of: EditorStories.checkpoint),
         EditorStories.samplerOrigin + NodeCardMetrics.inputSocket(0, of: sampler)),
        (EditorStories.encode.outputs[0].hue, EditorStories.encodeOrigin + NodeCardMetrics.outputSocket(0, of: EditorStories.encode),
         EditorStories.samplerOrigin + NodeCardMetrics.inputSocket(1, of: sampler)),
      ], size: float2(540, 260))
      let canvas = ZStack(alignment: .topLeading) {
        wires
        NodeCard(EditorStories.checkpoint)
        NodeCard(EditorStories.encode).padding(Inset(left: EditorStories.encodeOrigin.x, top: EditorStories.encodeOrigin.y, right: 0, bottom: 0))
        NodeCard(sampler).padding(Inset(left: EditorStories.samplerOrigin.x, top: EditorStories.samplerOrigin.y, right: 0, bottom: 0))
      }
      return canvas.frame(width: 540, height: 260, alignment: .topLeading)
    },
    snippet: { args in
      "NodeCard(NodeCardContent(title: \"KSampler\", hue: .indigo, inputs: [NodeSocket(\"model\", hue: .purple)], isSelected: \(args.bool("selected"))))\n// a canvas of its own: NodeCardDrawing.draw(layout, at: origin, scale: zoom, in: renderer)"
    }
  )

  /// The design canvas's Workflow graph: a text-to-image workflow, its sockets typed so a wire
  /// joins only what fits.
  static let workflow: NodeGraphDocument = {
    let wallpaper = ImageManager.shared.texture(named: "wallpaper", bundle: .module)
    func socket(_ name: String, _ type: String, _ hue: ThemeHue) -> NodeSocket { NodeSocket(name, hue: hue, type: type) }
    let model = socket("model", "MODEL", .purple), clip = socket("clip", "CLIP", .yellow), vae = socket("vae", "VAE", .red)
    let cond = socket("conditioning", "CONDITIONING", .orange), latent = socket("latent", "LATENT", .pink)
    let image = socket("image", "IMAGE", .blue)
    func named(_ s: NodeSocket, _ name: String) -> NodeSocket { var s = s; s.name = name; return s }
    let nodes = [
      NodeGraphNode("ckpt", at: SIMD2(0, 120), NodeCardContent(
        title: "Load Checkpoint", hue: .purple, outputs: [model, clip, vae],
        widgets: [NodeWidget("checkpoint", "sdxl_base_1.0")], width: 220, state: .cached)),
      NodeGraphNode("positive", at: SIMD2(300, 0), NodeCardContent(
        title: "Prompt", hue: .orange, inputs: [clip], outputs: [cond],
        widgets: [NodeWidget("text", "a lighthouse at dusk")], width: 220)),
      NodeGraphNode("negative", at: SIMD2(300, 110), NodeCardContent(
        title: "Negative Prompt", hue: .orange, inputs: [clip], outputs: [cond],
        widgets: [NodeWidget("text", "blurry")], width: 220, isCollapsed: true)),
      NodeGraphNode("latent", at: SIMD2(300, 220), NodeCardContent(
        title: "Empty Latent", hue: .pink, outputs: [latent],
        widgets: [NodeWidget("width", "1024"), NodeWidget("height", "1024")], width: 220)),
      NodeGraphNode("sampler", at: SIMD2(580, 40), NodeCardContent(
        title: "KSampler", hue: .indigo,
        inputs: [model, named(cond, "positive"), named(cond, "negative"), named(latent, "latent_image")],
        outputs: [latent], widgets: [NodeWidget("seed", "4821"), NodeWidget("steps", "20"), NodeWidget("cfg", "7.0")],
        width: 220, state: .running(step: 12, total: 20),
        // The step image so far, hanging under the card while it samples.
        preview: NodeCardPreview(wallpaper, height: 90, placement: .below))),
      NodeGraphNode("decode", at: SIMD2(860, 40), NodeCardContent(
        title: "VAE Decode", hue: .blue, inputs: [named(latent, "samples"), vae], outputs: [image], width: 220,
        state: .done(seconds: 1.2))),
      NodeGraphNode("save", at: SIMD2(1140, 60), NodeCardContent(
        title: "Save Image", hue: .blue, inputs: [named(image, "images")],
        widgets: [NodeWidget("prefix", "lighthouse")], width: 220, preview: NodeCardPreview(wallpaper, height: 120))),
      // Fed from the right: its wire runs backwards, round the cards.
      NodeGraphNode("upscale", at: SIMD2(860, 200), NodeCardContent(
        title: "Upscale", hue: .teal, inputs: [image], outputs: [image], widgets: [NodeWidget("scale", "2×")], width: 220,
        state: .failed("Out of memory"))),
      // Bends the VAE's long wire under the sampler.
      NodeGraphNode("reroute1", at: SIMD2(760, 360), .reroute("Reroute 1", hue: .red, type: "VAE")),
    ]
    let links = [
      NodeGraphLink(from: "ckpt", 1, to: "positive", 0), NodeGraphLink(from: "ckpt", 1, to: "negative", 0),
      NodeGraphLink(from: "ckpt", 0, to: "sampler", 0), NodeGraphLink(from: "positive", 0, to: "sampler", 1),
      NodeGraphLink(from: "negative", 0, to: "sampler", 2), NodeGraphLink(from: "latent", 0, to: "sampler", 3),
      NodeGraphLink(from: "sampler", 0, to: "decode", 0), NodeGraphLink(from: "ckpt", 2, to: "reroute1", 0),
      NodeGraphLink(from: "reroute1", 0, to: "decode", 1),
      NodeGraphLink(from: "decode", 0, to: "save", 0), NodeGraphLink(from: "decode", 0, to: "upscale", 0),
    ]
    // The output stage in a group: its title moves the three cards together.
    let output = NodeGraphGeometry.groupFrame(around: ["decode", "save", "upscale"], in: nodes)!
    let groups = [NodeGraphGroup("output", title: "Output", at: output.position, size: output.size, hue: .green)]
    return NodeGraphDocument(nodes: nodes, links: links, groups: groups)
  }()

  /// Cards edited in place: fields, a menu, a toggle, a prompt's preview, and a note.
  static let editing: NodeGraphDocument = {
    func socket(_ name: String, _ type: String, _ hue: ThemeHue) -> NodeSocket { NodeSocket(name, hue: hue, type: type) }
    let model = socket("model", "MODEL", .purple), clip = socket("clip", "CLIP", .yellow)
    let cond = socket("conditioning", "CONDITIONING", .orange), latent = socket("latent", "LATENT", .pink)
    func named(_ s: NodeSocket, _ name: String) -> NodeSocket { var s = s; s.name = name; return s }
    let nodes = [
      NodeGraphNode("ckpt", at: SIMD2(0, 80), NodeCardContent(
        title: "Load Checkpoint", hue: .purple, outputs: [model, clip],
        widgets: [NodeWidget("checkpoint", "sdxl_base_1.0", control: .menu(["sdxl_base_1.0", "flux_dev", "sd_1.5"]))],
        width: 220)),
      NodeGraphNode("prompt", at: SIMD2(280, 0), NodeCardContent(
        title: "Prompt", hue: .orange, inputs: [clip], outputs: [cond],
        widgets: [NodeWidget("text", "a lighthouse at dusk, waves breaking on the rocks, long exposure", lines: 3)],
        width: 220)),
      NodeGraphNode("sampler", at: SIMD2(560, 20), NodeCardContent(
        title: "KSampler", hue: .indigo, inputs: [model, named(cond, "positive"), named(latent, "latent_image")],
        outputs: [latent],
        widgets: [
          NodeWidget("seed", "4821", control: .field), NodeWidget("steps", "20", control: .field),
          NodeWidget("sampler", "euler", control: .menu(["euler", "euler_ancestral", "dpmpp_2m"])),
          NodeWidget("tiled", "false", control: .toggle(false)),
        ],
        width: 220)),
      NodeGraphNode("note", at: SIMD2(280, 170), .note(text: "Seed 4821 gives the lighthouse its beam: keep it when the prompt changes.")),
    ]
    let links = [
      NodeGraphLink(from: "ckpt", 1, to: "prompt", 0), NodeGraphLink(from: "ckpt", 0, to: "sampler", 0),
      NodeGraphLink(from: "prompt", 0, to: "sampler", 1),
    ]
    return NodeGraphDocument(nodes: nodes, links: links)
  }()

  static let nodeGraph = ComponentStories(
    .editor, "NodeGraph", summary: "A node graph editor's canvas: node cards and the wires between them over a dot grid, in groups, with Reroutes, collapsed cards, run states, previews and a minimap. Drag the canvas or scroll to pan, ⌘-scroll or pinch to zoom, click or ⇧-drag to select, drag cards to move them, drag from a socket to wire it, ⌥-click a wire for a Reroute, click a chevron to collapse a card, drag a group's title to move it with its cards, ⌘G to group the selection, click the minimap to go there, click a card's field, menu or toggle to edit it in place, double-click a note to edit its words, right-click for a menu of what is under the pointer. Controlled: every change is an edit the app applies.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Graph/NodeGraph.swift",
    args: [
      ArgType("zoom", .number(0.2 ... 2.5, step: 0.05), .number(0.7), "The viewport's zoom: a binding the pointer writes."),
      ArgType("selected", .text, .text("sampler"), "The selected nodes' ids, by commas: a binding."),
      ArgType("snap", .bool, .bool(true), "A dragged card snaps to the 20-point grid."),
      ArgType("wireStyle", .options(["curved", "rightAngle", "straight"]), .option("curved"), "How wires are drawn: AIStudio's three styles."),
      ArgType("minimap", .bool, .bool(true), "The overview in the bottom-right corner."),
      ArgType("cards", .options(["workflow", "editing"]), .option("workflow"), "The workflow, or cards edited in place: a click on a field, a menu or a toggle edits it; a double click on a note edits its words."),
      ArgType("modelWires", .bool, .bool(true), "MODEL wires drawn; off, only while a card they join is selected."),
    ],
    stories: [
      Story("Workflow", layout: .padded),
      Story("Right-angle wires", layout: .padded, ["wireStyle": .option("rightAngle")]),
      Story("Straight wires", layout: .padded, ["wireStyle": .option("straight"), "selected": .text("")]),
      Story("Zoomed out", layout: .padded, ["zoom": .number(0.4), "selected": .text("")]),
      Story("Nothing selected", layout: .padded, ["selected": .text("")]),
      Story("No minimap", layout: .padded, ["minimap": .bool(false)]),
      Story("Editing in place", layout: .padded, ["cards": .option("editing"), "selected": .text(""), "zoom": .number(1), "minimap": .bool(false)]),
      Story("Model wires hidden", layout: .padded, ["cards": .option("editing"), "selected": .text(""), "zoom": .number(1), "minimap": .bool(false), "modelWires": .bool(false)]),
    ],
    render: { args, context in
      let selected = Set(args.string("selected").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
      var document = args.option("cards") == "editing" ? EditorStories.editing : EditorStories.workflow
      let graph = NodeGraph(
        "Workflow", nodes: document.nodes, links: document.links, groups: document.groups,
        selection: NodeGraphSelection(nodes: selected.filter { id in document.nodes.contains { $0.id == id } }),
        viewport: NodeGraphViewport(offset: SIMD2(24, 24), zoom: Float(args.number("zoom"))),
        wireStyle: NodeWireStyle(rawValue: args.option("wireStyle")) ?? .curved, minimap: args.bool("minimap"),
        hiddenWireTypes: args.bool("modelWires") ? [] : ["MODEL"]
      )
      graph.snapsToGrid = args.bool("snap")
      // A right click's menu, for what it is on.
      graph.menu = { [unowned graph] target, point in
        switch target {
        case .canvas:
          return [MenuItem("Frame All") { graph.frame(nil) }, MenuItem("Select All") { graph.selectAll() }]
        case .node:
          return [
            MenuItem("Collapse") { graph.toggleCollapseSelection() }, MenuSeparator(),
            MenuItem("Delete", role: .destructive) { graph.deleteSelection() },
          ]
        case .link(let link):
          return [
            MenuItem("Insert Reroute") { graph.insertReroute(into: link, at: point) },
            MenuItem("Delete Wire", role: .destructive) { graph.disconnect(link) },
          ]
        case .group:
          return [MenuItem("Delete Group", role: .destructive) { graph.deleteSelection() }]
        }
      }
      let log = context.action("edit", String.self)
      graph.onEdit = { [unowned graph] edit in
        log("\(edit)")
        guard document.apply(edit), let ui = graph.context else { return }
        graph.setNodes(document.nodes, ui)
        graph.setLinks(document.links, ui)
        graph.setGroups(document.groups, ui)
      }
      graph.onSelectionChange = { selection in
        context.write("selected", .text(selection.nodes.sorted().joined(separator: ", ")))
      }
      graph.onViewportChange = { viewport in
        context.write("zoom", .number((Double(viewport.zoom) * 100).rounded() / 100))
      }
      return graph.frame(width: 1000, height: 360).border(.separator, width: 0.5)
    },
    snippet: { args in
      "NodeGraph(\"Workflow\", nodes: document.nodes, links: document.links, groups: document.groups,\n          selection: $selection, viewport: $viewport, wireStyle: .\(args.option("wireStyle")),\n          minimap: \(args.bool("minimap")), hiddenWireTypes: \(args.bool("modelWires") ? "[]" : "[\"MODEL\"]"),\n          onEdit: { edit in document.apply(edit) }, menu: self.menuItems)"
    }
  )

  static let findBar = ComponentStories(
    .editor, "FindBar", summary: "An editor's find and replace bar: query, count, ‹ ›, Aa / Word / .*, the replacement with Replace and All, and Done.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/TextEditor/Chrome/FindBar.swift",
    args: [
      ArgType("query", .text, .text("blurRadius"), "What it finds: a binding."),
      ArgType("replacement", .text, .text("radius"), "What it replaces with: a binding."),
      ArgType("count", .text, .text("4 of 8"), "The match count."),
      ArgType("caseSensitive", .bool, .bool(true), "Aa."),
      ArgType("wholeWord", .bool, .bool(false), "Word."),
      ArgType("regex", .bool, .bool(false), ".*"),
      ArgType("showReplace", .bool, .bool(true), "The replace half."),
    ],
    stories: [
      Story("Find and replace", layout: .padded, play: [
        .click("Word"), .expectArg("wholeWord", .bool(true)),
        .click("All"), .expectAction("replace all"),
        .click("Done"), .expectAction("done"),
      ]),
      Story("No results", layout: .padded, ["query": .text("glass\\w+Tint"), "count": .text("No results"), "regex": .bool(true), "caseSensitive": .bool(false), "showReplace": .bool(false)]),
    ],
    render: { args, context in
      FindBar(
        query: context.text("query"), replacement: context.text("replacement"), count: args.string("count"),
        caseSensitive: context.bool("caseSensitive"), wholeWord: context.bool("wholeWord"), regex: context.bool("regex"),
        showReplace: args.bool("showReplace"),
        onNext: context.action("next"), onPrevious: context.action("previous"), onReplace: context.action("replace"),
        onReplaceAll: context.action("replace all"), onDone: context.action("done")
      )
      .frame(width: 920)
    },
    snippet: { args in
      "FindBar(\n  query: $query, replacement: $replacement, count: \(swiftString(args.string("count"))),\n  caseSensitive: $caseSensitive, wholeWord: $wholeWord, regex: $regex,\n  showReplace: \(args.bool("showReplace")),\n  onNext: { findNext() }, onDone: { closeFind() }\n)"
    }
  )

  static let completionList = ComponentStories(
    .editor, "CompletionList", summary: "The completion popup on menu glass: a row per candidate with its kind, name and type, and the selected one's detail.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/TextEditor/Chrome/CompletionList.swift",
    args: [
      ArgType("items", .lines, .text("M print(_:) Void, M precondition(_:) Void, K private, P count Int, S Greeter"), "Candidates: badge, name and type, by commas."),
      ArgType("selected", .number(0 ... 9, step: 1), .number(0), "Which row is selected."),
      ArgType("footer", .text, .text("func print(_ items: Any...)"), "The line under the rows."),
    ],
    stories: [Story("Candidates")],
    render: { args, context in
      let selected = Int(args.number("selected"))
      let items = args.lines("items").enumerated().map { index, line -> CompletionItem in
        let parts = line.split(separator: " ").map(String.init)
        return CompletionItem(
          id: "\(index)\(index == selected ? "*" : "")", label: parts.count > 1 ? parts[1] : line,
          detail: parts.count > 2 ? parts[2...].joined(separator: " ") : "", badge: parts.first ?? "K",
          isSelected: index == selected, index: index
        )
      }
      return CompletionList(items: items, footer: args.string("footer"), onPick: context.action("picked", Int.self))
    },
    snippet: { args in "CompletionList(items: items, footer: \(swiftString(args.string("footer")))) { index in accept(index) }" }
  )

  static let statusBar = ComponentStories(
    .editor, "StatusBar", summary: "The line under an editor: the caret's place, a problem, and the file.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/TextEditor/Chrome/StatusBar.swift",
    args: [
      ArgType("position", .text, .text("Ln 4, Col 36"), "Where the caret is."),
      ArgType("problem", .text, .text(""), "What went wrong, in red."),
      ArgType("file", .text, .text("Greeter.swift"), "The file's name."),
    ],
    stories: [Story("Default", layout: .padded), Story("Problem", layout: .padded, ["problem": .text("The file changed on disk.")])],
    render: { args, _ in
      StatusBar(position: args.string("position"), problem: args.string("problem"), file: args.string("file")).frame(width: 560)
    },
    snippet: { args in
      "StatusBar(position: \(swiftString(args.string("position"))), problem: \(swiftString(args.string("problem"))), file: \(swiftString(args.string("file"))))"
    }
  )
}


/// The wires between the Node Card story's cards, drawn behind them with `NodeCardDrawing`.
private final class NodeWires : UIRenderableElement {
  private let wires: [(hue: ThemeHue, from: float2, to: float2)]
  private let fixedSize: float2
  private var position: float2 = .zero

  init(_ wires: [(ThemeHue, float2, float2)], size: float2) {
    self.wires = wires.map { (hue: $0.0, from: $0.1, to: $0.2) }
    self.fixedSize = size
    super.init()
  }

  override func mount(_ context: UIContext) { context.registerRenderableView(self) }
  override func unmount(_ context: UIContext) { context.unregisterRenderableView(self) }
  override func sizeThatFits(_ proposal: ProposedSize) -> float2 { self.fixedSize }
  override func calcSize(_ proposal: ProposedSize) -> float2 { self.fixedSize }
  override func calcPosition(_ position: float2) { self.position = position }
  override func getSize() -> float2 { self.fixedSize }

  override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let origin = effect.apply(to: self.position) - renderer.size * 0.5
    for wire in self.wires {
      NodeCardDrawing.drawWire(
        from: origin + wire.from * effect.scale, to: origin + wire.to * effect.scale, hue: wire.hue, scale: effect.scale,
        opacity: effect.opacity, in: renderer)
    }
  }
}
