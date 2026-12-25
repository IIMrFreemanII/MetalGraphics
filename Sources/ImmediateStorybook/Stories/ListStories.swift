import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The lists group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI (`Sources/Storybook/Stories/ListFormStories.swift`).
enum ListStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .lists, "ListRow",
      summary: "A row of a sidebar, tree, outline or list: fixed height, inset, rounded highlight on hover and when selected. With a label, a subtitle, a detail and a status square.",
      source: "Sources/ImmediateUI/Widgets/ListRow.swift",
      args: ListRowStory.args, stories: ListRowStory.stories, render: ListRowStory.render, snippet: ListRowStory.snippet
    )
    builder.component(
      .lists, "KindBadge", summary: "A symbol's kind as a small coloured tile with a letter.",
      source: "Sources/ImmediateUI/Widgets/ListRow.swift",
      args: KindBadgeStory.args, stories: KindBadgeStory.stories, render: KindBadgeStory.render, snippet: KindBadgeStory.snippet
    )
    builder.component(
      .lists, "InsertionLine", summary: "Where a dragged row would land: a 2 pt accent capsule across the list.",
      source: "Sources/ImmediateUI/Widgets/DragDrop.swift",
      args: InsertionLineStory.args, stories: InsertionLineStory.stories, render: InsertionLineStory.render,
      snippet: InsertionLineStory.snippet
    )
    builder.component(
      .lists, "Table", summary: "Rows of columns with a header.",
      source: "Sources/ImmediateUI/Widgets/Table.swift",
      args: TableStory.args, stories: TableStory.stories, render: TableStory.render, snippet: TableStory.snippet
    )
  }
}

// MARK: - ListRow

enum ListRowStory {
  static let label = 0, subtitle = 1, detail = 2, status = 3, selected = 4, prominent = 5, badge = 6, height = 7, indent = 8

  static let badges = ["none", "C", "S", "E", "P", "M", "V", "Pr"]
  static let statuses = ["none", "error", "warning", "note"]

