import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// The chat list that unfolds under the Chat column's header: a search field, a row per chat
/// (title, and the time of its last change as the detail), the 4 newest first and "Show all n".
/// A click selects a chat; a right click renames it in place or deletes it after a
/// confirmation. Rows are rebuilt only when what they show changes, never per frame.
public final class ChatListView: SingleChildElement {
  public static let collapsedCount = 4
  public static let rowHeight: Float = 26

  /// What one row shows, to tell whether it needs rebuilding.
  struct Row: Equatable {
    var id: UUID
    var title: String
    var detail: String
    var selected: Bool
    var editing: Bool
  }

  public var onSelect: ((UUID) -> Void)?
  /// A rename was committed; nil or empty clears the custom title.
  public var onRename: ((UUID, String?) -> Void)?
  public var onDelete: ((UUID) -> Void)?
  /// "Export as Markdown…" was chosen for a chat.
  public var onExport: ((UUID) -> Void)?
  /// The chats whose messages contain the search text (`AgentChatStore.chatIDs(matching:)`).
  private let contentMatches: @Sendable (String) -> Set<UUID>

  private let search = TextField("", text: "", prompt: "Search chats").leadingIcon(.magnifier)
  private let rows = VStack(alignment: .leading, spacing: 0)
  private let moreSlot = SingleChildElement()
  private let renameField = TextField("", text: "", prompt: "Chat title")
  private var dialog: PresentationElement!
  private weak var context: UIContext?

  private var summaries: [AgentChatStore.ChatSummary] = []
  private var selectedID: UUID?
  private var query = ""
  private var showsAll = false
  private var editing: UUID?
  private var renameFocused = false
  private var pendingDelete: UUID?
  private var shown: [Row] = []
  private var shownMore: Int?
  private var shownEmpty = false
  private let emptyText = Text("No chats match").font(.callout).foregroundColor(.secondaryLabel)
  private let formatter = DateComponentsFormatter()
  private let dayFormatter = DateFormatter()
  private let weekdayFormatter = DateFormatter()

