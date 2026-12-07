import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering
import MetalGraphicsAutomation
import simd

/// ModelObservers delivers changes to each panel on the thread where it mounted.
class DocumentPanel: SingleChildElement {
  let document: SceneDocument
  private(set) weak var context: UIContext?

  override init() {
    document = .shared
    super.init()
  }

  /// A panel over another document, for tests.
  init(document: SceneDocument) {
    self.document = document
    super.init()
  }

  override func mount(_ context: UIContext) {
    self.context = context
    document.changes.add(self, token: 0)
  }

  override func onMount(_ context: UIContext) { refresh(document.snapshot, context) }

  override func unmount(_ context: UIContext) {
    document.changes.remove(self)
    self.context = nil
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    refresh(document.snapshot, context)
  }

  func refresh(_ state: SceneDocument.State, _ context: UIContext) {}
}

// MARK: - Shared pieces of the rail panels

/// The 36 pt row on top of every rail panel: the title, a count or detail, and an optional
/// trailing control, with a 0.5 pt separator under it.
final class PanelHeader: SingleChildElement {
  private let detailText: Text
  private(set) var detail: String

  init(_ title: String, detail: String = "", trailing: UIElement? = nil) {
    self.detail = detail
    detailText = Text(detail).font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
    super.init()
    child = VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(title).font(.headline).lineLimit(1)
        detailText
        Spacer()
        if let trailing { trailing }
      }.padding(Inset(horizontal: 10)).frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
      Divider(thickness: 0.5)
    }
  }

  func setDetail(_ value: String, _ context: UIContext) {
    guard value != detail else { return }
    detail = value
    detailText.setText(value, context)
  }
}

/// A borderless "+" (or other icon) button that opens a menu of `items` under it. The items are
/// made afresh each time it opens. `Menu` takes a title, not an icon, so this is a `Button` over
/// a `ContextMenuElement`, opened by hand.
final class IconMenuButton: SingleChildElement {
  private(set) var menu: ContextMenuElement!
  private(set) var button: Button!

  init(icon: ThemeIcon = .plus, help: String, @UIElementBuilder items: @escaping () -> [UIElement]) {
    super.init()
    let button = Button(action: { [weak self] in self?.menu.open() }) { Image(icon: icon) }.buttonStyle(.borderless)
    self.button = button
    menu = button.contextMenu(items)
    child = menu.help(help)
  }
}

/// One row of the Outliner or the Lights list: a `ListRow` with a kind badge, that turns into a
/// text field for renaming in place. Click or double-click reports through `onActivate`; the
/// rename commits on Return or when focus leaves, and cancels on Escape. A row is draggable as
/// its reference and has a context menu.
final class NamedRow: SingleChildElement {
  let id: UUID
  private(set) var name: String
  private let row: ListRow
  private let badge: KindBadge
  private let letter: String
  private var badgeColor: float4
  private var normal: UIElement!
  private var editing: (field: TextField, token: Int)?
  private var tokens = 0
  private weak var context: UIContext?
  /// A click: the input says whether it was a double click or had ⌘ held.
  var onActivate: ((Input) -> Void)? { didSet { row.onActivate = onActivate } }
  /// The renamed text, on commit.
  var onRename: ((String) -> Void)?

  var isRenaming: Bool { editing != nil }

  init(id: UUID, name: String, letter: String, color: float4, detail: String? = nil, selected: Bool,
       reference: AgentReference, menu: @escaping () -> [UIElement]) {
    self.id = id
    self.name = name
    self.letter = letter
    self.badgeColor = color
    let badge = KindBadge(letter, color: color)
    self.badge = badge
    row = ListRow(name, detail: detail, selected: selected, height: 26, spacing: 8, content: { badge })
    super.init()
    normal = row.draggable(reference).contextMenu(menu)
    child = normal
  }

  override func mount(_ context: UIContext) { self.context = context }
  override func unmount(_ context: UIContext) { self.context = nil }

