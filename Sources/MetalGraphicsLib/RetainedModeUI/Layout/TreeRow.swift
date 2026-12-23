import simd

/// What the eye at the end of a `TreeRow` says about the row's item.
public enum TreeRowVisibility: Sendable, Hashable {
  /// Shown: the open eye appears while the pointer is over the row.
  case shown
  /// Hidden: the struck eye stays, and the label is dimmed.
  case hidden
  /// Some of what is inside is hidden: the open eye stays.
  case partial
}

/// A `TreeRow`'s sizes.
public enum TreeRowMetrics {
  /// The column of the arrow, kept empty on a row that has nothing inside.
  public static let arrowWidth: Float = 12
  /// How much further in each level starts.
  public static let levelIndent: Float = 14
  /// The column of the eye.
  public static let eyeWidth: Float = 18
  /// What the arrow and the eye are hit within: taller than the glyphs, no taller than a row.
  static let targetHeight: Float = 22
  static let spacing: Float = 5
}

/// One row of a tree: an arrow that opens it, its label, a count or detail, and an eye that hides
/// what it stands for. Not in SwiftUI.
///
///     let row = TreeRow("Forearm", detail: "5", depth: 2, expanded: false, visibility: .shown)
///     row.onToggle = { _ in open("forearm") }
///     row.onEye = { input in input.optionPressed ? showOnly("forearm") : hide("forearm") }
///     row.onActivate = { input in select("forearm", adding: input.commandPressed) }
///
/// `expanded` is nil for a row with nothing inside: its arrow's column stays empty, so that labels
/// line up. `visibility` is nil for a row that cannot be hidden. The row reports clicks and changes
/// nothing by itself: the caller sets what they change. A tree is these rows in a `LazyVStack`,
/// which builds only those in view.
public final class TreeRow: SingleChildElement {
  /// A click on the row, outside its arrow and eye.
  public var onActivate: ((Input) -> Void)? { didSet { self.listRow.onActivate = self.onActivate } }
  /// A click on the arrow.
  public var onToggle: ((Input) -> Void)? { didSet { self.arrow.onToggle = self.onToggle } }
  /// A click on the eye.
  public var onEye: ((Input) -> Void)? { didSet { self.eye?.onTap = self.onEye } }

  public private(set) var label: String
  public private(set) var isExpanded: Bool?
  public private(set) var visibility: TreeRowVisibility?
  public var isSelected: Bool { self.listRow.isSelected }

  /// Names the row, its arrow and its eye to automation.
  private var name: String
  private let arrow: DisclosureArrow
  private let eye: TreeRowEye?
  private let listRow: ListRow
  private var isHovered = false
  private weak var context: UIContext?

  /// `accessibilityLabel` names the row where its label alone does not tell it from others: "Left
  /// arm, Forearm".
  public init(
    _ label: String, detail: String? = nil, depth: Int = 0, expanded: Bool? = nil, selected: Bool = false,
    visibility: TreeRowVisibility? = nil, height: Float = 24, accessibilityLabel: String? = nil
  ) {
    self.label = label
    self.isExpanded = expanded
    self.visibility = visibility
    let name = accessibilityLabel ?? label
    self.name = name
    let arrow = DisclosureArrow(expanded: expanded, name: name)
    self.arrow = arrow
    let eye = visibility.map { TreeRowEye($0, name: name) }
    self.eye = eye
    let row = ListRow(
      label, detail: detail, selected: selected, height: height,
      indent: Float(depth) * TreeRowMetrics.levelIndent, spacing: TreeRowMetrics.spacing, content: { arrow })
    if let eye { row.addTrailing(eye) }
    if visibility == .hidden { row.dimLabel() }
    self.listRow = row
    super.init()
    self.applyContent([row])
    eye?.opacity = self.showsEye ? 1 : 0
    row.onHoverChange = { [weak self] hovered in
      guard let self else { return }
      self.isHovered = hovered
      if let context = self.context { self.eye?.setRevealed(self.showsEye, context) }
    }
  }

  private var showsEye: Bool { self.isHovered || self.visibility == .hidden || self.visibility == .partial }

  public override func mount(_ context: UIContext) { self.context = context }

  public override func unmount(_ context: UIContext) {
    self.context = nil
    self.isHovered = false
    self.eye?.opacity = self.showsEye ? 1 : 0
  }

  /// Shows `wrap(row)` in place of the bare row, for a context menu or a drag. Call it before the
  /// row is mounted.
  public func wrapRow(_ wrap: (UIElement) -> UIElement) {
    self.child = wrap(self.listRow)
  }

  public func setLabel(_ value: String, _ context: UIContext) {
    guard value != self.label else { return }
    if self.name == self.label { self.setAccessibilityLabel(value) }
    self.label = value
    self.listRow.setLabel(value, context)
  }

