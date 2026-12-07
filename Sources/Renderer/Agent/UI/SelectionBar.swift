import Foundation
import MetalGraphicsLib

/// The bar above the composer that names the scene's selection: "Selection", the primary
/// object's chip (or "3 objects") and + Reference, which puts chips for every selected object in
/// the composer. Hidden while nothing is selected. The selection is never attached on its own.
final class SelectionBar: SingleChildElement {
  /// What the bar shows: the selected objects and how the primary one looks.
  struct Content: Equatable {
    var count: Int
    var letter: String
    var hue: ThemeHue
    var label: String
  }

  var onReference: (() -> Void)?
  private(set) var content: Content?
  private var shown: UIElement = EmptyElement()

  override init() {
    super.init()
    child = shown
  }

  /// Shows `content`, or hides the bar for nil. Does nothing when it is what is shown.
  func setContent(_ content: Content?, _ context: UIContext) {
    guard content != self.content else { return }
    self.content = content
    guard let content else {
      setChild(EmptyElement(), context)
      return
    }
    let spacing = Theme.current.spacing
    let what: UIElement = content.count > 1
      ? Text("\(content.count) objects").font(.callout)
      : ReferenceChip(letter: content.letter, hue: content.hue, label: content.label)
    setChild(VStack(alignment: .leading, spacing: 0) {
      Divider(thickness: 0.5)
      HStack(spacing: spacing.xs) {
        Text("Selection").font(.callout).foregroundColor(.secondaryLabel)
        what
        Spacer()
        Button("+ Reference") { [weak self] in self?.onReference?() }.buttonStyle(.borderless)
      }.padding(Inset(vertical: spacing.xxs, horizontal: spacing.md))
    }.frame(maxWidth: .infinity, alignment: .leading), context)
  }
}
