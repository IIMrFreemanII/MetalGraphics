import simd

/// One thing the @-menu offers.
public struct MentionItem: Identifiable, Equatable, Sendable {
  public var id: String
  public var group: String
  public var letter: String
  public var hue: ThemeHue
  public var label: String
  public var detail: String?

  public init(id: String, group: String, letter: String, hue: ThemeHue, label: String, detail: String? = nil) {
    self.id = id
    self.group = group
    self.letter = letter
    self.hue = hue
    self.label = label
    self.detail = detail
  }
}

/// A `MentionPopup`'s sizes and type.
public enum MentionPopupMetrics {
  public static let width: Float = 300
  public static let maxHeight: Float = 260
  public static let padding: Float = 4
  public static let rowHeight: Float = 26
  public static let groupHeight: Float = 24
  public static let groupInset: Float = 8
  public static let emptyHeight: Float = 32
  public static var groupFont: TextFont { Theme.current.typography.subheadline }
  public static var emptyFont: TextFont { Theme.current.typography.callout }

  /// The card's height for `items` (in display order): padding, a header per group, a row per
  /// item, up to the maximum.
  static func height(for items: [MentionItem]) -> Float {
    guard !items.isEmpty else { return emptyHeight + padding * 2 }
    var groups = 0
    var previous: String?
    for item in items where item.group != previous {
      groups += 1
      previous = item.group
    }
    let content = Float(groups) * groupHeight + Float(items.count) * rowHeight + padding * 2
    return min(content, maxHeight)
  }
}

/// One row of a `MentionPopup`: a prominent `ListRow` with the item's badge. The pointer over
/// it selects it; a click chooses it.
final class MentionRow : SingleChildElement {
  let item: MentionItem
  private let row: ListRow

  init(item: MentionItem, selected: Bool, onHover: @escaping () -> Void, onChoose: @escaping () -> Void) {
    self.item = item
    self.row = ListRow(
      item.label, detail: item.detail, selected: selected, selectionStyle: .prominent,
      height: MentionPopupMetrics.rowHeight, margin: 0, spacing: 8, action: onChoose
    ) {
      KindBadge(item.letter, color: .hue(item.hue))
    }
    super.init()
    let hit = self.row.onHover { hovered, _ in if hovered { onHover() } }
    self.applyContent([hit])
  }

  func setSelected(_ selected: Bool, _ context: UIContext) {
    self.row.setSelected(selected, context)
  }
}

/// The @-autocomplete list: glass, the items grouped under small headers, one selected, scrolling
/// when it passes 260 points. Not in SwiftUI.
///
///     let popup = MentionPopup(items: matches) { item in insertChip(for: item) }
///     popup.moveSelection(by: 1, context)       // the Down key
///     popup.chooseSelected()                     // Return
///
/// The keys are the app's: the composer's editor keeps focus, and tells the popup.
public final class MentionPopup : SingleChildElement {
  public static let width: Float = MentionPopupMetrics.width
  public static let maxHeight: Float = MentionPopupMetrics.maxHeight

  /// The items as given; shown grouped, in the order each group first appears.
  public private(set) var items: [MentionItem]
  /// What a click, or `chooseSelected`, reports.
  public var onChoose: ((MentionItem) -> Void)?

  /// The items in the order they are shown.
  private var ordered: [MentionItem]
  private var selectedIndex = 0
  private var rows: [MentionRow] = []
  private let column = VStack(alignment: .leading, spacing: 0)
  private let frame: Frame
  private let proxy = ScrollViewProxy()
  private weak var context: UIContext?

  public init(items: [MentionItem] = [], onChoose: ((MentionItem) -> Void)? = nil) {
    self.items = items
    self.ordered = Self.grouped(items)
    self.onChoose = onChoose
    let column = self.column
    let proxy = self.proxy
    let scroll = ScrollViewReader(proxy: proxy) { _ in
      ScrollView(.vertical) { column.padding(MentionPopupMetrics.padding) }
    }
    let frame = Frame(width: MentionPopupMetrics.width, height: MentionPopupMetrics.height(for: Self.grouped(items))) { scroll }
    self.frame = frame
    super.init()
    self.column.applyContent(self.buildChildren())
    self.applyContent([CardChrome.popover(frame, material: .popover, scrolls: false)])
  }

  private static func grouped(_ items: [MentionItem]) -> [MentionItem] {
    var order: [String] = []
    var byGroup: [String: [MentionItem]] = [:]
    for item in items {
      if byGroup[item.group] == nil { order.append(item.group) }
      byGroup[item.group, default: []].append(item)
    }
    return order.flatMap { byGroup[$0] ?? [] }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  /// The rows and headers for `ordered`; made afresh when the items change.
  private func buildChildren() -> [UIElement] {
    var children: [UIElement] = []
    self.rows = []
    var previous: String?
    if self.ordered.isEmpty {
      children.append(
        Text("No matches").font(MentionPopupMetrics.emptyFont).foregroundColor(.tertiaryLabel)
          .frame(height: MentionPopupMetrics.emptyHeight)
          .frame(maxWidth: .infinity, alignment: .center)
      )
    }
    for (index, item) in self.ordered.enumerated() {
      if item.group != previous {
        previous = item.group
        children.append(
          Text(item.group).font(MentionPopupMetrics.groupFont).foregroundColor(.secondaryLabel).lineLimit(1)
            .padding(Inset(left: MentionPopupMetrics.groupInset, right: MentionPopupMetrics.groupInset))
            .frame(height: MentionPopupMetrics.groupHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
        )
      }
      let row = MentionRow(
        item: item, selected: index == self.selectedIndex,
        onHover: { [weak self] in
          guard let self, let context = self.context else { return }
          self.select(index, context)
        },
        onChoose: { [unowned self] in
          self.selectedIndex = index
          self.chooseSelected()
        }
      )
      self.rows.append(row)
      children.append(row.id(item.id))
    }
    return children
  }

  /// The items, grouped; the selection goes back to the first.
  public func setItems(_ items: [MentionItem], _ context: UIContext) {
    guard items != self.items else { return }
    self.items = items
    self.ordered = Self.grouped(items)
    self.selectedIndex = 0
    self.column.replaceChildren(self.buildChildren(), context)
    self.frame.setHeight(MentionPopupMetrics.height(for: self.ordered), context)
  }

  /// The item that Return would choose.
  public var selectedItem: MentionItem? {
    self.ordered.indices.contains(self.selectedIndex) ? self.ordered[self.selectedIndex] : nil
  }

  private func select(_ index: Int, _ context: UIContext) {
    guard index != self.selectedIndex, self.rows.indices.contains(index) else { return }
    if self.rows.indices.contains(self.selectedIndex) { self.rows[self.selectedIndex].setSelected(false, context) }
    self.selectedIndex = index
    self.rows[index].setSelected(true, context)
  }

  /// Moves the selection down for a positive `delta`, up for a negative, round the ends; the
  /// selected row scrolls into view.
  public func moveSelection(by delta: Int, _ context: UIContext) {
    let count = self.ordered.count
    guard count > 0 else { return }
    let next = ((self.selectedIndex + delta) % count + count) % count
    self.select(next, context)
    self.proxy.scrollTo(self.ordered[next].id)
  }

  public func chooseSelected() {
    guard let item = self.selectedItem else { return }
    self.onChoose?(item)
  }
}
