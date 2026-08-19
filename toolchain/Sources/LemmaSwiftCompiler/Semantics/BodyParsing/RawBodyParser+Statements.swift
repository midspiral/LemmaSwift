// The statement grammar of the verification subset: braced blocks, `let`/`var`
// bindings, assignments, `return`, `if`/`else`, and the type annotation a local
// binding may spell after ':' — that annotation grammar has no other caller.
// Runs during parse; the expression grammar it leans on lives in a sibling file.

extension RawBodyParser {
  mutating func parseBlockContents() throws -> [ParsedStatement] {
    var statements: [ParsedStatement] = []
    while !isAtEnd, currentText != "}" {
      // A proof step written above a statement runs before it, so it becomes its own statement
      // rather than something the following statement has to carry.
      let directives = current?.annotations ?? []
      statements += proofSteps(above: directives)
      let statement = try parseStatement()
      try requireLoopDirectivesGovernALoop(directives, statement: statement)
      statements.append(statement)
      _ = consumeIf(";")
    }
    guard consumeIf("}") else {
      throw error(
        code: "semantic.body.unclosed-block",
        message: "Expected '}' to close the Swift code block."
      )
    }
    return statements
  }

  /// Dispatches on the token that opens the statement. Each form below is handed
  /// that token and consumes it itself, so the default arm can still fall through
  /// to the expression grammar without having moved the cursor.
  private mutating func parseStatement() throws -> ParsedStatement {
    guard let token = current else {
      throw error(code: "semantic.body.expected-statement", message: "Expected a Swift statement.")
    }
    switch token.text {
    case "let", "var":
      return try parseLocalBinding(introducer: token)
    case "return":
      return try parseReturn(keyword: token)
    case "if":
      return try parseIfElse(keyword: token)
    case "guard":
      return try parseGuard(keyword: token)
    case "while":
      return try parseWhile(keyword: token)
    case "for":
      return try parseFor(keyword: token)
    default:
      if isAssignmentTarget(token) { return try parseAssignment(target: token) }
      return .expression(try parseExpression())
    }
  }

  private mutating func parseLocalBinding(introducer: ParsedToken) throws -> ParsedStatement {
    advance()
    let isMutable = introducer.text == "var"
    let name = try consumeIdentifier("Expected a local variable name after '\(introducer.text)'.")
    let annotation = try parseAnnotationIfPresent()
    guard consumeIf("=") else {
      throw error(
        code: "semantic.local.uninitialized",
        message: "Local bindings in the verification subset require an initializer."
      )
    }
    let initializer = try parseExpression()
    return .local(
      name: name.text,
      isMutable: isMutable,
      annotation: annotation,
      initializer: initializer,
      span: joined(introducer.span, initializer.span)
    )
  }

  private mutating func parseReturn(keyword: ParsedToken) throws -> ParsedStatement {
    advance()
    guard !isStatementBoundary else { return .return(nil, keyword.span) }
    let expression = try parseExpression()
    return .return(expression, joined(keyword.span, expression.span))
  }

  private var isStatementBoundary: Bool {
    guard let text = currentText else { return true }
    return text == "}" || text == ";" || text == "else"
  }

  /// An `invariant` or `decreases` above something that is not a loop governs nothing. Silently
  /// ignoring it would let a misplaced invariant look like a proved one.
  private func requireLoopDirectivesGovernALoop(
    _ directives: [RawAnnotation],
    statement: ParsedStatement
  ) throws {
    switch statement {
    case .whileLoop, .forLoop, .repeatLoop: return
    default: break
    }
    guard let stray = directives.first(where: { $0.kind == .invariant || $0.kind == .decreases })
    else { return }
    throw RawBodyParseError(
      code: "semantic.body.directive-without-loop",
      message: "'\(stray.kind.rawValue)' applies to a loop, and the statement below it is not one.",
      span: stray.span
    )
  }

  /// `assert` and `assume` directives above a statement, as statements in their own right.
  /// Anything else on the token belongs to the statement itself and is left alone.
  private func proofSteps(above directives: [RawAnnotation]) -> [ParsedStatement] {
    directives.compactMap { directive in
      guard let expression = directive.expression else { return nil }
      let step: ProofStep
      switch directive.kind {
      case .assert: step = .assert
      case .assume: step = .assume
      default: return nil
      }
      return .proofStep(
        step,
        ParsedExpression.fromSpecification(expression, span: directive.span),
        directive.span
      )
    }
  }

  /// `for binder in head { }`. The head is a range or a sequence; which one is decided by the
  /// operator after the lower bound, since a range is not a value in this subset.
  private mutating func parseFor(keyword: ParsedToken) throws -> ParsedStatement {
    let directives = keyword.annotations
    advance()
    let binder = try parseLoopBinder()
    guard consumeIf("in") else {
      throw error(
        code: "semantic.body.for-without-in",
        message: "A 'for' loop needs 'in' after its binding."
      )
    }
    let head = try parseLoopHead()
    let body = try parseThenBlock()
    let clauses = loopClauses(from: directives)
    return .forLoop(
      binder: binder,
      head: head,
      invariants: clauses.invariants,
      decreases: clauses.decreases,
      body: body,
      span: joined(keyword.span, body.last?.span ?? keyword.span)
    )
  }

  /// `_` binds nothing, which Swift writes for a loop that only counts.
  private mutating func parseLoopBinder() throws -> String? {
    if consumeIf("_") { return nil }
    return try consumeIdentifier("Expected a loop variable after 'for'.").text
  }

