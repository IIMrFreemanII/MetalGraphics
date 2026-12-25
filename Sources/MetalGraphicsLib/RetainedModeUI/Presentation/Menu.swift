import simd

/// A menu's sizes and type.
public enum MenuMetrics {
  public static let font = TextFont.system(size: 13)
  public static let shortcutColor: float4 = .secondaryLabel
  public static let itemInset = Inset(left: PickerMark.checkWidth + 8, top: 4, right: 12, bottom: 4)
  public static let listInset = Inset(vertical: 4, horizontal: 4)
  public static let separatorInset = Inset(vertical: 5, horizontal: 6)
  public static let minWidth: Float = 160
  /// Around the search field, inside the list's own inset.
  public static let searchInset = Inset(left: 4, top: 4, right: 4, bottom: 6)
  /// A menu shown in place, when not given a width.
  public static let panelWidth: Float = 220
  /// A section header's height, with its top padding: a little under an item's.
  public static let sectionHeaderHeight: Float = 20
  public static let sectionHeaderTopPadding: Float = 4
  /// How long the pointer rests on a `Submenu` before its panel opens, in seconds.
  public static let submenuDelay: Double = 0.15
}

/// What a menu's list highlights, steps through with the arrow keys and chooses: a `MenuItem`, a
/// `Submenu`. A header, a separator or any other element is none.
protocol MenuEntry : UIElement {
  var mark: PickerMark { get }
  var isEnabled: Bool { get }
  /// Told when the item is chosen or hovered: the menu it is in.
  var menu: MenuList? { get set }
  func choose()
  /// Ends what choosing it opened: a submenu's panel. Nothing for an item.
  func closeSubmenu()
}

extension MenuEntry {
  func closeSubmenu() {}
}

/// One command in a menu: its title, a check mark when `checked`, its key equivalent at the
/// trailing edge, red when destructive. The row under the pointer or the arrow keys is
/// highlighted; a click runs `action` and closes the menu. What a picker's menu rows look like.
///
///     MenuItem("Duplicate", shortcut: "⌘D") { duplicate() }
public final class MenuItem : SingleChildElement, MenuEntry {
  /// What choosing it runs. `@Component` arms it on mount and clears it on unmount.
  public var action: (() -> Void)?
  public private(set) var isChecked: Bool
  public let isEnabled: Bool
  let mark: PickerMark
  private let title: Text
  weak var menu: MenuList?
  var name: String { self.title.text }

  public init(
    _ title: String, checked: Bool = false, shortcut: String? = nil, role: ButtonRole? = nil, disabled: Bool = false,
    action: (() -> Void)? = nil
  ) {
    self.action = action
    self.isChecked = checked
    self.isEnabled = !disabled
    let color: float4 = disabled ? .tertiaryLabel : role == .destructive ? .destructive : .label
    let title = Text(title).font(MenuMetrics.font).foregroundColor(color).lineLimit(1)
    self.title = title
    let row = HStack(spacing: 16) {
      title
      Spacer()
      if let shortcut {
        Text(shortcut).font(MenuMetrics.font).foregroundColor(disabled ? .tertiaryLabel : MenuMetrics.shortcutColor)
      }
    }
    let mark = PickerMark(.menuItem, selected: checked) { row.padding(MenuMetrics.itemInset) }
    self.mark = mark
    super.init()
    let hit = HittableView(onTap: nil) { mark }
    self.applyContent([hit])
    hit.onTap = { [unowned self] _ in self.choose() }
    hit.onHover = { [unowned self] hovering, _ in
      if hovering { self.menu?.highlight(self) }
    }
  }

  func choose() {
    guard self.isEnabled else { return }
    let action = self.action
    self.menu?.chose(self)
    action?()
  }

  public func setChecked(_ value: Bool, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.isChecked else { return }
    self.isChecked = value
    self.mark.setProgress(value ? 1 : 0, context, animation: nil)
  }

  public func setTitle(_ value: String, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.title.text else { return }
    self.title.setText(value, context, animation: animation)
  }
}

/// A hairline between groups of a menu's items.
public final class MenuSeparator : SingleChildElement {
  public override init() {
    super.init()
    self.applyContent([Rectangle(.separator).frame(height: 0.5).padding(MenuMetrics.separatorInset)])
  }
}