  static let args: [ArgSpec] = [
    .text("label", "Greeter.swift", "Its label."),
    .text("subtitle", "", "A second line under the label."),
    .text("detail", "", "At the trailing edge."),
    .options("status", statuses, "none", "A square before it: a problem's severity."),
    .bool("selected", false, "Highlighted."),
    .bool("prominent", false, "Selected on the accent, as a menu's row."),
    .options("badge", badges, "none", "A kind badge before the label."),
    .number("height", 20 ... 44, step: 2, 24, "24 in lists, 26 in a sidebar, 38 with a subtitle."),
    .number("indent", 0 ... 60, step: 2, 0, "How deep in a tree."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("File"),
    StorySpec("Selected", [("selected", .bool(true))]),
    StorySpec("Problem", [
      ("label", .text("cannot find 'nam' in scope")), ("subtitle", .text("Sources/App/Greeter.swift:4:36")),
      ("status", .option("error")), ("height", .number(38)),
    ]),
    StorySpec("Completion", [
      ("label", .text("print(_:)")), ("detail", .text("Void")), ("badge", .option("M")), ("selected", .bool(true)),
      ("prominent", .bool(true)), ("height", .number(26)),
    ]),
    StorySpec("Outline", [("label", .text("greeting")), ("badge", .option("P")), ("indent", .number(14))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let rowStatus: ListRowStatus?
    switch args[option: status] {
    case 1: rowStatus = .error
    case 2: rowStatus = .warning
    case 3: rowStatus = .note
    default: rowStatus = nil
    }
    let kind = args[option: badge]
    let row = ui.listRow(
      ImText(args[text: label]), subtitle: ImText(args[text: subtitle]), detail: ImText(args[text: detail]), status: rowStatus,
      selected: args[bool: selected], prominent: args[bool: prominent], height: args[float: height], indent: args[float: indent],
      .frame(width: 360)
    ) {
      if kind > 0 { ui.kindBadge(ImText(badges[kind])) }
    }
    if row.clicked { env.action("tapped \(args[text: label])") }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    var parts = [swiftString(args[text: label])]
    if !args[text: subtitle].isEmpty { parts.append("subtitle: \(swiftString(args[text: subtitle]))") }
    if !args[text: detail].isEmpty { parts.append("detail: \(swiftString(args[text: detail]))") }
    if args[option: status] != 0 { parts.append("status: .\(statuses[args[option: status]])") }
    if args[bool: selected] { parts.append("selected: true") }
    if args[bool: prominent] { parts.append("prominent: true") }
    if args[float: height] != 24 { parts.append("height: \(Int(args[number: height]))") }
    if args[float: indent] != 0 { parts.append("indent: \(Int(args[number: indent]))") }
    let kind = args[option: badge]
    out.write("let row = ui.listRow(\(parts.joined(separator: ", ")))")
    out.write(kind == 0 ? "" : " {\n  ui.kindBadge(\"\(badges[kind])\")\n}")
    out.write("\nif row.clicked { open() }")
  }
}

// MARK: - KindBadge

enum KindBadgeStory {
  static let letter = 0

  static let letters = ["all", "C", "S", "E", "P", "M", "V", "Pr", "K"]

  static let args: [ArgSpec] = [
    .options("letter", letters, "S", "The kind; all shows each."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Struct"),
    StorySpec("Every kind", layout: .padded, [("letter", .option("all"))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let chosen = args[option: letter]
    if chosen != 0 {
      ui.kindBadge(ImText(letters[chosen]))
      return
    }
    ui.hstack(.spacing(ui.theme.spacing.lg).alignment(.topLeading)) {
      for i in 1 ..< letters.count {
        ui.id(index: i) {
          ui.vstack(.spacing(6)) {
            ui.kindBadge(ImText(letters[i]))
            ui.text(ImText(letters[i]), role: .footnote, color: .secondaryLabel)
          }
        }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let chosen = args[option: letter]
    out.write("ui.kindBadge(\"\(chosen == 0 ? "S" : letters[chosen])\")")
  }
}

// MARK: - InsertionLine

enum InsertionLineStory {
  static let indent = 0

  static let args: [ArgSpec] = [
    .number("indent", 0 ... 40, step: 2, 8, "Leading inset."),
  ]

  static let stories: [StorySpec] = [StorySpec("Between rows")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.vstack(.spacing(2).frame(width: 280).alignment(.topLeading)) {
      ui.listRow("Outline")
      // What a list shows while a row is dragged over it: a 2 pt accent capsule, `indent` in.
      ui.box(Style().padding(top: 0, leading: args[float: indent], bottom: 0, trailing: 0).fill(.horizontal)) {
        ui.rect(.accent, .frame(height: 2).cornerRadius(1))
      }
      ui.listRow("Inspector")
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("// drawn while a row is dragged over the list:\n")
    out.write("ui.box(.padding(top: 0, leading: \(Int(args[number: indent])), bottom: 0, trailing: 0).fill(.horizontal)) {\n")
    out.write("  ui.rect(.accent, .frame(height: 2).cornerRadius(1))\n}")
  }
}

// MARK: - Table

enum TableStory {
  static let rows = 0, marked = 1

  static let names = ["Ada", "Grace", "Alan", "Edsger", "Barbara", "Donald", "Margaret", "Ken", "Dennis", "Niklaus", "John", "Frances"]
  static let roles = ["Engineer", "Admiral", "Mathematician", "Professor", "Scientist", "Author"]

  static func role(_ person: Int) -> String { roles[person % roles.count] }

  /// What the table keeps between frames: its selection, its sort and the people in that order.
  /// A window's frames run on one thread; the "both" appearance draws two copies of one story.
  final class State: @unchecked Sendable {
    var selection: Int?
    var sort: TableSort?
    var count = 0
    var sorted: TableSort?
    var order: [Int] = Array(0 ..< 12)
  }

  static let state = State()

  static let args: [ArgSpec] = [
    .number("rows", 1 ... 12, step: 1, 5, "How many rows."),
    .bool("marked", false, "Titles in colours of their own, every other row washed."),
  ]

  static let stories: [StorySpec] = [StorySpec("People", layout: .padded), StorySpec("Marked", layout: .padded, [("marked", .bool(true))])]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let count = Int(args[number: rows])
    let s = state
    // The app sorts its own data: again only when the count or the sort changed.
    if s.count != count || s.sorted != s.sort {
      s.count = count
      s.sorted = s.sort
      var order = Array(0 ..< count)
      if let sort = s.sort {
        order.sort { a, b in
          let left = sort.column == 0 ? names[a] : role(a)
          let right = sort.column == 0 ? names[b] : role(b)
          return sort.ascending ? left < right : left > right
        }
      }
      s.order = order
      if let selected = s.selection, selected >= count { s.selection = nil }
    }
    var selection = s.selection
    let on = args[bool: marked]
    var sort = s.sort
    let changed = ui.table(
      "people", rows: count, columns: 2, selection: &selection, sort: &sort,
      .frame(width: 420, height: 60 + Float(count) * 26),
      header: { $0 == 0 ? "Name" : "Role" }, width: { $0 == 0 ? 160 : 260 },
      headerColor: { !on ? .secondaryLabel : $0 == 0 ? .hue(.red) : .accent }, shaded: { on && s.order[$0] % 2 == 1 }
    ) { row, column in
      let person = s.order[row]
      ui.text(ImText(column == 0 ? names[person] : role(person)), lineLimit: 1)
    }
    if changed {
      if selection != s.selection, let selection { env.action("selected", names[s.order[selection]]) }
      s.selection = selection
      s.sort = sort
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.table(\"people\", rows: people.count, columns: 2, selection: &selected, sort: &sort,\n")
    out.write("         header: { $0 == 0 ? \"Name\" : \"Role\" }, width: { $0 == 0 ? 160 : 260 }) { row, column in\n")
    out.write("  ui.text(column == 0 ? people[row].name : people[row].role, lineLimit: 1)\n}")
  }
}
