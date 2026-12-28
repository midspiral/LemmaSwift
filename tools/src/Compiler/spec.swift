import SwiftOperators
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

enum QuantifierDomain: String, CaseIterable {
  case int, nat

  var verificationType: VerificationType {
    switch self {
    case .int: .int
    case .nat: .natural
    }
  }
}

// Generation and specification rewriting share one spelling for each helper.
func quantifierHelperName(prefix: String, kind: QuantifierKind, domain: QuantifierDomain) -> String {
  "\(prefix)_\(kind.rawValue)_\(domain.rawValue)"
}

// Swift owns tokenization, grammar, diagnostics, and operator precedence.
func parseSwiftSyntax(_ source: String) throws -> SourceFileSyntax {
  try foldSyntax(Parser.parse(source: source), operators: .standardOperators)
}

private func foldSyntax(_ parsed: SourceFileSyntax, operators: OperatorTable) throws -> SourceFileSyntax {
  let errors = ParseDiagnosticsGenerator.diagnostics(for: parsed)
    .filter { $0.diagMessage.severity == .error }
  guard errors.isEmpty, !parsed.hasError else {
    throw TranslationError("invalid Swift syntax: " + errors.map(\.message).joined(separator: "; "))
  }
  do {
    guard let folded = try operators.foldAll(parsed).as(SourceFileSyntax.self) else {
      throw TranslationError("operator folding did not produce a Swift source file")
    }
    return folded
  } catch {
    throw TranslationError("unsupported operator syntax: \(error)")
  }
}

func parseSpecification(_ text: String, resultName: String = "__lemma_result",
  helperPrefix: String = "__lemma_spec") throws -> ExprSyntax {
  let normalized = SpecificationTokens(resultName: resultName, helperPrefix: helperPrefix).rewrite(Parser.parse(source: text)).description
  var operators = OperatorTable()
  // Insert the two proof groups below ternary into the official precedence
  // graph. SwiftOperators still performs every grouping and associativity step.
  let standard = Parser.parse(source: OperatorTable.standardOperators.description)
  let extended = SpecificationPrecedences().rewrite(standard).cast(SourceFileSyntax.self)
  try operators.addSourceFile(extended)
  try operators.addSourceFile(Parser.parse(source: """
    precedencegroup LemmaImplies {
      associativity: right
      higherThan: LemmaIff
    }
    precedencegroup LemmaIff {
      associativity: right
      higherThan: FunctionArrowPrecedence
    }
    infix operator ==>: LemmaImplies
    infix operator <==>: LemmaIff
    """))
  let expression = try parseSpecificationText(normalized, operators: operators)
  let validator = SpecificationValidation()
  validator.walk(expression)
  if let reason = validator.reason { throw TranslationError(reason) }
  let rewriter = SpecificationRewriter(helperPrefix: helperPrefix)
  let rewritten = rewriter.rewrite(expression)
  if let error = rewriter.error { throw error }
  return try parseSpecificationText(rewritten.description, operators: .standardOperators)
}

// A top-level `switch` is parsed as a statement even though Swift also permits
// it as an expression after `return` or `=`. Parentheses force the same
// expression context that generated specification helpers use.
private func parseSpecificationText(_ text: String, operators: OperatorTable) throws -> ExprSyntax {
  let parsed = try foldSyntax(Parser.parse(source: "(\(text))"), operators: operators)
  let wrapped = try specificationExpression(in: parsed)
  guard let tuple = wrapped.as(TupleExprSyntax.self), tuple.elements.count == 1,
    let element = tuple.elements.first, element.label == nil else {
    throw TranslationError("a specification must contain exactly one expression")
  }
  return element.expression
}

private final class SpecificationPrecedences: SyntaxRewriter {
  override func visit(_ node: PrecedenceGroupNameSyntax) -> PrecedenceGroupNameSyntax {
    node.name.text == "FunctionArrowPrecedence" ? node.with(\.name, .identifier("LemmaImplies")) : node
  }
}

func specificationExpression(in parsed: SourceFileSyntax) throws -> ExprSyntax {
  guard parsed.statements.count == 1, let item = parsed.statements.first,
    item.semicolon == nil, let expression = item.item.as(ExprSyntax.self) else {
    throw TranslationError("a specification must contain exactly one expression")
  }
  return expression
}

private final class SpecificationTokens: SyntaxRewriter {
  let resultName: String
  let helperPrefix: String
  init(resultName: String, helperPrefix: String) {
    self.resultName = resultName
    self.helperPrefix = helperPrefix
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ token: TokenSyntax) -> TokenSyntax {
    if token.tokenKind == .backslash,
      let next = token.nextToken(viewMode: .sourceAccurate),
      (next.tokenKind == .identifier("result") || next.tokenKind == .identifier("old") || next.tokenKind == .identifier("index")),
      token.endPositionBeforeTrailingTrivia == next.positionAfterSkippingLeadingTrivia {
      return token.with(\.tokenKind, .identifier(""))
    }
    if token.tokenKind == .identifier("result"),
      let previous = token.previousToken(viewMode: .sourceAccurate),
      previous.tokenKind == .backslash,
      previous.endPositionBeforeTrailingTrivia == token.positionAfterSkippingLeadingTrivia {
      return token.with(\.tokenKind, .identifier(resultName))
    }
    if token.tokenKind == .identifier("old"),
      let previous = token.previousToken(viewMode: .sourceAccurate),
      previous.tokenKind == .backslash,
      previous.endPositionBeforeTrailingTrivia == token.positionAfterSkippingLeadingTrivia {
      return token.with(\.tokenKind, .identifier("\(helperPrefix)_old"))
    }
    if token.tokenKind == .identifier("index"),
      let previous = token.previousToken(viewMode: .sourceAccurate),
      previous.tokenKind == .backslash,
      previous.endPositionBeforeTrailingTrivia == token.positionAfterSkippingLeadingTrivia {
      return token.with(\.tokenKind, .identifier("\(helperPrefix)_index"))
    }
    if token.tokenKind == .binaryOperator("===") { return token.with(\.tokenKind, .binaryOperator("==")) }
    if token.tokenKind == .binaryOperator("!==") { return token.with(\.tokenKind, .binaryOperator("!=")) }
    return token
  }
}

