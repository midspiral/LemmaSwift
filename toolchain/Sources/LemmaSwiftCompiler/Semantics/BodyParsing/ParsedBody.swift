// The tree RawBodyParser produces from a preserved Swift function body: the
// verification subset of Swift, with source syntax already discarded.
// It is the only thing the body grammar hands to semantic resolution.

/// One argument at a call site. Swift argument labels are part of what a call means, so they
/// are carried rather than discarded: the resolver checks them against the callee's parameters.
/// Which kind of proof step, in the order of trust: one is checked, the other is granted.
enum ProofStep: String, Sendable {
  case assert
  case assume
}

enum ParsedQuantifier: String, Sendable {
  case forAll = "forall"
  case exists
}

struct ParsedArgument: Sendable {
  let label: String?
  let value: ParsedExpression
}

indirect enum ParsedExpression: Sendable {
  case boolean(Bool, SourceSpan)
  case integer(Int64, SourceSpan)
  case nilLiteral(SourceSpan)
  case identifier(String, SourceSpan)
  case result(SourceSpan)
  case unsupported(String, SourceSpan)
  case sequence([ParsedExpression], SourceSpan)
  case unary(String, ParsedExpression, SourceSpan)
  case binary(String, ParsedExpression, ParsedExpression, SourceSpan)
  case member(ParsedExpression, String, SourceSpan)
  case subscriptAccess(ParsedExpression, ParsedExpression, SourceSpan)
  case call(ParsedExpression, [ParsedArgument], SourceSpan)
  /// `forall`/`exists` over one integer binder. Contract-only: the body grammar never builds one.
  case quantifier(ParsedQuantifier, String, ParsedExpression, SourceSpan)

  var span: SourceSpan {
    switch self {
    case .boolean(_, let span), .integer(_, let span), .nilLiteral(let span),
      .identifier(_, let span), .result(let span), .unsupported(_, let span),
      .sequence(_, let span), .unary(_, _, let span),
      .binary(_, _, _, let span), .member(_, _, let span), .subscriptAccess(_, _, let span),
      .call(_, _, let span), .quantifier(_, _, _, let span):
      span
    }
  }

  var isIntegerLiteral: Bool {
    if case .integer = self { return true }
    return false
  }
}

indirect enum ParsedStatement: Sendable {
  case local(
    name: String,
    isMutable: Bool,
    annotation: RawTypeReference?,
    initializer: ParsedExpression,
    span: SourceSpan
  )
  case assignment(name: String, value: ParsedExpression, span: SourceSpan)
  /// An `assert` or `assume` written above a statement. Both are proof steps rather than program
  /// steps: Swift runs neither. `assert` is a claim the prover must discharge; `assume` is an
  /// unproved assumption the author is taking on deliberately.
  case proofStep(ProofStep, ParsedExpression, SourceSpan)
  /// A loop, with the `//@ invariant` and `//@ decreases` written above it. Both travel with the
  /// loop rather than being inferred: an invariant is a claim the author makes, and a decreases
  /// measure is what makes termination provable.
  case whileLoop(
    condition: ParsedExpression,
    invariants: [ParsedExpression],
    decreases: ParsedExpression?,
    body: [ParsedStatement],
    span: SourceSpan
  )
  case ifElse(
    condition: ParsedExpression,
    thenBody: [ParsedStatement],
    elseBody: [ParsedStatement],
    span: SourceSpan
  )
  case `return`(ParsedExpression?, SourceSpan)
  case expression(ParsedExpression)

  var span: SourceSpan {
    switch self {
    case .local(_, _, _, _, let span), .assignment(_, _, let span),
      .ifElse(_, _, _, let span), .return(_, let span),
      .whileLoop(_, _, _, _, let span), .proofStep(_, _, let span):
      span
    case .expression(let expression): expression.span
    }
  }
}
