import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The editor group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI.
enum EditorStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .editor, "CodeEditor",
      summary: "TextEditor: styled, editable code with line numbers, the current line, brackets and search matches, in the theme's editor colours.",
      source: "Sources/ImmediateUI/Widgets/TextEditor.swift",
      args: CodeEditorStory.args, stories: CodeEditorStory.stories, render: CodeEditorStory.render, snippet: CodeEditorStory.snippet
    )
    builder.component(
      .editor, "FindBar",
      summary: "An editor's find and replace bar: query, count, ‹ ›, Aa / Word / .*, the replacement with Replace and All, and Done.",
      source: "Sources/ImmediateUI/Widgets/Overlays.swift",
      args: FindBarStory.args, stories: FindBarStory.stories, render: FindBarStory.render, snippet: FindBarStory.snippet
    )
    CompletionListStory.register(&builder)
    StatusBarStory.register(&builder)
  }
}

// MARK: - CodeEditor

enum CodeEditorStory {
  static let lineNumbers = 0, search = 1, editable = 2

  static let args: [ArgSpec] = [
    .bool("lineNumbers", true, "The gutter's numbers."),
    .text("search", "greeting", "Matches highlighted."),
    .bool("editable", true, "Whether it takes typing."),
  ]

  static let stories: [StorySpec] = [StorySpec("Swift", layout: .padded)]

  static let sampleCode = """
    struct Greeter {
      var name: String

      var greeting: String { "Hello, \\(name)!" }
    }

    let greeting = Greeter(name: "World").greeting
    print(greeting)
    """

  /// The editor, made once (its text is the story's own and an edit stays for the run).
  nonisolated(unsafe) static let editor: ImmediateTextEditor = {
    let editor = ImmediateTextEditor(text: sampleCode, styler: SwiftStyler())
    editor.matchesBrackets = true
    return editor
  }()

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let editor = Self.editor
    if editor.showsLineNumbers != args[bool: lineNumbers] { editor.showsLineNumbers = args[bool: lineNumbers] }
    if editor.isEditable != args[bool: editable] { editor.isEditable = args[bool: editable] }
    if editor.searchQuery != args[text: search] { editor.searchQuery = args[text: search] }
    ui.textEditor("Source", editor: editor, .frame(width: 560, height: 200).border(.separator, width: 0.5).cornerRadius(6))
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("let editor = ImmediateTextEditor(text: source, styler: SwiftStyler())\neditor.showsLineNumbers = \(args[bool: lineNumbers])\neditor.searchQuery = \(swiftString(args[text: search]))\nui.textEditor(\"Source\", editor: editor)")
  }
}

// MARK: - FindBar

enum FindBarStory {
  static let query = 0, replacement = 1, count = 2, caseSensitive = 3, wholeWord = 4, regex = 5, showReplace = 6

  static let args: [ArgSpec] = [
    .text("query", "blurRadius", "What it finds: a binding."),
    .text("replacement", "radius", "What it replaces with: a binding."),
    .text("count", "4 of 8", "The match count."),
    .bool("caseSensitive", true, "Aa."),
    .bool("wholeWord", false, "Word."),
    .bool("regex", false, ".*"),
    .bool("showReplace", true, "The replace half."),
  ]

  static let stories: [StorySpec] = [
    StorySpec(
      "Find and replace", layout: .padded,
      play: [
        .click("Word"), .expectArg("wholeWord", .bool(true)),
        .click("All"), .expectAction("replace all"),
        .click("Done"), .expectAction("done"),
      ]),
    StorySpec(
      "No results", layout: .padded,
      [
        ("query", .text("glass\\w+Tint")), ("count", .text("No results")), ("regex", .bool(true)), ("caseSensitive", .bool(false)),
        ("showReplace", .bool(false)),
      ]),
  ]

  /// "4 of 8" as (3, 8): the digits before and after "of"; (0, 0) for anything else.
  static func parse(_ text: String) -> (current: Int, total: Int) {
    var numbers = (0, 0)
    var which = 0
    var inNumber = false
    for u in text.utf8 {
      if u >= 0x30, u <= 0x39 {
        if which == 0 { numbers.0 = numbers.0 * 10 + Int(u - 0x30) } else { numbers.1 = numbers.1 * 10 + Int(u - 0x30) }
        inNumber = true
      } else if inNumber {
        inNumber = false
        which += 1
        if which > 1 { break }
      }
    }
    return numbers.1 == 0 ? (0, 0) : (max(numbers.0 - 1, 0), numbers.1)
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var q = args[text: query], r = args[text: replacement]
    var c = args[bool: caseSensitive], w = args[bool: wholeWord], x = args[bool: regex]
    let (current, total) = parse(args[text: count])
    let action = ui.findBar(
      query: &q, replacement: &r, matchCount: total, current: current, caseSensitive: &c, wholeWord: &w, regex: &x,
      showReplace: args[bool: showReplace], .frame(width: 920))
    if q != args[text: query] { args[text: query] = q }
    if r != args[text: replacement] { args[text: replacement] = r }
    if c != args[bool: caseSensitive] { args[bool: caseSensitive] = c }
    if w != args[bool: wholeWord] { args[bool: wholeWord] = w }
    if x != args[bool: regex] { args[bool: regex] = x }
    switch action {
    case .next: env.action("next")
    case .previous: env.action("previous")
    case .replace: env.action("replace")
    case .replaceAll: env.action("replace all")
    case .done: env.action("done")
    case nil: break
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if let action = ui.findBar(\n  query: &query, replacement: &replacement, matchCount: \(parse(args[text: count]).total), current: current,\n  caseSensitive: &caseSensitive, wholeWord: &wholeWord, regex: &regex,\n  showReplace: \(args[bool: showReplace])\n) { … }")
  }
}
