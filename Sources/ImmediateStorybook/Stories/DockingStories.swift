import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The docking group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI.
enum DockingStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .docking, "DockTabBar",
      summary: "A dock group's tabs on their bar: panel style (30, pills 22) or document style (40, pills 28, a hairline).",
      source: "Sources/ImmediateUI/Widgets/DockChrome.swift",
      args: DockTabBarStory.args, stories: DockTabBarStory.stories, render: DockTabBarStory.render, snippet: DockTabBarStory.snippet
    )
    builder.component(
      .docking, "DockTab", summary: "One tab: an icon, the title, an unsaved dot or a count, and a cross on hover.",
      source: "Sources/ImmediateUI/Widgets/DockChrome.swift",
      args: DockTabStory.args, stories: DockTabStory.stories, render: DockTabStory.render, snippet: DockTabStory.snippet
    )
    builder.component(
      .docking, "FloatingPanel",
      summary: "A card floating over docked content: floating panel glass, radius 7, the float shadow; a grip strip when it holds several panels.",
      source: "Sources/ImmediateUI/Widgets/DockChrome.swift",
      args: FloatingPanelStory.args, stories: FloatingPanelStory.stories, render: FloatingPanelStory.render,
      snippet: FloatingPanelStory.snippet
    )
    builder.component(
      .docking, "DropMarkers", summary: "Where a dragged panel can dock: five markers, the hovered one on the accent.",
      source: "Sources/ImmediateUI/Widgets/DockChrome.swift",
      args: DropMarkersStory.args, stories: DropMarkersStory.stories, render: DropMarkersStory.render, snippet: DropMarkersStory.snippet
    )
    builder.component(
      .docking, "DropPreview", summary: "Where the dragged panels would go: an accent tint with a 2 pt edge.",
      source: "Sources/ImmediateUI/Widgets/DockChrome.swift",
      args: DropPreviewStory.args, stories: DropPreviewStory.stories, render: DropPreviewStory.render, snippet: DropPreviewStory.snippet
    )
    builder.component(
      .docking, "DockGap", summary: "The 1 pt line between two docked panes.",
      source: "Sources/ImmediateUI/Widgets/Dock.swift",
      args: DockGapStory.args, stories: DockGapStory.stories, render: DockGapStory.render, snippet: DockGapStory.snippet
    )
    builder.component(
      .docking, "DockArea", summary: "Panels that dock, split, tab and float: drag a tab to see the markers.",
      source: "Sources/ImmediateUI/Widgets/Dock.swift",
      args: DockAreaStory.args, stories: DockAreaStory.stories, render: DockAreaStory.render, snippet: DockAreaStory.snippet
    )
    builder.component(
      .docking, "DockRail",
      summary: "A tab group as an icon rail: a 40 pt column of tiles, the shown panel beside it; click the shown tile to collapse to the column.",
      source: "Sources/ImmediateUI/Widgets/DockChrome.swift",
      args: DockRailStory.args, stories: DockRailStory.stories, render: DockRailStory.render, snippet: DockRailStory.snippet
    )
  }
}

// MARK: - DockTabBar

enum DockTabBarStory {
  static let style = 0, selection = 1, edited = 2, onSidebar = 3

