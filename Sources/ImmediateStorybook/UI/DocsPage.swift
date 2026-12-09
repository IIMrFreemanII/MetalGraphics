import Foundation
import ImmediateUI
import MetalGraphicsCore

/// What the Docs page keeps for the component it shows: each story's own args (the defaults and
/// the story's overrides, built once), the snippet editor of each, and the props table's cells.
/// Rebuilt when the component changes, never per frame. Specimens write into these args, not the
/// selection's, and log to a log of their own, so the Actions panel stays as it was.
final class DocsCache: @unchecked Sendable {
  private(set) var component = -1
  var args: [StoryArgs] = []
  var snippets: [SnippetEditor] = []
  let log = ActionLog()
  /// The props table, a row per arg: name, type, default, description.
  var names: [ImText] = []
  var types: [ImText] = []
  var defaults: [ImText] = []
  var summaries: [ImText] = []

  func prepare(component: Int) {
    guard self.component != component else { return }
    self.component = component
    let catalog = Catalog.shared
    let record = catalog.components[component]
    self.args = record.stories.range.map { catalog.makeArgs(component: component, story: $0) }
    self.snippets = record.stories.range.map { _ in SnippetEditor() }
    self.names = []
    self.types = []
    self.defaults = []
    self.summaries = []
    var base = StoryArgs(values: [], texts: [])
    for a in record.args.range {
      var value = catalog.argTypes[a].initial
      if value.kind == 0 {
        base.texts.append(catalog.textDefaults[Int(value.slot)])
        value.slot = Int32(base.texts.count - 1)
      }
      base.values.append(value)
    }
    for (i, a) in record.args.range.enumerated() {
      let type = catalog.argTypes[a]
      self.names.append(type.name)
      self.summaries.append(type.summary)
      self.types.append(ImText(Self.typeName(type.control, catalog)))
      self.defaults.append(ImText(catalog.display(base, component: component, index: i)))
    }
  }

  /// The type the Docs table names for an arg, as the retained Storybook does.
  static func typeName(_ control: ControlKind, _ catalog: Catalog) -> String {
    switch control {
    case .text: "String"
    case .lines: "[String]"
    case .bool: "Bool"
    case .number: "Float"
    case .options(let range):
      range.count <= 6 ? catalog.optionNames[range.range].joined(separator: " | ") : "one of \(range.count)"
    case .date: "Date"
    case .color: "float4"
    }
  }
}

