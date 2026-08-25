// Parses specification text (the argument of `//@ requires`, `//@ ensures`, …) into a
// SpecificationExpression tree — the second half of the parse stage for annotations.
// This file holds the public entry point, the precedence-climbing loop that folds binary
// operators, and the token cursor. The operand grammar lives in SpecificationPrefixForms
// and SpecificationPostfixForms.

/// The parse-stage entry point for annotation specifications.
public struct SpecificationParser: Sendable {
  public init() {}

  /// Parses one complete specification and rejects anything left over after it, so a
  /// typo such as `x > 0 y` fails here rather than silently dropping the tail.
  public func parse(_ source: String) throws -> SpecificationExpression {
    var parser = try SpecificationExpressionParser(source: source)
    return try parser.parse()
  }
}

/// Recursive-descent parser with precedence climbing over the lexer's token array.
struct SpecificationExpressionParser {
  private let tokens: [SpecificationToken]

  // Internal, not private, because `parseLambdaIfPresent` in SpecificationPrefixForms.swift
  // rewinds it to back out of a `(` that turned out to open a plain parenthesised
  // expression rather than a lambda parameter list.
  var index = 0

  init(source: String) throws {
    var lexer = SpecificationLexer(source: source)
    tokens = try lexer.lex()
  }

  mutating func parse() throws -> SpecificationExpression {
    let expression = try parseExpression(minimumPrecedence: 0)
    guard case .end = current.kind else {
      throw error("Unexpected token after specification expression", at: current.start)
    }
    return expression
  }

  /// Folds binary operators of at least `minimumPrecedence` around operands supplied by
  /// `parsePrefix`/`parsePostfix`.
  mutating func parseExpression(minimumPrecedence: Int) throws -> SpecificationExpression {
    lastOperandWasParenthesised = false
    var left = try parsePrefix()
    var leftWasGrouped = lastOperandWasParenthesised
    left = try parsePostfix(left)

    while true {
      // `condition ? thenValue : elseValue`. The then-branch parses to the `:` (which has no
      // precedence entry, so any expression stops there); the else-branch reparses at the
      // conditional's own level, which is what makes a trailing conditional fold to the right.
      if current.kind == .symbol("?"), Self.conditionalPrecedence >= minimumPrecedence {
        advance()
        let thenValue = try parseExpression(minimumPrecedence: 0)
        try consume(symbol: ":")
        let elseValue = try parseExpression(minimumPrecedence: Self.conditionalPrecedence)
        left = SpecificationExpression(
          kind: .conditional,
          children: [left, thenValue, elseValue],
          span: RelativeSourceSpan(
            startUTF8Offset: left.span.startUTF8Offset,
            endUTF8Offset: elseValue.span.endUTF8Offset
          )
        )
        leftWasGrouped = true
        continue
      }
      guard case .symbol(let operation) = current.kind,
        let precedence = Self.precedence[operation],
        precedence >= minimumPrecedence
      else { break }
      advance()
      lastOperandWasParenthesised = false
      let right = try parseRightOperand(of: operation, at: precedence)
      let rightWasGrouped = lastOperandWasParenthesised

      // Comparisons do not chain. `a == b < c` reads as if it compared three things and would
      // silently mean `a == (b < c)` — a Bool compared to a Bool. LemmaScript rejects it, so
      // this does too rather than accepting the same text with a different meaning.
      //
      // The operands are what is examined, not the next token: `<` binds tighter than `==`, so
      // by the time the loop comes round again the second comparison has already been folded
      // into the right operand and there is nothing left to look ahead at.
      if Self.nonAssociative.contains(operation),
        (isComparison(left) && !leftWasGrouped) || (isComparison(right) && !rightWasGrouped)
      {
        throw error(
          "Comparison operators cannot be chained; parenthesise to say which is meant",
          at: current.start
        )
      }

      left = makeBinary(operation: operation, left: left, right: right)
      leftWasGrouped = false
    }

    return left
  }

  /// The operand to the right of `operation`. A right-associative operator re-enters at
  /// its own precedence rather than one above it, which is what makes `a ==> b ==> c`
  /// fold as `a ==> (b ==> c)`.
  private mutating func parseRightOperand(of operation: String, at precedence: Int) throws
    -> SpecificationExpression
  {
    let nextMinimum = Self.rightAssociative.contains(operation) ? precedence : precedence + 1
    let right = try parseExpression(minimumPrecedence: nextMinimum)
    return try parsePostfix(right)
  }

