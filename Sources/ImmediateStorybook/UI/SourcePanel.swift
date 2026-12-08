import Foundation
import ImmediateUI
import MetalGraphicsCore

/// A read-only code editor holding the Swift that makes a component with some args. The text is
/// rewritten only when the component or its args differ from what it was written for, so a
/// steady frame compares a few values and builds no string.
final class SnippetEditor: @unchecked Sendable {
  let editor: ImmediateTextEditor
  private var component = -1
  private var args = StoryArgs(values: [], texts: [])
  private var buffer: [UInt8] = []

  init() {
    self.editor = ImmediateTextEditor(text: "", styler: SwiftStyler())
    self.editor.isEditable = false
    self.editor.showsLineNumbers = false
    self.editor.matchesBrackets = false
  }

  /// Shows the snippet of `component` for `args`, writing it only when it changed.
  func update(component: Int, args: StoryArgs) {
    if self.component == component, self.args == args { return }
    self.component = component
    self.args = args
    let catalog = Catalog.shared
    self.buffer.removeAll(keepingCapacity: true)
    catalog.snippets[Int(catalog.components[component].snippet)](args, &self.buffer)
    self.editor.document.setText(String(decoding: self.buffer, as: UTF8.self))
  }

  /// The text now shown.
  var text: String { self.editor.document.string }
}

/// The Source panel: the shown story's snippet, with the args as Controls has them.
enum SourcePanel {
  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    s.source.update(component: s.component, args: s.args)
    let editor = s.source.editor
    ui.id("source") {
      ui.textEditor("Source code", editor: editor, .fill())
    }
  }
}
