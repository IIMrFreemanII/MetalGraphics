import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The foundations group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI (`Sources/Storybook/Stories/FoundationStories.swift`). Names
/// and colours are built once into statics; a frame copies a name's bytes into the text arena.
enum FoundationStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .foundations, "Colors",
      summary: "Every colour role, as the theme resolves it in light and dark. Draw with roles, never literal colours.",
      source: "Sources/ImmediateUI/Widgets/Containers.swift",
      args: ColorsStory.args, stories: ColorsStory.stories, render: ColorsStory.render, snippet: ColorsStory.snippet
    )
    builder.component(
      .foundations, "Palette", web: "Hues",
      summary: "The palette's hues, for what is told apart by colour alone: swatches, badges, file types.",
      source: "Sources/ImmediateUI/Widgets/Containers.swift",
      args: PaletteStory.args, stories: PaletteStory.stories, render: PaletteStory.render, snippet: PaletteStory.snippet
    )
    builder.component(
      .foundations, "Typography", summary: "The type scale: SF, macOS sizes, the same in light and dark.",
      source: "Sources/ImmediateUI/Widgets/Containers.swift",
      args: TypographyStory.args, stories: TypographyStory.stories, render: TypographyStory.render,
      snippet: TypographyStory.snippet
    )
    builder.component(
      .foundations, "Glass",
      summary: "Frosted glass by role: what is under it, blurred and tinted. Only for overlays and chrome, over something to blur.",
      source: "Sources/ImmediateUI/Frame/Style.swift",
      args: GlassStory.args, stories: GlassStory.stories, render: GlassStory.render, snippet: GlassStory.snippet
    )
    builder.component(
      .foundations, "AnimatedIcon",
      summary: "Sixty-three glyphs on one spring, as the design template draws them: hover a tile, press it, click it to change state.",
      source: "Sources/ImmediateUI/Widgets/Images.swift",
      args: AnimatedIconStory.args, stories: AnimatedIconStory.stories, render: AnimatedIconStory.render,
      snippet: AnimatedIconStory.snippet
    )
    builder.component(
      .foundations, "Divider", summary: "A hairline between content: across a VStack, down an HStack.",
      source: "Sources/ImmediateUI/Widgets/Containers.swift",
      args: DividerStory.args, stories: DividerStory.stories, render: DividerStory.render, snippet: DividerStory.snippet
    )
    builder.component(
      .foundations, "WrapStack",
      summary: "Children left to right, wrapping onto the next line when the width runs out: chips, tags, suggestions.",
      source: "Sources/ImmediateUI/Widgets/Containers.swift",
      args: WrapStackStory.args, stories: WrapStackStory.stories, render: WrapStackStory.render, snippet: WrapStackStory.snippet
    )
    builder.component(
      .foundations, "ScrollIndicator", summary: "A scroll view's bar, on its own: 5 points wide, capsule ended.",
      source: "Sources/ImmediateUI/Widgets/ListRow.swift",
      args: ScrollIndicatorStory.args, stories: ScrollIndicatorStory.stories, render: ScrollIndicatorStory.render,
      snippet: ScrollIndicatorStory.snippet
    )
    builder.component(
      .foundations, "ColorScheme", web: "MGRoot",
      summary: "A subtree drawn light or dark whatever its window is: .colorScheme(_:), or .theme(_:) for a theme of its own.",
      source: "Sources/ImmediateUI/Frame/Scopes.swift",
      args: ColorSchemeStory.args, stories: ColorSchemeStory.stories, render: ColorSchemeStory.render,
      snippet: ColorSchemeStory.snippet
    )
  }
}

// MARK: - Shared

/// A number as Swift writes it.
private func foundationNumber(_ value: Double) -> String {
  value.rounded() == value ? "\(Int(value))" : "\(value)"
}

/// Samples in rows of `columns`: each of the `count` for which `include` is true, drawn by
/// `cell`, a row at a time. Nothing is built per frame but the nodes.
private func sampleGrid(
  _ ui: ImmediateContext, count: Int, columns: Int, spacing: Float = 14, include: (Int) -> Bool = { _ in true },
  cell: (Int) -> Void
) {
  var shown = 0
  for i in 0 ..< count where include(i) { shown += 1 }
  let rows = (shown + columns - 1) / columns
  ui.vstack(.spacing(spacing).alignment(.topLeading)) {
    for r in 0 ..< rows {
      ui.id(index: r) {
        ui.hstack(.spacing(spacing).alignment(.topLeading)) {
          var seen = 0
          for i in 0 ..< count where include(i) {
            if seen / columns == r { ui.id(index: i) { cell(i) } }
            seen += 1
          }
        }
      }
    }
  }
}