  func setName(_ value: String, _ context: UIContext) {
    guard value != name else { return }
    name = value
    row.setLabel(value, context)
  }

  func setDetail(_ value: String?, _ context: UIContext) { row.setDetail(value, context) }
  func setSelected(_ value: Bool, _ context: UIContext) { row.setSelected(value, context) }

  func setBadge(letter: String, color: float4, _ context: UIContext) {
    badge.setLetter(letter, context)
    badge.setColor(color, context)
    badgeColor = color
  }

  /// Replaces the label with a field holding the name, selected.
  func beginRename() {
    guard editing == nil, let context else { return }
    let field = TextField("", text: name)
    field.onTextChange = { [weak field] draft in
      guard let field, let context = field.context else { return }
      field.setText(draft, context)
    }
    tokens += 1
    let token = tokens
    field.onSubmit = { [weak self] in self?.finish(commit: true, token: token) }
    field.onEditingChanged = { [weak self] focused in
      guard !focused, let self, let context = self.context else { return }
      // Escape gives up focus before its key reaches the handler that cancels: decide after it.
      context.afterLayout { [weak self] in self?.finish(commit: true, token: token) }
      context.invalidate(.layout)
    }
    editing = (field, token)
    let editBadge = KindBadge(letter, color: badgeColor)
    let edit = ListRow(selected: true, height: 26, spacing: 8, content: { editBadge; field.frame(maxWidth: .infinity) })
      .onKeyPress(.escape) { [weak self] in
        self?.finish(commit: false, token: token)
        return .handled
      }
    setChild(edit, context)
    field.setFocused(true, context)
  }

  private func finish(commit: Bool, token: Int) {
    guard let editing, editing.token == token, let context else { return }
    let text = editing.field.text
    self.editing = nil
    setChild(normal, context)
    if commit { onRename?(text) }
  }
}

/// A label over three axis fields, or a plain labelled row: `label` in the secondary caption
/// over `content`.
func railLabel(_ text: String) -> Text { Text(text).font(.caption).foregroundColor(.secondaryLabel).lineLimit(1) }

/// Selects the camera on the selection, as the F key does.
func frameSelectionInViewport() {
  Task { @MainActor in _ = try? await RendererCameras.shared.perform("frame", arguments: .null) }
}

/// A case- and diacritic-insensitive substring match; an empty query matches everything.
func railMatches(_ name: String, query: String) -> Bool {
  query.isEmpty || name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
}

// MARK: - Outliner

final class ObjectPanel: DocumentPanel {
  private var rows: [UUID: NamedRow] = [:]
  private var list: VList<SceneObject>!
  private var header: PanelHeader!
  private let filterField = TextField("", text: "", prompt: "Filter").leadingIcon(.magnifier)
  private let caption = railLabel("")
  private let captionSlot = SingleChildElement()
  private var filter = ""
  private var shownIDs: [UUID] = []
  private var captionShown = false

  override init() {
    super.init()
    build()
  }

  override init(document: SceneDocument) {
    super.init(document: document)
    build()
  }

  private func build() {
    let state = document.snapshot
    shownIDs = state.scene.objects.map(\.id)
    header = PanelHeader("Outliner", detail: Self.count(state.scene.objects.count), trailing: IconMenuButton(help: "Add object") { [document] in
      MenuItem("Cube") { document.add(.cube) }
      MenuItem("Sphere") { document.add(.sphere) }
      MenuItem("Plane") { document.add(.plane) }
    })
    list = VList(alignment: .leading, spacing: 0, items: state.scene.objects) { [weak self] object in
      guard let self else { return EmptyElement() }
      return self.makeRow(object)
    }
    filterField.onTextChange = { [weak self] draft in
      guard let self, let context = self.context else { return }
      self.filterField.setText(draft, context)
      self.filter = draft
      self.refresh(self.document.snapshot, context)
    }
    captionSlot.child = EmptyElement()
    let content = VStack(alignment: .leading, spacing: 0) {
      header
      filterField.padding(Inset(vertical: 8, horizontal: 10))
      ScrollView { list.padding(Inset(horizontal: 4)) }.frame(maxWidth: .infinity, maxHeight: .infinity)
      captionSlot
    }
    child = content.focusable()
      .onKeyPress(.return) { [weak self] in
        guard let self, let id = self.document.snapshot.selection, let row = self.rows[id] else { return .ignored }
        row.beginRename()
        return .handled
      }
      .onKeyPress(.escape) { [weak self] in
        guard let self, !self.filter.isEmpty, let context = self.context else { return .ignored }
        self.filterField.setText("", context)
        self.filter = ""
        self.refresh(self.document.snapshot, context)
        return .handled
      }
  }

