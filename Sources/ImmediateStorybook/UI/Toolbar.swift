import ImmediateUI
import MetalGraphicsCore

/// The bar over the canvas: Canvas or Docs, the story's name, the canvas settings (appearance,
/// background, width, zoom, outline) and Reset. Each control calls the `StorybookState` setter the
/// Story menu and the `storybook.*` commands call. Picker titles are static, so a frame records
/// the bar without allocating.
enum Toolbar {
  static let appearances: [ImText] = ["Auto", "Light", "Dark", "Both"]
  static let backgrounds: [ImText] = ["Content", "Grouped", "Window", "Card", "Wallpaper"]
  static let widths: [ImText] = ["Fit", "320", "480", "600", "800", "1024"]

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let theme = ui.theme
    let bar = Style.frame(maxWidth: .infinity, minHeight: 38).padding(horizontal: theme.spacing.md).spacing(theme.spacing.sm)
      .background(.barTint).alignment(.leading)
    ui.hstack(bar) {
      ui.id("toolbar") {
        var mode = Int(s.mode)
        if ui.segmented(.empty, selection: &mode, count: 2, .frame(width: 130).help("Mode"), title: { $0 == 0 ? "Canvas" : "Docs" }) {
          s.setMode(mode)
        }
        ui.text("\(s.selection.component) — \(s.selection.story)", role: .headline, lineLimit: 1)
        ui.spacer()
        if s.mode == 0 { settings(ui, &s) }
        if ui.button("Reset") { s.resetArgs() }
      }
    }
    ui.divider()
  }

  /// The canvas settings, which Docs does not use.
  private static func settings(_ ui: ImmediateContext, _ s: inout StorybookState) {
    var appearance = Int(s.appearance)
    ui.id("appearance") {
      if ui.picker(.empty, selection: &appearance, count: appearances.count, .help("Appearance"), title: { appearances[$0] }) {
        s.setAppearance(appearance)
      }
    }
    var background = Int(s.background)
    ui.id("background") {
      if ui.picker(.empty, selection: &background, count: backgrounds.count, .help("Background"), title: { backgrounds[$0] }) {
        s.setBackground(background)
      }
    }
    var width = Int(s.width)
    ui.id("width") {
      if ui.picker(.empty, selection: &width, count: widths.count, .help("Width"), title: { widths[$0] }) {
        s.setWidth(width)
      }
    }
    ui.hstack(.spacing(2)) {
      if ui.button("\u{2212}", .help("Zoom Out")) { s.stepZoom(-1) }
      ui.text("\(Int((s.zoom * 100).rounded()))%", role: .footnote, color: .secondaryLabel, .frame(width: 40, alignment: .center))
      if ui.button("+", .help("Zoom In")) { s.stepZoom(1) }
    }
    var outline = s.outline
    if ui.toggleChip("Outline", isOn: &outline) { s.setOutline(outline) }
  }
}
