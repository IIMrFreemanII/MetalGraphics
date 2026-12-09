import MetalGraphicsCore
import simd

/// One line of a `completionList`: the kind's letter (M, P, V, C, S, E, Pr: what `kindBadge`
/// colours), the name and, at the trailing edge, the type ("" for none).
public struct CompletionRow: BitwiseCopyable {
  public var badge: ImText
  public var label: ImText
  public var detail: ImText

  public init(badge: ImText, label: ImText, detail: ImText = .empty) {
    self.badge = badge
    self.label = label
    self.detail = detail
  }
}

/// A `completionList`'s sizes, as the retained `PopupChromeMetrics`.
enum PopupChromeMetrics {
  /// The rows' width, less the card's padding.
  static let width: Float = 420
  static let rowHeight: Float = 26
  static let padding: Float = 5
  static let rowSpacing: Float = 8
  static let footerTop: Float = 6
  static let footerSide: Float = 8
  static let footerBottom: Float = 2
  static let ruleTop: Float = 4
}

/// A `statusBar`'s sizes, as the retained `BarChromeMetrics`.
enum BarChromeMetrics {
  static let height: Float = 24
  static let spacing: Float = 12
  static let inset: Float = 12
}

extension ImmediateContext {
  /// A prominent row of a popup list (completion, @-mentions): `height` tall, a rounded highlight
  /// while hovered and, while `selected`, the accent fill with the accent's foreground on the
  /// label and the detail. `leading` is a badge before the label; `detail` sits at the trailing
  /// edge. The retained `ListRow(selectionStyle: .prominent, margin: 0, spacing: 8)` with a
  /// label and detail set in the roles given. Automation finds it by `label`, as a row.
  func popupRow(
    _ id: UInt64, label: ImText, labelRole: TextRole, detail: ImText, detailRole: TextRole, selected: Bool, height: Float,
    leading: () -> Void
  ) -> Interaction {
    let state = self.interact(id)
    var s = Style()
      .padding(top: 0, leading: ListMetrics.rowPadding, bottom: 0, trailing: ListMetrics.rowPadding)
      .cornerRadius(self.theme.radii.md)
    s.spec.x.mode = .grow
    s.spec.x.max = .infinity
    s.spec.y.mode = .fixed
    s.spec.y.value = height
    if selected {
      s = s.background(.accent)
      s.flags.insert(.selected)
    } else if state.hovered {
      s = s.background(.hover)
    }
    let meta = self.nodes.metas.append(NodeMeta(label: label, role: .row))
    self.open(
      .hstack, s.spacing(PopupChromeMetrics.rowSpacing), id: id, align: float2(0, 0.5), flags: .interactive,
      interact: state.slot, meta: meta
    )
    leading()
    self.appendText(label, role: labelRole, color: selected ? .accentForeground : .label, lineLimit: 1, style: Style())
    self.spacer()
    if !detail.isEmpty {
      self.appendText(
        detail, role: detailRole, color: selected ? .role(.accentForeground, alpha: 0.85) : .secondaryLabel, lineLimit: 1, style: Style())
    }
    self.close()
    return state
  }

  // MARK: Completion list

  /// The completion popup, the retained `CompletionList`: menu glass, `count` rows (`row(i)` says
  /// what row `i` shows: the kind's badge, the name, the type), the `selected` one on the accent,
  /// and under a hairline the `footer`, the selected one's detail. Returns the index of the row
  /// clicked this frame. Not in SwiftUI; put it over the text, where the caret is. The keys and
  /// the selection are the app's.
  ///
  ///     if let i = ui.completionList(count: items.count, selected: selected, footer: "Void") { i in
  ///       CompletionRow(badge: items[i].badge, label: items[i].label, detail: items[i].type)
  ///     } { accept(i) }
  ///
  /// `row` is called once per row each frame: give it text that outlives the frame (literals,
  /// `ImText` made in it from the app's strings), not an array built to pass in.
  @discardableResult
  public func completionList(
    count: Int, selected: Int, footer: ImText = .empty, _ style: Style = .none, row: (Int) -> CompletionRow
  ) -> Int? {
    let theme = self.theme
    self.idStack.append(self.id("Completion list"))
    defer { self.idStack.count -= 1 }
    let labelRole = self.font(.system(size: 12.5, design: .monospaced))
    let detailRole = self.font(.system(size: 11.5))
    let footerRole = self.font(.system(size: 11))
    var picked: Int?
    self.openCard(
      style.frame(width: PopupChromeMetrics.width + PopupChromeMetrics.padding * 2), glass: .menu, radius: theme.radii.lg,
      shadowRadius: 12, shadowY: 6, inner: Style().padding(PopupChromeMetrics.padding).fill(.horizontal), align: float2(0, 0))
    for i in 0..<count {
      let r = row(i)
      let state = self.popupRow(
        self.id(UInt64(bitPattern: Int64(i))), label: r.label, labelRole: labelRole, detail: r.detail, detailRole: detailRole,
        selected: i == selected, height: PopupChromeMetrics.rowHeight
      ) {
        self.kindBadge(r.badge)
      }
      if state.clicked { picked = i }
    }
    if !footer.isEmpty {
      self.append(
        .divider, Style().frame(height: 0.5).frame(maxWidth: .infinity).background(.separator).padding(top: PopupChromeMetrics.ruleTop))
      self.appendText(
        footer, role: footerRole, color: .secondaryLabel, lineLimit: 1,
        style: Style().padding(
          top: PopupChromeMetrics.footerTop, leading: PopupChromeMetrics.footerSide, bottom: PopupChromeMetrics.footerBottom,
          trailing: PopupChromeMetrics.footerSide))
    }
    self.closeCard()
    return picked
  }

  // MARK: Status bar

  /// The line under an editor, the retained `StatusBar`: where the caret is, what went wrong in
  /// the destructive colour, and the file's name at the trailing edge, on a bar over the content
  /// with a hairline above. 24 tall and as wide as it is given. Not in SwiftUI.
  ///
  ///     ui.statusBar(position: "Ln 12, Col 4", problem: loadError, file: "Greeter.swift")
  public func statusBar(position: ImText, problem: ImText = .empty, file: ImText = .empty, _ style: Style = .none) {
    let role = self.font(.system(size: 11))
    var bar = style.background(.barOverContent)
    if bar.spec.x.mode == .fit, bar.spec.x.max == .infinity { bar.spec.x.mode = .grow }
    self.open(.zstack, bar, align: float2(0, 0))
    self.open(
      .hstack,
      Style().padding(horizontal: BarChromeMetrics.inset).spacing(BarChromeMetrics.spacing)
        .frame(minHeight: BarChromeMetrics.height).fill(.horizontal),
      align: float2(0, 0.5))
    self.appendText(position, role: role, color: .secondaryLabel, lineLimit: 0, style: Style())
    self.appendText(problem, role: role, color: .destructive, lineLimit: 1, style: Style())
    self.spacer()
    self.appendText(file, role: role, color: .secondaryLabel, lineLimit: 0, style: Style())
    self.close()
    self.append(.divider, Style().frame(height: 0.5).frame(maxWidth: .infinity).background(.separator))
    self.close()
  }
}
