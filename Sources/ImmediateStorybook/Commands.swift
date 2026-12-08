import AppKit
import MetalGraphicsLib

/// What each Story menu item does. The `storybook.*` automation commands call the same functions.
@MainActor enum StoryCommands {
  static func nextStory() { Store.edit { $0.selectNeighbour(1) } }
  static func previousStory() { Store.edit { $0.selectNeighbour(-1) } }
  static func showCanvas() { Store.edit { $0.setMode(0) } }
  static func showDocs() { Store.edit { $0.setMode(1) } }
  static func cycleAppearance() { Store.edit { $0.cycleAppearance() } }
  static func actualSize() { Store.edit { $0.setZoom(1) } }
  static func zoomIn() { Store.edit { $0.stepZoom(1) } }
  static func zoomOut() { Store.edit { $0.stepZoom(-1) } }
  static func toggleOutline() { Store.edit { $0.setOutline(!$0.outline) } }
  static func resetArgs() { Store.edit { $0.resetArgs() } }
  static func clearActions() { Store.edit { $0.clearActions() } }

  static func install(in main: NSMenu) {
    let menu = main.addSubmenu("Story")
    menu.addCommand("Next Story", key: String(KeyEquivalent.downArrow.character), modifiers: [.command, .option]) { nextStory() }
    menu.addCommand("Previous Story", key: String(KeyEquivalent.upArrow.character), modifiers: [.command, .option]) { previousStory() }
    menu.addItem(.separator())
    menu.addCommand("Canvas", key: "1") { showCanvas() }
    menu.addCommand("Docs", key: "2") { showDocs() }
    menu.addItem(.separator())
    menu.addCommand("Cycle Appearance", key: "l", modifiers: [.command, .shift]) { cycleAppearance() }
    menu.addCommand("Actual Size", key: "0") { actualSize() }
    menu.addCommand("Zoom In", key: "=") { zoomIn() }
    menu.addCommand("Zoom Out", key: "-") { zoomOut() }
    menu.addCommand("Toggle Outline", key: "o", modifiers: [.command, .option]) { toggleOutline() }
    menu.addItem(.separator())
    menu.addCommand("Reset Args", key: "r", modifiers: [.command, .option]) { resetArgs() }
    menu.addCommand("Clear Actions", key: "k") { clearActions() }
  }
}
