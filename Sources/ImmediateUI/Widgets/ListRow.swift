import MetalGraphicsCore
import simd

/// A problem's severity, as the square a `listRow` shows before its content: the retained
/// `ListRowStatus`.
public enum ListRowStatus: UInt8, Sendable, BitwiseCopyable {
  case error, warning, note

  /// Its colour: destructive, warning, info.
  var color: float4 {
    switch self {
    case .error: .destructive
    case .warning: .warning
    case .note: .info
    }
  }
}

extension ImmediateContext {
  /// One row of a sidebar, tree, outline or list as the design system draws them, the retained
  /// `ListRow`: `height` tall (24; 38 with a `subtitle`), inset 8 from the sides and `indent`
  /// more at the leading edge, a rounded highlight while hovered and while `selected` (the label
  /// medium weight; with `prominent` the accent fill and the accent's foreground, as completion
  /// and quick open draw it). Before the label go the status square (error, warning or note) and
  /// `leading` (an icon, a kind badge); `subtitle` sits under the label in the secondary colour
  /// and `detail` at the trailing edge. Automation finds it by `label`, as a row.
  ///
  ///     let row = ui.listRow("main.swift", subtitle: "Sources/App", detail: "2:1", status: .warning) {
  ///       ui.kindBadge("S")
  ///     }
  ///     if row.doubleClicked { open() }
  ///
  /// Give rows that share a label an id each (`ui.id(index:)`).
  @discardableResult
  public func listRow(
    _ label: ImText, subtitle: ImText = .empty, detail: ImText = .empty, status: ListRowStatus? = nil,
    selected: Bool = false, prominent: Bool = false, height: Float? = nil, indent: Float = 0,
    _ style: Style = .none, leading: () -> Void = {}
  ) -> Interaction {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    let state = self.interact(id, disabled: disabled)
    let theme = self.theme
    let twoLines = !subtitle.isEmpty
    var s = Style()
      .padding(top: 0, leading: ListMetrics.rowPadding + indent, bottom: 0, trailing: ListMetrics.rowPadding)
      .cornerRadius(theme.radii.md)
    s.spec.x = style.spec.x.mode == .fit && style.spec.x.max == .infinity && style.spec.x.min == 0
      ? { var a = AxisSpec(); a.mode = .grow; a.max = .infinity; return a }() : style.spec.x
    s.spec.y.mode = .fixed
    s.spec.y.value = height ?? (twoLines ? ListMetrics.twoLineRowHeight : ListMetrics.rowHeight)
    s.spec.offset = style.spec.offset
    s.flags = style.flags
    s.effect = style.effect
    s.hasEffect = style.hasEffect
    if selected {
      s = s.background(prominent ? .accent : .selection)
      s.flags.insert(.selected)
    } else if state.hovered {
      s = s.background(.hover)
    }
    let onAccent = selected && prominent
    var meta = NodeMeta(label: style.help.isEmpty ? label : style.help, role: .row)
    meta.tooltip = !style.help.isEmpty
    self.open(
      .hstack, s.spacing(theme.spacing.xs), id: id, align: float2(0, 0.5), flags: .interactive, interact: state.slot,
      meta: self.nodes.metas.append(meta)
    )
    if let status {
      self.append(
        .shape, Style().frame(width: ListMetrics.statusSide, height: ListMetrics.statusSide)
          .cornerRadius(ListMetrics.statusRadius).background(status.color)
      )
    }
    leading()
    let labelRole: TextRole = selected && !prominent ? self.font(.system(size: 13, weight: .medium)) : .body
    let labelColor: float4 = onAccent ? .accentForeground : .label
    if twoLines {
      self.open(.vstack, Style().spacing(ListMetrics.lineSpacing), align: float2(0, 0))
      self.appendText(label, role: labelRole, color: labelColor, lineLimit: 1, style: Style())
      self.appendText(subtitle, role: .subheadline, color: onAccent ? .role(.accentForeground, alpha: 0.85) : .secondaryLabel, lineLimit: 1, style: Style())
      self.close()
    } else {
      self.appendText(label, role: labelRole, color: labelColor, lineLimit: 1, style: Style())
    }
    self.spacer()
    if !detail.isEmpty {
      self.appendText(detail, role: .subheadline, color: onAccent ? .role(.accentForeground, alpha: 0.85) : .secondaryLabel, lineLimit: 1, style: Style())
    }
    self.close()
    return state
  }

  /// A symbol's kind as a small coloured tile with a letter: C for a class, S a struct, M a
  /// method. `color` is the tile's colour; without it the letter's own (`KindBadgeColor`: M
  /// method, P property, V variable, C class, S struct, E enum, Pr protocol, grey for the rest).
  /// The retained `KindBadge`.
  ///
  ///     ui.kindBadge("S")
  public func kindBadge(_ letter: ImText, color: float4? = nil, _ style: Style = .none) {
    let tile = color ?? KindBadgeColor.color(
      forUTF8: self.arena.pointee.buffer(letter).bindMemory(to: UInt8.self)
    )
    var s = Style().frame(width: ListMetrics.kindBadgeSide, height: ListMetrics.kindBadgeSide)
      .background(tile).cornerRadius(ListMetrics.kindBadgeRadius)
    s.spec.offset = style.spec.offset
    s.flags = style.flags
    s.help = style.help
    self.open(.zstack, s, align: float2(0.5, 0.5))
    self.appendText(letter, role: self.font(.system(size: 10, weight: .bold)), color: .accentForeground, lineLimit: 1, style: Style())
    self.close()
  }

  /// A scroll bar as a scroll view draws it, on its own: the 5 point capsule-ended bar, `length`
  /// long, in the scroll indicator colour (`vertical`, else horizontal). For a spec or a custom
  /// scroller. The retained `ScrollIndicator`.
  ///
  ///     ui.scrollIndicator(length: 60)
  public func scrollIndicator(length: Float, vertical: Bool = true, _ style: Style = .none) {
    let thickness = ListMetrics.scrollIndicatorThickness
    var s = Style().frame(width: vertical ? thickness : length, height: vertical ? length : thickness)
      .background(.scrollIndicator).cornerRadius(thickness * 0.5)
    s.spec.offset = style.spec.offset
    s.flags = style.flags
    self.append(.shape, s)
  }
}

extension ListMetrics {
  /// A two-line row's height, as the Problems list's: `ListRowMetrics.twoLineHeight`.
  static var twoLineRowHeight: Float { 38 }
  /// The status square's side and corner radius: `ListRowMetrics.statusSide`.
  static var statusSide: Float { 8 }
  static var statusRadius: Float { 2 }
  /// Between a label and its subtitle: `ListRowMetrics.lineSpacing`.
  static var lineSpacing: Float { 1 }
  /// A kind badge's side and corner radius: `KindBadge.side`.
  static var kindBadgeSide: Float { 16 }
  static var kindBadgeRadius: Float { 4 }
  /// A scroll bar's thickness: `ScrollViewIndicator.thickness`.
  static var scrollIndicatorThickness: Float { 5 }
}