  /// Renames it to automation; nothing is drawn.
  public func setAccessibilityLabel(_ value: String) {
    self.name = value
    self.arrow.name = value
    self.eye?.name = value
  }

  public func setDetail(_ value: String?, _ context: UIContext) { self.listRow.setDetail(value, context) }
  public func setSelected(_ value: Bool, _ context: UIContext) { self.listRow.setSelected(value, context) }
  /// Points the row out: `ListRow.flash(_:)`.
  public func flash(_ context: UIContext) { self.listRow.flash(context) }

  /// Turns the arrow; nil for a row with nothing inside.
  public func setExpanded(_ value: Bool?, _ context: UIContext) {
    guard value != self.isExpanded else { return }
    self.isExpanded = value
    self.arrow.setExpanded(value, context)
  }

  /// What the eye shows. A row made without one has no place for it.
  public func setVisibility(_ value: TreeRowVisibility, _ context: UIContext) {
    guard let eye = self.eye, value != self.visibility else { return }
    self.visibility = value
    eye.setState(value, context)
    eye.setRevealed(self.showsEye, context)
    self.listRow.setLabelDimmed(value == .hidden, context)
  }
}

extension TreeRow: AutomationLabelled, AutomationSelectable {
  package var automationLabel: String? { self.name }
  package var automationSelected: Bool { self.isSelected }
}

/// The arrow that opens a row of a tree, in a column of its own width: a click on it does not
/// reach the row. Empty, and nothing to click, when there is nothing to open.
final class DisclosureArrow: SingleChildElement {
  var onToggle: ((Input) -> Void)?
  var name: String { didSet { self.target.name = self.name } }
  private(set) var isExpanded: Bool?
  private let icon: AnimatedIcon
  private let target: TreeRowTarget
  private let blank: UIElement

  init(expanded: Bool?, name: String) {
    self.isExpanded = expanded
    self.name = name
    let icon = AnimatedIcon(.chevronRight, active: expanded == true).foregroundColor(.secondaryLabel)
    self.icon = icon
    let target = TreeRowTarget(name: name, verb: Self.verb(expanded)) {
      icon.frame(width: TreeRowMetrics.arrowWidth, height: TreeRowMetrics.targetHeight)
    }
    self.target = target
    let blank = Rectangle(.clear).frame(width: TreeRowMetrics.arrowWidth, height: 1)
    self.blank = blank
    super.init()
    self.applyContent([expanded == nil ? blank : target])
    target.onTap = { [weak self] input in self?.onToggle?(input) }
  }

  private static func verb(_ expanded: Bool?) -> String { expanded == true ? "Close" : "Open" }

  func setExpanded(_ value: Bool?, _ context: UIContext) {
    guard value != self.isExpanded else { return }
    let had = self.isExpanded != nil
    self.isExpanded = value
    self.target.verb = Self.verb(value)
    if (value != nil) != had { self.setChild(value == nil ? self.blank : self.target, context) }
    if let value { self.icon.setActive(value, context) }
  }
}

/// The eye at the end of a row: open, or struck through for something hidden. It fades with the
/// row's hover and keeps its place while unseen.
final class TreeRowEye: EffectElement {
  var name: String { didSet { self.target.name = self.name } }
  var onTap: ((Input) -> Void)? { didSet { self.target.onTap = self.onTap } }
  private let icon: AnimatedIcon
  private let target: TreeRowTarget

  init(_ state: TreeRowVisibility, name: String) {
    self.name = name
    let icon = AnimatedIcon(.eye, active: state == .hidden).foregroundColor(.secondaryLabel)
    self.icon = icon
    let target = TreeRowTarget(name: name, verb: Self.verb(state)) {
      icon.frame(width: TreeRowMetrics.eyeWidth, height: TreeRowMetrics.targetHeight)
    }
    self.target = target
    super.init(opacity: 1) { target }
  }

  private static func verb(_ state: TreeRowVisibility) -> String { state == .hidden ? "Show" : "Hide" }

  func setState(_ value: TreeRowVisibility, _ context: UIContext) {
    self.target.verb = Self.verb(value)
    self.icon.setActive(value == .hidden, context)
  }

  func setRevealed(_ value: Bool, _ context: UIContext) {
    self.setOpacity(value ? 1 : 0, context, animation: context.theme(for: self).motion.hover)
  }
}

/// What the arrow and the eye are clicked on, named by what a click does: "Open Left arm".
final class TreeRowTarget: HittableView, AutomationLabelled {
  var name: String
  var verb: String
  package var automationLabel: String? { self.verb + " " + self.name }

  init(name: String, verb: String, @UIElementBuilder content: () -> [UIElement]) {
    self.name = name
    self.verb = verb
    super.init(content: content)
  }
}
