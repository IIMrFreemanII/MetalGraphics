/// An element that keeps more of the theme than colours, which are resolved when drawn: a
/// `TextEditor`'s whole `EditorTheme`, say. It registers with `UIContext.addThemeObserver` on
/// mount, and catches up there with any change it missed while unmounted.
public protocol ThemeObserving: AnyObject {
  func themeDidChange(_ theme: Theme, _ context: UIContext)
}
