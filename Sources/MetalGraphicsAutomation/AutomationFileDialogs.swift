import AppKit

/// Presents normal AppKit file panels and makes their completion addressable by in-process
/// automation. Modern file panels host their chooser in a remote view and expose no public
/// setter for selected URLs; this bridge provides an explicit, validated completion route.
@MainActor public enum AutomationFileDialogs {
  private struct Pending {
    let panel: NSSavePanel
    let completion: @MainActor ([URL]?) -> Void
  }
  private static var pending: [ObjectIdentifier: Pending] = [:]

  /// A normal Open panel. Cancellation returns nil; acceptance returns the selected URLs.
  public static func begin(_ panel: NSOpenPanel, for window: NSWindow? = nil, completion: @escaping @MainActor ([URL]?) -> Void) {
    let key = ObjectIdentifier(panel)
    pending[key] = Pending(panel: panel, completion: completion)
    let finish: @MainActor (NSApplication.ModalResponse) -> Void = { response in
      guard let entry = pending.removeValue(forKey: key) else { return }
      entry.completion(response == .OK ? panel.urls : nil)
    }
    if let window { panel.beginSheetModal(for: window, completionHandler: finish) }
    else { panel.begin(completionHandler: finish) }
  }

  /// A normal Save panel. Cancellation returns nil; acceptance returns the destination URL.
  public static func begin(_ panel: NSSavePanel, for window: NSWindow? = nil, completion: @escaping @MainActor (URL?) -> Void) {
    let key = ObjectIdentifier(panel)
    pending[key] = Pending(panel: panel, completion: { completion($0?.first) })
    let finish: @MainActor (NSApplication.ModalResponse) -> Void = { response in
      guard let entry = pending.removeValue(forKey: key) else { return }
      entry.completion(response == .OK ? panel.url.map { [$0] } : nil)
    }
    if let window { panel.beginSheetModal(for: window, completionHandler: finish) }
    else { panel.begin(completionHandler: finish) }
  }

  /// Synchronous counterparts for existing save-before-close and quit guards. The modal
  /// loop still services native automation; an accepted URL overrides its cancellation exit.
  public static func runModal(_ panel: NSOpenPanel) -> [URL]? {
    let key = ObjectIdentifier(panel)
    var chosen: [URL]?
    var answered = false
    pending[key] = Pending(panel: panel, completion: { chosen = $0; answered = true })
    let response = panel.runModal()
    pending.removeValue(forKey: key)
    return answered ? chosen : (response == .OK ? panel.urls : nil)
  }

  public static func runModal(_ panel: NSSavePanel) -> URL? {
    let key = ObjectIdentifier(panel)
    var chosen: [URL]?
    var answered = false
    pending[key] = Pending(panel: panel, completion: { chosen = $0; answered = true })
    let response = panel.runModal()
    pending.removeValue(forKey: key)
    return answered ? chosen?.first : (response == .OK ? panel.url : nil)
  }

  static func canChooseURL(_ panel: NSSavePanel) -> Bool { pending[ObjectIdentifier(panel)] != nil }

  /// Completes the application's registered continuation exactly once, after dismissing the
  /// real panel. Its native cancellation callback sees the removed entry and is ignored.
  static func accept(_ panel: NSSavePanel, url: URL) {
    guard let entry = pending.removeValue(forKey: ObjectIdentifier(panel)) else { return }
    panel.cancel(nil)
    entry.completion([url])
  }
}
