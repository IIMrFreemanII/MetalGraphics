import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The forms group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI (`Sources/Storybook/Stories/ListFormStories.swift`).
enum FormStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .forms, "Form",
      summary: "Settings: a 600 pt column of outlined cards, one per Section, with a header and footer, on the grouped background.",
      source: "Sources/ImmediateUI/Widgets/Form.swift",
      args: FormStory.args, stories: FormStory.stories, render: FormStory.render, snippet: FormStory.snippet
    )
  }
}

enum FormStory {
  static let header = 0, footer = 1, lineNumbers = 2

  static let args: [ArgSpec] = [
    .text("header", "Editor", "The section's header."),
    .text("footer", "Applies to every open file.", "The section's footer."),
    .bool("lineNumbers", true, "A toggle's value: a binding."),
  ]

  static let stories: [StorySpec] = [StorySpec("Settings", layout: .fullscreen)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var numbers = args[bool: lineNumbers]
    // Values the retained story holds constant: the form is a specimen of its layout.
    var indent = 0
    var tabWidth = 2
    var name = ""
    ui.form(.fill()) {
      // The retained form's column is at most 600 wide, centred in a wider form.
      ui.hstack(.fill(.horizontal)) {
        ui.spacer()
        ui.vstack(Style.fill(.horizontal).frame(maxWidth: 600).spacing(20).alignment(.topLeading)) {
          ui.section(ImText(args[text: header]), footer: ImText(args[text: footer])) {
            ui.formRow {
              if ui.toggle("Show line numbers", isOn: &numbers, .fill(.horizontal)) { args[bool: lineNumbers] = numbers }
            }
            ui.formRow {
              ui.picker("Indent with", selection: &indent, count: 2, style: .segmented) { $0 == 0 ? "Spaces" : "Tabs" }
            }
            ui.formRow {
              ui.stepper("Tab width: 2", value: &tabWidth, in: 1 ... 8)
            }
          }
          ui.section("Account") {
            ui.formRow("Name") {
              ui.textField("Name field", text: &name, prompt: "Required", .frame(width: 240))
            }
            ui.formRow("Signed in as") {
              ui.text("Guest", color: .secondaryLabel)
            }
          }
        }
        ui.spacer()
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.form {\n  ui.section(\(swiftString(args[text: header])), footer: \(swiftString(args[text: footer]))) {\n")
    out.write("    ui.formRow { ui.toggle(\"Show line numbers\", isOn: &lineNumbers) }\n  }\n}")
  }
}