  public init(contentMatches: @escaping @Sendable (String) -> Set<UUID> = { _ in [] }) {
    self.contentMatches = contentMatches
    super.init()
    let spacing = Theme.current.spacing
    formatter.allowedUnits = [.minute, .hour]
    formatter.unitsStyle = .short
    formatter.maximumUnitCount = 1
    dayFormatter.setLocalizedDateFormatFromTemplate("MMM d")
    weekdayFormatter.setLocalizedDateFormatFromTemplate("EEE")

    search.onTextChange = { [weak self] value in
      guard let self, let context else { return }
      search.setText(value, context)
      query = value
      rebuild(context, now: Date())
    }
    renameField.onTextChange = { [weak self] value in
      guard let self, let context else { return }
      renameField.setText(value, context)
    }
    renameField.onSubmit = { [weak self] in self?.commitRename() }
    renameField.onEditingChanged = { [weak self] focused in
      guard let self else { return }
      if focused { renameFocused = true } else if renameFocused { cancelRename() }
    }

    let content = VStack(alignment: .leading, spacing: 0) {
      search.padding(Inset(left: spacing.md, top: spacing.sm, right: spacing.md, bottom: spacing.xs))
      rows
      moreSlot.padding(Inset(horizontal: spacing.md))
      Divider(thickness: 0.5)
    }.frame(maxWidth: .infinity, alignment: .leading).background(.windowBackground)
    moreSlot.child = EmptyElement()
    dialog = content.alert(
      "Delete chat?",
      isPresented: Binding(get: { [weak self] in self?.pendingDelete != nil }, set: { [weak self] value in
        if !value { self?.pendingDelete = nil }
      })
    ) { [weak self] in
      Button("Delete", role: .destructive) { [weak self] in
        guard let self, let id = pendingDelete else { return }
        pendingDelete = nil
        onDelete?(id)
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The chat and its renders are removed. This cannot be undone.")
    }
    child = dialog
  }

  public override func mount(_ context: UIContext) {
    self.context = context
    super.mount(context)
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
    super.unmount(context)
  }

  // MARK: - Showing

  /// Takes the store's chats. `now` dates the relative times.
  public func update(_ summaries: [AgentChatStore.ChatSummary], selected: UUID, now: Date, _ context: UIContext) {
    self.summaries = summaries
    selectedID = selected
    rebuild(context, now: now)
  }

  /// Folds the list back to its start: no search, the newest 4, nothing being renamed.
  public func reset(_ context: UIContext) {
    query = ""
    search.setText("", context)
    showsAll = false
    editing = nil
    rebuild(context, now: Date())
  }

  /// Focuses the search field.
  public func focusSearch(_ context: UIContext) {
    search.setFocused(true, context)
  }

  public var isRenaming: Bool { editing != nil }

  /// The chats a search and "Show all" leave: newest first.
  private func visible() -> (chats: [AgentChatStore.ChatSummary], hidden: Int, inMessages: Set<UUID>) {
    let sorted = summaries.sorted { $0.updated > $1.updated }
    let needle = query.trimmingCharacters(in: .whitespaces)
    if !needle.isEmpty {
      let inText = contentMatches(needle)
      var inMessages: Set<UUID> = []
      let kept = sorted.filter { chat in
        if chat.title.localizedCaseInsensitiveContains(needle) { return true }
        guard inText.contains(chat.id) else { return false }
        inMessages.insert(chat.id)
        return true
      }
      return (kept, 0, inMessages)
    }
    guard !showsAll, sorted.count > Self.collapsedCount else { return (sorted, 0, []) }
    return (Array(sorted.prefix(Self.collapsedCount)), sorted.count, [])
  }

  private func rebuild(_ context: UIContext, now: Date) {
    let (chats, total, inMessages) = visible()
    let next = chats.map {
      Row(id: $0.id, title: $0.title, detail: inMessages.contains($0.id) ? "in messages" : timeLabel($0.updated, now: now), selected: $0.id == selectedID, editing: $0.id == editing)
    }
    if next != shown {
      shown = next
      var children: [UIElement] = next.map { makeRow($0) }
      if next.isEmpty { children = [emptyText.padding(Inset(vertical: Theme.current.spacing.xs, horizontal: Theme.current.spacing.md))] }
      rows.replaceChildren(children, context)
    }
    let more = total > 0 ? total : nil
    if more != shownMore {
      shownMore = more
      if let more {
        moreSlot.setChild(HStack(spacing: 0) {
          Spacer()
          Button("Show all \(more)") { [weak self] in
            guard let self, let live = self.context else { return }
            showsAll = true
            rebuild(live, now: Date())
          }.buttonStyle(.borderless)
        }.frame(maxWidth: .infinity), context)
      } else {
        moreSlot.setChild(EmptyElement(), context)
      }
    }
  }

  private func makeRow(_ row: Row) -> UIElement {
    let spacing = Theme.current.spacing
    if row.editing {
      return renameField.padding(Inset(vertical: 1, horizontal: spacing.md))
        .onKeyPress(.escape) { [weak self] in
          self?.cancelRename()
          return .handled
        }
    }
    let id = row.id
    return ListRow(row.title, detail: row.detail, selected: row.selected, height: Self.rowHeight, margin: spacing.xxs, action: { [weak self] in
      self?.onSelect?(id)
    }).contextMenu { [weak self] in
      MenuItem("Rename…") { self?.beginRename(id) }
      MenuItem("Export as Markdown…") { self?.onExport?(id) }
      MenuItem("Delete…", role: .destructive) { self?.askDelete(id) }
    }
  }

  // MARK: - Rename and delete

  public func beginRename(_ id: UUID) {
    guard let context, let chat = summaries.first(where: { $0.id == id }) else { return }
    editing = id
    renameFocused = false
    renameField.setText(chat.title, context)
    rebuild(context, now: Date())
    context.afterLayout { [weak self, weak context] in
      guard let self, let context, editing == id else { return }
      renameField.setFocused(true, context)
    }
  }

  private func commitRename() {
    guard let context, let id = editing else { return }
    let title = renameField.text
    editing = nil
    renameFocused = false
    onRename?(id, title)
    rebuild(context, now: Date())
  }

  private func cancelRename() {
    guard let context, editing != nil else { return }
    editing = nil
    renameFocused = false
    rebuild(context, now: Date())
  }

  public func askDelete(_ id: UUID) {
    guard let context, let chat = summaries.first(where: { $0.id == id }) else { return }
    pendingDelete = id
    dialog.setTitle("Delete “\(chat.title)”?", context)
    dialog.setIsPresented(true, context)
  }

  // MARK: - Times

  /// "now", "2 min", "3 hr", "Yesterday", a weekday within the week, else a short date.
  public func timeLabel(_ date: Date, now: Date) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "now" }
    let calendar = Calendar.current
    if seconds < 6 * 3600 || calendar.isDate(date, inSameDayAs: now) {
      return formatter.string(from: seconds) ?? ""
    }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    if seconds < 6 * 86_400 { return weekdayFormatter.string(from: date) }
    return dayFormatter.string(from: date)
  }
}