// MARK: - Colors

enum ColorsStory {
  static let filter = 0

  static let roles = ThemeColor.allCases
  static let names: [String] = roles.map { ".\($0)" }
  static let lowered: [String] = roles.map { "\($0)".lowercased() }

  static let args: [ArgSpec] = [.text("filter", "", "Show roles whose name has this in it.")]

  static let stories: [StorySpec] = [StorySpec("Roles", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let query = args[text: filter].isEmpty ? "" : args[text: filter].lowercased()
    sampleGrid(ui, count: roles.count, columns: 6, include: { query.isEmpty || lowered[$0].contains(query) }) { i in
      ui.vstack(.spacing(4).alignment(.topLeading)) {
        ui.rect(.role(roles[i]), .frame(width: 96, height: 44).cornerRadius(6).border(.separator, width: 0.5))
        ui.text(ImText(names[i]), role: .footnote, color: .secondaryLabel, lineLimit: 1)
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.rect(.secondaryLabel, .frame(width: 96, height: 44).background(.card))")
  }
}

// MARK: - Palette

enum PaletteStory {
  static let hues = ThemeHue.allCases
  static let names: [String] = hues.map { ".\($0)" }

  static let args: [ArgSpec] = []

  static let stories: [StorySpec] = [StorySpec("Hues", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    sampleGrid(ui, count: hues.count, columns: 7) { i in
      ui.vstack(.spacing(4).alignment(.topLeading)) {
        ui.rect(.hue(hues[i]), .frame(width: 80, height: 36).cornerRadius(6))
        ui.text(ImText(names[i]), role: .footnote, color: .secondaryLabel, lineLimit: 1)
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.icon(.folder, color: .hue(.folder))\nui.kindBadge(\"S\", color: .hue(.badgeStruct))")
  }
}

// MARK: - Typography

enum TypographyStory {
  static let sample = 0

  static let names = [
    "largeTitle", "title", "title2", "title3", "headline", "body", "callout", "subheadline", "footnote", "mono", "monoSmall",
  ]
  static let styles: [TextRole] = [
    .largeTitle, .title, .title2, .title3, .headline, .body, .callout, .subheadline, .footnote, .mono, .monoSmall,
  ]

  static let args: [ArgSpec] = [.text("sample", "The quick brown fox", "The text each style shows.")]

  static let stories: [StorySpec] = [StorySpec("Scale", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let text = ImText(args[text: sample])
    ui.vstack(.spacing(10).alignment(.topLeading)) {
      for i in 0 ..< styles.count {
        ui.id(index: i) {
          ui.hstack(.spacing(16).alignment(.firstTextBaseline)) {
            ui.text(ImText(names[i]), role: .footnote, color: .secondaryLabel, lineLimit: 1, .frame(width: 90, alignment: .leading))
            ui.text(text, role: styles[i])
          }
        }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.text(\(swiftString(args[text: sample])), role: .headline)")
  }
}

// MARK: - Glass

enum GlassStory {
  static let material = 0, radius = 1

  static let materials = ThemeMaterial.allCases
  static let names: [String] = materials.map { ".\($0)" }
  static let options: [String] = materials.map { "\($0)" }

  static let args: [ArgSpec] = [
    .options("material", ["all"] + options, "popover", "The material's role; all shows each."),
    .number("radius", 0 ... 24, step: 1, 10, "The corner radius."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Popover"),
    StorySpec("Every role", layout: .padded, [("material", .option("all"))]),
  ]

  /// One role's card over a patch of the wallpaper, so there is something to blur.
  private static func card(_ ui: ImmediateContext, _ i: Int, _ corner: Float) {
    ui.zstack(.frame(width: 220, height: 130).cornerRadius(8).clipped()) {
      ui.image(ui.loadImage(named: "wallpaper", bundle: .module), mode: .fill, .frame(width: 220, height: 130))
      ui.zstack(.frame(width: 150, height: 70).glass(materials[i]).cornerRadius(corner).border(.separator, width: 0.5)) {
        ui.text(ImText(names[i]), role: .callout, lineLimit: 1)
      }
    }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let corner = args[float: radius]
    let chosen = args[option: material]
    if chosen == 0 {
      sampleGrid(ui, count: materials.count, columns: 4) { card(ui, $0, corner) }
    } else {
      card(ui, chosen - 1, corner)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let role = args[option: material] == 0 ? "popover" : options[args[option: material] - 1]
    let corner = foundationNumber(args[number: radius])
    out.write("ui.zstack(.frame(width: 150, height: 70).glass(.\(role)).cornerRadius(\(corner)).border(.separator, width: 0.5)) {\n  ui.text(\".\(role)\")\n}")
  }
}

// MARK: - AnimatedIcon

enum AnimatedIconStory {
  static let show = 0, glyph = 1, active = 2, loop = 3, mount = 4, color = 5, scale = 6, speed = 7

  static let shows = ["glyph", "all", "toolbar", "sidebar", "search", "problems"]
  static let glyphs = AnimatedGlyph.allCases
  static let glyphNames: [String] = glyphs.map(\.rawValue)
  static let colorNames: [String] = roleNames + hueNames.map { "hue." + $0 }
  static let colors: [float4] = ThemeColor.allCases.map { .role($0) } + ThemeHue.allCases.map { .hue($0) }
  static let activeNames = ["none", "false", "true"]

  private static let roleNames = ThemeColor.allCases.map { "\($0)" }
  private static let hueNames = ThemeHue.allCases.map { "\($0)" }

  /// A tint of the glyph's split fill or bell badge.
  private static func tint(_ part: GlyphTint, _ color: float4) -> GlyphTints {
    var t = GlyphTints()
    t[part] = color
    return t
  }
  static let fillAccent = tint(.fill, .accent)
  static let badgeDestructive = tint(.badge, .destructive)
  static let checkSuccess = tint(.check, .success)

  static let args: [ArgSpec] = [
    .options("show", shows, "glyph", "One glyph, every glyph, or glyphs in context."),
    .options("glyph", glyphNames, "bell", "Which glyph."),
    .options("active", activeNames, "none", "Its state; none leaves it unset."),
    .bool("loop", false, "Loops its motion, where it has one."),
    .bool("mount", false, "Plays its entrance as it appears."),
    .options("color", colorNames, "label", "Its colour: a role or a hue."),
    .number("scale", 1 ... 4, step: 0.5, 3, "Its size, times its box."),
    .number("speed", 0.25 ... 1, step: 0.25, 1, "How fast it plays."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Every glyph", layout: .padded, [("show", .option("all")), ("scale", .number(2))]),
    StorySpec("Bell", [("glyph", .option("bell")), ("active", .option("true"))]),
    StorySpec("In a toolbar", layout: .padded, [("show", .option("toolbar"))]),
    StorySpec("In a sidebar", layout: .padded, [("show", .option("sidebar"))]),
    StorySpec("Search field", layout: .padded, [("show", .option("search"))]),
    StorySpec("Problems", layout: .padded, [("show", .option("problems")), ("mount", .bool(true))]),
  ]

  /// `scale` times the glyph's box, as the longer side in points.
  private static func size(_ glyph: AnimatedGlyph, _ scale: Float) -> Float {
    let box = glyph.box
    return max(box.x, box.y) * scale
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let tint = colors[args[option: color]]
    let held: Bool? = args[option: active] == 0 ? nil : args[option: active] == 2
    let looping = args[bool: loop], mounting = args[bool: mount]
    let factor = args[float: scale], rate = args[float: speed]
    func icon(_ g: AnimatedGlyph, _ scale: Float) {
      ui.animatedIcon(
        g, active: held, loop: looping || g == .spinner, mount: mounting, speed: rate, size: size(g, scale), color: tint,
        trigger: g.isStateful ? .click : .hover)
    }
    switch args[option: show] {
    case 1:
      // Each in a tile of its own, so hovering a tile plays its glyph.
      sampleGrid(ui, count: glyphs.count, columns: 9) { i in
        ui.pressable(ImText(glyphNames[i]), .frame(width: 92, height: 64)) {
          ui.vstack(.spacing(6).frame(width: 88)) {
            icon(glyphs[i], factor)
            ui.text(ImText(glyphNames[i]), role: .footnote, color: .secondaryLabel, lineLimit: 1)
          }
        }
      }
    case 2:
      ui.hstack(.spacing(2)) {
        toolbarButton(ui, "Sidebar", .sidebarLeft, 1.15, active: false)
        toolbarButton(ui, "Back", .chevronLeft, 1.3)
        toolbarButton(ui, "Forward", .chevronRight, 1.3)
        ui.text("Renderer", role: .headline)
        ui.spacer(minLength: 24)
        toolbarButton(ui, "Split", .splitRight, 1.15, active: false, tints: fillAccent)
        toolbarButton(ui, "Search", .magnifier, 1.25)
        toolbarButton(ui, "Play", .playPause, 1.15, active: false)
        toolbarButton(ui, "Notifications", .bell, 1.15, active: true, tints: badgeDestructive)
        toolbarButton(ui, "Lock", .lock, 1.15, active: false)
        toolbarButton(ui, "Settings", .gear, 1.15)
      }
    case 3:
      ui.vstack(.frame(width: 220).spacing(0)) {
        ui.listRow("Sources", detail: "3") {
          ui.animatedIcon(.chevronRight, active: true, color: .secondaryLabel, trigger: .click)
          ui.animatedIcon(.folder, active: true, color: .hue(.folder), trigger: .click)
        }
        ui.listRow("Renderer.swift", selected: true, indent: 26) {
          ui.animatedIcon(.swift, size: size(.swift, 0.9), color: .secondaryLabel)
        }
        ui.listRow("Shaders.metal", indent: 26) {
          ui.animatedIcon(.langMetal, size: size(.langMetal, 0.9), color: .secondaryLabel)
        }
        ui.listRow("Resources", detail: "12") {
          ui.animatedIcon(.chevronRight, active: false, color: .secondaryLabel, trigger: .click)
          ui.animatedIcon(.folder, active: false, color: .hue(.folder), trigger: .click)
        }
      }
    case 4:
      ui.vstack(.spacing(10).alignment(.topLeading)) {
        var query = ""
        ui.textField("Search files", text: &query, prompt: "Search files", icon: .magnifier, .frame(width: 230))
        ui.hstack(.spacing(8)) {
          ui.button("Delete", role: .destructive) {
            ui.animatedIcon(.trash, color: .destructive)
            ui.text("Delete", color: .destructive, lineLimit: 1)
          }
          ui.button("Copy path") {
            ui.animatedIcon(.copyCheck, active: false, tints: checkSuccess, trigger: .click)
            ui.text("Copy path", lineLimit: 1)
          }
          ui.button("Refresh") {
            ui.animatedIcon(.refresh)
            ui.text("Refresh", lineLimit: 1)
          }
          ui.button("New file", style: .borderedProminent) {
            ui.animatedIcon(.plus, color: .accentForeground)
            ui.text("New file", color: .accentForeground, lineLimit: 1)
          }
        }
      }
    case 5:
      ui.vstack(.frame(width: 300).spacing(0)) {
        ui.listRow("Cannot find 'device' in scope", detail: "42") {
          ui.animatedIcon(.error, mount: mounting, color: .destructive)
        }
        ui.listRow("'scale' was never used", detail: "88") {
          ui.animatedIcon(.warning, loop: looping, mount: mounting, color: .warning)
        }
        ui.listRow("Metal 3 features available", detail: "1") {
          ui.animatedIcon(.note, mount: mounting, color: .accent)
        }
      }
    default:
      let g = glyphs[args[option: glyph]]
      ui.pressable(ImText(glyphNames[args[option: glyph]]), .frame(width: 96, height: 72)) { icon(g, factor) }
    }
  }

  private static func toolbarButton(
    _ ui: ImmediateContext, _ label: ImText, _ glyph: AnimatedGlyph, _ scale: Float, active: Bool? = nil,
    tints: GlyphTints = GlyphTints()
  ) {
    ui.button(label, style: .borderless) {
      ui.animatedIcon(
        glyph, active: active, tints: tints, size: size(glyph, scale), color: .accent, trigger: active == nil ? .hover : .click)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let name = colorNames[args[option: color]]
    let tint = name.hasPrefix("hue.") ? ".hue(.\(name.dropFirst(4)))" : ".\(name)"
    let shown = args[option: show] == 0 ? glyphNames[args[option: glyph]] : "bell"
    var arguments = ".\(shown)"
    if args[option: active] != 0 { arguments += ", active: \(activeNames[args[option: active]])" }
    if args[bool: loop] { arguments += ", loop: true" }
    if args[bool: mount] { arguments += ", mount: true" }
    if args[float: speed] != 1 { arguments += ", speed: \(foundationNumber(args[number: speed]))" }
    arguments += ", color: \(tint)"
    out.write("ui.animatedIcon(\(arguments))")
    if args[float: scale] != 1 {
      out.write("  // \(foundationNumber(args[number: scale])) times its box: size: \(foundationNumber(args[number: scale])) * box")
    }
  }
}

// MARK: - Divider

enum DividerStory {
  static let thickness = 0

  static let args: [ArgSpec] = [.number("thickness", 0.5 ... 4, step: 0.5, 0.5, "Its thickness in points.")]

  static let stories: [StorySpec] = [StorySpec("In a column")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.vstack(.spacing(8).frame(width: 240)) {
      ui.text("Above")
      ui.divider(thickness: args[float: thickness])
      ui.text("Below")
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    if args[float: thickness] == 1 {
      out.write("ui.divider()")
    } else {
      out.write("ui.divider(thickness: \(foundationNumber(args[number: thickness])))")
    }
  }
}

// MARK: - WrapStack

enum WrapStackStory {
  static let width = 0, spacing = 1, lineSpacing = 2, alignment = 3

  static let args: [ArgSpec] = [
    .number("width", 120 ... 480, step: 10, 280, "The width it is offered."),
    .number("spacing", 0 ... 24, step: 1, 6, "Between neighbours on a line."),
    .number("lineSpacing", 0 ... 24, step: 1, 6, "Between lines."),
    .options("alignment", ["leading", "center", "trailing"], "leading", "Where each line sits in the stack's width."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Chips"),
    StorySpec("Centered", [("alignment", .option("center"))]),
    StorySpec("Narrow", [("width", .number(140))]),
  ]

  /// The retained story's chips, in its order.
  static let labels: [ImText] = ["Swift", "Metal", "Shaders", "A longer suggestion", "UI", "Layout", "Wrap", "Chips and tags"]
  static let alignments: [Alignment] = [.topLeading, .top, .topTrailing]
  static let alignmentNames: [String] = ["topLeading", "top", "topTrailing"]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.box(.frame(width: args[float: width], alignment: .topLeading)) {
      ui.wrapStack(
        spacing: args[float: spacing], lineSpacing: args[float: lineSpacing], alignment: alignments[args[option: alignment]]
      ) {
        for label in labels {
          var on = false
          _ = ui.toggleChip(label, isOn: &on)
        }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.wrapStack(spacing: \(foundationNumber(args[number: spacing])), lineSpacing: \(foundationNumber(args[number: lineSpacing])), alignment: .\(alignmentNames[args[option: alignment]])) {\n  ui.toggleChip(\"Swift\", isOn: &swift)\n  ui.toggleChip(\"Metal\", isOn: &metal)\n}")
  }
}

// MARK: - ScrollIndicator

enum ScrollIndicatorStory {
  static let length = 0, vertical = 1

  static let args: [ArgSpec] = [
    .number("length", 20 ... 200, step: 10, 80, "Its length."),
    .bool("vertical", true, "Up and down, or across."),
  ]

  static let stories: [StorySpec] = [StorySpec("Vertical"), StorySpec("Horizontal", [("vertical", .bool(false))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.scrollIndicator(length: args[float: length], vertical: args[bool: vertical])
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.scrollIndicator(length: \(foundationNumber(args[number: length])), vertical: \(args[bool: vertical]))")
  }
}

// MARK: - ColorScheme

enum ColorSchemeStory {
  static let appearance = 0

  static let names = ["light", "dark"]

  static let args: [ArgSpec] = [.options("appearance", names, "dark", "What the card is drawn in.")]

  static let stories: [StorySpec] = [StorySpec("A dark card"), StorySpec("A light card", [("appearance", .option("light"))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let dark = args[option: appearance] == 1
    let card = Style.padding(16).background(.card).cornerRadius(10).border(.separator, width: 0.5)
    ui.colorScheme(dark ? .dark : .light, card) {
      ui.vstack(.spacing(8).alignment(.topLeading)) {
        ui.text("Scoped", role: .headline)
        ui.text("Drawn in \(names[args[option: appearance]]), whatever the window shows.", color: .secondaryLabel)
        ui.button("Button", style: .borderedProminent)
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.colorScheme(.\(names[args[option: appearance]]), card) {\n  ui.text(\"Scoped\")\n}")
  }
}
