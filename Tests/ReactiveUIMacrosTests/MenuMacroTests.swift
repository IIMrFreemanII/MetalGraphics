import Foundation
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

@testable import ReactiveUIMacrosPlugin

/// The component's expansion, whitespace-normalised, and its diagnostics.
private func expand(_ source: String) -> (text: String, diagnostics: [String]) {
  let file = Parser.parse(source: source)
  let context = BasicMacroExpansionContext()
  let expanded = file.expand(
    macroSpecs: ["Component": MacroSpec(type: ComponentMacro.self), "State": MacroSpec(type: StateMacro.self)],
    contextGenerator: { syntax in
      BasicMacroExpansionContext(sharingWith: context, lexicalContext: syntax.allMacroLexicalContexts())
    },
    indentationWidth: .spaces(2)
  )
  let text = expanded.description
    .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { !$0.isEmpty }.joined(separator: "\n")
  return (text, context.diagnostics.map { withoutReference($0.message) })
}

private func component(states: String, _ body: String) -> String {
  """
  @Component
  final class C: SingleChildElement {
  \(states)

    @UIElementBuilder var body: [UIElement] {
  \(body)
    }
  }
  """
}

/// `text` holds `part`; the expansion is shown when it does not.
private func expectContains(_ text: String, _ part: String, sourceLocation: Testing.SourceLocation = #_sourceLocation) {
  if !text.contains(part) { Issue.record("missing \(part) in\n\(text)", sourceLocation: sourceLocation) }
}

@Suite("Menus")
struct MenuMacroTests {
  @Test("Menu's title follows its state; its items are a handler, armed on mount and cleared on unmount")
  func menu() {
    let (text, diagnostics) = expand(component(
      states: "  @State var title: String = \"Sort\"\n  @State var byName: Bool = true",
      """
          Menu(self.title) {
            MenuItem("Name", checked: self.byName) { self.byName = true }
            MenuSeparator()
            RenameItem(owner: self)
          }
      """
    ))
    #expect(diagnostics.isEmpty, "\(diagnostics)")
    expectContains(text, "private var __n0a: Menu? = nil")
    expectContains(text, "let n0a = Menu(self._title)\n")
    expectContains(text, "n.setTitle(self._title, context")
    expectContains(text, "self.__n0a?.items = presentationContent({")
    expectContains(text, "self.__n0a?.items = nil")
    // Built when the menu opens, not with the tree: a component of the app's own may be in it.
    #expect(!text.contains("let n0_0 = MenuItem"))
    #expect(!text.contains("= RenameItem(owner: self)\n"))
  }

  @Test("items: written as an argument is the handler too")
  func labelledItems() {
    let (text, diagnostics) = expand(component(
      states: "",
      """
          Menu("Scene", items: { MenuItem("Reset") })
      """
    ))
    #expect(diagnostics.isEmpty, "\(diagnostics)")
    expectContains(text, "let n0a = Menu(\"Scene\")\n")
    expectContains(text, "self.__n0a?.items = presentationContent({")
  }

  @Test(".contextMenu's items are armed like Menu's; the element it wraps is built with the tree")
  func contextMenu() {
    let (text, diagnostics) = expand(component(
      states: "  @State var name: String = \"Notes\"",
      """
          Text(self.name).contextMenu {
            MenuItem("Rename") { self.name = "Renamed" }
            MenuItem("Delete", role: .destructive) { self.delete() }
          }
      """
    ))
    #expect(diagnostics.isEmpty, "\(diagnostics)")
    expectContains(text, "private var __n0b: ContextMenuElement? = nil")
    expectContains(text, "let n0b = n0a.contextMenu()")
    expectContains(text, "self.__n0b?.items = presentationContent({")
    expectContains(text, "self.__n0b?.items = nil")
    #expect(!text.contains("MenuItem(\"Rename\")\n.font"))
  }

  @Test(".contextMenu takes a method reference: armed like a closure, the chain built with the placeholder")
  func contextMenuReference() {
    let (text, diagnostics) = expand(component(
      states: "  @State var name: String = \"Notes\"",
      """
          Text(self.name).contextMenu(self.menuEntries)
      """
    ))
    #expect(diagnostics.isEmpty, "\(diagnostics)")
    expectContains(text, "let n0b = n0a.contextMenu()")
    expectContains(text, "self.__n0b?.items = presentationContent(self.menuEntries)")
    expectContains(text, "self.__n0b?.items = nil")
    #expect(!text.contains("contextMenu(self.menuEntries)()"))
  }

  @Test("A labelled handler takes a reference too: .onTapGesture(perform: self.tap)")
  func labelledHandlerReference() {
    let (text, diagnostics) = expand(component(
      states: "  @State var name: String = \"Notes\"",
      """
          Text(self.name).onTapGesture(count: 2, perform: self.open)
      """
    ))
    #expect(diagnostics.isEmpty, "\(diagnostics)")
    // The chain keeps the other arguments and takes the placeholder; the reference is armed on mount.
    expectContains(text, "let n0b = n0a.onTapGesture(count: 2) { _ in")
    expectContains(text, "self.__n0b?.tapAction = HittableView.tapAction(self.open)")
    expectContains(text, "self.__n0b?.tapAction = nil")
    #expect(!text.contains("n0a.onTapGesture(count: 2, perform: self.open)"))
  }
}
