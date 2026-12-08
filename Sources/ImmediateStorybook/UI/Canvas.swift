import ImmediateUI
import MetalGraphicsCore

/// The canvas: the shown story drawn with its args, laid out as the story asks; or, in Docs
/// mode, the component's docs page (a placeholder until the Docs phase). The story is recorded
/// under the selection's revision, so another story, a reset or an edit in Controls starts its
/// widgets afresh.
enum Canvas {
  static let margin: Float = 24

  static let backgrounds: [float4] = [.contentBackground, .groupedBackground, .windowBackground, .card, .windowBackground]

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let canvas = Style.fill().background(backgrounds[Int(s.background)]).alignment(.topLeading)
    ui.vstack(canvas) {
      if s.mode == 1 {
        ui.vstack(.fill().alignment(.center)) {
          ui.text("Docs", role: .title2, color: .secondaryLabel)
        }
      } else {
        story(ui, &s)
      }
    }
  }

  private static func story(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let catalog = Catalog.shared
    let render = catalog.renderers[Int(catalog.components[s.component].render)]
    let layout = catalog.stories[s.story].layout
    let env = StoryEnv(log: s.actions)
    ui.id(s.revision) {
      switch layout {
      case .centered:
        ui.vstack(.fill().alignment(.center)) {
          ui.vstack(.padding(margin)) { render(&s.args, env, ui) }
        }
      case .padded:
        ui.scroll("storybook.canvas", .fill()) {
          ui.vstack(.frame(maxWidth: .infinity).padding(margin).alignment(.topLeading)) { render(&s.args, env, ui) }
        }
      case .fullscreen:
        ui.vstack(.fill().alignment(.topLeading)) { render(&s.args, env, ui) }
      }
    }
    s.noteStoryWrites()
  }
}
