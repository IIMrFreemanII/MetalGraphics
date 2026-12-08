import Foundation

extension ThemeStore {
  /// Every retained reader, in every window, made the first time one asks and fed by the store's
  /// listeners. One list: all of the theme changes together.
  var observers: ModelObservers {
    self.extensionObject {
      let observers = ModelObservers()
      return (observers, { observers.notify() })
    }
  }

  /// For `@Bindable`: every property feeds the same readers.
  public func __observers(named name: String) -> ModelObservers {
    self.observers
  }
}
