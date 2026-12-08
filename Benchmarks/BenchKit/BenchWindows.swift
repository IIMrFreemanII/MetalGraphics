import AppKit

/// Keeps a quiet run's windows out of the user's way, the same in both apps (`--quiet`), and
/// the app with them: it runs as an accessory, with no focus, Dock icon or menu bar.
///
/// - `offscreen` pushes each window past every display (macOS keeps a corner of a titled window
///   on screen whatever its origin), leaving a corner 1 % opaque, floating and click-through.
///   MetalGraphics stops drawing a window it counts as hidden, so its app also sets
///   `RootViewRenderer.drawsWhenOccluded`, in case something hides it anyway.
/// - `transparent` keeps each window on screen, 1 % opaque, above other windows on every Space,
///   letting clicks through: visible to the system, so no switch is needed.
public enum BenchWindows {
  /// How opaque a quiet window is. Not 0: macOS counts a window of alpha 0 as hidden
  /// (`occlusionState` without `.visible`).
  public static let quietAlpha: CGFloat = 0.01

  /// Makes `window` unobtrusive the way `mode` says. Idempotent.
  @MainActor public static func makeUnobtrusive(_ window: NSWindow, mode: QuietMode) {
    switch mode {
    case .off:
      return
    case .offscreen:
      // Past every display's top left, with room for a window of any size.
      let union = NSScreen.screens.reduce(NSRect.zero) { $0.union($1.frame) }
      window.setFrameOrigin(NSPoint(x: union.minX - window.frame.width - 10_000, y: union.minY - window.frame.height - 10_000))
      // macOS keeps a corner of a titled window on screen whatever its origin: what is left is
      // 1 % opaque and lets every click through. Not 0: macOS counts a fully transparent window
      // as hidden, and SwiftUI may stop rendering a hidden one (the run marks itself invalid).
      // The corner floats above other windows on every Space, so nothing covers it either.
      window.alphaValue = quietAlpha
      window.hasShadow = false
      window.ignoresMouseEvents = true
      window.level = .floating
      window.collectionBehavior.insert([.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary])
      window.hidesOnDeactivate = false
      return
    case .transparent:
      break
    }
    window.alphaValue = quietAlpha
    window.ignoresMouseEvents = true
    window.hasShadow = false
    window.level = .floating
    window.collectionBehavior.insert([.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary])
    window.hidesOnDeactivate = false
  }

  /// Makes the app an accessory and applies `makeUnobtrusive` to every window it opens until
  /// the returned timer is invalidated, which the run does as measuring begins: every window has
  /// opened by then, and the sweep's wakeups stay out of what is measured. On the main thread.
  @MainActor static func keepQuiet(_ mode: QuietMode) -> Timer {
    NSApplication.shared.setActivationPolicy(.accessory)
    var seen = Set<ObjectIdentifier>()
    // Every 10 ms, so a new window shows opaque for a frame at most.
    return Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in
      MainActor.assumeIsolated {
        for window in NSApp.windows where !seen.contains(ObjectIdentifier(window)) {
          seen.insert(ObjectIdentifier(window))
          makeUnobtrusive(window, mode: mode)
        }
      }
    }
  }
}
