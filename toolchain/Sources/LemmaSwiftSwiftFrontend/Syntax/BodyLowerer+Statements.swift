// The statement forms the verification subset lowers: local bindings, assignment, `return`,
// `if`/`else`, `guard` (desugared), `while`, `for`, and bare expressions. `switch` lives in its
// own file. Each form reads the concrete swift-syntax node — grammar questions were settled by
// SwiftParser, so what remains is deciding whether the construct has a verified meaning.

import LemmaSwiftCompiler
import SwiftSyntax

extension BodyLowerer {
  func lowerItem(_ item: CodeBlockItemSyntax, store: AnnotationStore) throws -> ParsedStatement {
    switch item.item {
    case .decl(let declaration):
      guard let variable = declaration.as(VariableDeclSyntax.self) else {
        throw LoweringError(
          code: "semantic.body.unsupported-statement",
          message: "Nested declarations are outside the verification subset.",
          span: span(of: declaration)
        )
      }
      return try lowerLocalBinding(variable)
    case .stmt(let statement):
      return try lowerStatement(statement, store: store)
    case .expr(let expression):
      return try lowerExpressionStatement(expression, store: store)
    }
  }

  private func lowerStatement(
    _ statement: StmtSyntax, store: AnnotationStore
  ) throws -> ParsedStatement {
    if let returnStatement = statement.as(ReturnStmtSyntax.self) {
      guard let value = returnStatement.expression else {
        return .return(nil, span(of: returnStatement.returnKeyword))
      }
      let lowered = try lowerExpression(value)
      return .return(lowered, joined(span(of: returnStatement.returnKeyword), lowered.span))
    }
    if let guardStatement = statement.as(GuardStmtSyntax.self) {
      return try lowerGuard(guardStatement, store: store)
    }
    if let whileStatement = statement.as(WhileStmtSyntax.self) {
      return try lowerWhile(whileStatement, store: store)
    }
    if let forStatement = statement.as(ForStmtSyntax.self) {
      return try lowerFor(forStatement, store: store)
    }
    if let wrapped = statement.as(ExpressionStmtSyntax.self) {
      return try lowerExpressionStatement(wrapped.expression, store: store)
    }
    throw LoweringError(
      code: "semantic.body.unsupported-statement",
      message: "Statement '\(firstTokenText(of: statement))' is outside the verification subset.",
      span: span(of: statement)
    )
  }

  /// An expression in statement position: `if` and `switch` are expression nodes in the syntax
  /// tree but statements to the subset, an assignment is an infix `=` the folder grouped, and
  /// anything else is a bare expression statement.
  private func lowerExpressionStatement(
    _ expression: ExprSyntax, store: AnnotationStore
  ) throws -> ParsedStatement {
    if let ifExpression = expression.as(IfExprSyntax.self) {
      return try lowerIfElse(ifExpression, store: store)
    }
    if let switchExpression = expression.as(SwitchExprSyntax.self) {
      return try lowerSwitch(switchExpression, store: store)
    }
    if let infix = expression.as(InfixOperatorExprSyntax.self),
      infix.operator.is(AssignmentExprSyntax.self)
    {
      // `base[index] = value` on a plain local name: the subset's keyed write. Which base types
      // admit it is the resolver's decision; this layer only records the shape.
      if let subscriptCall = infix.leftOperand.as(SubscriptCallExprSyntax.self),
        subscriptCall.trailingClosure == nil,
        subscriptCall.arguments.count == 1,
        let indexArgument = subscriptCall.arguments.first,
        indexArgument.label == nil,
        let base = subscriptCall.calledExpression.as(DeclReferenceExprSyntax.self),
        base.argumentNames == nil
      {
        let index = try lowerExpression(indexArgument.expression)
        let value = try lowerExpression(infix.rightOperand)
        return .subscriptAssignment(
          name: base.baseName.text,
          index: index,
          value: value,
          span: joined(span(of: base), value.span)
        )
      }
      guard let target = infix.leftOperand.as(DeclReferenceExprSyntax.self),
        target.argumentNames == nil
      else {
        throw unsupportedExpression("=", at: span(of: infix.operator))
      }
      let value = try lowerExpression(infix.rightOperand)
      return .assignment(
        name: target.baseName.text,
        value: value,
        span: joined(span(of: target), value.span)
      )
    }
    return .expression(try lowerExpression(expression))
  }