/// A small heading over a group of a menu's items: footnote type in the secondary colour, in line
/// with the items' labels. It is not an item: the pointer passes over it, a click on it keeps the
/// menu open, and the arrow keys skip it.
///
///     MenuSectionHeader("Sort by")
///     MenuItem("Name", checked: true) { sort(.name) }
public final class MenuSectionHeader : SingleChildElement {
  public let title: String

  public init(_ title: String) {
    self.title = title
    super.init()
    let inset = Inset(
      left: MenuMetrics.itemInset.left, top: MenuMetrics.sectionHeaderTopPadding, right: MenuMetrics.itemInset.right,
      bottom: 2
    )
    let text = Text(title).font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
    self.applyContent([
      text.padding(inset).frame(
        maxWidth: .infinity, minHeight: MenuMetrics.sectionHeaderHeight, maxHeight: MenuMetrics.sectionHeaderHeight,
        alignment: .leading)
    ])
  }
}

/// An item that opens a second menu beside it, as a `MenuItem` with a chevron where a shortcut
/// would be. The pointer resting on it for `MenuMetrics.submenuDelay`, a click, or → opens the
/// panel to its right (to its left when there is no room), made from `items` afresh each time.
/// Choosing an item in it runs the item and closes the whole menu; the pointer moving to another
/// item of the menu, ← and Escape close the panel alone.
///
///     Submenu("Add") {
///       MenuItem("Cube") { add(.cube) }
///       MenuItem("Sphere") { add(.sphere) }
///     }
public final class Submenu : SingleChildElement, MenuEntry, WakeTarget {
  public let title: String
  let isEnabled = true
  let mark: PickerMark
  weak var menu: MenuList?
  let makeItems: () -> [UIElement]
  /// What its open panel holds.
  private(set) weak var list: MenuList?
  private let hit: HittableView
  private var hovered = false
  private weak var layer: PopoverLayer?
  private weak var context: UIContext?

  public init(_ title: String, @UIElementBuilder items: @escaping () -> [UIElement]) {
    self.title = title
    self.makeItems = items
    let row = HStack(spacing: 16) {
      Text(title).font(MenuMetrics.font).foregroundColor(.label).lineLimit(1)
      Spacer()
      Image(icon: .chevronRight).foregroundColor(MenuMetrics.shortcutColor)
    }
    let mark = PickerMark(.menuItem, selected: false) { row.padding(MenuMetrics.itemInset) }
    self.mark = mark
    let hit = HittableView(onTap: nil) { mark }
    self.hit = hit
    super.init()
    self.applyContent([hit])
    hit.onTap = { [unowned self] _ in self.choose() }
    hit.onHover = { [unowned self] hovering, _ in self.hover(hovering) }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    context.cancelWake(for: self)
    self.layer?.dismiss(animated: false)
    self.hovered = false
    self.context = nil
  }

  /// Whether its panel is open.
  public var isOpen: Bool { self.layer.map { !$0.isDismissing } ?? false }

  private func hover(_ hovering: Bool) {
    guard hovering != self.hovered, let context = self.context else { return }
    self.hovered = hovering
    if hovering {
      self.menu?.highlight(self)
      if !self.isOpen { context.requestWake(at: context.clock() + MenuMetrics.submenuDelay, for: self) }
    } else {
      context.cancelWake(for: self)
    }
  }

  public func wake(_ context: UIContext, now: Double) {
    guard self.hovered, self.mounted else { return }
    self.openPanel(highlightingFirst: false)
  }

  /// A click or Return: opens the panel.
  func choose() {
    self.menu?.highlight(self)
    self.openPanel(highlightingFirst: false)
  }

  /// Opens the panel and highlights its first item, as → does.
  func openFromKeyboard() {
    self.menu?.highlight(self)
    self.openPanel(highlightingFirst: true)
  }

  func closeSubmenu() {
    guard let context = self.context else { return }
    context.cancelWake(for: self)
    self.layer?.dismiss(animated: true)
  }