/// The docs page of the shown component, in Docs mode: what it is, where it lives, its props,
/// and each story in light and dark with the Swift that makes it.
///
/// Only the stories in view are recorded: each is a `measured` block, and one whose last rect is
/// more than a screen away from the scroll view's is a placeholder of its last height instead.
/// A story comes into view one frame after it scrolls near (the margin keeps that frame off
/// screen); the first frame records them all, which measures them.
enum DocsPage {
  static let maxWidth: Float = 900
  static let columns: [Float] = [130, 200, 130]
  /// How far out of the scroll view, in its own heights, a story is still recorded.
  static let margin: Float = 1

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let catalog = Catalog.shared
    let theme = ui.theme
    let component = s.component
    let record = catalog.components[component]
    let cache = s.docs
    cache.prepare(component: component)
    let page = Style().frame(maxWidth: maxWidth).padding(horizontal: 32, vertical: 28).spacing(theme.spacing.md).alignment(.topLeading)
    ui.id("docs") {
      ui.vstack(.fill().background(.contentBackground)) {
        ui.scroll("docs.scroll", .fill()) {
          ui.vstack(.frame(maxWidth: .infinity).alignment(.top)) {
            ui.vstack(page) {
              ui.text(record.name, role: .title)
              ui.text(record.summary, color: .secondaryLabel)
              ui.hstack(.spacing(6)) {
                ui.text(record.group.title, role: .footnote, color: .secondaryLabel)
                ui.text("·", role: .footnote, color: .tertiaryLabel)
                ui.text(record.source, role: .monoSmall, color: .secondaryLabel)
              }
              if record.args.count > 0 { props(ui, cache) }
              ui.text("Stories", role: .headline, .padding(top: 8))
              let viewport = ui.scrollViewport("docs.scroll")
              for i in 0 ..< Int(record.stories.count) {
                ui.id(index: i) {
                  if let viewport, let last = ui.lastRect("story"), !Self.isNear(last, viewport) {
                    ui.measuredPlaceholder("story", height: last.w, .frame(maxWidth: .infinity))
                  } else {
                    ui.measured("story", .frame(maxWidth: .infinity).spacing(theme.spacing.md).alignment(.topLeading)) {
                      story(ui, cache, component, i, global: Int(record.stories.start) + i)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  /// Whether a story laid out at `rect` is within `margin` heights of the scroll view's `viewport`.
  static func isNear(_ rect: float4, _ viewport: float4) -> Bool {
    let reach = viewport.w * margin
    return rect.y + rect.w >= viewport.y - reach && rect.y <= viewport.y + viewport.w + reach
  }

  // MARK: Props

  private static func props(_ ui: ImmediateContext, _ cache: DocsCache) {
    let theme = ui.theme
    ui.text("Props", role: .headline, .padding(top: 8))
    var selection: Int? = nil
    var sort: TableSort? = nil
    let rows = cache.names.count
    let height = ListMetrics.rowHeight * Float(rows + 1) + 2
    ui.vstack(.frame(maxWidth: .infinity).frame(height: height).background(.card).cornerRadius(theme.radii.lg).clipped()) {
      ui.table("docs.props", rows: rows, columns: 4, selection: &selection, sort: &sort, .fill(),
               header: { ["Name", "Type", "Default", "Description"][$0] },
               width: { $0 < 3 ? columns[$0] : 300 }) { row, column in
        switch column {
        case 0: ui.text(cache.names[row], role: .monoSmall, lineLimit: 1)
        case 1: ui.text(cache.types[row], role: .monoSmall, color: .secondaryLabel, lineLimit: 1)
        case 2: ui.text(cache.defaults[row], role: .monoSmall, color: .secondaryLabel, lineLimit: 1)
        default: ui.text(cache.summaries[row], role: .footnote, lineLimit: 1)
        }
      }
    }
  }

  // MARK: Stories

  private static func story(_ ui: ImmediateContext, _ cache: DocsCache, _ component: Int, _ i: Int, global: Int) {
    let catalog = Catalog.shared
    let theme = ui.theme
    ui.text(ImText(catalog.storyNames[global]), role: .headline)
    ui.hstack(.frame(maxWidth: .infinity).spacing(1).background(.separator).cornerRadius(theme.radii.lg).clipped()) {
      specimen(ui, cache, component, i, global, .light, "light")
      specimen(ui, cache, component, i, global, .dark, "dark")
    }
    let snippet = cache.snippets[i]
    snippet.update(component: component, args: cache.args[i])
    let lineHeight = (theme.typography.mono.size * 1.25).rounded(.up)
    let height = Float(max(1, snippet.editor.document.lineCount)) * lineHeight + 2 * theme.spacing.sm
    ui.vstack(.frame(maxWidth: .infinity).frame(height: height).background(.card).cornerRadius(theme.radii.sm).clipped()) {
      ui.textEditor("Snippet", editor: snippet.editor, .fill())
    }
  }

  /// The story drawn once in `appearance`, over its own background, with args of its own to this
  /// story and widgets of its own to this specimen: a write shows in the other specimen next frame.
  private static func specimen(
    _ ui: ImmediateContext, _ cache: DocsCache, _ component: Int, _ i: Int, _ global: Int, _ appearance: Appearance, _ id: String
  ) {
    let catalog = Catalog.shared
    let layout = catalog.stories[global].layout
    let style = Style.frame(maxWidth: .infinity, minHeight: layout == .fullscreen ? 240 : 80)
      .padding(20).background(.contentBackground).alignment(layout == .centered ? .center : .topLeading)
    let render = catalog.runners[Int(catalog.components[component].render)].run
    let env = StoryEnv(log: cache.log)
    ui.id(id) {
      ui.colorScheme(appearance, style) {
        let before = cache.args[i]
        render(&cache.args[i], env, ui)
        if cache.args[i] != before { ui.requestFrame() }
      }
    }
  }
}
