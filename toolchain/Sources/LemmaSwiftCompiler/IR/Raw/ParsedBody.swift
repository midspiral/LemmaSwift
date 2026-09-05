// The structured form of a preserved Swift function body: the verification subset of Swift,
// with source syntax already discarded. The frontend lowers swift-syntax into this tree and
// carries it in the Raw IR; it is the only thing semantic resolution reads of a body. The
// specification parser feeds the same expression tree through `fromSpecification`, so contract
// clauses and body expressions resolve through one grammar of meanings.

/// Which kind of proof step, in the order of trust: one is checked, the other is granted.
public enum ProofStep: String, Codable, Equatable, Sendable {
  case assert
  case assume
}

public enum ParsedQuantifier: String, Codable, Equatable, Sendable {
  case forAll = "forall"
  case exists
}

/// One entry of a dictionary literal.
public struct ParsedDictionaryEntry: Codable, Equatable, Sendable {
  public let key: ParsedExpression
  public let value: ParsedExpression

  public init(key: ParsedExpression, value: ParsedExpression) {
    self.key = key
    self.value = value
  }
}

/// What a `for` loop walks: a range, or the elements of a sequence.
public enum ParsedLoopHead: Codable, Equatable, Sendable {
  case range(lower: ParsedExpression, upper: ParsedExpression, isClosed: Bool)
  case elements(ParsedExpression)
}

/// One `case` of a switch, which may list several patterns.
public struct ParsedCase: Codable, Equatable, Sendable {
  public let patterns: [ParsedCasePattern]
  public let body: [ParsedStatement]
  public let span: SourceSpan

  public init(patterns: [ParsedCasePattern], body: [ParsedStatement], span: SourceSpan) {
    self.patterns = patterns
    self.body = body
    self.span = span
  }
}

/// One pattern: an enum case name, optionally binding its associated values.
public struct ParsedCasePattern: Codable, Equatable, Sendable {
  public let typeName: String?
  public let caseName: String
  public let bindings: [ParsedCaseBinding]?
  public let span: SourceSpan

  public init(
    typeName: String?, caseName: String, bindings: [ParsedCaseBinding]?, span: SourceSpan
  ) {
    self.typeName = typeName
    self.caseName = caseName
    self.bindings = bindings
    self.span = span
  }
}

public struct ParsedCaseBinding: Codable, Equatable, Sendable {
  public let label: String?
  public let name: String?
  public let span: SourceSpan

  public init(label: String?, name: String?, span: SourceSpan) {
    self.label = label
    self.name = name
    self.span = span
  }
}

/// One argument at a call site. Swift argument labels are part of what a call means, so they
/// are carried rather than discarded: the resolver checks them against the callee's parameters.
public struct ParsedArgument: Codable, Equatable, Sendable {
  public let label: String?
  public let value: ParsedExpression

  public init(label: String?, value: ParsedExpression) {
    self.label = label
    self.value = value
  }
}

public indirect enum ParsedExpression: Codable, Equatable, Sendable {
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
  /// A string literal, already decoded — escapes are resolved before this node is built.
  case string(String, SourceSpan)
  /// An interpolated string literal: decoded text segments and the expressions between them,
  /// in source order. Concatenation of the segments' renderings is the value Swift builds.
  case interpolation([ParsedInterpolationSegment], SourceSpan)
  /// The leading-dot form `.won`, whose type comes from context.
  case implicitMember(String, SourceSpan)
  /// A closure. The body is one expression: the subset has no statement closures.
  case closure(parameterNames: [String], body: ParsedExpression, span: SourceSpan)
  case dictionaryLiteral([ParsedDictionaryEntry], SourceSpan)
  /// `condition ? thenValue : elseValue` — one value chosen by a condition. Swift's ternary and
  /// the specification dialect's conditional both lower here; Dafny has the same construct as
  /// `if c then a else b`, so selection is a value form, never a trap.
  case conditional(
    condition: ParsedExpression,
    thenValue: ParsedExpression,
    elseValue: ParsedExpression,
    span: SourceSpan
  )
  /// `forall`/`exists` over one mathematical integer binder. Contract-only: body lowering
  /// never builds one. A nil spelling is the shared default, `int`.
  case quantifier(
    ParsedQuantifier,
    binder: String,
    binderType: String?,
    body: ParsedExpression,
    span: SourceSpan
  )

  public var span: SourceSpan {
    switch self {
    case .boolean(_, let span), .integer(_, let span), .nilLiteral(let span),
      .identifier(_, let span), .result(let span), .unsupported(_, let span),
      .sequence(_, let span), .unary(_, _, let span), .interpolation(_, let span),
      .binary(_, _, _, let span), .member(_, _, let span), .subscriptAccess(_, _, let span),
      .call(_, _, let span), .quantifier(_, _, _, _, let span),
      .string(_, let span), .implicitMember(_, let span), .closure(_, _, let span),
      .dictionaryLiteral(_, let span), .conditional(_, _, _, let span):
      span
    }
  }

  public var isIntegerLiteral: Bool {
    if case .integer = self { return true }
    return false
  }

  public var needsExpectedType: Bool {
    switch self {
    case .integer, .nilLiteral, .implicitMember: true
    case .call(let callee, _, _): callee.needsExpectedType
    case .conditional(_, let thenValue, let elseValue, _):
      thenValue.needsExpectedType && elseValue.needsExpectedType
    default: false
    }
  }
}

