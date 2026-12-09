import ImmediateUI
import MetalGraphicsCore

/// The sidebar's content, as the retained `StorybookRoot` and `SidebarList` lay it out: its title,
/// a search field with a magnifier over the stories, a title per group, a row per component led
/// by a chevron that opens and closes it, and an indented row per story under an open one, the
/// shown one selected. A component matching the search shows all its stories, a story matching it shows
/// under its component; a search opens everything it finds.
///
/// The rows sit in one scroll view with a fixed id, so opening a group never moves the scroll.
/// Opening or closing a component animates as the retained sidebar does: the chevron turns, its
/// stories fade, and the rows below slide while their block grows or shrinks. A search, which
/// opens everything it finds, is instant.
enum Sidebar {
  /// The stories' indent: the width of the gap before their rows.
  static let storyIndent: Float = 18

  /// A row's height: the retained `NavigationMetrics.sidebarRowHeight`.
  static let rowHeight: Float = 26

  /// How long a component takes to open or close: the theme's `motion.interaction` (0.18 s ease
  /// out), as the retained sidebar's `SidebarList` animates it.
  static let revealDuration: Double = 0.18

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let catalog = Catalog.shared
    // The window's translucent title bar sits over the sidebar's top: clear of the traffic lights.
    ui.box(.frame(height: TitleBarInsets.standard.top - 8))
    ui.sidebarSection("Storybook")
    ui.box(.frame(maxWidth: .infinity).padding(top: 0, leading: 4, bottom: 8, trailing: 4)) {
      ui.textField("Search Stories", text: &s.search, prompt: "Search", icon: .magnifier, .frame(maxWidth: .infinity))
    }
    let query = s.search.isEmpty ? "" : s.search.trimmingCharacters(in: .whitespaces).lowercased()
    var shown = 0
    ui.scroll("storybook.sidebar", .fill()) {
      ui.vstack(.frame(maxWidth: .infinity).alignment(.topLeading)) {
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
          ui.id(index: c) {
            if group != component.group {
              group = component.group
              // A group's title, apart from the one above it.
              if shown > 0 { ui.box(.frame(height: 8)) }
              ui.sidebarSection(component.group.title)
            }
            shown += 1
            // The component: a row led by a chevron that turns down while it is open.
            let open = !query.isEmpty || s.expanded[c]
            let row = ui.listRow(component.name, height: rowHeight) {
              ui.animatedIcon(.chevronRight, active: open, color: .secondaryLabel)
            }
            if row.clicked {
              s.expanded[c].toggle()
            }
            // 0 closed, 1 open: follows the click alone, so a search never animates.
            let reveal = ui.animated("reveal", to: s.expanded[c] ? 1 : 0, duration: revealDuration, curve: .easeOut)
            let shownFraction: Float = query.isEmpty ? reveal : 1
            guard open || shownFraction > 0 else { return }
            var count = 0
            for story in component.stories.range where componentMatches || catalog.storyNames[story].lowercased().contains(query) {
              count += 1
            }
            // The stories, in a block as tall as the fraction shown and as opaque: what is below slides.
            let height = Float(count) * rowHeight * shownFraction
            ui.box(.frame(height: height).fill(.horizontal).alignment(.topLeading).clipped().opacity(shownFraction)) {
              ui.vstack(.frame(maxWidth: .infinity).alignment(.topLeading)) {
                for story in component.stories.range {
                  guard componentMatches || catalog.storyNames[story].lowercased().contains(query) else { continue }
                  ui.id(index: story) {
                    let selected = s.story == story && s.component == c
                    if ui.listRow(catalog.stories[story].name, selected: selected, height: rowHeight, indent: storyIndent).clicked {
                      s.select(catalog.id(ofStory: story))
                    }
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
