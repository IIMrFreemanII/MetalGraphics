import ImmediateUI
import MetalGraphicsCore

/// The sidebar's content: a search field over the stories, a title per group, a row per
/// component that opens and closes, and a row per story under an open one, the shown one
/// selected. A component matching the search shows all its stories, a story matching it shows
/// under its component; a search opens everything it finds.
///
/// The rows sit in one scroll view with a fixed id, so opening a group never moves the scroll.
enum Sidebar {
  /// The stories' indent: the width of the gap before their rows.
  static let storyIndent: Float = 18

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let catalog = Catalog.shared
    // The window's translucent title bar sits over the sidebar's top: clear of the traffic lights.
    ui.box(.frame(height: TitleBarInsets.standard.top - 8))
    ui.textField("Search Stories", text: &s.search, prompt: "Search", .frame(maxWidth: .infinity))
    let query = s.search.isEmpty ? "" : s.search.trimmingCharacters(in: .whitespaces).lowercased()
    var shown = 0
    ui.scroll("storybook.sidebar", .fill()) {
      ui.vstack(.frame(maxWidth: .infinity).spacing(ui.theme.spacing.xxxs).alignment(.topLeading)) {
        var group: StoryGroup?
        for c in 0 ..< catalog.components.count {
          let component = catalog.components[c]
          let name = catalog.componentNames[c]
          let componentMatches = query.isEmpty || name.lowercased().contains(query)
          var any = componentMatches
          if !any {
            for story in component.stories.range where catalog.storyNames[story].lowercased().contains(query) { any = true; break }
          }
          guard any else { continue }
          shown += 1
          ui.id(index: c) {
            if group != component.group {
              group = component.group
              ui.sidebarSection(component.group.title)
            }
            if ui.sidebarLink(component.name, selected: false) {
              s.expanded[c].toggle()
              if s.component != c { s.select(catalog.id(ofStory: Int(component.stories.start))) }
            }
            guard !query.isEmpty || s.expanded[c] else { return }
            for story in component.stories.range {
              guard componentMatches || catalog.storyNames[story].lowercased().contains(query) else { continue }
              ui.id(index: story) {
                ui.hstack(.frame(maxWidth: .infinity).alignment(.leading)) {
                  ui.box(.frame(width: storyIndent))
                  if ui.sidebarLink(catalog.stories[story].name, selected: s.story == story && s.component == c) {
                    s.select(catalog.id(ofStory: story))
                  }
                }
              }
            }
          }
        }
        if shown == 0 {
          ui.text("No stories match “\(s.search)”", role: .footnote, color: .secondaryLabel, .padding(10))
        }
      }
    }
  }
}