// Only proof-dialect constructs are rewritten. SwiftParser supplies all syntax,
// and the compiler subsequently binds closure parameters and ordinary names.
final class SpecificationRewriter: SyntaxRewriter {
  let helperPrefix: String
  var error: Error?
  init(helperPrefix: String) { self.helperPrefix = helperPrefix; super.init(viewMode: .sourceAccurate) }

  override func visit(_ node: InfixOperatorExprSyntax) -> ExprSyntax {
    let rewritten = super.visit(node)
    guard let binary = rewritten.as(InfixOperatorExprSyntax.self),
      let operation = binary.operator.as(BinaryOperatorExprSyntax.self) else { return rewritten }
    let lhs = binary.leftOperand.trimmedDescription
    let rhs = binary.rightOperand.trimmedDescription
    switch operation.operator.text {
    case "==>": return expression("(!\(parenthesized(lhs))) || \(parenthesized(rhs))", fallback: rewritten)
    case "<==>":
      // Double negation preserves iff's Bool requirement; plain == would also
      // accept integers and silently change the specification language.
      return expression("(!(!\(parenthesized(lhs)))) == (!(!\(parenthesized(rhs))))", fallback: rewritten)
    default: return rewritten
    }
  }

  override func visit(_ node: DeclReferenceExprSyntax) -> ExprSyntax {
    if node.baseName.text == "undefined" { return expression("nil", fallback: ExprSyntax(node)) }
    return super.visit(node)
  }

  override func visit(_ node: FunctionCallExprSyntax) -> ExprSyntax {
    let rewritten = super.visit(node)
    guard let call = rewritten.as(FunctionCallExprSyntax.self),
      let name = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text else { return rewritten }
    if name == "perm" {
      guard call.arguments.count == 2, call.trailingClosure == nil,
        call.arguments.allSatisfy({ $0.label == nil }) else {
        error = TranslationError("perm requires two array arguments")
        return rewritten
      }
      let args = Array(call.arguments)
      return expression("\(helperPrefix)_perm(\(args[0].expression.trimmedDescription), \(args[1].expression.trimmedDescription))", fallback: rewritten)
    }
    guard let kind = QuantifierKind(rawValue: name) else { return rewritten }
    guard call.arguments.count == 2, call.trailingClosure == nil,
      let binder = call.arguments.first, let body = call.arguments.last,
      body.label == nil,
      let binding = binder.expression.as(DeclReferenceExprSyntax.self) else {
      error = TranslationError("\(name) requires a binder and one predicate expression")
      return rewritten
    }
    let binderName = binder.label?.text ?? binding.baseName.text
    let domainName = binder.label == nil ? QuantifierDomain.int.rawValue : binding.baseName.text
    guard let domain = QuantifierDomain(rawValue: domainName), binderName != "_" else {
      error = TranslationError("quantifier binders must be named and use int or nat")
      return rewritten
    }
    let closure = "{ (\(binderName): Swift.Int) -> Swift.Bool in return \(body.expression.trimmedDescription) }"
    let helper = quantifierHelperName(prefix: helperPrefix, kind: kind, domain: domain)
    return expression("\(helper)(\(closure))", fallback: rewritten)
  }

  private func parenthesized(_ text: String) -> String { "(\(text))" }

  private func expression(_ text: String, fallback: ExprSyntax) -> ExprSyntax {
    do {
      return try specificationExpression(in: parseSwiftSyntax(text))
        .with(\.leadingTrivia, fallback.leadingTrivia).with(\.trailingTrivia, fallback.trailingTrivia)
    }
    catch { self.error = error; return fallback }
  }
}

final class SpecificationValidation: SyntaxVisitor {
  var reason: String?
  init() { super.init(viewMode: .sourceAccurate) }

  override func visit(_ node: KeyPathExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "key paths and proof escapes other than \\result are unsupported"
    return .skipChildren
  }
  override func visit(_ node: RegexLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "regular-expression specifications are unsupported"
    return .skipChildren
  }
  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    // Allow inline closures passed to modeled pure collection combinators.
    let call = node.parent?.as(FunctionCallExprSyntax.self)
      ?? node.parent?.as(LabeledExprSyntax.self)?.parent?.parent?.as(FunctionCallExprSyntax.self)
    if let call, let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      ["map", "compactMap", "filter", "allSatisfy", "contains", "first", "firstIndex", "lastIndex", "merging"].contains(member.declName.baseName.text) {
      return .visitChildren
    }
    reason = "write forall/exists binders instead of Swift closures in specifications"
    return .skipChildren
  }
  override func visit(_ node: AssignmentExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "assignments are not specification expressions"
    return .skipChildren
  }
  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }
  override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    guard node.openingPounds == nil, node.openingQuote.tokenKind == .stringQuote,
      node.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) }) else {
      reason = "specifications require ordinary single-line strings without interpolation"
      return .skipChildren
    }
    for segment in node.segments {
      guard let segment = segment.as(StringSegmentSyntax.self) else { continue }
      var escaped = false
      for character in segment.content.text {
        if escaped {
          if !["n", "r", "t", "\"", "\\", "u"].contains(character) {
            reason = "unsupported string escape in specification"
          }
          escaped = false
        } else if character == "\\" { escaped = true }
      }
    }
    return .skipChildren
  }
}
