import Foundation

/// A window's ear for `ThemeStore.shared`: on its window's thread, swaps the context's theme for
/// the one showing. Subscribed before the window's tree is built, so it hears a change before
/// any component of the tree does.
final class ThemeSubscriber : UIElement {
  private unowned let context: UIContext

  init(context: UIContext) {
    self.context = context
    super.init()
    ThemeStore.shared.observers.add(self, token: 0)
  }

  func stop() {
    ThemeStore.shared.observers.remove(self)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    self.context.setTheme(ThemeStore.shared.theme)
  }
}
