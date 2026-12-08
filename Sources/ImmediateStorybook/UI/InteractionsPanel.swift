import ImmediateUI
import MetalGraphicsCore

/// The Interactions panel: the shown story's play steps, each with how it went (not run, running,
/// pass, or why it failed), and Run, which resets the story and runs them.
enum InteractionsPanel {
  static let rowHeight: Float = 24

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let theme = ui.theme
    let catalog = Catalog.shared
    let record = catalog.stories[s.story]
    let n = Int(record.play.count)
    let shown = s.play.story == s.story
    ui.id("interactions") {
      ui.vstack(.fill().alignment(.topLeading)) {
        ui.hstack(.frame(maxWidth: .infinity).padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs).alignment(.leading)) {
          if n == 0 {
            ui.text("No play function", role: .footnote, color: .secondaryLabel)
          } else if !shown || s.play.results.allSatisfy({ $0 == "" }) {
            ui.text("\(n) steps", role: .footnote, color: .secondaryLabel)
          } else if s.play.failed {
            ui.text("Failed at step \(s.play.index + 1)", role: .footnote, color: .destructive)
          } else if s.play.running {
            ui.text("Running…", role: .footnote, color: .secondaryLabel)
          } else {
            ui.text("Passed", role: .footnote, color: .success)
          }
          ui.spacer()
          if ui.button("Run", .disabled(n == 0 || (shown && s.play.running))) {
            Player.start(&s)
            ui.requestFrame()
          }
        }
        ui.divider()
        if n == 0 {
          ui.vstack(.fill().alignment(.center)) {
            ui.text("This story has no play function.", role: .footnote, color: .secondaryLabel)
          }
        } else {
          ui.list("interactions.list", count: n, rowHeight: rowHeight, padding: theme.spacing.sm) { i in
            let result = shown && i < s.play.results.count ? s.play.results[i] : ""
            ui.hstack(.spacing(theme.spacing.md).alignment(.leading)) {
              ui.text(result == "pass" ? "✓" : result == "" ? "·" : result == "running" ? "…" : "✕",
                      color: result == "pass" ? .success : result == "" || result == "running" ? .secondaryLabel : .destructive,
                      lineLimit: 1, .frame(width: 16, alignment: .center))
              describe(ui, catalog, s.component, catalog.play[Int(record.play.start) + i])
              if result != "" && result != "pass" && result != "running" {
                ui.text(ImText(result), color: .destructive, lineLimit: 1)
              }
            }
          }
        }
      }
    }
  }

  /// A step in words.
  private static func describe(_ ui: ImmediateContext, _ catalog: Catalog, _ component: Int, _ step: PlayStep) {
    switch step {
    case .click(let label): ui.text("click “\(label)”", lineLimit: 1)
    case .hover(let label): ui.text("hover “\(label)”", lineLimit: 1)
    case .expect(let text): ui.text("expect “\(text)” shown", lineLimit: 1)
    case .expectAction(let name): ui.text("expect action “\(name)”", lineLimit: 1)
    case .expectArg(let arg, let value):
      let name = catalog.argNames[Int(catalog.components[component].args.start) + Int(arg)]
      switch value.kind {
      case 0: ui.text("expect \(name) = “\(catalog.textDefaults[Int(value.slot)])”", lineLimit: 1)
      case 1: ui.text("expect \(name) = \(value.number != 0)", lineLimit: 1)
      default: ui.text("expect \(name) = \(value.number, precision: 2)", lineLimit: 1)
      }
    }
  }
}
