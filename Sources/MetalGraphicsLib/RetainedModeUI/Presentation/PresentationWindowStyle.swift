import simd

extension PresentationWindowStyle {
  /// The style `presentation` shows with: the nearest set on it, around it, or on the presentation
  /// it is in, else `.inline`. O(depth); once per presentation.
  static func effective(for presentation: PresentationElement) -> PresentationWindowStyle {
    // On the element it modifies: `Button(…).presentationWindow(.floating).sheet(…)`.
    var current = presentation.child
    while let element = current {
      if let style = element as? PresentationWindowStyleElement { return style.style }
      guard let single = element as? SingleChildElement else { break }
      current = single.child
    }
    var ancestor = presentation.parent
    while let element = ancestor {
      if let style = element as? PresentationWindowStyleElement { return style.style }
      if let root = element as? PresentationRoot { return root.inheritedWindowStyle }
      ancestor = element.parent
    }
    return .inline
  }
}

/// Sets the window style of the presentations under it. Made by `.presentationWindow(_:)`. Draws
/// nothing and takes its content's layout.
public final class PresentationWindowStyleElement : SingleChildElement {
  public private(set) var style: PresentationWindowStyle

  public init(_ style: PresentationWindowStyle, @UIElementBuilder content: () -> [UIElement]) {
    self.style = style
    super.init()
    self.applyContent(content())
  }

  /// Applies to what is presented from now on; what shows stays where it is.
  public func setStyle(_ value: PresentationWindowStyle, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.style = value
  }
}

extension UIElementWrapping where Self: UIElement {
  /// Shows the sheets, covers, popovers, alerts and dialogs under it in a window of their own, or
  /// over the app's (see `PresentationWindowStyle`).
  public func presentationWindow(_ style: PresentationWindowStyle) -> PresentationWindowStyleElement {
    PresentationWindowStyleElement(style) { self }
  }
}