  private func openPanel(highlightingFirst: Bool) {
    guard let context = self.context, !self.isOpen else { return }
    let list = MenuList(self.makeItems())
    self.list = list
    list.onChoose = { [weak self] in
      guard let self else { return }
      self.layer?.dismiss(animated: true)
      self.menu?.onChoose?()
    }
    list.onBack = { [weak self] in self?.layer?.dismiss(animated: true) }
    // The parent menu's own layer takes a click outside, and its items still hover and take
    // clicks under this one: only the panel's card takes input.
    let layer = PopoverLayer(
      list, anchor: self.hit, alignment: .trailing, modal: false, material: .menu, attachment: .beside,
      passThrough: true)
    layer.onRemoved = { [weak self] in self?.layer = nil }
    self.layer = layer
    context.present(layer, parent: self.hit)
    if highlightingFirst { list.highlightFirst() }
  }
}

/// A search field for the top of a menu, written before its items. Typing puts what it finds in the place of the items: every
/// `MenuItem` of the menu and of its submenus whose title has the text in it, those with a word that begins with it first, each with
/// its submenu's title at the right. It has the keyboard while the menu is open: ↑ ↓ and Return still choose, → opens a submenu,
/// Escape clears the text, then closes the menu.
///
///     Menu("Add") {
///       MenuSearch()
///       Submenu("Mesh") { MenuItem("Cube") { add(.cube) } }
///     }
public final class MenuSearch : SingleChildElement {
  let field: TextField

  public init(_ prompt: String = "Search") {
    self.field = TextField("", text: "", prompt: prompt).leadingIcon(.magnifier)
    super.init()
    self.applyContent([self.field.frame(maxWidth: .infinity).padding(MenuMetrics.searchInset)])
  }
}

/// A menu's items in a column, with ↑ ↓ to move the highlight and Return or Space to choose:
/// what an open `Menu` and a `MenuPanel` hold.
final class MenuList : SingleChildElement {
  private var items: [any MenuEntry]
  private let search: MenuSearch?
  /// What the search looks through, made when it is first used: before the items leave the screen, which may disarm them.
  private lazy var all = Self.everything(self.elements, in: nil)
  private let elements: [UIElement]
  /// Where the items are, or what was found.
  private let holder = SingleChildElement()
  private let column = VStack(alignment: .leading, spacing: 0)
  private var width: Float?
  private weak var highlighted: (any MenuEntry)?
  private weak var context: UIContext?
  /// Told after an item is chosen: closes the menu.
  var onChoose: (() -> Void)?
  /// Told on ←: a submenu's panel closes.
  var onBack: (() -> Void)?

  init(_ elements: [UIElement]) {
    let search = elements.first as? MenuSearch
    let elements = search == nil ? elements : Array(elements.dropFirst())
    self.search = search
    self.elements = elements
    self.items = elements.compactMap { $0 as? (any MenuEntry) }
    super.init()
    var column = self.column
    column.applyContent(elements)
    if let search {
      self.holder.applyContent([self.column])
      column = VStack(alignment: .leading, spacing: 0)
      column.applyContent([search, self.holder])
      search.field.onTextChange = { [unowned self] in self.find($0) }
      search.field.keyFilter = { [unowned self] in self.searchKey($0) }
    }
    let keys = KeyPressElement(keys: [.upArrow, .downArrow, .return, .space, .rightArrow, .leftArrow], phases: [.down, .repeat], action: nil) {
      column.padding(MenuMetrics.listInset).frame(minWidth: MenuMetrics.minWidth, alignment: .leading)
    }
    self.applyContent([TextStyleElement(defaults: TextEnvironment().font(MenuMetrics.font)) { keys }])
    keys.action = { [unowned self] press in self.key(press.key) }
    for item in self.items { item.menu = self }
  }

  override func mount(_ context: UIContext) {
    self.context = context
  }

  override func unmount(_ context: UIContext) {
    self.context = nil
  }

  /// Gives its search field, if it has one, the keyboard once it is shown.
  func startSearch() {
    _ = self.search?.field.focused(true)
  }

  /// An item the search can find: with its action, and the submenu it is in.
  private struct Entry {
    let item: MenuItem
    let action: (() -> Void)?
    let submenu: String?
  }

  private static func everything(_ elements: [UIElement], in submenu: String?) -> [Entry] {
    elements.flatMap { element -> [Entry] in
      if let item = element as? MenuItem { return [Entry(item: item, action: item.action, submenu: submenu)] }
      if let menu = element as? Submenu { return self.everything(menu.makeItems(), in: menu.title) }
      return []
    }
  }

