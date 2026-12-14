import simd

/// A pane header's sizes.
public enum PaneHeaderMetrics {
  /// The row's height, not counting the hairline under it.
  public static let height: Float = 36
  /// Between the row's edges and its content.
  public static let inset: Float = 10
}

/// The row on top of a panel: its title in headline type, a count or detail after it in the
/// secondary caption, a spacer, and an optional control at the trailing edge, with a 0.5 pt
/// separator under it. The rail panels of an editor (outliner, inspector, lights) start with one.
///
///     PaneHeader("Outliner", detail: "12", trailing: Button(action: add) { Image(icon: .plus) }.buttonStyle(.borderless))
///
/// `setTitle` and `setDetail` change the texts in place and skip a value it already shows.
public final class PaneHeader : SingleChildElement {
  public private(set) var title: String
  public private(set) var detail: String
  private let titleText: Text
  private let detailText: Text

  public init(_ title: String, detail: String = "", trailing: UIElement? = nil) {
    self.title = title
    self.detail = detail
    let titleText = Text(title).font(.headline).lineLimit(1)
    let detailText = Text(detail).font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
    self.titleText = titleText
    self.detailText = detailText
    super.init()
    self.applyContent([
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          titleText
          detailText
          Spacer()
          if let trailing { trailing }
        }
        .padding(Inset(horizontal: PaneHeaderMetrics.inset))
        .frame(maxWidth: .infinity, minHeight: PaneHeaderMetrics.height, maxHeight: PaneHeaderMetrics.height)
        Divider(thickness: 0.5)
      },
    ])
  }

  /// Replaces the detail after the title; nothing changes when it is the same.
  public func setDetail(_ value: String, _ context: UIContext) {
    guard value != self.detail else { return }
    self.detail = value
    self.detailText.setText(value, context)
  }

  /// Replaces the title; nothing changes when it is the same.
  public func setTitle(_ value: String, _ context: UIContext) {
    guard value != self.title else { return }
    self.title = value
    self.titleText.setText(value, context)
  }
}
