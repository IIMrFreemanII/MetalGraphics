import MetalGraphicsCore
import simd

/// The form's measurements, each the retained `FormMetrics` constant of the same name
/// (`RetainedModeUI/Form/FormControl.swift`).
enum FormLayout {
  /// `formInset` around the sections, `formTopInset` above the first, `sectionSpacing` between.
  static let inset: Float = 20
  static let topInset: Float = 18
  static let sectionSpacing: Float = 20
  /// `cardCornerRadius`.
  static let cardRadius: Float = 10
  /// `rowInset` (9 above and below, 14 at the sides) and `rowMinHeight` (22) around a row's content.
  static let rowInset = float2(14, 9)
  static let rowMinHeight: Float = 22
  /// `captionGap`: between a header or footer and the card.
  static let captionGap: Float = 6
  /// The card's outline, as `SectionCard` strokes it.
  static let cardOutline: Float = 0.5
}

extension ImmediateContext {
  /// Sections of rows down a grouped background, as SwiftUI's `Form` in its grouped style: fills
  /// what it is offered. Wrap it in `scroll` when it can be taller than the window.
  ///
  ///     ui.form {
  ///       ui.section("Account", footer: "Shown to others.") {
  ///         ui.formRow("Name") { ui.textField("Name", text: &name) }
  ///         ui.formRow { ui.toggle("Wi-Fi", isOn: &wifi) }
  ///       }
  ///     }
  public func form(_ style: Style = .none, content: () -> Void) {
    var s = Self.flexible(style)
    if !style.hasPaint { s = s.background(.groupedBackground) }
    s = s.padding(top: FormLayout.topInset, leading: FormLayout.inset, bottom: FormLayout.inset, trailing: FormLayout.inset)
    // Sections sit under one another at the leading edge, as wide as the form.
    self.open(.vstack, s, spacing: FormLayout.sectionSpacing, align: float2(0, 0))
    content()
    self.close()
  }

  /// A rounded card of rows with an optional `header` above it and `footer` under it, in the
  /// theme's secondary colour. Rows written with `formRow` are padded and separated as the
  /// retained `Section` does its children. `Section`'s immediate counterpart.
  public func section(_ header: ImText = .empty, footer: ImText = .empty, _ style: Style = .none, content: () -> Void) {
    self.open(.vstack, Self.fillWidth(style), spacing: FormLayout.captionGap, align: float2(0, 0))
    if !header.isEmpty {
      // The retained header is the callout type in semibold; the headline role is that, a size up.
      self.appendText(header, role: .headline, color: .secondaryLabel, lineLimit: 1, style: Style().padding(horizontal: FormLayout.rowInset.x))
    }
    var card = Style()
      .frame(maxWidth: .infinity)
      .background(.card)
      .border(.separator, width: FormLayout.cardOutline)
      .cornerRadius(FormLayout.cardRadius)
    card.flags.insert(.clips)
    self.open(.vstack, card, align: float2(0, 0))
    content()
    self.close()
    if !footer.isEmpty {
      self.appendText(footer, role: .subheadline, color: .secondaryLabel, lineLimit: 0, style: Style().padding(horizontal: FormLayout.rowInset.x))
    }
    self.close()
  }

  /// A row of a section's card: padded, at least as tall as a line of controls, a separator
  /// above it when it is not the first. With a `label` it is the label at the leading edge and
  /// `content` at the trailing one (`LabeledContent`); without, the content fills the row.
  public func formRow(_ label: ImText = .empty, _ style: Style = .none, content: () -> Void) {
    self.flushMemoBatch()
    if self.nodes.firstChild[self.current] >= 0 {
      // The retained separator starts at the rows' leading inset and runs to the card's edge.
      self.open(.vstack, Style().frame(maxWidth: .infinity).padding(top: 0, leading: FormLayout.rowInset.x), align: float2(0, 0))
      self.append(.divider, Style().frame(height: FormLayout.cardOutline).frame(maxWidth: .infinity).background(.separator))
      self.close()
    }
    var row = Self.fillWidth(style)
      .padding(horizontal: FormLayout.rowInset.x, vertical: FormLayout.rowInset.y)
      .frame(minHeight: FormLayout.rowMinHeight + FormLayout.rowInset.y * 2)
    row.spec.x.mode = .grow
    self.open(.hstack, row, spacing: ControlMetrics.labelSpacing)
    if label.isEmpty {
      content()
    } else {
      self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style())
      self.spacer()
      self.open(.hstack, Style(), spacing: self.theme.spacing.sm)
      content()
      self.close()
    }
    self.close()
  }
}
