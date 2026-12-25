import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The Controls group's components. Each reads and writes its args by index and calls the
/// widget the way an app would; a value it changes is written back only when it changes, so a
/// steady frame touches the args not at all. Same components, stories, args and defaults as the
/// retained Storybook's (`Sources/Storybook/Stories/ControlStories.swift`).
enum ControlStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .controls, "Button",
      summary: "A button; its look follows the theme. Every state from the Components board: rest, hover, pressed, disabled, focus.",
      source: "Sources/ImmediateUI/Widgets/Button.swift",
      args: ButtonStory.args, stories: ButtonStory.stories, render: ButtonStory.render, snippet: ButtonStory.snippet
    )
    builder.component(
      .controls, "Toggle", summary: "A switch with a label; a click anywhere on the row flips it.",
      source: "Sources/ImmediateUI/Widgets/Controls.swift",
      args: ToggleStory.args, stories: ToggleStory.stories, render: ToggleStory.render, snippet: ToggleStory.snippet
    )
    builder.component(
      .controls, "TextField",
      summary: "One line of text: a label beside it in a form, a prompt while empty, an icon before it.",
      source: "Sources/ImmediateUI/Widgets/TextField.swift",
      args: TextFieldStory.args, stories: TextFieldStory.stories, render: TextFieldStory.render, snippet: TextFieldStory.snippet
    )
    builder.component(
      .controls, "SecureField", summary: "A text field that shows dots.",
      source: "Sources/ImmediateUI/Widgets/TextField.swift",
      args: SecureFieldStory.args, stories: SecureFieldStory.stories, render: SecureFieldStory.render, snippet: SecureFieldStory.snippet
    )
    builder.component(
      .controls, "Picker", summary: "One option of several: a menu, segments, or an inline list with a check.",
      source: "Sources/ImmediateUI/Widgets/Pickers.swift",
      args: PickerStory.args, stories: PickerStory.stories, render: PickerStory.render, snippet: PickerStory.snippet
    )
    builder.component(
      .controls, "Slider", summary: "A value in a range, dragged along a track.",
      source: "Sources/ImmediateUI/Widgets/Controls.swift",
      args: SliderStory.args, stories: SliderStory.stories, render: SliderStory.render, snippet: SliderStory.snippet
    )
    builder.component(
      .controls, "ProgressView", summary: "How far along something is.",
      source: "Sources/ImmediateUI/Widgets/Controls.swift",
      args: ProgressStory.args, stories: ProgressStory.stories, render: ProgressStory.render, snippet: ProgressStory.snippet
    )
    builder.component(
      .controls, "Stepper", summary: "− and + to change a number a step at a time.",
      source: "Sources/ImmediateUI/Widgets/Controls.swift",
      args: StepperStory.args, stories: StepperStory.stories, render: StepperStory.render, snippet: StepperStory.snippet
    )
    builder.component(
      .controls, "ToggleChip", summary: "A small on/off chip: a find bar's Aa, Word, .* options.",
      source: "Sources/ImmediateUI/Widgets/Controls.swift",
      args: ToggleChipStory.args, stories: ToggleChipStory.stories, render: ToggleChipStory.render, snippet: ToggleChipStory.snippet
    )
    builder.component(
      .controls, "DisclosureGroup", summary: "A label that shows or hides what is under it.",
      source: "Sources/ImmediateUI/Widgets/Controls.swift",
      args: DisclosureStory.args, stories: DisclosureStory.stories, render: DisclosureStory.render, snippet: DisclosureStory.snippet
    )
    builder.component(
      .controls, "LabeledContent", web: "FormRow", summary: "A label and a value, or any view, as a form row.",
      source: "Sources/ImmediateUI/Widgets/Controls.swift",
      args: LabeledStory.args, stories: LabeledStory.stories, render: LabeledStory.render, snippet: LabeledStory.snippet
    )
  }
}

// MARK: - Button

enum ButtonStory {
  static let title = 0, style = 1, role = 2, disabled = 3

  static let styles = ["bordered", "borderedProminent", "borderless", "plain"]
  static let kinds: [ImmediateContext.ButtonStyle] = [.bordered, .borderedProminent, .borderless, .plain]
  static let roles: [ImmediateContext.ButtonRole?] = [nil, .destructive, .cancel]