  private func lowerLocalBinding(_ variable: VariableDeclSyntax) throws -> ParsedStatement {
    let introducer = variable.bindingSpecifier.text
    guard introducer == "let" || introducer == "var", variable.bindings.count == 1,
      let binding = variable.bindings.first
    else {
      throw LoweringError(
        code: "semantic.body.unsupported-statement",
        message: "Local bindings in the verification subset declare one name with 'let' or 'var'.",
        span: span(of: variable)
      )
    }
    let name = try bindingName(of: binding.pattern)
    let annotation = binding.typeAnnotation.map { typeReference(of: $0.type) }
    guard binding.accessorBlock == nil, let initializer = binding.initializer else {
      throw LoweringError(
        code: "semantic.local.uninitialized",
        message: "Local bindings in the verification subset require an initializer.",
        span: span(of: variable)
      )
    }
    let value = try lowerExpression(initializer.value)
    return .local(
      name: name,
      isMutable: introducer == "var",
      annotation: annotation,
      initializer: value,
      span: joined(span(of: variable.bindingSpecifier), value.span)
    )
  }

  private func bindingName(of pattern: PatternSyntax) throws -> String {
    if let identifier = pattern.as(IdentifierPatternSyntax.self) {
      return identifier.identifier.text
    }
    if pattern.is(WildcardPatternSyntax.self) { return "_" }
    throw LoweringError(
      code: "semantic.syntax.expected-identifier",
      message: "Expected a local variable name.",
      span: span(of: pattern)
    )
  }

  // MARK: - Branching

  private func lowerIfElse(
    _ node: IfExprSyntax, store: AnnotationStore
  ) throws -> ParsedStatement {
    let condition = try lowerCondition(node.conditions)
    let thenBody = try lowerItems(node.body.statements, store: store)
    var elseBody: [ParsedStatement] = []
    var endSpan = thenBody.last?.span ?? condition.span
    if let elseClause = node.elseBody {
      switch elseClause {
      case .codeBlock(let block):
        elseBody = try lowerItems(block.statements, store: store)
        endSpan = elseBody.last?.span ?? endSpan
      case .ifExpr:
        throw LoweringError(
          code: "semantic.if.else-if",
          message: "'else if' is outside the initial verification subset.",
          span: span(of: elseClause)
        )
      }
    }
    return .ifElse(
      condition: condition,
      thenBody: thenBody,
      elseBody: elseBody,
      span: joined(span(of: node.ifKeyword), endSpan)
    )
  }

  /// `guard c else { ... }` is `if !c { ... }` with the same meaning and the same proof, so it
  /// is desugared here rather than carried through every later stage as its own form.
  private func lowerGuard(
    _ node: GuardStmtSyntax, store: AnnotationStore
  ) throws -> ParsedStatement {
    let condition = try lowerCondition(node.conditions)
    let elseBody = try lowerItems(node.body.statements, store: store)
    let endSpan = elseBody.last?.span ?? condition.span
    return .ifElse(
      condition: .unary("!", condition, condition.span),
      thenBody: elseBody,
      elseBody: [],
      span: joined(span(of: node.guardKeyword), endSpan)
    )
  }

  /// The subset's conditions are single boolean expressions: optional bindings, pattern
  /// matches, and availability conditions have no verified meaning.
  private func lowerCondition(_ conditions: ConditionElementListSyntax) throws -> ParsedExpression {
    guard conditions.count == 1, let element = conditions.first,
      case .expression(let expression) = element.condition
    else {
      throw LoweringError(
        code: "semantic.if.unsupported-condition",
        message: "Conditions in the verification subset are single boolean expressions.",
        span: span(of: conditions)
      )
    }
    return try lowerExpression(expression)
  }

