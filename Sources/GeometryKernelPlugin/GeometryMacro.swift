import SwiftCompilerPlugin
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

@main struct Plugin: CompilerPlugin {
  let providingMacros: [Macro.Type] = [GeometryMacro.self]
}

/// Type-check the original Swift function and a second, symbolic specialization.
/// Only immutable intermediates followed by one write can be lifted.
public struct GeometryMacro: PeerMacro {
  public static func expansion(
    of node: AttributeSyntax, providingPeersOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    guard let fn = declaration.as(FunctionDeclSyntax.self), let body = fn.body,
      fn.signature.parameterClause.parameters.count == 2, fn.signature.effectSpecifiers == nil
    else {
      throw MacroExpansionErrorMessage("Expected a point function with two parameters")
    }
    let parameters = Array(fn.signature.parameterClause.parameters)
    let p = (parameters[0].secondName ?? parameters[0].firstName).text
    let u = (parameters[1].secondName ?? parameters[1].firstName).text
    guard parameters[0].type.trimmedDescription == "inout KernelPoint",
      parameters[1].type.trimmedDescription == "KernelControls"
    else {
      throw MacroExpansionErrorMessage("Use (inout KernelPoint, KernelControls)")
    }
    let domains = [
      ".point": "PointProgram", ".edge": "ElementProgram<EdgeDomain>",
      ".corner": "ElementProgram<CornerDomain>", ".face": "ElementProgram<PrimitiveDomain>",
    ]
    guard let program = domains[node.arguments?.trimmedDescription ?? ""] else {
      throw MacroExpansionErrorMessage("Use .point, .edge, .corner or .face")
    }
    var locals = Set<String>()
    func valid(_ syntax: Syntax) -> Bool {
      switch syntax.kind {
      case .token, .binaryOperatorExpr, .assignmentExpr, .floatLiteralExpr, .integerLiteralExpr:
        return true
      case .declReferenceExpr:
        let key = syntax.trimmedDescription
        return key == p || key == u || locals.contains(key)
      case .functionCallExpr:
        guard let fn = syntax.as(FunctionCallExprSyntax.self),
          ["wave", "cosine", "choose"].contains(fn.calledExpression.trimmedDescription),
          fn.trailingClosure == nil
        else { return false }
        return fn.arguments.allSatisfy { valid(Syntax($0.expression)) }
      case .memberAccessExpr:
        return [
          p + ".restPosition", p + ".restNormal", p + ".activation", u + ".amount", u + ".time",
          ".activation",
        ].contains(syntax.trimmedDescription)
      case .subscriptCallExpr: return syntax.trimmedDescription == p + "[.activation]"
      case .infixOperatorExpr, .sequenceExpr, .exprList, .tupleExpr, .labeledExprList, .labeledExpr:
        return syntax.children(viewMode: .sourceAccurate).allSatisfy { valid($0) }
      default: return false
      }
    }
    for item in body.statements.dropLast() {
      guard let decl = item.item.as(VariableDeclSyntax.self), decl.bindingSpecifier.text == "let",
        decl.bindings.count == 1, let binding = decl.bindings.first,
        let identifier = binding.pattern.as(IdentifierPatternSyntax.self),
        let value = binding.initializer?.value, valid(Syntax(value))
      else {
        throw MacroExpansionErrorMessage(
          "Unsupported point statement: \(item.trimmedDescription.prefix(80))")
      }
      locals.insert(identifier.identifier.text)
    }
    guard let last = body.statements.last?.item.as(ExprSyntax.self),
      last.trimmedDescription.split(separator: "=", maxSplits: 1).first?.filter({ !$0.isWhitespace }
      ) == p + ".position",
      let expression = last.as(InfixOperatorExprSyntax.self)?.rightOperand
        ?? last.as(SequenceExprSyntax.self)?.elements.last,
      valid(Syntax(expression))
    else {
      throw MacroExpansionErrorMessage("End with a supported assignment to \(p).position")
    }
    let access = fn.modifiers.contains(where: { $0.name.text == "public" }) ? "public " : ""
    let prefix = fn.modifiers.contains(where: { $0.name.text == "static" }) ? "static " : ""
    return [
      DeclSyntax(
        stringLiteral: """
          \(access)\(prefix)func \(fn.name.text)Kernel() -> \(program) {
            \(program) { \(p), \(u) in
              \(body.statements.trimmedDescription)
            }
          }
          """)
    ]
  }
}
