import Foundation
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosGenericTestSupport
import Testing

@testable import ReactiveUIMacrosPlugin

private let macros: [String: Macro.Type] = ["Component": ComponentMacro.self, "State": StateMacro.self]

/// The expansion as the compiler would see it, and the diagnostics with their severity.
private func expand(_ source: String) -> (text: String, diagnostics: [Diagnostic]) {
  let file = Parser.parse(source: source)
  let context = BasicMacroExpansionContext()
  let expanded = file.expand(
    macroSpecs: macros.mapValues { MacroSpec(type: $0) },
    contextGenerator: { syntax in
      BasicMacroExpansionContext(sharingWith: context, lexicalContext: syntax.allMacroLexicalContexts())
    },
    indentationWidth: .spaces(2)
  )
  return (expanded.description, context.diagnostics)
}



@Suite("Reference")
struct DiagnosticReferenceTests {
  @Test("every F message ends with its code and the doc anchor that explains it")
  func suffix() {
    #expect(DiagnosticReference.suffix("F3") == " [F3: docs/CompileTimeState.md#f3]")
    #expect(DiagnosticReference.suffix("F24") == " [F24: docs/CompileTimeState.md#f24]")
    #expect(DiagnosticReference.suffix("X1") == "")
    #expect(withoutReference("a message. [F3: docs/CompileTimeState.md#f3]") == "a message.")
  }
}

@Suite("Messages")
struct MessageTests {
  private func component(members: String = "", _ body: String) -> String {
    """
    @Component
    final class C: SingleChildElement {
      @State var color: float4 = .blue
      @State var on: Bool = false
    \(members)

      @UIElementBuilder var body: [UIElement] {
    \(body)
      }
    }
    """
  }

  private func messages(_ source: String) -> [String] {
    expand(source).diagnostics.map(\.message).map(withoutReference)
  }

  @Test("F2: several conditions in one 'if' say how to write them")
  func severalConditions() {
    let messages = messages(component("    if self.on, self.color == .red {\n      Rectangle(.red)\n    }"))
    #expect(messages.count == 1)
    #expect(messages.first?.contains("join them with '&&'") == true)
  }

  // The F4 met most often: agents wrote their own component into a body (phase 1 of
  // docs/UIAuthoringSkillPlan.md), and one gave up on @Component when the message said only to
  // extract what already was a class.
  @Test("F4: a component of one's own in a body says where it can be built")
  func ownComponent() {
    #expect(messages(component("    NoteList(notes: [])")) == [
      "'NoteList' is not an element @Component knows: a body holds only the library's elements "
        + "(ElementCatalog.swift). Build a component of your own where code runs: a list's row closure "
        + "('VList(items: self.rows) { row in NoteList(…) }'), or a presentation's or navigation "
        + "destination's content. A new library element needs a TypeSpec in ElementCatalog.swift."
    ])
  }

  @Test("F10: a model's array says how to show it")
  func modelArray() {
    let messages = messages(component(
      members: "  @Bindable let model: NotesModel = .shared",
      "    VList(items: self.model.notes) { note in\n      NoteRow(note: note)\n    }"
    ))
    #expect(messages.count == 1)
    #expect(messages.first?.contains("'self.model.notes' is a model's array, which a list cannot show yet") == true)
    #expect(messages.first?.contains("subscribe in 'onMount', not through @Bindable") == true)
  }

  @Test("F7: a hand-written __modelDidChange beside a @Bindable model")
  func handWrittenModelDidChange() {
    let messages = messages(component(
      members: "  @Bindable let model: NotesModel = .shared\n  override func __modelDidChange(_ token: Int, _ animated: Bool) {}",
      "    Text(self.model.title)"
    ))
    #expect(messages == [
      "@Component generates '__modelDidChange' for its @Bindable models. To subscribe to a model by hand "
        + "(in 'onMount'), hold it as a plain 'let', not @Bindable."
    ])
  }

  @Test("F7: a component subscribing by hand, with no @Bindable, may override it")
  func handSubscription() {
    #expect(messages(component(
      members: "  let model: NotesModel = .shared\n  override func __modelDidChange(_ token: Int, _ animated: Bool) {}",
      "    Text(\"Notes\")"
    )) == [])
  }
}