  private mutating func parseLoopHead() throws -> ParsedLoopHead {
    let lower = try parseExpression()
    if consumeIf("..<") {
      return .range(lower: lower, upper: try parseExpression(), isClosed: false)
    }
    if consumeIf("...") {
      return .range(lower: lower, upper: try parseExpression(), isClosed: true)
    }
    return .elements(lower)
  }

  /// The invariants and measure a loop's directives carry. Shared by every loop form so they all
  /// read the same directives the same way.
  private func loopClauses(
    from directives: [RawAnnotation]
  ) -> (invariants: [ParsedExpression], decreases: ParsedExpression?) {
    var invariants: [ParsedExpression] = []
    var decreases: ParsedExpression?
    for directive in directives {
      guard let expression = directive.expression else { continue }
      let converted = ParsedExpression.fromSpecification(expression, span: directive.span)
      switch directive.kind {
      case .invariant: invariants.append(converted)
      case .decreases: decreases = converted
      default: continue
      }
    }
    return (invariants, decreases)
  }

  /// A loop, with the `//@ invariant` and `//@ decreases` written above it. Those directives are
  /// carried on the `while` token by the flattener, because the parser reads a token stream and
  /// this is where the statement begins.
  private mutating func parseWhile(keyword: ParsedToken) throws -> ParsedStatement {
    let directives = keyword.annotations
    advance()
    let condition = try parseExpression()
    let body = try parseThenBlock()

    let clauses = loopClauses(from: directives)

    return .whileLoop(
      condition: condition,
      invariants: clauses.invariants,
      decreases: clauses.decreases,
      body: body,
      span: joined(keyword.span, body.last?.span ?? condition.span)
    )
  }

  /// `guard c else { ... }` is `if !c { ... }` with the same meaning and the same proof, so it is
  /// desugared here rather than carried through every later stage as its own form. Swift requires
  /// the else block to leave the scope, which is exactly the early-return shape the emitter
  /// already rewrites into an if/else expression.
  private mutating func parseGuard(keyword: ParsedToken) throws -> ParsedStatement {
    advance()
    let condition = try parseExpression()
    guard consumeIf("else") else {
      throw error(
        code: "semantic.body.guard-without-else",
        message: "A 'guard' must be followed by 'else'."
      )
    }
    let elseBody = try parseElseBlock()
    let endSpan = elseBody.last?.span ?? condition.span
    return .ifElse(
      condition: .unary("!", condition, condition.span),
      thenBody: elseBody,
      elseBody: [],
      span: joined(keyword.span, endSpan)
    )
  }

  private mutating func parseIfElse(keyword: ParsedToken) throws -> ParsedStatement {
    advance()
    let condition = try parseExpression()
    let thenBody = try parseThenBlock()
    var elseBody: [ParsedStatement] = []
    var endSpan = thenBody.last?.span ?? condition.span
    if consumeIf("else") {
      elseBody = try parseElseBlock()
      endSpan = elseBody.last?.span ?? endSpan
    }
    return .ifElse(
      condition: condition,
      thenBody: thenBody,
      elseBody: elseBody,
      span: joined(keyword.span, endSpan)
    )
  }

  /// Called with the condition already parsed: an `if` body must be braced in the
  /// verification subset.
  private mutating func parseThenBlock() throws -> [ParsedStatement] {
    guard consumeIf("{") else {
      throw error(
        code: "semantic.if.expected-block",
        message: "An if statement in the verification subset requires a braced body."
      )
    }
    return try parseBlockContents()
  }

  /// Called with `else` already consumed: only a braced block may follow, because
  /// `else if` is outside the initial verification subset.
  private mutating func parseElseBlock() throws -> [ParsedStatement] {
    guard consumeIf("{") else {
      throw error(
        code: "semantic.if.else-if",
        message: "'else if' is outside the initial verification subset."
      )
    }
    return try parseBlockContents()
  }

  /// A bare identifier followed by '=' opens an assignment; every other statement
  /// the default arm sees is a bare expression.
  private func isAssignmentTarget(_ token: ParsedToken) -> Bool {
    ASCII.isIdentifier(token.text) && peekText == "="
  }

  private mutating func parseAssignment(target: ParsedToken) throws -> ParsedStatement {
    advance()
    _ = consumeIf("=")
    let value = try parseExpression()
    return .assignment(name: target.text, value: value, span: joined(target.span, value.span))
  }

  // MARK: - Local type annotations

  /// The named, array and optional forms a local binding may spell after ':'.
  /// Produces the same RawTypeReference shape the Swift frontend builds, so the
  /// resolver cannot tell where a type annotation came from.
  private mutating func parseAnnotationIfPresent() throws -> RawTypeReference? {
    guard consumeIf(":") else { return nil }
    return try parseTypeReference()
  }

  private mutating func parseTypeReference() throws -> RawTypeReference {
    if currentText == "[" { return try parseArrayType() }
    let name = try consumeIdentifier("Expected an explicit local type after ':'.")
    return optionalIfMarked(RawTypeReference(kind: .named, spelling: name.text, name: name.text))
  }

  private mutating func parseArrayType() throws -> RawTypeReference {
    advance()
    let element = try parseTypeReference()
    guard consumeIf("]") else {
      throw error(code: "semantic.type.unclosed-array", message: "Expected ']' in an array type.")
    }
    let array = RawTypeReference(
      kind: .array,
      spelling: "[\(element.spelling)]",
      children: [element]
    )
    return optionalIfMarked(array)
  }

  /// Wraps `base` only when a '?' follows it, spelling the optional the same way
  /// the Swift frontend does.
  private mutating func optionalIfMarked(_ base: RawTypeReference) -> RawTypeReference {
    guard consumeIf("?") else { return base }
    return RawTypeReference(kind: .optional, spelling: "\(base.spelling)?", children: [base])
  }
}
