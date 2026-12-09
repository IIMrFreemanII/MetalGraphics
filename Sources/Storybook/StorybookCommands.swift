import AppKit
import MetalGraphicsLib

@MainActor enum StorybookCommands {
  // What each Story menu item does. The automation commands call the same functions.
  static func nextStory() { StorybookModel.shared.selectNeighbour(1, in: StoryRegistry.catalog()) }
  static func previousStory() { StorybookModel.shared.selectNeighbour(-1, in: StoryRegistry.catalog()) }
  static func showCanvas() { StorybookModel.shared.setMode(.canvas) }
  static func showDocs() { StorybookModel.shared.setMode(.docs) }
  static func cycleAppearance() { StorybookModel.shared.cycleAppearance() }
  static func actualSize() { StorybookModel.shared.setZoom(1) }
  static func zoomIn() { StorybookModel.shared.stepZoom(1) }
  static func zoomOut() { StorybookModel.shared.stepZoom(-1) }
  static func toggleOutline() { StorybookModel.shared.setOutline(!StorybookModel.shared.outline) }
  static func resetArgs() { StorybookModel.shared.resetArgs(in: StoryRegistry.catalog()) }
  static func clearActions() { StorybookModel.shared.clearActions() }
  static func replay() { StorybookModel.shared.replay() }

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
