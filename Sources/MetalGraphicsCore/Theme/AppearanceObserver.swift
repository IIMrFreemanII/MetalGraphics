import AppKit

/// Follows the system appearance on the main thread and writes it to `ThemeStore.shared`, which
/// tells every window. Started with the first window.
@MainActor package enum AppearanceObserver {
  private static var observation: NSKeyValueObservation?

  static package func startIfNeeded() {
    guard self.observation == nil, let app = NSApp else { return }
    ThemeStore.shared.setSystemAppearance(Self.appearance(of: app.effectiveAppearance))
    self.observation = app.observe(\.effectiveAppearance, options: [.new]) { app, _ in
      MainActor.assumeIsolated {
        ThemeStore.shared.setSystemAppearance(Self.appearance(of: app.effectiveAppearance))
      }
    }
  }

  static package func appearance(of appearance: NSAppearance) -> Appearance {
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
  }
}