  // MARK: - Loops

  private func lowerWhile(
    _ node: WhileStmtSyntax, store: AnnotationStore
  ) throws -> ParsedStatement {
    let leading = leadingDirectives(of: node, store: store)
    let condition = try lowerCondition(node.conditions)
    let body = try lowerLoopBody(node.body, store: store)
    let clauses = try loopClauses(leading: leading, bodyPrefix: body.prefixDirectives)
    return .whileLoop(
      condition: condition,
      invariants: clauses.invariants,
      decreases: clauses.decreases,
      body: body.statements,
      span: joined(span(of: node.whileKeyword), body.statements.last?.span ?? condition.span)
    )
  }

  private func lowerFor(_ node: ForStmtSyntax, store: AnnotationStore) throws -> ParsedStatement {
    guard node.tryKeyword == nil, node.awaitKeyword == nil, node.caseKeyword == nil,
      node.whereClause == nil, node.typeAnnotation == nil
    else {
      throw LoweringError(
        code: "semantic.body.unsupported-statement",
        message: "This 'for' form is outside the verification subset.",
        span: span(of: node)
      )
    }
    let leading = leadingDirectives(of: node, store: store)
    let binder: String? = try {
      if node.pattern.is(WildcardPatternSyntax.self) { return nil }
      guard let identifier = node.pattern.as(IdentifierPatternSyntax.self) else {
        throw LoweringError(
          code: "semantic.syntax.expected-identifier",
          message: "Expected a loop variable after 'for'.",
          span: span(of: node.pattern)
        )
      }
      return identifier.identifier.text
    }()
    let head = try lowerLoopHead(node.sequence)
    let body = try lowerLoopBody(node.body, store: store)
    let clauses = try loopClauses(leading: leading, bodyPrefix: body.prefixDirectives)
    return .forLoop(
      binder: binder,
      head: head,
      invariants: clauses.invariants,
      decreases: clauses.decreases,
      body: body.statements,
      span: joined(span(of: node.forKeyword), body.statements.last?.span ?? span(of: node))
    )
  }

  /// What the loop walks: a range when the folded head is a top-level range operator, otherwise
  /// the elements of a sequence. Ranges are not values in this subset, so the operator is read
  /// here and nowhere else.
  private func lowerLoopHead(_ expression: ExprSyntax) throws -> ParsedLoopHead {
    if let infix = expression.as(InfixOperatorExprSyntax.self),
      let operatorToken = infix.operator.as(BinaryOperatorExprSyntax.self),
      operatorToken.operator.text == "..<" || operatorToken.operator.text == "..."
    {
      return .range(
        lower: try lowerExpression(infix.leftOperand),
        upper: try lowerExpression(infix.rightOperand),
        isClosed: operatorToken.operator.text == "..."
      )
    }
    return .elements(try lowerExpression(expression))
  }

  /// The directives written above the loop keyword. They sit on the enclosing statement item,
  /// where `lowerItems` already read them for proof steps; the loop reads the same set for its
  /// clauses.
  private func leadingDirectives(
    of node: some SyntaxProtocol, store: AnnotationStore
  ) -> [RawAnnotation] {
    var current: Syntax? = Syntax(node)
    while let syntax = current {
      if let item = syntax.as(CodeBlockItemSyntax.self) {
        return store.byItem[item.id] ?? []
      }
      current = syntax.parent
    }
    return []
  }

  func firstTokenText(of node: some SyntaxProtocol) -> String {
    node.firstToken(viewMode: .sourceAccurate)?.text ?? "<unknown>"
  }

  private func typeReference(of type: TypeSyntax) -> RawTypeReference {
    TypeReferenceBuilder().build(type)
  }
}
