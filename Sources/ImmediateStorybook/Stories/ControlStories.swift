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
  }
}

// MARK: - Button

enum ButtonStory {
  static let title = 0, style = 1, role = 2, disabled = 3

  static let styles = ["bordered", "borderedProminent", "borderless", "plain"]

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
    let off = args[bool: disabled]
    if args[option: style] == 0 {
      // "all": each style, a caption under it.
      ui.hstack(.spacing(ui.theme.spacing.lg).alignment(.topLeading)) {
        for i in 0 ..< styles.count {
          ui.id(index: i) {
            ui.vstack(.spacing(ui.theme.spacing.xs)) {
              if ui.button(label, .disabled(off)) { env.action("tapped \(args[text: title])") }
              ui.text(".\(styles[i])", role: .footnote, color: .secondaryLabel)
            }
          }
        }
      }
    } else if ui.button(label, .disabled(off)) {
      env.action("tapped \(args[text: title])")
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if ui.button(\(swiftString(args[text: title]))) { save() }")
  }
}

// MARK: - Toggle

enum ToggleStory {
  static let label = 0, isOn = 1, disabled = 2

  static let args: [ArgSpec] = [
    .text("label", "Show line numbers", "Its label."),
    .bool("isOn", true, "On or off: a binding."),
    .bool("disabled", false, "Greyed, and it takes no clicks."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("On", play: [.click("Show line numbers"), .expectArg("isOn", .bool(false)), .expectAction("isOn changed")]),
    StorySpec("Off", [("isOn", .bool(false))]),
    StorySpec("Disabled", [("disabled", .bool(true))], play: [.click("Show line numbers"), .expectArg("isOn", .bool(true))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var on = args[bool: isOn]
    if ui.toggle(ImText(args[text: label]), isOn: &on, .frame(width: 300).disabled(args[bool: disabled])) {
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
    let style = Style.frame(width: caption.isEmpty ? 240 : 260).disabled(args[bool: disabled])
    // The field is found by its label; without one, by "Input".
    let changed: Bool
    if caption.isEmpty {
      changed = ui.textField("Input", text: &value, prompt: ImText(args[text: prompt]), style)
    } else {
      var edited = false
      ui.hstack(.spacing(ui.theme.spacing.md).alignment(.leading)) {
        ui.text(ImText(caption), .frame(width: 120, alignment: .leading))
        edited = ui.textField(ImText(caption), text: &value, prompt: ImText(args[text: prompt]), style)
      }
      changed = edited
    }
    if changed { args[text: text] = value }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.textField(\(swiftString(args[text: label])), text: &text, prompt: \(swiftString(args[text: prompt])))")
  }
}