  static let args: [ArgSpec] = [
    .text("title", "Save", "Its label."),
    .options("style", ["all"] + styles, "bordered", "How it is drawn; all shows each."),
    .options("role", ["none", "destructive", "cancel"], "none", "What it does, which tints it."),
    .bool("disabled", false, "Greyed, and it takes no clicks."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Styles", layout: .padded, [("style", .option("all"))]),
    StorySpec("Bordered", play: [.click("Save"), .expectAction("tapped Save")]),
    StorySpec("Prominent", [("style", .option("borderedProminent"))]),
    StorySpec("Destructive", [("role", .option("destructive")), ("title", .text("Delete"))]),
    StorySpec("Disabled", [("disabled", .bool(true))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let label = ImText(args[text: title])
    let off = Style.disabled(args[bool: disabled])
    let role = roles[args[option: Self.role]]
    if args[option: style] == 0 {
      // "all": each style, a caption under it.
      ui.hstack(.spacing(ui.theme.spacing.lg).alignment(.topLeading)) {
        for i in 0 ..< styles.count {
          ui.id(index: i) {
            ui.vstack(.spacing(ui.theme.spacing.xs)) {
              if ui.button(label, style: kinds[i], role: role, off) { env.action("tapped \(args[text: title])") }
              ui.text(".\(styles[i])", role: .footnote, color: .secondaryLabel)
            }
          }
        }
      }
    } else if ui.button(label, style: kinds[args[option: style] - 1], role: role, off) {
      env.action("tapped \(args[text: title])")
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let roleName = ["",", role: .destructive", ", role: .cancel"][args[option: role]]
    let styleName = args[option: style] == 0 ? "bordered" : ButtonStory.styles[args[option: style] - 1]
    let styleArg = styleName == "bordered" ? "" : ", style: .\(styleName)"
    out.write("if ui.button(\(swiftString(args[text: title]))\(styleArg)\(roleName)")
    out.write(args[bool: disabled] ? ", .disabled(true)) { save() }" : ") { save() }")
  }
}

// MARK: - Toggle

enum ToggleStory {
  static let label = 0, isOn = 1, size = 2, disabled = 3

  static let args: [ArgSpec] = [
    .text("label", "Show line numbers", "Its label."),
    .bool("isOn", true, "On or off: a binding."),
    .options("size", ["regular", "small"], "regular", "Small, for a dense row: with an empty label, the switch alone."),
    .bool("disabled", false, "Greyed, and it takes no clicks."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("On", play: [.click("Show line numbers"), .expectArg("isOn", .bool(false)), .expectAction("isOn changed")]),
    StorySpec("Off", [("isOn", .bool(false))]),
    StorySpec("Small", [("size", .option("small"))]),
    StorySpec("Disabled", [("disabled", .bool(true))], play: [.click("Show line numbers"), .expectArg("isOn", .bool(true))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var on = args[bool: isOn]
    let style: ToggleStyle = args[option: size] == 1 ? .smallSwitch : .switch
    if ui.toggle(ImText(args[text: label]), isOn: &on, style: style, .frame(width: 300).disabled(args[bool: disabled])) {
      args[bool: isOn] = on
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.toggle(\(swiftString(args[text: label])), isOn: &isOn)")
  }
}

// MARK: - TextField

enum TextFieldStory {
  static let label = 0, text = 1, prompt = 2, icon = 3, disabled = 4
  static let icons = ThemeIcon.allCases

  static let args: [ArgSpec] = [
    .text("label", "", "Its label, beside it in a form."),
    .text("text", "", "Its text: a binding."),
    .text("prompt", "Search", "What shows while it is empty."),
    .options("icon", ["none"] + ThemeIcon.allCases.map { "\($0)" }, "magnifier", "A glyph before the text."),
    .bool("disabled", false, "Greyed, and it takes no keys."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Search"),
    StorySpec("Filled", [("text", .text("Greeter.swift"))]),
    StorySpec("In a form", [("label", .text("Name")), ("prompt", .text("Required")), ("icon", .option("none"))]),
    StorySpec("Disabled", [("disabled", .bool(true)), ("text", .text("Read only"))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var value = args[text: text]
    let caption = args[text: label]
    // The retained story: 240 wide alone, 420 with a label beside it.
    let style = Style.frame(width: caption.isEmpty ? 240 : 420).disabled(args[bool: disabled])
    let glyph: ThemeIcon? = args[option: icon] == 0 ? nil : icons[args[option: icon] - 1]
    // The field is found by its label; without one, by "Input".
    let changed: Bool
    if caption.isEmpty {
      changed = ui.textField("Input", text: &value, prompt: ImText(args[text: prompt]), icon: glyph, style)
    } else {
      var edited = false
      // The label and the field share the 420.
      ui.hstack(.frame(width: 420).spacing(ui.theme.spacing.md).alignment(.leading)) {
        ui.text(ImText(caption), .frame(width: 120, alignment: .leading))
        edited = ui.textField(
          ImText(caption), text: &value, prompt: ImText(args[text: prompt]), icon: glyph,
          Style.frame(maxWidth: .infinity).disabled(args[bool: disabled]))
      }
      changed = edited
    }
    if changed { args[text: text] = value }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.textField(\(swiftString(args[text: label])), text: &text, prompt: \(swiftString(args[text: prompt]))")
    if args[option: icon] > 0 { out.write(", icon: .\(TextFieldStory.icons[args[option: icon] - 1])") }
    out.write(")")
  }
}


// MARK: - SecureField

enum SecureFieldStory {
  static let label = 0, text = 1, prompt = 2

  static let args: [ArgSpec] = [
    .text("label", "Password", "Its label."),
    .text("text", "hunter2", "Its text: a binding."),
    .text("prompt", "At least 8 characters", "What shows while it is empty."),
  ]

  static let stories: [StorySpec] = [StorySpec("Filled"), StorySpec("Empty", [("text", .text(""))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var value = args[text: text]
    var edited = false
    ui.hstack(.spacing(ui.theme.spacing.md).alignment(.leading)) {
      ui.text(ImText(args[text: label]), .frame(width: 120, alignment: .leading))
      edited = ui.secureField(ImText(args[text: label]), text: &value, prompt: ImText(args[text: prompt]), .frame(width: 260))
    }
    if edited { args[text: text] = value }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.secureField(\(swiftString(args[text: label])), text: &password, prompt: \(swiftString(args[text: prompt])))")
  }
}

// MARK: - Picker

enum PickerStory {
  static let label = 0, options = 1, selection = 2, style = 3, chevrons = 4
  static let styles: [ImmediateContext.PickerStyle] = [.menu, .segmented, .inline]

  static let args: [ArgSpec] = [
    .text("label", "Theme", "Its label."),
    .lines("options", "System, Light, Dark", "The options, by commas."),
    .text("selection", "System", "The option picked: a binding."),
    .options("style", ["menu", "segmented", "inline"], "menu", "How the options show."),
    .bool("chevrons", true, "The menu style's up-down arrows; off, a plain pill."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Menu"),
    StorySpec("Segmented", [
      ("label", .text("Indent with")), ("options", .text("Spaces, Tabs")), ("selection", .text("Spaces")), ("style", .option("segmented")),
    ]),
    StorySpec("Inline", [("style", .option("inline"))]),
    StorySpec("Pill", [
      ("label", .text("")), ("options", .text("Oct 1, 2026")), ("selection", .text("Oct 1, 2026")), ("chevrons", .bool(false)),
    ]),
  ]

  /// The `i`th non-empty, trimmed item of a comma-separated list; empty past the end. Scans the
  /// text in place: no array, and a short result is a small string with no heap.
  static func item(_ list: String, _ i: Int) -> String {
    var n = 0
    var start = list.startIndex
    while true {
      var end = start
      while end < list.endIndex, list[end] != "," { end = list.index(after: end) }
      var lo = start, hi = end
      while lo < hi, list[lo] == " " { lo = list.index(after: lo) }
      while hi > lo, list[list.index(before: hi)] == " " { hi = list.index(before: hi) }
      if lo < hi {
        if n == i { return String(list[lo ..< hi]) }
        n += 1
      }
      if end == list.endIndex { return "" }
      start = list.index(after: end)
    }
  }

  static func count(_ list: String) -> Int {
    var n = 0
    while !item(list, n).isEmpty { n += 1 }
    return n
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let list = args[text: options]
    let total = count(list)
    let current = args[text: selection]
    var picked = 0
    for i in 0 ..< total where item(list, i) == current { picked = i }
    let caption = args[text: label]
    let frame = caption.isEmpty ? Style.none : Style.frame(width: 360)
    if ui.picker(
      ImText(caption), selection: &picked, count: total, style: styles[args[option: style]], indicator: args[bool: chevrons], frame,
      title: { ImText(item(list, $0)) })
    {
      args[text: selection] = item(list, picked)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let list = args[text: options]
    let name = ["menu", "segmented", "inline"][args[option: style]]
    out.write("ui.picker(\(swiftString(args[text: label])), selection: &selection, count: \(count(list))")
    if name != "menu" { out.write(", style: .\(name)") }
    if !args[bool: chevrons] { out.write(", indicator: false") }
    out.write(") { names[$0] }  // " + list)
  }
}

// MARK: - Slider

enum SliderStory {
  static let label = 0, value = 1

  static let args: [ArgSpec] = [
    .text("label", "Volume", "Its label."),
    .number("value", 0 ... 1, step: 0.01, 0.6, "Its value: a binding."),
  ]

  static let stories: [StorySpec] = [StorySpec("Default"), StorySpec("Empty", [("value", .number(0))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var v = args[float: value]
    if ui.slider(ImText(args[text: label]), value: &v, in: 0 ... 1, .frame(width: 360)) { args[float: value] = v }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.slider(\(swiftString(args[text: label])), value: &volume, in: 0 ... 1)")
  }
}

// MARK: - ProgressView

enum ProgressStory {
  static let value = 0

  static let args: [ArgSpec] = [.number("value", 0 ... 1, step: 0.01, 0.4, "Done, of 1.")]

  static let stories: [StorySpec] = [StorySpec("Default"), StorySpec("Done", [("value", .number(1))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.progress(args[float: value], .frame(width: 300))
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let n = args[number: value]
    out.write("ui.progress(\(n.rounded() == n ? "\(Int(n))" : "\(n)"))")
  }
}

// MARK: - Stepper

enum StepperStory {
  static let label = 0, value = 1

  static let args: [ArgSpec] = [
    .text("label", "Lives", "Its label."),
    .number("value", 1 ... 9, step: 1, 3, "Its value: a binding."),
  ]

  static let stories: [StorySpec] = [StorySpec("Default")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var v = Int(args[number: value])
    // The label carries the value, as the retained `Stepper("Lives: 3")` does.
    let title: ImText = "\(args[text: label]): \(v)"
    if ui.stepper(title, value: &v, in: 1 ... 9, showsValue: false, id: "Lives", .frame(width: 300)) {
      args[number: value] = Double(v)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.stepper(\"\(args[text: label]): \\(lives)\", value: &lives, in: 1 ... 9, showsValue: false, id: \"Lives\")")
  }
}

// MARK: - ToggleChip

enum ToggleChipStory {
  static let title = 0, isOn = 1

  static let args: [ArgSpec] = [
    .text("title", "Aa", "Its label."),
    .bool("isOn", true, "On or off: a binding."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("On", play: [.click("Aa"), .expectArg("isOn", .bool(false))]),
    StorySpec("Off", [("isOn", .bool(false))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var on = args[bool: isOn]
    if ui.toggleChip(ImText(args[text: title]), isOn: &on) { args[bool: isOn] = on }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.toggleChip(\(swiftString(args[text: title])), isOn: &caseSensitive)")
  }
}

// MARK: - DisclosureGroup

enum DisclosureStory {
  static let label = 0, isExpanded = 1

  static let args: [ArgSpec] = [
    .text("label", "Advanced", "Its label."),
    .bool("isExpanded", true, "Open or closed: a binding."),
  ]

  static let stories: [StorySpec] = [StorySpec("Open"), StorySpec("Closed", [("isExpanded", .bool(false))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var open = args[bool: isExpanded]
    let toggled = ui.disclosure(ImText(args[text: label]), isExpanded: &open, .frame(width: 320)) {
      // Two fixed switches, as the retained story's `.constant` bindings, each a row as the
      // retained group lays its content: a hairline above, 9 points above and below.
      var debug = false, verbose = true
      ui.divider(thickness: 0.5)
      ui.toggle("Debug overlay", isOn: &debug, .padding(vertical: 9))
      ui.divider(thickness: 0.5)
      ui.toggle("Verbose logging", isOn: &verbose, .padding(vertical: 9))
    }
    if toggled { args[bool: isExpanded] = open }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.disclosure(\(swiftString(args[text: label])), isExpanded: &advanced) {\n  ui.toggle(\"Debug overlay\", isOn: &debug)\n}")
  }
}

// MARK: - LabeledContent

enum LabeledStory {
  static let label = 0, value = 1

  static let args: [ArgSpec] = [
    .text("label", "Signed in as", "Its label."),
    .text("value", "Ada", "What it shows."),
  ]

  static let stories: [StorySpec] = [StorySpec("Default")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.labeled(ImText(args[text: label]), .frame(width: 360)) {
      ui.text(ImText(args[text: value]), color: .secondaryLabel)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.labeled(\(swiftString(args[text: label]))) { ui.text(\(swiftString(args[text: value])), color: .secondaryLabel) }")
  }
}