  private static func count(_ n: Int) -> String { "\(n) \(n == 1 ? "object" : "objects")" }

  private func makeRow(_ object: SceneObject) -> UIElement {
    let id = object.id
    let row = NamedRow(
      id: id, name: object.name, letter: String(object.shape.rawValue.prefix(1)).uppercased(),
      color: SIMD4(object.color, 1), selected: document.snapshot.selectedIDs.contains(id),
      reference: .object(id), menu: { [weak self] in self?.menuItems(for: id) ?? [] })
    row.onActivate = { [weak self] input in
      guard let self else { return }
      if input.clickCount == 2 { self.document.select(id); row.beginRename() }
      else { self.document.select(id, extending: input.commandPressed) }
    }
    row.onRename = { [weak self] text in self?.document.renameObject(id, to: text) }
    rows[id] = row
    return row
  }

  /// What a context-menu command acts on: the selection when the row is in it, else the row,
  /// which then becomes the whole selection.
  private func targets(for id: UUID) -> [UUID] {
    let selected = document.snapshot.selectedIDs
    if selected.contains(id) { return selected }
    document.select(id)
    return [id]
  }

  private func menuItems(for id: UUID) -> [UIElement] {
    let items: [UIElement] = [
      MenuItem("Rename", shortcut: "\u{21A9}") { [weak self] in
        guard let self else { return }
        _ = self.targets(for: id)
        self.rows[id]?.beginRename()
      },
      MenuItem("Duplicate", shortcut: "\u{2318}D") { [weak self] in
        guard let self else { return }
        _ = self.targets(for: id)
        self.document.duplicate()
      },
      MenuItem("Frame", shortcut: "F") { [weak self] in
        _ = self?.targets(for: id)
        frameSelectionInViewport()
      },
      MenuItem("Reference in Chat") { [weak self] in
        guard let self else { return }
        AgentComposerInbox.shared.insert(self.targets(for: id).map { .object($0) })
      },
      MenuSeparator(),
      MenuItem("Delete", shortcut: "\u{2318}\u{232B}", role: .destructive) { [weak self] in
        guard let self else { return }
        _ = self.targets(for: id)
        self.document.delete()
      },
    ]
    return items
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    let all = state.scene.objects
    header.setDetail(Self.count(all.count), context)
    let visible = all.filter { railMatches($0.name, query: filter) }
    let ids = visible.map(\.id)
    if shownIDs != ids {
      let present = Set(all.map(\.id))
      rows = rows.filter { present.contains($0.key) }
      list.setItems(visible, context)
      shownIDs = ids
    }
    for object in visible {
      guard let row = rows[object.id] else { continue }
      row.setSelected(state.selectedIDs.contains(object.id), context)
      row.setName(object.name, context)
      row.setBadge(letter: String(object.shape.rawValue.prefix(1)).uppercased(), color: SIMD4(object.color, 1), context)
    }
    let active = !filter.isEmpty
    if active {
      caption.setText("\(visible.count) of \(all.count) match \u{201C}\(filter)\u{201D}", context)
    }
    if active != captionShown {
      captionShown = active
      captionSlot.setChild(active ? caption.padding(Inset(vertical: 6, horizontal: 14)) : EmptyElement(), context)
    }
  }
}