public indirect enum ParsedStatement: Codable, Equatable, Sendable {
  case local(
    name: String,
    isMutable: Bool,
    annotation: RawTypeReference?,
    initializer: ParsedExpression,
    span: SourceSpan
  )
  case assignment(name: String, value: ParsedExpression, span: SourceSpan)
  /// `base[index] = value` on a local binding. The subset's one keyed-write statement: the
  /// resolver decides which base types admit it (arrays and dictionaries), and a dictionary
  /// `value` may be the nil literal, which Swift defines as key removal.
  case subscriptAssignment(
    name: String, index: ParsedExpression, value: ParsedExpression, span: SourceSpan)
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

  public var span: SourceSpan {
    switch self {
    case .local(_, _, _, _, let span), .assignment(_, _, let span),
      .subscriptAssignment(_, _, _, let span),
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

/// Re-expresses a parsed specification as body syntax. Every node inherits the annotation's
/// span, because specification offsets are relative to the annotation text and would point
/// into the wrong place if used as file spans. Malformed nodes become `.unsupported` so the
/// expression resolver reports them with its normal diagnostics rather than trapping here.
// Public rather than internal: the frontend converts a loop's clauses from the same
// specification grammar the contract resolver reads, and both must produce the same tree
// from the same text.
extension ParsedExpression {
  public static func fromSpecification(
    _ expression: SpecificationExpression, span: SourceSpan
  ) -> ParsedExpression {
    switch expression.kind {
    case .identifier:
      return .identifier(expression.value ?? "<missing>", span)
    case .integerLiteral:
      if let value = expression.value.flatMap(Int64.init) { return .integer(value, span) }
      return .unsupported("Invalid integer literal in specification.", span)
    case .booleanLiteral:
      return .boolean(expression.value == "true", span)
    case .undefinedLiteral:
      return .nilLiteral(span)
    case .result:
      return .result(span)
    case .unary:
      guard let operation = expression.value, let operand = expression.children.first else {
        return .unsupported("Malformed unary specification expression.", span)
      }
      return .unary(operation, fromSpecification(operand, span: span), span)
    case .binary:
      guard let operation = expression.value, expression.children.count == 2 else {
        return .unsupported("Malformed binary specification expression.", span)
      }
      return .binary(
        operation,
        fromSpecification(expression.children[0], span: span),
        fromSpecification(expression.children[1], span: span),
        span
      )
    case .memberAccess:
      guard let member = expression.value, let base = expression.children.first else {
        return .unsupported("Malformed member specification expression.", span)
      }
      return .member(fromSpecification(base, span: span), member, span)
    case .subscriptAccess:
      guard expression.children.count == 2 else {
        return .unsupported("Malformed subscript specification expression.", span)
      }
      return .subscriptAccess(
        fromSpecification(expression.children[0], span: span),
        fromSpecification(expression.children[1], span: span),
        span
      )
    case .call:
      guard let callee = expression.children.first else {
        return .unsupported("Malformed call specification expression.", span)
      }
      return .call(
        fromSpecification(callee, span: span),
        expression.children.dropFirst().map {
          // The specification grammar has no argument labels, so a contract call is positional.
          ParsedArgument(label: nil, value: fromSpecification($0, span: span))
        },
        span
      )
    case .stringLiteral:
      guard let value = expression.value else {
        return .unsupported("Malformed string literal specification expression.", span)
      }
      return .string(value, span)
    case .quantifier:
      guard let quantifier = ParsedQuantifier(rawValue: expression.value ?? ""),
        let binder = expression.names.first,
        let body = expression.children.first
      else {
        return .unsupported("A quantifier needs one binder and one body.", span)
      }
      return .quantifier(
        quantifier,
        binder: binder,
        binderType: expression.binderType,
        body: fromSpecification(body, span: span),
        span: span
      )
    case .conditional:
      guard expression.children.count == 3 else {
        return .unsupported("Malformed conditional specification expression.", span)
      }
      return .conditional(
        condition: fromSpecification(expression.children[0], span: span),
        thenValue: fromSpecification(expression.children[1], span: span),
        elseValue: fromSpecification(expression.children[2], span: span),
        span: span
      )
    case .lambda:
      return .unsupported("Lambdas are outside the verified subset.", span)
    }
  }
}

/// One piece of an interpolated string literal.
public enum ParsedInterpolationSegment: Codable, Equatable, Sendable {
  case text(String)
  case expression(ParsedExpression)
}
