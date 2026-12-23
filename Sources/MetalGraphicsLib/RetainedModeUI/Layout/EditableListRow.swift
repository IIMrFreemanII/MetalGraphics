import simd

/// A `ListRow` with a `KindBadge` before its label that turns into a text field to rename in
/// place: an outliner's or a list of lights' row.
///
///     let row = EditableListRow("Key Light", badge: "L", badgeColor: .hue(.orange), selected: true)
///     row.onActivate = { input in select(input.modifiers.contains(.command)) }
///     row.onRename = { name in rename(to: name) }
///     row.wrapRow { $0.draggable(reference).contextMenu { MenuItem("Rename") { row.beginEditing() } } }
///
/// A click or double click reports through `onActivate`. `beginEditing()` swaps the row for a
/// field holding the label, all selected and focused: Return, or focus going elsewhere, commits
/// through `onRename`; Escape gives up and the row comes back with the label it had. The row does
/// not change its own label on a commit: the caller sets it with `setLabel` once it accepts the
/// name.
///
/// In a tree, `arrowColumn` gives it a `TreeRow`'s arrow before the badge: `expanded` and
/// `setExpanded` turn it, nil leaves the column empty, and a click on it goes to `onToggle`.
public final class EditableListRow : SingleChildElement {
  public private(set) var label: String
  /// A click on the row: the input says whether it was a double click or had ⌘ held. Forwarded
  /// to the `ListRow`.
  public var onActivate: ((Input) -> Void)? { didSet { self.listRow.onActivate = self.onActivate } }
  /// The text of the field, on commit: Return, or focus leaving it. Not on Escape.
  public var onRename: ((String) -> Void)?
  /// A click on the arrow of a row made with `arrowColumn`.
  public var onToggle: ((Input) -> Void)? { didSet { self.arrow?.onToggle = self.onToggle } }

  private let arrow: DisclosureArrow?
  private let listRow: ListRow
  private let badge: KindBadge
  private let height: Float
  private var letter: String
  private var badgeColor: float4
  private var normal: UIElement
  private var editing: (field: TextField, token: Int)?
  private var tokens = 0
  private weak var context: UIContext?

  public init(
    _ label: String, badge letter: String, badgeColor: float4, detail: String? = nil, selected: Bool = false,
    height: Float = 26, arrowColumn: Bool = false, expanded: Bool? = nil
  ) {
    self.label = label
    self.letter = letter
    self.badgeColor = badgeColor
    self.height = height
    let badge = KindBadge(letter, color: badgeColor)
    self.badge = badge
    let arrow = arrowColumn ? DisclosureArrow(expanded: expanded, name: label) : nil
    self.arrow = arrow
    let row = ListRow(
      label, detail: detail, selected: selected, height: height, spacing: Self.spacing(arrowColumn),
      content: { () -> [UIElement] in arrow.map { [$0, badge] } ?? [badge] })
    self.listRow = row
    self.normal = row
    super.init()
    self.applyContent([row])
  }

  /// Between the parts of the row: closer where an arrow comes first.
  private static func spacing(_ arrowColumn: Bool) -> Float { arrowColumn ? 6 : 8 }

  public override func mount(_ context: UIContext) { self.context = context }
  public override func unmount(_ context: UIContext) { self.context = nil }

  /// Whether the field is showing in place of the row.
  public var isEditing: Bool { self.editing != nil }

  /// The row shown when not editing, to wrap in `.draggable`, `.contextMenu` and the like: see
  /// `wrapRow`.
  public var row: UIElement { self.listRow }

  /// Shows `wrap(row)` as the row when not editing, in place of the bare row. Call it before the
  /// row is mounted:
  /// `row.wrapRow { $0.draggable(reference).contextMenu { … } }`.
  public func wrapRow(_ wrap: (UIElement) -> UIElement) {
    self.normal = wrap(self.listRow)
    guard self.editing == nil else { return }
    if let context = self.context {
      self.setChild(self.normal, context)
    } else {
      self.child = self.normal
    }
  }

  public func setLabel(_ value: String, _ context: UIContext) {
    guard value != self.label else { return }
    self.label = value
    self.arrow?.name = value
    self.listRow.setLabel(value, context)
  }

  /// Turns the arrow of a row made with `arrowColumn`; nil for an item with nothing inside.
  public func setExpanded(_ value: Bool?, _ context: UIContext) { self.arrow?.setExpanded(value, context) }

  public func setDetail(_ value: String?, _ context: UIContext) { self.listRow.setDetail(value, context) }
  public func setSelected(_ value: Bool, _ context: UIContext) { self.listRow.setSelected(value, context) }
  /// Points the row out: `ListRow.flash(_:)`.
  public func flash(_ context: UIContext) { self.listRow.flash(context) }

  public func setBadge(letter: String, color: float4, _ context: UIContext) {
    self.badge.setLetter(letter, context)
    self.badge.setColor(color, context)
    self.letter = letter
    self.badgeColor = color
  }

  /// Replaces the row with a field holding the label, all selected and focused.
  public func beginEditing() {
    guard self.editing == nil, let context = self.context else { return }
    let field = TextField("", text: self.label)
    field.onTextChange = { [weak field] draft in
      guard let field, let context = field.context else { return }
      field.setText(draft, context)
    }
    self.tokens += 1
    let token = self.tokens
    field.onSubmit = { [weak self] in self?.finish(commit: true, token: token) }
    field.onEditingChanged = { [weak self] focused in
      guard !focused, let self, let context = self.context else { return }
      // Escape gives up focus before its key reaches the handler that cancels: decide after it.
      context.afterLayout { [weak self] in self?.finish(commit: true, token: token) }
      context.invalidate(.layout)
    }
    self.editing = (field, token)
    let editBadge = KindBadge(self.letter, color: self.badgeColor)
    let arrowed = self.arrow != nil
    let edit = ListRow(selected: true, height: self.height, spacing: Self.spacing(arrowed), content: { () -> [UIElement] in
      let content = [editBadge, field.frame(maxWidth: .infinity)]
      return arrowed ? [Rectangle(.clear).frame(width: TreeRowMetrics.arrowWidth, height: 1)] + content : content
    }).onKeyPress(.escape) { [weak self] in
      self?.finish(commit: false, token: token)
      return .handled
    }
    self.setChild(edit, context)
    field.setFocused(true, context)
  }

  private func finish(commit: Bool, token: Int) {
    guard let editing = self.editing, editing.token == token, let context = self.context else { return }
    let text = editing.field.text
    self.editing = nil
    self.setChild(self.normal, context)
    if commit { self.onRename?(text) }
  }
}
