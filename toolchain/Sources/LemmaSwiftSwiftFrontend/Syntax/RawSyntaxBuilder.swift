// Mirrors a Swift body's syntax tree into the Raw IR so later stages can re-read it without
// swift-syntax, and names the node kinds the v0.1 verification subset refuses.
// A refused kind surfaces as an `eligibility.syntax.<kind>` issue on the enclosing declaration,
// which is how the frontend fails closed instead of emitting IR the resolver would reject.

import LemmaSwiftCompiler
import SwiftSyntax

struct RawSyntaxBuilder {
  let sourceMapper: SourceMapper

  /// A declaration body: the preserved syntax plus everything in it the subset cannot verify.
  func rawBody(_ body: some SyntaxProtocol) -> RawBody {
    RawBody(
      status: .syntaxPreserved,
      syntax: build(body),
      unsupportedSyntax: unsupportedSyntax(in: body)
    )
  }

  func build(_ node: some SyntaxProtocol) -> RawSyntaxNode {
    build(Syntax(node))
  }

  func build(_ syntax: Syntax) -> RawSyntaxNode {
    let token = syntax.as(TokenSyntax.self).map { token in
      RawSyntaxToken(
        kind: String(describing: token.tokenKind),
        text: token.text,
        isMissing: token.presence == .missing
      )
    }
    let children = syntax.children(viewMode: .sourceAccurate).map(build)
    return RawSyntaxNode(
      kind: String(describing: syntax.kind),
      token: token,
      children: children,
      span: sourceMapper.span(of: syntax)
    )
  }

  func unsupportedSyntax(in node: some SyntaxProtocol) -> [RawUnsupportedSyntax] {
    var results: [RawUnsupportedSyntax] = []
    collectUnsupported(in: Syntax(node), results: &results)
    return results
  }

  private func collectUnsupported(in syntax: Syntax, results: inout [RawUnsupportedSyntax]) {
    let kind = String(describing: syntax.kind)
    if let reason = Self.unsupportedKinds[kind] {
      results.append(
        RawUnsupportedSyntax(kind: kind, reason: reason, span: sourceMapper.span(of: syntax))
      )
    }
    for child in syntax.children(viewMode: .sourceAccurate) {
      collectUnsupported(in: child, results: &results)
    }
  }

  // Both the keys and the messages are user-visible: they become the code and the message of an
  // `eligibility.syntax.<kind>` issue. Changing a string here changes compiler output.
  private static let unsupportedKinds: [String: String] = [
    "asExpr": "Runtime casts are outside the v0.1 verification subset.",
    "availabilityCondition": "Platform availability cannot affect a verified function.",
    "awaitExpr": "Concurrency is outside the v0.1 verification subset.",
    "borrowExpr": "Ownership borrowing is outside the v0.1 verification subset.",
    "breakStmt": "Loop exits are deferred until loop lowering is implemented.",
    "catchClause": "Error handling is outside the v0.1 verification subset.",
    "closureExpr": "Closures and higher-order functions are outside the v0.1 verification subset.",
    "consumeExpr": "Ownership consumption is outside the v0.1 verification subset.",
    "continueStmt": "Loop continues are deferred until loop lowering is implemented.",
    "copyExpr": "Explicit ownership copies are outside the v0.1 verification subset.",
    "deferStmt": "Deferred execution is outside the v0.1 verification subset.",
    "dictionaryExpr": "Dictionary semantics are outside the v0.1 verification subset.",
    "doExpr": "Do expressions are outside the v0.1 verification subset.",
    "doStmt": "Error-handling blocks are outside the v0.1 verification subset.",
    "fallThroughStmt": "Switch fallthrough is outside the v0.1 verification subset.",
    "floatLiteralExpr": "Floating-point semantics are outside the v0.1 verification subset.",
    "forStmt": "Loop lowering is planned for the Wordle-kernel milestone.",
    "forceUnwrapExpr": "Forced optional unwrapping is outside the v0.1 verification subset.",
    "genericSpecializationExpr": "Generics are outside the v0.1 verification subset.",
    "ifConfigDecl": "Conditional compilation cannot be translated deterministically in v0.1.",
    "inOutExpr": "Inout mutation is outside the v0.1 verification subset.",
    "isExpr": "Runtime type checks are outside the v0.1 verification subset.",
    "keyPathExpr": "Key paths are outside the v0.1 verification subset.",
    "labeledStmt": "Labeled control flow is outside the v0.1 verification subset.",
    "macroExpansionDecl": "Macro expansion is outside the v0.1 verification subset.",
    "macroExpansionExpr": "Macro expansion is outside the v0.1 verification subset.",
    "packElementExpr": "Variadic generics are outside the v0.1 verification subset.",
    "packExpansionExpr": "Variadic generics are outside the v0.1 verification subset.",
    "postfixIfConfigExpr":
      "Conditional compilation cannot be translated deterministically in v0.1.",
    "regexLiteralExpr": "Regex semantics are outside the v0.1 verification subset.",
    "repeatStmt": "Loop lowering is planned for the Wordle-kernel milestone.",
    "simpleStringLiteralExpr": "String semantics are outside the v0.1 verification subset.",
    "stringLiteralExpr": "String semantics are outside the v0.1 verification subset.",
    "superExpr": "Class inheritance is outside the v0.1 verification subset.",
    "ternaryExpr": "Ternary expressions are outside the initial lowering subset.",
    "throwStmt": "Throwing control flow is outside the v0.1 verification subset.",
    "tryExpr": "Throwing control flow is outside the v0.1 verification subset.",
    "whileStmt": "Loop lowering is planned for the Wordle-kernel milestone.",
    "yieldStmt": "Coroutine yields are outside the v0.1 verification subset.",
  ]
}
