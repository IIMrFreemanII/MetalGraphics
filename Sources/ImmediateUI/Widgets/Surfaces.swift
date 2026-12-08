import MetalGraphicsCore
import simd

/// The cards presentations draw on, in place: a popover's, a sheet's, an alert's, a confirmation
/// dialog's, a tooltip's and an open menu's, drawn where they are recorded (no overlay, not modal,
/// not anchored). The overlays (`popover`, `sheet`, `alert`, `menu`, tooltips) are these cards on
/// an overlay root, so there is one look. The retained `Popover`, `Sheet`, `Alert`,
/// `ConfirmationDialog`, `Tooltip` and `MenuPanel`, for a specimen or a surface of an app's own.
extension ImmediateContext {
  /// How `alertCard` lays its actions out. Nested, as `PickerStyle` is, so an app importing both
  /// UIs never meets two `AlertLayout`s.
  public enum AlertLayout: UInt8, Sendable, BitwiseCopyable {
    /// Side by side for one or two actions, stacked for more.
    case automatic
    case row
    case stack
  }

  /// An alert card's width, as the retained `Alert`.
  static let alertWidth: Float = 260
  /// A confirmation dialog card's width, as the retained `ConfirmationDialog`.
  static let confirmationDialogWidth: Float = 280
  /// A multiline tooltip wraps at this width.
  static let tooltipMaxWidth: Float = 420

  // MARK: Surfaces (the one look of each card)

  /// Opens a card: a box (`outer`: its size, offset) holding its glass, hairline and shadow as a
  /// shape of their own (so the shadow is the card's, and what is on it casts none), and over
  /// it a column (`inner`) for the content. Close with `closeCard`.
  func openCard(_ outer: Style, glass: ThemeMaterial, radius: Float, shadowRadius: Float, shadowY: Float, inner: Style, align: float2) {
    self.open(.zstack, outer, align: float2(0, 0))
    self.append(.shape, Style().fill().glass(glass).border(.separator, width: 0.5).cornerRadius(radius)
      .shadow(color: .shadow, radius: shadowRadius, y: shadowY))
    self.open(.vstack, inner, align: align)
  }

  func closeCard() {
    self.close()
    self.close()
  }

  /// Popover glass, radius 10, a 12 pt shadow.
  func openPopoverCard(_ style: Style) {
    let theme = self.theme
    self.openCard(style, glass: .popover, radius: theme.radii.lg, shadowRadius: 12, shadowY: 6,
                  inner: Style().padding(theme.spacing.md), align: float2(0, 0))
  }

  /// Sheet glass, radius 12, a 22 pt shadow: a sheet's, an alert's, a dialog's. A `width` makes
  /// the column fill it.
  func openSheetCard(_ style: Style, width: Float? = nil, padding: Float, spacing: Float, align: float2) {
    var inner = Style().padding(padding).spacing(spacing)
    var outer = style
    if let width {
      outer = outer.frame(width: width)
      inner = inner.fill(.horizontal)
    }
    self.openCard(outer, glass: .sheet, radius: self.theme.radii.xl, shadowRadius: 22, shadowY: 10, inner: inner, align: align)
  }

  /// Menu glass, radius 10, a 12 pt shadow.
  func openMenuCard(_ style: Style, width: Float?) {
    var outer = style
    var inner = Style().padding(self.theme.spacing.xxs)
    if let width {
      outer = outer.frame(width: width)
      inner = inner.fill(.horizontal)
    }
    self.openCard(outer, glass: .menu, radius: self.theme.radii.lg, shadowRadius: 12, shadowY: 6, inner: inner, align: float2(0, 0))
  }

  // MARK: Popover

  /// A popover's card with `content` on it, in place: what `popover` shows beside its anchor.
  ///
  ///     ui.popoverCard { ui.text("Pinned") }
  public func popoverCard(_ style: Style = .none, content: () -> Void) {
    self.openPopoverCard(style)
    content()
    self.closeCard()
  }

  // MARK: Sheet

  /// A sheet's card in place: `title`, the `content`, and `actions` at the trailing edge
  /// (cancel first, the prominent one last, as the retained `SheetLayout`), `width` wide.
  ///
  ///     ui.sheetCard(title: "Rename", content: { ui.textField("Name", text: &name) }, actions: {
  ///       ui.button("Cancel"); ui.button("Rename")
  ///     })
  public func sheetCard(title: ImText, width: Float = 320, _ style: Style = .none, content: () -> Void, actions: () -> Void) {
    let theme = self.theme
    self.openSheetCard(style, width: width, padding: theme.spacing.xl, spacing: theme.spacing.lg, align: float2(0, 0))
    if !title.isEmpty { self.appendText(title, role: .headline, color: .label, lineLimit: 0, style: Style()) }
    self.open(.vstack, Style().spacing(10).fill(.horizontal), align: float2(0, 0))
    content()
    self.close()
    self.open(.hstack, Style().spacing(theme.spacing.sm).fill(.horizontal), align: float2(0, 0.5))
    self.append(.spacer, Style())
    actions()
    self.close()
    self.closeCard()
  }

