import Foundation
import ImmediateUI
import MetalGraphicsCore

/// The canvas: the shown story drawn with its args, laid out as the story asks, in the canvas
/// settings' appearance, background, width and zoom; or, in Docs mode, the component's docs page.
/// The story is recorded under the selection's revision, so another story, a reset or an edit in
/// Controls starts its widgets afresh.
///
/// Auto draws the story once, in the window's theme. Light and Dark draw it in a `colorScheme`
/// scope; Both draws two copies side by side, each in its own scope and its own `ui.id` (so each
/// has widgets of its own), over the same args: a change in one shows in the other next frame.
/// The story is recorded in a `capture` ("story", or "story.light" and "story.dark") that the
/// layout outline draws over when it is on, the Inspector snapshots and the player looks in (in
/// Both, the light copy).
enum Canvas {
  static let margin: Float = 24

  /// The backgrounds, by `StorybookState.backgrounds`; the last, the wallpaper, is an image.
  static let backgrounds: [float4] = [.contentBackground, .groupedBackground, .windowBackground, .card, .windowBackground]
  static let wallpaper = 4
  /// The widths, by `StorybookState.widths`; 0 is Fit.
  static let widths: [Float] = [0, 320, 480, 600, 800, 1024]
  /// The canvas's area, kept so the Inspector's highlight (in window points) can be placed in it.
  static let areaID: ImText = "storybook.canvas.area"

  /// `inMain`: the canvas is in the window the player's clicks are sent to.
  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState, inMain: Bool = true) {
    if s.mode == 1 {
      DocsPage.frame(ui, &s)
    } else {
      ui.geometry(areaID, .fill()) { _ in story(ui, &s, inMain: inMain) }
      if inMain { s.canvasArea = ui.lastRect(areaID) }
    }
  }

  private static func story(_ ui: ImmediateContext, _ s: inout StorybookState, inMain: Bool) {
    let area = Style.fill().alignment(.topLeading)
    let plain = area.background(backgrounds[Int(s.background)])
    let wallpapered = s.background == UInt8(wallpaper)
    switch s.appearance {
    case 1:
      ui.colorScheme(.light, wallpapered ? area : plain) { copy(ui, &s, "story", caption: nil, inMain: inMain) }
    case 2:
      ui.colorScheme(.dark, wallpapered ? area : plain) { copy(ui, &s, "story", caption: nil, inMain: inMain) }
    case 3:
      ui.hstack(.fill().spacing(0)) {
        ui.id("light") {
          ui.colorScheme(.light, wallpapered ? area : plain) { copy(ui, &s, "story.light", caption: "Light", inMain: inMain) }
        }
        ui.id("dark") {
          ui.colorScheme(.dark, wallpapered ? area : plain) {
            copy(ui, &s, "story.dark", caption: "Dark", inMain: inMain, observed: false)
          }
        }
      }
    default:
      ui.vstack(wallpapered ? area : plain) { copy(ui, &s, "story", caption: nil, inMain: inMain) }
    }
    highlight(ui, &s)
    s.noteStoryWrites()
  }

  /// The Inspector's selected node outlined over the canvas.
  private static func highlight(_ ui: ImmediateContext, _ s: inout StorybookState) {
    guard let rect = s.inspector.selectedRect, let area = ui.lastRect(areaID) else { return }
    ui.box(Style.frame(width: rect.z, height: rect.w).offset(x: rect.x - area.x, y: rect.y - area.y)
      .border(.accent, width: 2).hitTesting(false))
  }

  /// One copy of the story over its background (the wallpaper, when that is the one), with its
  /// caption at the top-leading corner in Both. `observed`: the Inspector and the player look at
  /// this copy.
  private static func copy(
    _ ui: ImmediateContext, _ s: inout StorybookState, _ id: ImText, caption: ImText?, inMain: Bool, observed: Bool = true
  ) {
    ui.zstack(.fill().alignment(.topLeading)) {
      if s.background == UInt8(wallpaper) {
        let handle = ui.loadImage(named: "wallpaper", bundle: .module)
        ui.image(handle, mode: .fill, .fill().hitTesting(false))
      }
      body(ui, &s, id, inMain: inMain, observed: observed)
      if let caption {
        ui.hstack(.padding(top: 6, leading: 8, bottom: 0, trailing: 0).hitTesting(false)) {
          ui.text(caption, role: .footnote, color: .secondaryLabel)
        }
      }
    }
  }

  /// The story in its layout, at the chosen width and zoom, in the capture `id`.
  private static func body(_ ui: ImmediateContext, _ s: inout StorybookState, _ id: ImText, inMain: Bool, observed: Bool) {
    let catalog = Catalog.shared
    let render = catalog.runners[Int(catalog.components[s.component].render)].run
    let layout = catalog.stories[s.story].layout
    let env = StoryEnv(log: s.actions, replays: s.replayCounter, revision: s.revision)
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
            record(ui, &s, id, style, render, env, inMain: inMain, observed: observed)
          }
        }
      case .padded:
        var style = width > 0 ? Style.frame(width: width) : Style.frame(maxWidth: .infinity)
        if zoomed { style = style.scale(scale, anchor: float2(0, 0)).hitTesting(false) }
        ui.scroll("storybook.canvas", .fill()) {
          ui.vstack(.frame(maxWidth: .infinity).padding(margin).alignment(.topLeading)) {
            record(ui, &s, id, style, render, env, inMain: inMain, observed: observed)
          }
        }
      case .fullscreen:
        var style = Style.fill()
        if zoomed { style = style.scale(scale, anchor: float2(0, 0)).hitTesting(false) }
        ui.vstack(.fill().alignment(.topLeading)) {
          record(ui, &s, id, style, render, env, inMain: inMain, observed: observed)
        }
      }
    }
  }

  /// The story in its capture, then what looks at the capture: the layout outline, the
  /// Inspector's snapshot and the play function's next step. All at the id nesting the capture
  /// was recorded at, which the capture's lookups need.
  private static func record(
    _ ui: ImmediateContext, _ s: inout StorybookState, _ id: ImText, _ style: Style, _ render: StoryRender, _ env: StoryEnv,
    inMain: Bool, observed: Bool
  ) {
    ui.capture(id, style) { render(&s.args, env, ui) }
    if s.outline { ui.outline(captured: id) }
    guard observed else { return }
    if inMain { s.storyRect = ui.capturedRect(id) }
    if s.snapshotWanted {
      let model = s.inspector
      if model.revision != s.revision {
        model.selection = nil
        model.revision = s.revision
      }
      ui.snapshot(captured: id, into: &model.snapshot)
      // The snapshot is of last frame: one more when the nodes moved, until they stand still.
      if model.refresh() { ui.requestFrame() }
    }
    Player.advance(ui, &s, capture: id, canSend: inMain)
  }
}
