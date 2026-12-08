import ImmediateUI
import MetalGraphicsCore

/// The Actions panel: what the story's callbacks and write-backs logged, newest first, each
/// with its time, its name and its value, and a Clear button.
enum ActionsPanel {
  static let rowHeight: Float = 24

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let theme = ui.theme
    let log = s.actions
    ui.id("actions") {
      ui.vstack(.fill().alignment(.topLeading)) {
        ui.hstack(.frame(maxWidth: .infinity).padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs).alignment(.leading)) {
          ui.text("\(log.count) actions", role: .footnote, color: .secondaryLabel)
          ui.spacer()
          if ui.button("Clear") { s.clearActions() }
        }
        if log.count == 0 {
          ui.vstack(.fill().alignment(.center)) {
            ui.text("No actions yet. Interact with the story.", role: .footnote, color: .secondaryLabel)
          }
        } else {
          ui.list("actions.list", count: log.count, rowHeight: rowHeight, padding: theme.spacing.sm) { i in
            let entry = log[newestFirst: i]
            ui.hstack(.spacing(theme.spacing.md).alignment(.leading)) {
              ui.text(ImText(entry.time), role: .monoSmall, color: .secondaryLabel, lineLimit: 1, .frame(width: 64, alignment: .leading))
              ui.text(ImText(entry.name), lineLimit: 1, .frame(width: 180, alignment: .leading))
              ui.text(ImText(entry.value), color: .secondaryLabel, lineLimit: 1)
            }
          }
        }
      }
    }
  }
}
