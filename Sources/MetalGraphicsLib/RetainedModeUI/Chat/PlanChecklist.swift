import simd

public enum PlanItemStatus: String, Sendable {
  case pending, inProgress, completed
}

/// One step of a plan.
public struct PlanItem: Equatable, Sendable {
  public var text: String
  public var status: PlanItemStatus

  public init(_ text: String, status: PlanItemStatus = .pending) {
    self.text = text
    self.status = status
  }
}

/// A `PlanChecklist`'s sizes, type and colours.
public enum PlanChecklistMetrics {
  public static let padding: Float = 10
  public static let headerSpacing: Float = 6
  public static let rowSpacing: Float = 2
  public static let rowMinHeight: Float = 20
  public static let rowItemSpacing: Float = 8
  public static let glyphSide: Float = 12
  public static let borderWidth: Float = 0.5
  public static var radius: Float { Theme.current.radii.md }
  public static var titleFont: TextFont { Theme.current.typography.headline }
  public static var countFont: TextFont { Theme.current.typography.subheadline }
  public static var rowFont: TextFont { Theme.current.typography.callout }
  public static let fill: float4 = .card
  public static let borderColor: float4 = .border

  /// "2 of 5": the completed over the total.
  public static func countText(_ items: [PlanItem]) -> String {
    "\(items.filter { $0.status == .completed }.count) of \(items.count)"
  }

  static func textColor(_ status: PlanItemStatus) -> float4 {
    status == .completed ? .secondaryLabel : .label
  }

  static func textWeight(_ status: PlanItemStatus) -> TextFont.Weight? {
    status == .inProgress ? .medium : nil
  }
}

/// A row of a `PlanChecklist`: a status glyph and a text that wraps.
final class PlanRow : SingleChildElement {
  private(set) var item: PlanItem
  private let slot: Frame
  private let text: Text
  private var glyphs: [PlanItemStatus: UIElement] = [:]

  init(_ item: PlanItem) {
    self.item = item
    let text = Text(item.text)
      .font(PlanChecklistMetrics.rowFont)
      .foregroundColor(PlanChecklistMetrics.textColor(item.status))
      .fontWeight(PlanChecklistMetrics.textWeight(item.status))
    self.text = text
    self.slot = ChatChrome.glyphSlot(side: PlanChecklistMetrics.glyphSide, EmptyElement())
    super.init()
    self.slot.child = self.glyph(for: item.status)
    self.applyContent([
      HStack(spacing: PlanChecklistMetrics.rowItemSpacing) {
        self.slot
        text
      }
      .frame(maxWidth: .infinity, minHeight: PlanChecklistMetrics.rowMinHeight, alignment: .leading)
    ])
  }

  private func glyph(for status: PlanItemStatus) -> UIElement {
    if let glyph = self.glyphs[status] { return glyph }
    let glyph: UIElement
    switch status {
    case .pending: glyph = ChatChrome.ring(side: 10, color: .tertiaryLabel)
    case .inProgress: glyph = ChatChrome.dot(side: 8, color: .accent)
    case .completed: glyph = Image(icon: .checkmark).foregroundColor(.success)
    }
    self.glyphs[status] = glyph
    return glyph
  }

  func setItem(_ item: PlanItem, _ context: UIContext) {
    guard item != self.item else { return }
    let old = self.item
    self.item = item
    self.text.setText(item.text, context)
    if item.status != old.status {
      self.slot.setChild(self.glyph(for: item.status), context)
      self.text.setForegroundColor(PlanChecklistMetrics.textColor(item.status), context)
      self.text.setFontWeight(PlanChecklistMetrics.textWeight(item.status), context)
    }
  }
}

/// A plan the agent is working through: a card with a title and "2 of 5", and a row per step,
/// pending, in progress or done. Not in SwiftUI.
///
///     PlanChecklist(title: "Plan", items: [
///       PlanItem("Read Scene.metal", status: .completed),
///       PlanItem("Add the shadow pass", status: .inProgress),
///       PlanItem("Run the tests"),
///     ])
///
/// `setItems` keeps its rows by position: only a row whose step changed writes anything.
public final class PlanChecklist : SingleChildElement {
  public private(set) var title: String
  public private(set) var items: [PlanItem]

  private let titleText: Text
  private let countText: Text
  private let rows = VStack(alignment: .leading, spacing: PlanChecklistMetrics.rowSpacing)
  private var rowElements: [PlanRow] = []

  public init(title: String = "Plan", items: [PlanItem] = []) {
    self.title = title
    self.items = items
    let titleText = Text(title).font(PlanChecklistMetrics.titleFont).lineLimit(1)
    self.titleText = titleText
    let countText = Text(PlanChecklistMetrics.countText(items))
      .font(PlanChecklistMetrics.countFont)
      .foregroundColor(.secondaryLabel)
      .lineLimit(1)
    self.countText = countText
    super.init()
    self.rowElements = items.map { PlanRow($0) }
    self.rows.applyContent(self.rowElements)
    let shape = UIShape.rect(cornerRadius: PlanChecklistMetrics.radius)
    let header = HStack(spacing: PlanChecklistMetrics.headerSpacing) {
      titleText
      countText
      Spacer()
    }
    self.applyContent([
      VStack(alignment: .leading, spacing: PlanChecklistMetrics.headerSpacing) {
        header
        self.rows
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(PlanChecklistMetrics.padding)
      .background(PlanChecklistMetrics.fill, in: shape)
      .border(PlanChecklistMetrics.borderColor, width: PlanChecklistMetrics.borderWidth, in: shape)
    ])
  }

  public func setTitle(_ title: String, _ context: UIContext) {
    guard title != self.title else { return }
    self.title = title
    self.titleText.setText(title, context)
  }

  /// The steps: rows are reused by index, and only those that changed update.
  public func setItems(_ items: [PlanItem], _ context: UIContext) {
    guard items != self.items else { return }
    self.items = items
    self.countText.setText(PlanChecklistMetrics.countText(items), context)
    let shared = min(items.count, self.rowElements.count)
    for index in 0..<shared {
      self.rowElements[index].setItem(items[index], context)
    }
    guard items.count != self.rowElements.count else { return }
    if items.count > self.rowElements.count {
      self.rowElements.append(contentsOf: items[shared...].map { PlanRow($0) })
    } else {
      self.rowElements.removeLast(self.rowElements.count - items.count)
    }
    self.rows.replaceChildren(self.rowElements, context)
  }
}
