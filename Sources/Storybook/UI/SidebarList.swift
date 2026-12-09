import MetalGraphicsLib
import simd

/// The sidebar's stories: a title per group, a row per component that opens and closes, and a
/// row per story under an open one, the shown one selected. Filtered by the search: a component
/// matching it shows all its stories, a story matching it shows under its component.
///
/// Its rows are made once and kept: an update picks which to show and sets their state, so a
/// component opening or closing animates (the chevron turns, its stories fade in or out and the
/// rows below slide) with the theme's `motion.interaction`. A search or a selection is instant.
final class SidebarList : ModelWatcher {
  static let storyIndent: Float = 18
  static let font = TextFont.system(size: 13)

  override var watched: [String] { ["search", "expanded", "selection"] }
  /// `watched`'s index of `expanded`: the change that animates.
  private static let expandedToken = 1

  /// The rows' column, kept for the sidebar's life inside one scroll view: a change replaces the
  /// rows, not the scroll view, so the sidebar stays where it was scrolled to.
  private var column = VStack(alignment: .leading, spacing: 0)
  private var titles: [StoryGroup: UIElement] = [:]
  private var firstTitles: [StoryGroup: UIElement] = [:]
  private var components: [String: ComponentRows] = [:]
  /// Shown when the search matches nothing; its text is the search's.
  private let empty = Text("").font(.system(size: 12)).foregroundColor(.secondaryLabel)
  private lazy var emptyRow: UIElement = self.empty.padding(10)

  /// One component's rows: its header, and its stories in a block that fades in and out.
  private final class ComponentRows {
    let header: ListRow
    let chevron: AnimatedIcon
    private(set) var stories = VStack(alignment: .leading, spacing: 0)
    private(set) var block: UIElement
    /// Each story's row, by story name, made once.
    var rows: [String: ListRow] = [:]
    var open: Bool

    init(header: ListRow, chevron: AnimatedIcon, open: Bool) {
      self.header = header
      self.chevron = chevron
      self.block = self.stories.transition(.opacity)
      self.open = open
    }

    /// Shows `rows` as its stories, without animation. Before the sidebar is mounted (no
    /// context) the block is made anew around them.
    func setStories(_ rows: [UIElement], _ context: UIContext?) {
      if let context {
        self.stories.replaceChildren(rows, context)
      } else {
        self.stories = VStack(alignment: .leading, spacing: 0) { () -> [UIElement] in return rows }
        self.block = self.stories.transition(.opacity)
      }
    }
  }

  override init() {
    super.init()
    let rows = self.rows(context: nil)
    self.column = VStack(alignment: .leading, spacing: 0) { () -> [UIElement] in return rows }
    self.child = ScrollView(.vertical) {
      self.column
        .font(Self.font)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  override func update(_ token: Int, _ context: UIContext) {
    let animation = token == Self.expandedToken ? context.theme.motion.interaction : nil
    self.column.replaceChildren(self.rows(context: context, animation: animation), context, animation: animation)
  }

  /// The rows to show now, from the kept ones: their state set through `context`, or at
  /// construction (no context) as they are made.
  private func rows(context: UIContext?, animation: UIAnimation? = nil) -> [UIElement] {
    let model = self.model
    let catalog = StoryRegistry.catalog()
    let query = model.search.trimmingCharacters(in: .whitespaces).lowercased()
    var rows: [UIElement] = []
    for group in StoryGroup.allCases {
      var groupRows: [UIElement] = []
      for component in catalog.components where component.group == group {
        let componentMatches = query.isEmpty || component.name.lowercased().contains(query)
        let stories = component.stories.filter { componentMatches || $0.name.lowercased().contains(query) }
        guard !stories.isEmpty else { continue }
        let open = !query.isEmpty || model.expanded.contains(component.name)
        let entry = self.entry(for: component.name, open: open)
        if entry.open != open, let context {
          entry.open = open
          entry.chevron.setActive(open, context, animation: animation)
        }
        groupRows.append(entry.header)
        guard open else { continue }
        var storyRows: [UIElement] = []
        for story in stories {
          let id = component.id(of: story)
          let selected = id == model.selection
          let row = entry.rows[story.name] ?? {
            let row = ListRow(story.name, selected: selected, height: NavigationMetrics.sidebarRowHeight, margin: 0, indent: Self.storyIndent, action: {
              model.select(id, in: StoryRegistry.catalog())
            })
            entry.rows[story.name] = row
            return row
          }()
          if let context { row.setSelected(selected, context) }
          storyRows.append(row)
        }
        // Its stories change without animation: only the block's coming and going animates.
        entry.setStories(storyRows, context)
        groupRows.append(entry.block)
      }
      guard !groupRows.isEmpty else { continue }
      rows.append(self.title(group, first: rows.isEmpty))
      rows.append(contentsOf: groupRows)
    }
    if rows.isEmpty {
      let text = "No stories match “\(model.search)”"
      // Never at construction: the search starts empty, and every group has stories.
      if let context { self.empty.setText(text, context) }
      rows.append(self.emptyRow)
    }
    return rows
  }

  private func entry(for name: String, open: Bool) -> ComponentRows {
    if let entry = self.components[name] { return entry }
    let model = self.model
    let chevron = AnimatedIcon(.chevronRight, active: open)
    let header = ListRow(name, height: NavigationMetrics.sidebarRowHeight, margin: 0, action: {
      if model.expanded.contains(name) { model.expanded.remove(name) } else { model.expanded.insert(name) }
    }, content: {
      chevron.foregroundColor(.secondaryLabel)
    })
    let entry = ComponentRows(header: header, chevron: chevron, open: open)
    self.components[name] = entry
    return entry
  }

  /// A group's title, with room above it unless it is the first shown. Both kinds are kept per
  /// group, so a search that hides the groups above one does not rebuild it.
  private func title(_ group: StoryGroup, first: Bool) -> UIElement {
    if let title = (first ? self.firstTitles : self.titles)[group] { return title }
    let title = SidebarTitle(group.rawValue).padding(Inset(top: first ? 0 : 8))
    if first { self.firstTitles[group] = title } else { self.titles[group] = title }
    return title
  }
}
