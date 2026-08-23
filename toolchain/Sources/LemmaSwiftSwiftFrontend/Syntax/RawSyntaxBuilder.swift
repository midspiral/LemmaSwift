// Mirrors a Swift body's syntax tree into the Raw IR so later stages can re-read it without
// swift-syntax, and names the node kinds the v0.1 verification subset refuses.
// A refused kind surfaces as an `eligibility.syntax.<kind>` issue on the enclosing declaration,
// which is how the frontend fails closed instead of emitting IR the resolver would reject.

import LemmaSwiftCompiler
import SwiftSyntax

/// A body's preserved syntax together with what scanning its statement annotations produced.
/// Returned rather than accumulated into shared state so the builder stays a value.
struct RawBodyScan {
  let body: RawBody
  let diagnostics: [CompilerDiagnostic]
  let attachedOffsets: Set<Int>
}

struct RawSyntaxBuilder {
  let sourceMapper: SourceMapper

  private var comments: AnnotationAttachment { AnnotationAttachment(sourceMapper: sourceMapper) }

  /// A declaration body: the preserved syntax, the statement annotations written inside it, and
  /// everything in it the subset cannot verify.
  func rawBody(
    _ body: some SyntaxProtocol,
    excludingAnnotationOffsets: Set<Int> = []
  ) -> RawBodyScan {
    var diagnostics: [CompilerDiagnostic] = []
    var attachedOffsets: Set<Int> = []
    let syntax = build(
      Syntax(body),
      excludingAnnotationOffsets: excludingAnnotationOffsets,
      diagnostics: &diagnostics,
      attachedOffsets: &attachedOffsets
    )
    return RawBodyScan(
      body: RawBody(
        status: .syntaxPreserved,
        syntax: syntax,
        unsupportedSyntax: unsupportedSyntax(in: body)
      ),
      diagnostics: diagnostics,
      attachedOffsets: attachedOffsets
    )
  }

  func build(_ node: some SyntaxProtocol) -> RawSyntaxNode {
    var diagnostics: [CompilerDiagnostic] = []
    var attachedOffsets: Set<Int> = []
    return build(
      Syntax(node),
      excludingAnnotationOffsets: [],
      diagnostics: &diagnostics,
      attachedOffsets: &attachedOffsets
    )
  }

  func build(
    _ syntax: Syntax,
    excludingAnnotationOffsets: Set<Int>,
    diagnostics: inout [CompilerDiagnostic],
    attachedOffsets: inout Set<Int>
  ) -> RawSyntaxNode {
    let token = syntax.as(TokenSyntax.self).map { token in
      RawSyntaxToken(
        kind: String(describing: token.tokenKind),
        text: token.text,
        isMissing: token.presence == .missing
      )
    }
    let children = syntax.children(viewMode: .sourceAccurate).map {
      build(
        $0,
        excludingAnnotationOffsets: excludingAnnotationOffsets,
        diagnostics: &diagnostics,
        attachedOffsets: &attachedOffsets
      )
    }
    return RawSyntaxNode(
      kind: String(describing: syntax.kind),
      token: token,
      children: children,
      span: sourceMapper.span(of: syntax),
      annotations: statementAnnotations(
        of: syntax,
        excludingAnnotationOffsets: excludingAnnotationOffsets,
        diagnostics: &diagnostics,
        attachedOffsets: &attachedOffsets
      )
    )
  }

  /// One statement in a block is a `CodeBlockItem`, and its first token is where the `//@`
  /// comments above the statement attach. Scanning anywhere else would either miss them or
  /// attach the same comment to several nested nodes.
  private func statementAnnotations(
    of syntax: Syntax,
    excludingAnnotationOffsets: Set<Int>,
    diagnostics: inout [CompilerDiagnostic],
    attachedOffsets: inout Set<Int>
  ) -> [RawAnnotation] {
    guard syntax.is(CodeBlockItemSyntax.self) else { return [] }
    let scanner = comments
    let found = scanner.comments(preceding: syntax.firstToken(viewMode: .sourceAccurate))
      .filter { !excludingAnnotationOffsets.contains($0.span.start.utf8Offset) }
    guard !found.isEmpty else { return [] }
    return scanner.parse(
      comments: found,
      placement: .statementLeading,
      diagnostics: &diagnostics,
      attachedOffsets: &attachedOffsets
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
    "repeatStmt": "Loops are not yet lowered to verification IR.",
    "simpleStringLiteralExpr": "String semantics are outside the v0.1 verification subset.",
    "stringLiteralExpr": "String semantics are outside the v0.1 verification subset.",
    "superExpr": "Class inheritance is outside the v0.1 verification subset.",
    "ternaryExpr": "Ternary expressions are outside the initial lowering subset.",
    "throwStmt": "Throwing control flow is outside the v0.1 verification subset.",
    "tryExpr": "Throwing control flow is outside the v0.1 verification subset.",
    "yieldStmt": "Coroutine yields are outside the v0.1 verification subset.",
  ]
}