  /// The binary node spans from the start of its left operand to the end of its right,
  /// so the operator token itself never widens or narrows the reported range.
  private func makeBinary(
    operation: String,
    left: SpecificationExpression,
    right: SpecificationExpression
  ) -> SpecificationExpression {
    // LemmaScript carries one canonical equality spelling in its Raw AST. Keep Swift-friendly
    // aliases at the surface, but do not let them create a second downstream syntax tree.
    let normalizedOperation = switch operation {
    case "==": "==="
    case "!=": "!=="
    default: operation
    }
    return SpecificationExpression(
      kind: .binary,
      value: normalizedOperation,
      children: [left, right],
      span: RelativeSourceSpan(
        startUTF8Offset: left.span.startUTF8Offset,
        endUTF8Offset: right.span.endUTF8Offset
      )
    )
  }

  // MARK: - Token cursor

  @discardableResult
  mutating func consume(symbol: String) throws -> SpecificationToken {
    guard case .symbol(let actual) = current.kind, actual == symbol else {
      throw error("Expected '\(symbol)'", at: current.start)
    }
    let token = current
    advance()
    return token
  }

  mutating func consumeIf(symbol: String) -> SpecificationToken? {
    guard case .symbol(let actual) = current.kind, actual == symbol else { return nil }
    let token = current
    advance()
    return token
  }

  func isCurrent(symbol: String) -> Bool {
    current.kind == .symbol(symbol)
  }

  var current: SpecificationToken {
    tokens[index]
  }

  /// The token after `current`, or the trailing `.end` when there is none.
  var peek: SpecificationToken {
    tokens[min(index + 1, tokens.count - 1)]
  }

  /// Stops on the trailing `.end` token, so an over-advance is harmless rather than fatal.
  mutating func advance() {
    if index < tokens.count - 1 { index += 1 }
  }

  func span(of token: SpecificationToken) -> RelativeSourceSpan {
    RelativeSourceSpan(startUTF8Offset: token.start, endUTF8Offset: token.end)
  }

  func error(_ message: String, at offset: Int) -> SpecificationParseError {
    SpecificationParseError(message: message, utf8Offset: offset)
  }

  // MARK: - Operator table

  // The Swift-body grammar (Semantics/BodyParsing/RawBodyParser+Expressions.swift) keeps its
  // own copy of these precedences, assigning every operator the same level as this table
  // does today. The two tables are deliberately not shared: they are free to diverge, and
  // they already do on associativity.
  private static let precedence: [String: Int] = [
    "<==>": 1,
    "==>": 2,
    // 3 is the conditional `? :`, folded by `parseExpression` itself: `?` is a ternary trigger,
    // not a binary operator, so it cannot live in this table.
    "||": 4,
    "&&": 5,
    "===": 6,
    "!==": 6,
    "==": 6,
    "!=": 6,
    "<": 7,
    "<=": 7,
    ">": 7,
    ">=": 7,
    "+": 8,
    "-": 8,
    "&": 9,
    "*": 10,
    "/": 10,
    "%": 10,
    "<<": 11,
  ]

  /// The conditional sits between implication and disjunction: `p ==> a ? b : c` reads the
  /// conditional as the consequent, and `a || b ? c : d` reads the disjunction as the condition
  /// — the grouping TypeScript gives the same text, minus the implications it does not have.
  static let conditionalPrecedence = 3

  // Must stay private to this parser. The body grammar folds every operator to the left;
  // if it ever picked up this set, `a ==> b ==> c` would silently re-associate from
  // a ==> (b ==> c) to (a ==> b) ==> c — a different truth function in a verifier.
  /// Both implication and equivalence associate to the right, matching LemmaScript. Identical
  /// contract text has to build the identical tree in both toolchains, or the same words would
  /// certify different propositions.
  private static let rightAssociative: Set<String> = ["==>", "<==>"]

  /// Set by `parsePrefix` when the operand it just read was a parenthesised group. The tree
  /// cannot record that, and it is the only thing distinguishing `a == (b < c)` — which the
  /// author chose — from `a == b < c`, which they almost certainly did not.
  var lastOperandWasParenthesised = false

  /// Whether an operand is a comparison. Parenthesisation is tracked separately, because the
  /// tree cannot show it and `a == (b < c)` is something the author chose to say.
  private func isComparison(_ expression: SpecificationExpression) -> Bool {
    expression.kind == .binary && Self.nonAssociative.contains(expression.value ?? "")
  }

  /// Equality and ordering, which chain in neither toolchain.
  private static let nonAssociative: Set<String> = [
    "===", "!==", "==", "!=", "<", "<=", ">", ">=",
  ]
}
