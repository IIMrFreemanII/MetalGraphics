import SwiftSyntaxMacros
import SwiftSyntaxMacrosGenericTestSupport
import Testing

@testable import ReactiveUIMacrosPlugin

let testMacros: [String: Macro.Type] = [
  "State": StateMacro.self,
  "Component": ComponentMacro.self,
]

@Suite("@State expansion")
struct StateMacroTests {

  // NOTE: assertMacroExpansion renders accessor-macro output with the original initializer
  // stripped. The real compiler keeps it — that is what the init accessor is for — and the app
  // build is the authoritative check.
  @Test("value type expands to an init accessor over private storage")
  func valueType() {
    assertMacroExpansion(
      """
      class C {
        @State var color: float4 = .blue
      }
      """,
      expandedSource: """
      class C {
        var color: float4 {
            @storageRestrictions(initializes: _color)
            init(initialValue) {
              _color = initialValue
            }
            get {
              _color
            }
            set {
              _color = newValue
              self.__update_color()
            }
            _modify {
              yield &_color
              self.__update_color()
            }
        }

        private var _color: float4

        var $color: Binding<float4> {
          Binding(unowned: self, \\.color)
        }

        private func __requiresComponent_color() {
          let _: any ReactiveComponent = self
        }
      }
      """,
      macros: testMacros
    )
  }

  @Test("optional type")
  func optionalType() {
    assertMacroExpansion(
      """
      class C {
        @State var selected: Item? = nil
      }
      """,
      expandedSource: """
      class C {
        var selected: Item? {
            @storageRestrictions(initializes: _selected)
            init(initialValue) {
              _selected = initialValue
            }
            get {
              _selected
            }
            set {
              _selected = newValue
              self.__update_selected()
            }
            _modify {
              yield &_selected
              self.__update_selected()
            }
        }

        private var _selected: Item?

        var $selected: Binding<Item?> {
          Binding(unowned: self, \\.selected)
        }

        private func __requiresComponent_selected() {
          let _: any ReactiveComponent = self
        }
      }
      """,
      macros: testMacros
    )
  }

  @Test("an inferred type is rejected: a macro sees syntax only")
  func inferredTypeIsRejected() {
    assertMacroExpansion(
      """
      class C {
        @State var isLoggedIn = false
      }
      """,
      expandedSource: """
      class C {
        var isLoggedIn = false
      }
      """,
      diagnostics: [
        DiagnosticSpec(
          message: "@State requires an explicit type annotation, e.g. 'var isLoggedIn: Bool = …'." + DiagnosticReference.suffix("F5"),
          line: 2,
          column: 14,
          fixIts: [FixItSpec(message: "Annotate it as 'Bool'")]
        )
      ],
      macros: testMacros,
      applyFixIts: ["Annotate it as 'Bool'"],
      fixedSource: """
      class C {
        @State var isLoggedIn: Bool = false
      }
      """
    )
  }

  @Test("F5's fix-it writes in only a type no literal leaves in doubt")
  func typeFixItOnlyForUnambiguousLiterals() {
    for (value, type) in [("\"\"", "String"), ("0", "Int")] {
      assertMacroExpansion(
        "class C {\n  @State var x = \(value)\n}",
        expandedSource: "class C {\n  var x = \(value)\n}",
        diagnostics: [
          DiagnosticSpec(
            message: "@State requires an explicit type annotation, e.g. 'var x: Bool = …'." + DiagnosticReference.suffix("F5"),
            line: 2, column: 14,
            fixIts: [FixItSpec(message: "Annotate it as '\(type)'")]
          )
        ],
        macros: testMacros,
        applyFixIts: ["Annotate it as '\(type)'"],
        fixedSource: "class C {\n  @State var x: \(type) = \(value)\n}"
      )
    }
    // A float literal is as often a Float as a Double here: no fix-it.
    assertMacroExpansion(
      "class C {\n  @State var x = 0.5\n}",
      expandedSource: "class C {\n  var x = 0.5\n}",
      diagnostics: [
        DiagnosticSpec(
          message: "@State requires an explicit type annotation, e.g. 'var x: Bool = …'." + DiagnosticReference.suffix("F5"),
          line: 2, column: 14
        )
      ],
      macros: testMacros
    )
  }

  @Test("'let' is rejected")
  func letIsRejected() {
    assertMacroExpansion(
      """
      class C {
        @State let color: float4 = .blue
      }
      """,
      expandedSource: """
      class C {
        let color: float4 = .blue
      }
      """,
      diagnostics: [
        DiagnosticSpec(
          message: "@State requires a stored 'var'; 'let' can never change." + DiagnosticReference.suffix("F5"),
          line: 2,
          column: 10
        )
      ],
      macros: testMacros
    )
  }
}
