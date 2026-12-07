import AppKit
import MetalGraphicsLib

@MainActor enum StorybookCommands {
  static func install(in main: NSMenu) {
    let menu = main.addSubmenu("Story")
    menu.addCommand("Next Story", key: String(KeyEquivalent.downArrow.character), modifiers: [.command, .option]) {
      StorybookModel.shared.selectNeighbour(1, in: StoryRegistry.catalog())
    }
    menu.addCommand("Previous Story", key: String(KeyEquivalent.upArrow.character), modifiers: [.command, .option]) {
      StorybookModel.shared.selectNeighbour(-1, in: StoryRegistry.catalog())
    }
    menu.addItem(.separator())
    menu.addCommand("Canvas", key: "1") { StorybookModel.shared.setMode(.canvas) }
    menu.addCommand("Docs", key: "2") { StorybookModel.shared.setMode(.docs) }
    menu.addItem(.separator())
    menu.addCommand("Cycle Appearance", key: "l", modifiers: [.command, .shift]) { StorybookModel.shared.cycleAppearance() }
    menu.addCommand("Actual Size", key: "0") { StorybookModel.shared.setZoom(1) }
    menu.addCommand("Zoom In", key: "=") { StorybookModel.shared.stepZoom(1) }
    menu.addCommand("Zoom Out", key: "-") { StorybookModel.shared.stepZoom(-1) }
    menu.addCommand("Toggle Outline", key: "o", modifiers: [.command, .option]) {
      StorybookModel.shared.setOutline(!StorybookModel.shared.outline)
    }
    menu.addItem(.separator())
    menu.addCommand("Reset Args", key: "r", modifiers: [.command, .option]) { StorybookModel.shared.resetArgs(in: StoryRegistry.catalog()) }
    menu.addCommand("Clear Actions", key: "k") { StorybookModel.shared.clearActions() }
  }
}
