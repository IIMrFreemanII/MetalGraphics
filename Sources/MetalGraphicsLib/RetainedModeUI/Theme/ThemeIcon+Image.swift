extension Image {
  /// One of the design system's glyphs, at its natural size, in the foreground colour
  /// (`.label` unless `.foregroundColor(_:)` says otherwise). Not in SwiftUI.
  public convenience init(icon: ThemeIcon) {
    self.init(svg: icon.svg)
  }
}
