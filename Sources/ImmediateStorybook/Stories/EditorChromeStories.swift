import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

// MARK: - CompletionList

enum CompletionListStory {
  static let items = 0, selected = 1, footer = 2

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .editor, "CompletionList",
      summary: "The completion popup on menu glass: a row per candidate with its kind, name and type, and the selected one's detail.",
      source: "Sources/ImmediateUI/Widgets/EditorChrome.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .lines("items", "M print(_:) Void, M precondition(_:) Void, K private, P count Int, S Greeter", "Candidates: badge, name and type, by commas."),
    .number("selected", 0 ... 9, step: 1, 0, "Which row is selected."),
    .text("footer", "func print(_ items: Any...)", "The line under the rows."),
  ]

  static let stories: [StorySpec] = [StorySpec("Candidates")]

  /// The candidates of the `items` arg, parsed when its text changes and kept: the frame only
  /// reads them.
  struct Parsed {
    var source = ""
    var badges: [String] = []
    var labels: [String] = []
    var details: [String] = []
  }

  nonisolated(unsafe) static var parsed = Parsed()

  static func refresh(_ source: String) {
    guard source != parsed.source else { return }
    var next = Parsed(source: source)
    for line in source.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
      let parts = line.split(separator: " ").map(String.init)
      next.badges.append(parts.first ?? "K")
      next.labels.append(parts.count > 1 ? parts[1] : line)
      next.details.append(parts.count > 2 ? parts[2...].joined(separator: " ") : "")
    }
    parsed = next
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    refresh(args[text: items])
    if let index = ui.completionList(
      count: parsed.badges.count, selected: Int(args[number: selected]), footer: ImText(args[text: footer]),
      row: { CompletionRow(badge: ImText(parsed.badges[$0]), label: ImText(parsed.labels[$0]), detail: ImText(parsed.details[$0])) })
    {
      env.action("picked", String(index))
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if let i = ui.completionList(count: items.count, selected: selected, footer: \(swiftString(args[text: footer]))) { i in\n  CompletionRow(badge: items[i].badge, label: items[i].label, detail: items[i].type)\n} { accept(i) }")
  }
}

// MARK: - StatusBar

enum StatusBarStory {
  static let position = 0, problem = 1, file = 2

  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .editor, "StatusBar", summary: "The line under an editor: the caret's place, a problem, and the file.",
      source: "Sources/ImmediateUI/Widgets/EditorChrome.swift",
      args: args, stories: stories, render: render, snippet: snippet
    )
  }

  static let args: [ArgSpec] = [
    .text("position", "Ln 4, Col 36", "Where the caret is."),
    .text("problem", "", "What went wrong, in red."),
    .text("file", "Greeter.swift", "The file's name."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Default", layout: .padded),
    StorySpec("Problem", layout: .padded, [("problem", .text("The file changed on disk."))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.statusBar(position: ImText(args[text: position]), problem: ImText(args[text: problem]), file: ImText(args[text: file]), .frame(width: 560))
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.statusBar(position: \(swiftString(args[text: position])), problem: \(swiftString(args[text: problem])), file: \(swiftString(args[text: file])))")
  }
}