  // MARK: Alert and confirmation dialog

  /// An alert's card in place: the centred `title` and `message`, then the buttons `actions`
  /// records: side by side for up to two (`actionCount`, the caller's), stacked for more, or as
  /// `layout` says. 260 wide, as the retained `Alert`. The card only lays out: the caller orders
  /// the buttons (cancel first of two, last of a stack) and styles them.
  ///
  ///     ui.alertCard("Delete the file?", message: "This cannot be undone.", actionCount: 2) {
  ///       ui.button("Cancel"); ui.button("Delete")
  ///     }
  public func alertCard(
    _ title: ImText, message: ImText = .empty, layout: AlertLayout = .automatic, actionCount: Int, _ style: Style = .none, actions: () -> Void
  ) {
    let theme = self.theme
    self.openSheetCard(style, width: Self.alertWidth, padding: theme.spacing.lg, spacing: theme.spacing.md, align: float2(0.5, 0))
    let centred = Style().frame(maxWidth: .infinity, alignment: .center)
    if !title.isEmpty { self.appendText(title, role: .headline, color: .label, lineLimit: 0, style: centred) }
    if !message.isEmpty { self.appendText(message, role: .callout, color: .secondaryLabel, lineLimit: 0, style: centred) }
    let stacked = layout == .stack || (layout == .automatic && actionCount > 2)
    if stacked {
      self.open(.vstack, Style().spacing(theme.spacing.xs).fill(.horizontal), align: float2(0.5, 0.5))
    } else {
      self.open(.hstack, Style().spacing(theme.spacing.sm).fill(.horizontal), align: float2(0.5, 0.5))
    }
    actions()
    self.close()
    self.closeCard()
  }

  /// A confirmation dialog's card in place: the `title` (unless hidden), the `message`, and the
  /// choices `actions` records stacked full width, 280 wide, as the retained
  /// `ConfirmationDialog`. The caller adds Cancel and styles the buttons.
  public func confirmationDialogCard(
    _ title: ImText, message: ImText = .empty, titleVisible: Bool = true, _ style: Style = .none, actions: () -> Void
  ) {
    let theme = self.theme
    self.openSheetCard(style, width: Self.confirmationDialogWidth, padding: theme.spacing.lg, spacing: theme.spacing.md, align: float2(0.5, 0))
    let centred = Style().frame(maxWidth: .infinity, alignment: .center)
    if titleVisible, !title.isEmpty { self.appendText(title, role: .footnote, color: .secondaryLabel, lineLimit: 0, style: centred) }
    if !message.isEmpty { self.appendText(message, role: .callout, color: .secondaryLabel, lineLimit: 0, style: centred) }
    self.open(.vstack, Style().spacing(theme.spacing.xs).fill(.horizontal), align: float2(0.5, 0.5))
    actions()
    self.close()
    self.closeCard()
  }

  // MARK: Tooltip

  /// A tooltip's card in place: a small label on tooltip glass, or with `multiline` a hover card
  /// of up to 420 points that wraps, as the editor shows over a symbol. Not interactive.
  ///
  ///     ui.tooltipCard("Build and run (⌘R)")
  public func tooltipCard(_ text: ImText, multiline: Bool = false, _ style: Style = .none) {
    let theme = self.theme
    let inner = multiline
      ? Style().padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs + 2)
      : Style().padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xxs)
    self.openCard(style, glass: .tooltip, radius: multiline ? theme.radii.md : theme.radii.sm, shadowRadius: 8, shadowY: 4, inner: inner, align: float2(0, 0.5))
    if multiline {
      self.appendText(text, role: .footnote, color: .label, lineLimit: 0, style: Style().frame(maxWidth: Self.tooltipMaxWidth, alignment: .leading))
    } else {
      self.appendText(text, role: .footnote, color: .label, lineLimit: 1, style: Style())
    }
    self.closeCard()
  }

  // MARK: Menu panel

  /// An open menu's panel in place, `width` wide: the `menuItem`s and `menuDivider`s `content`
  /// records, on menu glass. Nothing closes it; the items' results are the caller's.
  ///
  ///     ui.menuPanel { ui.menuItem("Cut", shortcut: "⌘X"); ui.menuDivider(); ui.menuItem("Delete", role: .destructive) }
  public func menuPanel(width: Float = 220, _ style: Style = .none, content: () -> Void) {
    self.openMenuCard(style, width: width)
    content()
    self.closeCard()
  }
}