  static let args: [ArgSpec] = [
    .options("style", ["panel", "document"], "document", "Panel or document tabs."),
    .number("selection", 0 ... 2, step: 1, 0, "The shown tab: a binding."),
    .bool("edited", true, "The first document has unsaved changes."),
    .bool("onSidebar", false, "On the sidebar tint."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Documents", layout: .padded),
    StorySpec("Panels", layout: .padded, [("style", .option("panel")), ("selection", .number(1))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let document = args[option: style] == 1
    let edited = args[bool: Self.edited]
    let selected = Int(args[number: selection])
    let action = ui.dockTabBar(
      "tabs", count: 3, selection: selected, style: document ? .document : .panel, onSidebar: args[bool: onSidebar], .frame(width: 560)
    ) { i in
      if document {
        switch i {
        case 0: return .init("Greeter.swift", icon: .document, iconColor: .hue(.orange), isEdited: edited)
        case 1: return .init("main.swift", icon: .document, iconColor: .hue(.orange))
        default: return .init("README.md", icon: .document, iconColor: .hue(.blue))
        }
      }
      switch i {
      case 0: return .init("Outline")
      case 1: return .init("Problems", badge: 2)
      default: return .init("Console")
      }
    }
    switch action {
    case .select(let i): if i != selected { args[number: selection] = Double(i) }
    case .close(let i): env.action("close", "\(i)")
    case nil: break
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let style = args[option: style] == 1 ? "document" : "panel"
    out.write("if let action = ui.dockTabBar(\"tabs\", count: 3, selection: tab, style: .\(style)) { i in … } { … }")
  }
}

// MARK: - DockTab

enum DockTabStory {
  static let title = 0, selected = 1, style = 2, isEdited = 3, badge = 4

  static let args: [ArgSpec] = [
    .text("title", "Greeter.swift", "Its title."),
    .bool("selected", true, "The shown tab."),
    .options("style", ["panel", "document"], "document", "Its style."),
    .bool("isEdited", false, "An unsaved dot."),
    .number("badge", 0 ... 99, step: 1, 0, "A count."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Document"),
    StorySpec("Edited", [("isEdited", .bool(true))]),
    StorySpec("Count", [("title", .text("Problems")), ("style", .option("panel")), ("badge", .number(3))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let document = args[option: style] == 1
    let info = ImmediateContext.DockTabInfo(
      ImText(args[text: title]), icon: document ? .document : nil, iconColor: .hue(.orange), isEdited: args[bool: isEdited],
      badge: Int(args[number: badge]))
    switch ui.dockTab(info, selected: args[bool: selected], style: document ? .document : .panel) {
    case .select: env.action("select")
    case .close: env.action("close")
    case nil: break
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("layout.panels[id]?.isEdited = \(args[bool: isEdited])\nlayout.panels[id]?.badge = \(Int(args[number: badge]))")
  }
}

// MARK: - FloatingPanel

enum FloatingPanelStory {
  static let grip = 0

  static let args: [ArgSpec] = [.bool("grip", true, "The grip strip on top.")]

  static let stories: [StorySpec] = [StorySpec("With grip"), StorySpec("Single", [("grip", .bool(false))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.zstack(.frame(width: 360, height: 220).cornerRadius(8).clipped()) {
      ui.image("wallpaper", bundle: .module, mode: .fill, .frame(width: 360, height: 220))
      ui.floatingPanel(title: "Inspector", grip: args[bool: grip], .frame(width: 240, height: 140)) {
        _ = ui.dockTabBar("float", count: 2, selection: 0) { i in .init(i == 0 ? "Inspector" : "Notes") }
        ui.text("Floating over the workspace.", color: .secondaryLabel, .padding(12))
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.floatingPanel(title: \"Inspector\", grip: \(args[bool: grip])) {\n  content\n}")
  }
}

// MARK: - DropMarkers

enum DropMarkersStory {
  static let hovered = 0

  static let zones: [DockZone?] = [nil] + DockZone.allCases.map { Optional($0) }

  static let args: [ArgSpec] = [
    .options("hovered", ["none"] + DockZone.allCases.map(\.rawValue), "right", "The zone under the pointer.")
  ]

  static let stories: [StorySpec] = [StorySpec("Right"), StorySpec("None", [("hovered", .option("none"))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.dropMarkers(hovered: zones[args[option: hovered]])
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let zone = zones[args[option: hovered]].map { ".\($0.rawValue)" } ?? "nil"
    out.write("ui.dropMarkers(hovered: \(zone))")
  }
}

// MARK: - DropPreview

enum DropPreviewStory {
  static let args: [ArgSpec] = []

  static let stories: [StorySpec] = [StorySpec("Right half")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.hstack(.spacing(0).background(.contentBackground).border(.separator, width: 0.5)) {
      ui.text("Editor", color: .secondaryLabel, .frame(width: 180, height: 140, alignment: .center))
      ui.dropPreview(.frame(width: 180, height: 140))
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.dropPreview(.frame(width: 180, height: 140))")
  }
}

// MARK: - DockGap

enum DockGapStory {
  static let vertical = 0

  static let args: [ArgSpec] = [.bool("vertical", true, "Between panes side by side, or one over the other.")]

  static let stories: [StorySpec] = [StorySpec("Between panes")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    // The gap is the area's own tint showing between two panes: a hairline of it.
    if args[bool: vertical] {
      ui.hstack(.spacing(0)) {
        ui.text("Outline", color: .secondaryLabel, .frame(width: 140, height: 90, alignment: .center).background(.contentBackground))
        ui.rect(.gapTint, .frame(width: 1, height: 90))
        ui.text("Editor", color: .secondaryLabel, .frame(width: 140, height: 90, alignment: .center).background(.contentBackground))
      }
    } else {
      ui.vstack(.spacing(0)) {
        ui.text("Editor", color: .secondaryLabel, .frame(width: 140, height: 90, alignment: .center).background(.contentBackground))
        ui.rect(.gapTint, .frame(width: 140, height: 1))
        ui.text("Console", color: .secondaryLabel, .frame(width: 140, height: 90, alignment: .center).background(.contentBackground))
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("// the area's gapTint between two panes\nui.rect(.gapTint, .frame(\(args[bool: vertical] ? "width" : "height"): 1))")
  }
}

// MARK: - DockArea

enum DockAreaStory {
  static let args: [ArgSpec] = []

  static let stories: [StorySpec] = [StorySpec("Workspace", layout: .fullscreen)]

  /// The workspace, built once: its own, not saved, kept across frames so a move persists for the run.
  nonisolated(unsafe) static var layout: DockLayout = {
    var layout = DockLayout()
    let outline = layout.addPanel(kind: "outline", title: "Outline", id: "outline")
    let greeter = layout.addPanel(kind: "file", title: "Greeter.swift", id: "greeter")
    let main = layout.addPanel(kind: "file", title: "main.swift", id: "main")
    let console = layout.addPanel(kind: "console", title: "Console", id: "console")
    layout.hosts = [
      DockHost(
        id: "main",
        root: .row(
          [
            .group([outline]),
            .column([.group([greeter, main]), .group([console])], fractions: [0.65, 0.35]),
          ], fractions: [0.3, 0.7]))
    ]
    return layout
  }()

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    // The files are documents, so their group shows document tabs; the rest, panel tabs.
    ui.dockArea("dock", layout: &layout, host: "main", .frame(maxWidth: .infinity).frame(height: 380), panel: { id in
      switch id {
      case "outline":
        ui.vstack(.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(vertical: 6)) {
          ui.listRow("Greeter", leading: { ui.kindBadge("S") })
          ui.listRow("name", indent: 14, leading: { ui.kindBadge("P") })
        }
      case "console":
        ui.text("Build complete!", role: .monoSmall, color: .secondaryLabel, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12))
      default:
        ui.text("struct Greeter { … }", role: .monoSmall, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12))
      }
    }, panelInfo: { id in
      ImmediateContext.DockTabInfo(.empty, style: id == "greeter" || id == "main" ? .document : nil)
    })
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("var layout = DockLayout()  // addPanel, then hosts = [DockHost(id: \"main\", root: .row([…]))]\nui.dockArea(\"dock\", layout: &layout, host: \"main\", panel: { id in … },\n  panelInfo: { id in .init(.empty, style: isFile(id) ? .document : nil) })")
  }
}

// MARK: - DockRail

enum DockRailStory {
  static let collapsed = 0

  static let args: [ArgSpec] = [.bool("collapsed", false, "The rail group folded to its column.")]

  static let stories: [StorySpec] = [StorySpec("Open", layout: .padded), StorySpec("Collapsed", layout: .padded, [("collapsed", .bool(true))])]

  /// The panel the rail shows, which its tiles change.
  nonisolated(unsafe) static var shown = 0

  static let titles: [ImText] = ["Outliner", "Inspector", "Lights"]
  static let icons: [ThemeIcon] = [.layers, .inspector, .sun]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let folded = args[bool: collapsed]
    let selection = shown
    ui.hstack(.frame(maxWidth: .infinity, minHeight: 260, maxHeight: 260).spacing(0).background(.contentBackground).border(.separator, width: 0.5)) {
      if let i = ui.dockRail("rail", count: 3, selection: selection, collapsed: folded, .frame(height: 260), item: { i in
        .init(titles[i], icon: icons[i])
      }) {
        // The shown tile folds the group; another shows its panel, unfolded.
        if i == selection, !folded {
          args[bool: collapsed] = true
        } else {
          shown = i
          if folded { args[bool: collapsed] = false }
        }
      }
      if !folded {
        ui.vstack(.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)) {
          ui.text(titles[selection], role: .headline, .padding(top: 8, leading: 12, bottom: 8, trailing: 12))
          if selection == 0 {
            ui.listRow("Cube", leading: { ui.kindBadge("C") })
            ui.listRow("Sphere", leading: { ui.kindBadge("S") })
          }
        }
      }
      ui.divider()
      ui.text("Build complete!", role: .monoSmall, color: .secondaryLabel, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12))
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if let i = ui.dockRail(\"rail\", count: 3, selection: shown, collapsed: \(args[bool: collapsed])) { i in … } {\n  collapsed = i == shown && !collapsed\n}")
  }
}
