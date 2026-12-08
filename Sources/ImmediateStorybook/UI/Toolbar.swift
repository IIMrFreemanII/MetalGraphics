import ImmediateUI
import MetalGraphicsCore

/// The bar over the canvas: Canvas or Docs, the story's name, and Reset. (The canvas settings,
/// appearance, background, width, zoom and outline, are set by the Story menu and the
/// `storybook.*` commands; their controls join this bar with the canvas that draws them.)
enum Toolbar {
  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let theme = ui.theme
    let bar = Style.frame(maxWidth: .infinity, minHeight: 38).padding(horizontal: theme.spacing.md).spacing(theme.spacing.md)
      .background(.barTint).alignment(.leading)
    ui.hstack(bar) {
      ui.id("toolbar") {
        var mode = Int(s.mode)
        if ui.segmented(.empty, selection: &mode, count: 2, .frame(width: 150).help("Mode"), title: { $0 == 0 ? "Canvas" : "Docs" }) {
          s.setMode(mode)
        }
        ui.text("\(s.selection.component) — \(s.selection.story)", role: .headline, lineLimit: 1)
        ui.spacer()
        if ui.button("Reset") { s.resetArgs() }
      }
    }
    ui.divider()
  }
}
