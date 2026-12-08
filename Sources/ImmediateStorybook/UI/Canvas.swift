import Foundation
import ImmediateUI
import MetalGraphicsCore

/// The canvas: the shown story drawn with its args, laid out as the story asks, in the canvas
/// settings' appearance, background, width and zoom; or, in Docs mode, the component's docs page
/// (a placeholder until the Docs phase). The story is recorded under the selection's revision,
/// so another story, a reset or an edit in Controls starts its widgets afresh.
///
/// Auto draws the story once, in the window's theme. Light and Dark draw it in a `colorScheme`
/// scope; Both draws two copies side by side, each in its own scope and its own `ui.id` (so each
/// has widgets of its own), over the same args: a change in one shows in the other next frame.
/// The story is recorded in a `capture` ("story", or "story.light" and "story.dark") that the
/// layout outline draws over when it is on.
enum Canvas {
  static let margin: Float = 24

  /// The backgrounds, by `StorybookState.backgrounds`; the last, the wallpaper, is an image.
  static let backgrounds: [float4] = [.contentBackground, .groupedBackground, .windowBackground, .card, .windowBackground]
  static let wallpaper = 4
  /// The widths, by `StorybookState.widths`; 0 is Fit.
  static let widths: [Float] = [0, 320, 480, 600, 800, 1024]

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    if s.mode == 1 {
      ui.vstack(.fill().background(backgrounds[Int(s.background)]).alignment(.center)) {
        ui.text("Docs", role: .title2, color: .secondaryLabel)
      }
    } else {
      story(ui, &s)
    }
  }

  private static func story(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let area = Style.fill().alignment(.topLeading)
    let plain = area.background(backgrounds[Int(s.background)])
    let wallpapered = s.background == UInt8(wallpaper)
    switch s.appearance {
    case 1:
      ui.colorScheme(.light, wallpapered ? area : plain) { copy(ui, &s, "story", caption: nil) }
    case 2:
      ui.colorScheme(.dark, wallpapered ? area : plain) { copy(ui, &s, "story", caption: nil) }
    case 3:
      ui.hstack(.fill().spacing(0)) {
        ui.id("light") {
          ui.colorScheme(.light, wallpapered ? area : plain) { copy(ui, &s, "story.light", caption: "Light") }
        }
        ui.id("dark") {
          ui.colorScheme(.dark, wallpapered ? area : plain) { copy(ui, &s, "story.dark", caption: "Dark") }
        }
      }
    default:
      ui.vstack(wallpapered ? area : plain) { copy(ui, &s, "story", caption: nil) }
    }
    s.noteStoryWrites()
  }

  /// One copy of the story over its background (the wallpaper, when that is the one), with its
  /// caption at the top-leading corner in Both.
  private static func copy(_ ui: ImmediateContext, _ s: inout StorybookState, _ id: ImText, caption: ImText?) {
    ui.zstack(.fill().alignment(.topLeading)) {
      if s.background == UInt8(wallpaper) {
        let handle = ui.loadImage(named: "wallpaper", bundle: .module)
        ui.image(handle, mode: .fill, .fill().hitTesting(false))
      }
      body(ui, &s, id)
      if let caption {
        ui.hstack(.padding(top: 6, leading: 8, bottom: 0, trailing: 0).hitTesting(false)) {
          ui.text(caption, role: .footnote, color: .secondaryLabel)
        }
      }
    }
  }

  /// The story in its layout, at the chosen width and zoom, in the capture `id`.
  private static func body(_ ui: ImmediateContext, _ s: inout StorybookState, _ id: ImText) {
    let catalog = Catalog.shared
    let render = catalog.renderers[Int(catalog.components[s.component].render)]
    let layout = catalog.stories[s.story].layout
    let env = StoryEnv(log: s.actions)
    let width = widths[Int(s.width)]
    let zoomed = s.zoom != 1
    let scale = Float(s.zoom)
    ui.id(s.revision) {
      switch layout {
      case .centered:
        var style = Style()
        if width > 0 { style = style.frame(width: width) }
        if zoomed { style = style.scale(scale).hitTesting(false) }
        ui.vstack(.fill().alignment(.center)) {
          ui.vstack(.padding(margin)) {
            ui.capture(id, style) { render(&s.args, env, ui) }
            if s.outline { ui.outline(captured: id) }
          }
        }
      case .padded:
        var style = width > 0 ? Style.frame(width: width) : Style.frame(maxWidth: .infinity)
        if zoomed { style = style.scale(scale, anchor: float2(0, 0)).hitTesting(false) }
        ui.scroll("storybook.canvas", .fill()) {
          ui.vstack(.frame(maxWidth: .infinity).padding(margin).alignment(.topLeading)) {
            ui.capture(id, style) { render(&s.args, env, ui) }
            if s.outline { ui.outline(captured: id) }
          }
        }
      case .fullscreen:
        var style = Style.fill()
        if zoomed { style = style.scale(scale, anchor: float2(0, 0)).hitTesting(false) }
        ui.vstack(.fill().alignment(.topLeading)) {
          ui.capture(id, style) { render(&s.args, env, ui) }
          if s.outline { ui.outline(captured: id) }
        }
      }
    }
  }
}