  private func find(_ text: String) {
    guard let context = self.context, let field = self.search?.field else { return }
    field.setText(text, context)
    self.highlight(nil)
    let query = text.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else {
      self.items = self.elements.compactMap { $0 as? (any MenuEntry) }
      self.holder.setChild(self.column, context)
      return
    }
    // The menu keeps the width it opened with.
    let width = self.width ?? self.holder.getSize().x
    self.width = width
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let matches = self.all.filter { $0.item.name.range(of: query, options: options) != nil }
    func begins(_ name: String) -> Bool {
      name.split(separator: " ").contains { $0.range(of: query, options: options.union(.anchored)) != nil }
        || name.range(of: query, options: options.union(.anchored)) != nil
    }
    let sorted = matches.filter { begins($0.item.name) } + matches.filter { !begins($0.item.name) }
    var found = sorted.map {
      MenuItem($0.item.name, checked: $0.item.isChecked, shortcut: $0.submenu, disabled: !$0.item.isEnabled, action: $0.action)
    }
    if found.isEmpty { found = [MenuItem("No results", disabled: true)] }
    for item in found { item.menu = self }
    self.items = found
    let rows = VStack(alignment: .leading, spacing: 0)
    rows.applyContent(found)
    self.holder.setChild(rows.frame(width: width, alignment: .leading), context)
    self.highlightFirst()
  }

  /// The keys the menu takes from its search field.
  private func searchKey(_ press: KeyPress) -> KeyPress.Result {
    guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
    let isSearching = self.search?.field.text.isEmpty == false
    switch press.key {
    case .upArrow, .downArrow, .return: return self.innermost.key(press.key)
    case .leftArrow, .rightArrow: return isSearching ? .ignored : self.innermost.key(press.key)
    case .escape where isSearching:
      self.find("")
      return .handled
    case .escape where self.innermost !== self:
      self.innermost.onBack?()
      return .handled
    default: return .ignored
    }
  }

  /// The list of the last open submenu, or this one.
  private var innermost: MenuList {
    guard let submenu = self.highlighted as? Submenu, submenu.isOpen, let list = submenu.list else { return self }
    return list.innermost
  }

  func highlight(_ item: (any MenuEntry)?) {
    guard item !== self.highlighted, let context = self.context else { return }
    let old = self.highlighted
    old?.mark.setHighlighted(false, context)
    self.highlighted = item
    item?.mark.setHighlighted(true, context)
    // The pointer or an arrow moved on: what the old item opened closes.
    old?.closeSubmenu()
  }

  func highlightFirst() {
    self.highlight(self.items.first { $0.isEnabled })
  }

  func chose(_ item: MenuItem) {
    self.onChoose?()
  }

  private func key(_ key: KeyEquivalent) -> KeyPress.Result {
    let enabled = self.items.filter(\.isEnabled)
    guard !enabled.isEmpty else { return .ignored }
    let index = enabled.firstIndex { $0 === self.highlighted }
    switch key {
    case .upArrow:
      self.highlight(enabled[index.map { $0 == 0 ? enabled.count - 1 : $0 - 1 } ?? enabled.count - 1])
    case .downArrow:
      self.highlight(enabled[index.map { $0 == enabled.count - 1 ? 0 : $0 + 1 } ?? 0])
    case .rightArrow:
      guard let submenu = self.highlighted as? Submenu else { return .ignored }
      submenu.openFromKeyboard()
    case .leftArrow:
      guard let back = self.onBack else { return .ignored }
      back()
    default:
      if let highlighted = self.highlighted { highlighted.choose() } else { self.onChoose?() }
    }
    return .handled
  }
}

/// An open menu in place: its items on menu glass. For a spec, or a menu an app shows itself;
/// `Menu` opens one from a button.
///
///     MenuPanel {
///       MenuItem("Cut", shortcut: "⌘X") { … }
///       MenuSeparator()
///       MenuItem("Delete", role: .destructive) { … }
///     }
public final class MenuPanel : SingleChildElement {
  public init(width: Float = MenuMetrics.panelWidth, @UIElementBuilder items: () -> [UIElement]) {
    super.init()
    self.applyContent([CardChrome.popover(MenuList(items()).frame(width: width), material: .menu, scrolls: false)])
  }
}

