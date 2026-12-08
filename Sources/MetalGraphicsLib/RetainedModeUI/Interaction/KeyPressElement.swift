import AppKit
import GameController


/// Offers key presses that reach it to `action`. Made by `.onKeyPress`.
///
/// A press reaches it when the focused element is inside it, or, with nothing focused, when no
/// focusable element is around it. See `UIContext.dispatchKeys(_:)`.
public final class KeyPressElement : SingleChildElement {
  private let keys: Set<KeyEquivalent>?
  private let characters: CharacterSet?
  private let phases: KeyPress.Phases

  /// Settable, and cleared while unmounted, like a `HittableView`'s handlers.
  public var action: ((KeyPress) -> KeyPress.Result)?

  public init(
    keys: Set<KeyEquivalent>? = nil, characters: CharacterSet? = nil, phases: KeyPress.Phases,
    action: ((KeyPress) -> KeyPress.Result)?, @UIElementBuilder content: () -> [UIElement]
  ) {
    self.keys = keys
    self.characters = characters
    self.phases = phases
    self.action = action
    super.init()
    self.applyContent(content())
  }

  /// `@Component` assigns `action` through these, so a handler written with no parameter fits
  /// it as well as one that takes the press.
  public static func adapt(_ action: @escaping () -> KeyPress.Result) -> (KeyPress) -> KeyPress.Result {
    { _ in action() }
  }

  public static func adapt(_ action: @escaping (KeyPress) -> KeyPress.Result) -> (KeyPress) -> KeyPress.Result {
    action
  }

  public override func mount(_ context: UIContext) {
    context.registerKeyHandler(self)
  }

  public override func unmount(_ context: UIContext) {
    context.unregisterKeyHandler(self)
  }

  func handle(_ press: KeyPress) -> KeyPress.Result {
    guard let action = self.action, self.phases.contains(press.phase) else { return .ignored }
    if let keys = self.keys, !keys.contains(press.key) { return .ignored }
    if let characters = self.characters {
      // A key that types nothing matches no character set.
      guard !press.characters.isEmpty,
            press.characters.unicodeScalars.allSatisfy({ characters.contains($0) })
      else { return .ignored }
    }
    return action(press)
  }
}

extension UIElementWrapping where Self: UIElement {
  /// Calls `action` when `key` goes down or repeats while this element, or something in it, is
  /// focused. `.handled` stops the press; `.ignored` passes it on to the handlers around this one.
  public func onKeyPress(_ key: KeyEquivalent, action: @escaping () -> KeyPress.Result) -> KeyPressElement {
    KeyPressElement(keys: [key], phases: [.down, .repeat], action: KeyPressElement.adapt(action)) {
      self
    }
  }

  public func onKeyPress(
    _ key: KeyEquivalent, phases: KeyPress.Phases = [.down, .repeat],
    action: @escaping (KeyPress) -> KeyPress.Result
  ) -> KeyPressElement {
    KeyPressElement(keys: [key], phases: phases, action: action) {
      self
    }
  }

  public func onKeyPress(
    keys: Set<KeyEquivalent>, phases: KeyPress.Phases = [.down, .repeat],
    action: @escaping (KeyPress) -> KeyPress.Result
  ) -> KeyPressElement {
    KeyPressElement(keys: keys, phases: phases, action: action) {
      self
    }
  }

  /// Only presses whose every typed character is in `characters`.
  public func onKeyPress(
    characters: CharacterSet, phases: KeyPress.Phases = [.down, .repeat],
    action: @escaping (KeyPress) -> KeyPress.Result
  ) -> KeyPressElement {
    KeyPressElement(characters: characters, phases: phases, action: action) {
      self
    }
  }

  /// Every key.
  public func onKeyPress(
    phases: KeyPress.Phases = [.down, .repeat], action: @escaping (KeyPress) -> KeyPress.Result
  ) -> KeyPressElement {
    KeyPressElement(phases: phases, action: action) {
      self
    }
  }
}
