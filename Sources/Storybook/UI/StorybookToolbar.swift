import MetalGraphicsLib
import ReactiveUI

/// The toolbar's items, in the detail column's bar beside the story's name: Canvas or Docs, and
/// the appearance.
@Component
final class StorybookToolbarLeading : SingleChildElement {
  @Bindable let model: StorybookModel = .shared

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 10) {
      Picker("", selection: $model.mode) {
        Text("Canvas").tag(CanvasMode.canvas)
        Text("Docs").tag(CanvasMode.docs)
      }
      .pickerStyle(.segmented)
      Picker("", selection: $model.appearance) {
        Text("Auto").tag(CanvasAppearance.window)
        Text("Light").tag(CanvasAppearance.light)
        Text("Dark").tag(CanvasAppearance.dark)
        Text("Both").tag(CanvasAppearance.sideBySide)
      }
      .pickerStyle(.segmented)
    }
  }
}

/// The canvas's own settings, in a row over it (as Storybook on the web keeps its canvas tools
/// over the preview): the background, the width, the zoom, the layout outline and, at the
/// trailing edge, Reset. Not in the title row, which is too narrow for them beside the title.
enum CanvasToolbar {
  static func make() -> UIElement {
    CanvasToolbarItems()
      .padding(FindBarMetrics.inset)
      .frame(maxWidth: .infinity, minHeight: FindBarMetrics.height, maxHeight: FindBarMetrics.height, alignment: .leading)
      .background(FindBarMetrics.background)
  }

  /// The row, its hairline and the canvas under it: the canvas panel's content.
  static func over(_ canvas: UIElement) -> UIElement {
    VStack(spacing: 0) {
      Self.make()
      Rectangle(.separator).frame(maxWidth: .infinity, minHeight: 0.5, maxHeight: 0.5)
      canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

/// The canvas row's items. Each is bound to the model; the canvas keeps them in the window's
/// storage.
@Component
final class CanvasToolbarItems : SingleChildElement {
  @Bindable let model: StorybookModel = .shared

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: FindBarMetrics.spacing) {
      Picker("", selection: $model.background) {
        Text("Content").tag(CanvasBackground.content)
        Text("Grouped").tag(CanvasBackground.grouped)
        Text("Window").tag(CanvasBackground.window)
        Text("Card").tag(CanvasBackground.card)
        Text("Wallpaper").tag(CanvasBackground.wallpaper)
      }
      Picker("", selection: $model.viewport) {
        Text("Fit").tag(Viewport.fit)
        Text("320").tag(Viewport.w320)
        Text("480").tag(Viewport.w480)
        Text("600").tag(Viewport.w600)
        Text("800").tag(Viewport.w800)
        Text("1024").tag(Viewport.w1024)
      }
      Picker("", selection: $model.zoom) {
        Text("50%").tag(0.5)
        Text("75%").tag(0.75)
        Text("100%").tag(1.0)
        Text("125%").tag(1.25)
        Text("150%").tag(1.5)
        Text("200%").tag(2.0)
      }
      ToggleChip("Outline", isOn: $model.outline)
      Spacer()
      Button("Reset") { self.model.resetArgs(in: StoryRegistry.catalog()) }
        .buttonStyle(.bordered)
    }
  }
}
