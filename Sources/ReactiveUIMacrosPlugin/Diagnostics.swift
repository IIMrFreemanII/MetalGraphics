import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

struct ReactiveUIDiagnostic: DiagnosticMessage {
  let message: String
  let diagnosticID: MessageID
  let severity: DiagnosticSeverity

  init(_ id: String, _ message: String, severity: DiagnosticSeverity = .error) {
    self.message = message
    self.diagnosticID = MessageID(domain: "ReactiveUI", id: id)
    self.severity = severity
  }
}

struct ReactiveUIFixIt: FixItMessage {
  let message: String
  let fixItID: MessageID

  init(_ id: String, _ message: String) {
    self.message = message
    self.fixItID = MessageID(domain: "ReactiveUI", id: id)
  }
}

/// Where an F code is explained: the compiler prints only the message, never the code, so the
/// message carries both. `docs/CompileTimeState.md` §7 has an anchor per code.
enum DiagnosticReference {
  static func suffix(_ id: String) -> String {
    guard id.hasPrefix("F"), id.dropFirst().allSatisfy(\.isNumber) else { return "" }
    return " [\(id): docs/CompileTimeState.md#\(id.lowercased())]"
  }
}

extension MacroExpansionContext {
  func error(_ id: String, _ message: String, at node: some SyntaxProtocol, fixIts: [FixIt] = []) {
    diagnose(Diagnostic(
      node: Syntax(node), message: ReactiveUIDiagnostic(id, message + DiagnosticReference.suffix(id)), fixIts: fixIts
    ))
  }

  func warning(_ id: String, _ message: String, at node: some SyntaxProtocol, fixIts: [FixIt] = []) {
    diagnose(Diagnostic(
      node: Syntax(node),
      message: ReactiveUIDiagnostic(id, message + DiagnosticReference.suffix(id), severity: .warning),
      fixIts: fixIts
    ))
  }
}
