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

/// One entry of a dictionary literal.
struct ParsedDictionaryEntry: Sendable {
  let key: ParsedExpression
  let value: ParsedExpression
}

/// What a `for` loop walks: a range, or the elements of a sequence.
enum ParsedLoopHead: Sendable {
  case range(lower: ParsedExpression, upper: ParsedExpression, isClosed: Bool)
  case elements(ParsedExpression)
}

/// One `case` of a switch, which may list several patterns.
struct ParsedCase: Sendable {
  let patterns: [ParsedCasePattern]
  let body: [ParsedStatement]
  let span: SourceSpan
}

/// One pattern: an enum case name, optionally binding its associated values.
struct ParsedCasePattern: Sendable {
  let typeName: String?
  let caseName: String
  let bindings: [ParsedCaseBinding]?
  let span: SourceSpan
}

struct ParsedCaseBinding: Sendable {
  let label: String?
  let name: String?
  let span: SourceSpan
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
  /// A string literal, already decoded — escapes are resolved by the lexer, not carried.
  case string(String, SourceSpan)
  /// The leading-dot form `.won`, whose type comes from context.
  case implicitMember(String, SourceSpan)
  /// A closure. The body is one expression: the subset has no statement closures.
  case closure(parameterNames: [String], body: ParsedExpression, span: SourceSpan)
  case dictionaryLiteral([ParsedDictionaryEntry], SourceSpan)
  /// `forall`/`exists` over one mathematical integer binder. Contract-only: the body grammar
  /// never builds one. A nil spelling is the shared default, `int`.
  case quantifier(
    ParsedQuantifier,
    binder: String,
    binderType: String?,
    body: ParsedExpression,
    span: SourceSpan
  )

  var span: SourceSpan {
    switch self {
    case .boolean(_, let span), .integer(_, let span), .nilLiteral(let span),
      .identifier(_, let span), .result(let span), .unsupported(_, let span),
      .sequence(_, let span), .unary(_, _, let span),
      .binary(_, _, _, let span), .member(_, _, let span), .subscriptAccess(_, _, let span),
      .call(_, _, let span), .quantifier(_, _, _, _, let span),
      .string(_, let span), .implicitMember(_, let span), .closure(_, _, let span),
      .dictionaryLiteral(_, let span):
      span
    }
  }

  var isIntegerLiteral: Bool {
    if case .integer = self { return true }
    return false
  }

  var needsExpectedType: Bool {
    switch self {
    case .integer, .nilLiteral, .implicitMember: true
    case .call(let callee, _, _): callee.needsExpectedType
    default: false
    }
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
  case forLoop(
    binder: String?,
    head: ParsedLoopHead,
    invariants: [ParsedExpression],
    decreases: ParsedExpression?,
    body: [ParsedStatement],
    span: SourceSpan
  )
  case repeatLoop(
    body: [ParsedStatement],
    condition: ParsedExpression,
    invariants: [ParsedExpression],
    decreases: ParsedExpression?,
    span: SourceSpan
  )
  case switchStatement(
    subject: ParsedExpression,
    cases: [ParsedCase],
    defaultBody: [ParsedStatement]?,
    defaultSpan: SourceSpan?,
    span: SourceSpan
  )
  /// The thrown value is never parsed: `throws` is verified by proving the throw unreachable.
  case throwStatement(span: SourceSpan)
  case havoc(
    name: String,
    annotation: RawTypeReference?,
    isDeclaration: Bool,
    isMutable: Bool,
    span: SourceSpan
  )
  case ghostBinding(
    name: String,
    isMutable: Bool,
    annotation: RawTypeReference,
    value: ParsedExpression,
    span: SourceSpan
  )
  case ghostAssignment(name: String, value: ParsedExpression, span: SourceSpan)
  /// A dotted name, still unresolved at this layer.
  case reveal(name: String, span: SourceSpan)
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
      .whileLoop(_, _, _, _, let span), .proofStep(_, _, let span),
      .forLoop(_, _, _, _, _, let span), .repeatLoop(_, _, _, _, let span),
      .switchStatement(_, _, _, _, let span), .throwStatement(let span),
      .havoc(_, _, _, _, let span), .ghostBinding(_, _, _, _, let span),
      .ghostAssignment(_, _, let span), .reveal(_, let span):
      span
    case .expression(let expression): expression.span
    }
  }
}
