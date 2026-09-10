import SwiftOperators
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

// Swift owns tokenization, grammar, diagnostics, and operator precedence.
func parseSwiftSyntax(_ source: String) throws -> SourceFileSyntax {
  let parsed = Parser.parse(source: source)
  let errors = ParseDiagnosticsGenerator.diagnostics(for: parsed)
    .filter { $0.diagMessage.severity == .error }
  guard errors.isEmpty, !parsed.hasError else {
    throw TranslationError("invalid Swift syntax: " + errors.map(\.message).joined(separator: "; "))
  }
  do {
    guard let folded = try OperatorTable.standardOperators.foldAll(parsed).as(SourceFileSyntax.self) else {
      throw TranslationError("operator folding did not produce a Swift source file")
    }
    return folded
  } catch {
    throw TranslationError("unsupported operator syntax: \(error)")
  }
}

func parseSpecification(_ text: String) throws -> ExprSyntax {
  // This is the sole proof-language spelling extension. SwiftParser handles the
  // resulting expression; no separate expression lexer or precedence table exists.
  let normalized = ResultEscapeRewriter().rewrite(Parser.parse(source: text)).description
  let parsed = try parseSwiftSyntax(normalized)
  guard parsed.statements.count == 1,
    let item = parsed.statements.first,
    item.semicolon == nil,
    let expression = item.item.as(ExprSyntax.self)
  else {
    throw TranslationError("a specification must contain exactly one Swift expression")
  }
  let unsupported = UnsupportedSpecification()
  unsupported.walk(expression)
  if let reason = unsupported.reason { throw TranslationError(reason) }
  return expression
}

private final class ResultEscapeRewriter: SyntaxRewriter {
  override func visit(_ token: TokenSyntax) -> TokenSyntax {
    guard token.tokenKind == .backslash,
      let next = token.nextToken(viewMode: .sourceAccurate),
      next.tokenKind == .identifier("result"),
      token.endPositionBeforeTrailingTrivia == next.positionAfterSkippingLeadingTrivia
    else { return token }
    return token.with(\.tokenKind, .identifier(""))
  }
}

private final class UnsupportedSpecification: SyntaxVisitor {
  var reason: String?
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: KeyPathExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "key paths and proof escapes other than \\result are unsupported"
    return .skipChildren
  }
  override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "string specifications are unsupported"
    return .skipChildren
  }
  override func visit(_ node: RegexLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "regular-expression specifications are unsupported"
    return .skipChildren
  }
}