/// A button that opens a menu of commands, as SwiftUI's `Menu`: its title with a chevron, and
/// under it, on menu glass, the items. Choosing one runs it and closes the menu; so do a click
/// outside, Escape and a scroll.
///
///     Menu("Sort") {
///       MenuItem("Name", checked: true) { sort(.name) }
///       MenuItem("Date") { sort(.date) }
///     }
///
/// A `@Component` body holds it as written; its items closure is a handler there, so it may read
/// and write the component's state and build its own components.
public final class Menu : SingleChildElement {
  /// What the menu shows, made afresh each time it opens. In a `@Component` body it is the trailing
  /// closure, a handler: `@Component` arms it on mount and clears it on unmount.
  public var items: (() -> [UIElement])?
  private let face: HittableView
  private let title: Text
  private var menu: PopoverHandle?
  private weak var context: UIContext?

  public convenience init(_ title: String, @UIElementBuilder items: @escaping () -> [UIElement]) {
    self.init(title)
    self.items = items
  }

  /// A menu whose items are set later: what a `@Component` body's `Menu(title) { … }` builds, its
  /// items armed as a handler.
  public init(_ title: String) {
    let title = Text(title).font(FormMetrics.font).foregroundColor(FormMetrics.labelColor)
    self.title = title
    let face = HittableView(onTap: nil) {
      PopupFace(chevrons: false) {
        HStack(spacing: 6) {
          title
          AnimatedIcon(.chevronDown).foregroundColor(.secondaryLabel)
        }
      }
    }
    self.face = face
    super.init()
    self.applyContent([face])
    face.onTap = { [unowned self] _ in self.open() }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    if let menu = self.menu { context.dismissPopover(menu, animated: false) }
    self.context = nil
  }

  /// Opens the menu under the button: its items are made afresh each time.
  public func open() {
    guard let context = self.context, self.menu?.isPresented != true else { return }
    let list = MenuList(self.items?() ?? [])
    list.startSearch()
    list.onChoose = { [weak self] in
      guard let self, let menu = self.menu, let context = self.context else { return }
      context.dismissPopover(menu, animated: true)
    }
    self.menu = context.presentPopover(list, anchor: self.face, alignment: .leading, material: .menu) { [weak self] in
      self?.menu = nil
    }
  }

  public func setTitle(_ value: String, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.title.text else { return }
    self.title.setText(value, context, animation: animation)
  }
}

/// An element that opens a menu on a right click: `.contextMenu { … }`. The menu opens under
/// it, leading-aligned, on menu glass; its items are made afresh each time.
public final class ContextMenuElement : SingleChildElement {
  /// What the menu shows, made afresh each time it opens. In a `@Component` body it is the trailing
  /// closure, a handler: `@Component` arms it on mount and clears it on unmount.
  public var items: (() -> [UIElement])?
  private let hit: HittableView
  private var menu: PopoverHandle?
  private weak var context: UIContext?

  init(items: (() -> [UIElement])?, @UIElementBuilder content: () -> [UIElement]) {
    self.items = items
    let hit = HittableView(onTap: nil) {}
    hit.applyContent(content())
    self.hit = hit
    super.init()
    self.applyContent([hit])
    hit.onSecondaryTap = { [unowned self] _ in self.open() }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    if let menu = self.menu { context.dismissPopover(menu, animated: false) }
    self.context = nil
  }

  /// Opens the menu, as a right click does.
  public func open() {
    guard let context = self.context, self.menu?.isPresented != true else { return }
    let list = MenuList(self.items?() ?? [])
    list.startSearch()
    list.onChoose = { [weak self] in
      guard let self, let menu = self.menu, let context = self.context else { return }
      context.dismissPopover(menu, animated: true)
    }
    self.menu = context.presentPopover(list, anchor: self.hit, alignment: .leading, material: .menu) { [weak self] in
      self?.menu = nil
    }
  }
}

public extension UIElement {
  /// Opens a menu of `items` on a right click on this element. See `ContextMenuElement`.
  func contextMenu(@UIElementBuilder _ items: @escaping () -> [UIElement]) -> ContextMenuElement {
    ContextMenuElement(items: items) { self }
  }

  /// A context menu whose items are set later: what a `@Component` body's `.contextMenu { … }`
  /// builds, its items armed as a handler on mount.
  func contextMenu() -> ContextMenuElement {
    ContextMenuElement(items: nil) { self }
  }
}
