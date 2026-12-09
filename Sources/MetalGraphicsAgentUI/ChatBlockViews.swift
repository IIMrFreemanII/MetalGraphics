import AppKit
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The transcript's views of the blocks an app's own tools produce: a check, an app event, a relaunch
/// and a proposed change. Compositions of library components (`PlanChecklist`, `DiffView`,
/// `LabeledContent`, `Button`); every label is plain text, so automation finds them by label.
enum ChatBlockViews {
  /// A pass/fail list titled with its result, thumbnails of the images the check made, and buttons
  /// for the app's actions on a failed check ("Fix with Claude").
  static func check(_ check: AgentCheckRecord, fileURL: (String) -> URL, actions: [String] = [],
                    run: @escaping (String) -> Void = { _ in }) -> UIElement {
    let spacing = Theme.current.spacing
    let items = check.items.map { PlanItem($0.title + ($0.detail.map { " — " + $0 } ?? ""), status: $0.passed ? .completed : .pending) }
    let list = PlanChecklist(title: check.title + (check.passed ? " · passed" : " · failed"), items: items)
    let thumbnails: [UIElement] = check.images.compactMap { name in
      guard let image = NSImage(contentsOf: fileURL(name)) else { return nil }
      return Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 96, maxHeight: 64)
    }
    let buttons: [UIElement] = actions.map { title in Button(title) { run(title) }.buttonStyle(.bordered) }
    guard !thumbnails.isEmpty || !buttons.isEmpty else { return list }
    return VStack(alignment: .leading, spacing: spacing.xs) {
      list
      if !thumbnails.isEmpty { HStack(spacing: spacing.xs) { return thumbnails } }
      if !buttons.isEmpty { HStack(spacing: spacing.xs) { return buttons } }
    }
  }

  /// A compact row: an icon, the title and the first line of the detail.
  static func event(_ event: AgentEventRecord) -> UIElement {
    let spacing = Theme.current.spacing
    var row: [UIElement] = [
      Image(icon: .sparkle).foregroundColor(.secondaryLabel),
      Text(event.title).font(.callout),
    ]
    if let line = event.detail.split(separator: "\n", omittingEmptySubsequences: true).first {
      row.append(Text(String(line)).font(.callout).foregroundColor(.secondaryLabel).lineLimit(1))
    }
    return HStack(spacing: spacing.xs) { return row }
  }

  /// A divider-style row, centred: "Relaunched · reason".
  static func relaunch(_ reason: String) -> UIElement {
    let spacing = Theme.current.spacing
    return VStack(alignment: .center, spacing: spacing.xxs) {
      Divider(thickness: 0.5)
      Text("Relaunched · " + reason).font(.caption).foregroundColor(.secondaryLabel)
    }.frame(maxWidth: .infinity, alignment: .center)
  }

  /// A proposed change: its summary, a diff or the before and after values, and Accept and Reject
  /// while it is pending, else how it was resolved.
  static func change(_ change: AgentChangeProposal, resolve: @escaping (UUID, Bool) -> Void) -> UIElement {
    let spacing = Theme.current.spacing
    var rows: [UIElement] = [Text(change.summary).font(.subheadline).foregroundColor(.secondaryLabel)]
    if let file = change.preview["file"].string, let old = change.preview["old"].string, let new = change.preview["new"].string {
      rows.append(DiffView(title: file, lines: DiffLine.lines(old: old, new: new)))
    } else if let before = change.preview["before"].object, let after = change.preview["after"].object {
      let entries: [UIElement] = Set(before.keys).union(after.keys).sorted().map { key in
        LabeledContent(key, value: Self.text(before[key]) + " → " + Self.text(after[key]))
      }
      rows.append(VStack(alignment: .leading, spacing: spacing.xxs) { return entries })
    }
    switch change.state {
    case .pending:
      let id = change.id
      rows.append(HStack(spacing: spacing.xs) {
        Button("Accept") { resolve(id, true) }.buttonStyle(.borderedProminent)
        Button("Reject") { resolve(id, false) }.buttonStyle(.bordered)
      })
    case .accepted:
      rows.append(Text("Accepted").font(.caption).foregroundColor(.secondaryLabel))
    case .rejected:
      rows.append(Text("Rejected").font(.caption).foregroundColor(.secondaryLabel))
    }
    return VStack(alignment: .leading, spacing: spacing.xs) { return rows }
  }

  private static func text(_ value: AutomationValue?) -> String {
    guard let value else { return "—" }
    return value.string ?? AgentPrompts.encode(value) ?? "—"
  }
}
