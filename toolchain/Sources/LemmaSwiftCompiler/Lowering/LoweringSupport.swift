public enum LoweringSupport {
  public static let milestone = "M2"
  public static let backendNeutralIRVersion = VerificationModule.schemaVersion
}

public struct VerificationLoweringResult: Sendable {
  public let module: VerificationModule?
  public let diagnostics: [CompilerDiagnostic]

  public init(module: VerificationModule?, diagnostics: [CompilerDiagnostic]) {
    self.module = module
    self.diagnostics = diagnostics
  }

  public var succeeded: Bool {
    module != nil && !diagnostics.contains { $0.severity == .error }
  }
}

public struct VerificationLoweringError: Error, Equatable, Sendable, CustomStringConvertible {
  public let diagnostics: [CompilerDiagnostic]

  public init(diagnostics: [CompilerDiagnostic]) {
    self.diagnostics = diagnostics
  }

  public var description: String {
    diagnostics.map { "\($0.code): \($0.message)" }.joined(separator: "\n")
  }
}

public struct VerificationLowerer: Sendable {
  public init() {}

  public func lower(_ typedModule: TypedModule) -> VerificationLoweringResult {
    var diagnostics: [CompilerDiagnostic] = []
    let functions = typedModule.functions.compactMap { function in
      lower(function, diagnostics: &diagnostics)
    }
    let orderedDiagnostics = diagnostics.sorted { left, right in
      let leftFile = left.span?.file ?? ""
      let rightFile = right.span?.file ?? ""
      if leftFile != rightFile { return leftFile < rightFile }
      let leftOffset = left.span?.start.utf8Offset ?? -1
      let rightOffset = right.span?.start.utf8Offset ?? -1
      if leftOffset != rightOffset { return leftOffset < rightOffset }
      if left.code != right.code { return left.code < right.code }
      return left.message < right.message
    }
    guard !orderedDiagnostics.contains(where: { $0.severity == .error }) else {
      return VerificationLoweringResult(module: nil, diagnostics: orderedDiagnostics)
    }
    return VerificationLoweringResult(
      module: VerificationModule(
        name: typedModule.name,
        sourceFiles: typedModule.sourceFiles.map {
          VerificationSourceFile(sourcePath: $0.sourcePath, sourceHash: $0.sourceHash)
        },
        functions: functions
      ),
      diagnostics: orderedDiagnostics
    )
  }

  public func lowerOrThrow(_ typedModule: TypedModule) throws -> VerificationModule {
    let result = lower(typedModule)
    guard let module = result.module, result.succeeded else {
      throw VerificationLoweringError(diagnostics: result.diagnostics)
    }
    return module
  }

  private func lower(
    _ function: TypedFunction,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationFunction? {
    guard let requires = lowerExpressions(function.contract.requires, diagnostics: &diagnostics),
      let ensures = lowerExpressions(function.contract.ensures, diagnostics: &diagnostics),
      let body = lowerStatements(function.body, diagnostics: &diagnostics)
    else { return nil }
    return VerificationFunction(
      symbolID: function.symbolID,
      qualifiedName: function.qualifiedName,
      parameters: function.parameters.map {
        VerificationParameter(name: $0.localName, type: lower($0.type), span: $0.span)
      },
      returnType: lower(function.returnType),
      contract: VerificationContract(requires: requires, ensures: ensures),
      body: body,
      sourcePath: function.sourcePath,
      sourceHash: function.sourceHash,
      span: function.span
    )
  }

  private func lowerExpressions(
    _ expressions: [TypedExpression],
    diagnostics: inout [CompilerDiagnostic]
  ) -> [VerificationExpression]? {
    var results: [VerificationExpression] = []
    for expression in expressions {
      guard let lowered = lower(expression, diagnostics: &diagnostics) else { return nil }
      results.append(lowered)
    }
    return results
  }

  private func lowerStatements(
    _ statements: [TypedStatement],
    diagnostics: inout [CompilerDiagnostic]
  ) -> [VerificationStatement]? {
    var results: [VerificationStatement] = []
    for statement in statements {
      switch statement {
      case .local(let local):
        guard let initializer = lower(local.initializer, diagnostics: &diagnostics) else { return nil }
        results.append(
          .local(
            name: local.name,
            type: lower(local.type),
            isMutable: local.isMutable,
            initializer: initializer,
            span: local.span
          )
        )
      case .assignment(let name, let value, let span):
        guard let loweredValue = lower(value, diagnostics: &diagnostics) else { return nil }
        results.append(.assignment(name: name, value: loweredValue, span: span))
      case .ifElse(let condition, let thenBody, let elseBody, let span):
        guard let loweredCondition = lower(condition, diagnostics: &diagnostics),
          let loweredThen = lowerStatements(thenBody, diagnostics: &diagnostics),
          let loweredElse = lowerStatements(elseBody, diagnostics: &diagnostics)
        else { return nil }
        results.append(
          .ifElse(
            condition: loweredCondition,
            thenBody: loweredThen,
            elseBody: loweredElse,
            span: span
          )
        )
      case .return(let expression, let span):
        guard let expression else {
          results.append(.return(nil, span: span))
          continue
        }
        guard let loweredExpression = lower(expression, diagnostics: &diagnostics) else { return nil }
        results.append(.return(loweredExpression, span: span))
      case .expression(let expression):
        guard let loweredExpression = lower(expression, diagnostics: &diagnostics) else { return nil }
        results.append(.expression(loweredExpression))
      }
    }
    return results
  }

  private func lower(
    _ expression: TypedExpression,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationExpression? {
    let kind: VerificationExpressionKind
    switch expression.kind {
    case .booleanLiteral(let value):
      kind = .booleanLiteral(value)
    case .integerLiteral(let value):
      kind = .integerLiteral(value)
    case .nilLiteral:
      kind = .nilLiteral
    case .identifier(let name):
      kind = .variable(name)
    case .result:
      kind = .result
    case .sequenceLiteral(let elements):
      guard let lowered = lowerExpressions(elements, diagnostics: &diagnostics) else { return nil }
      kind = .sequenceLiteral(lowered)
    case .unary(let operation, let operand):
      guard let loweredOperand = lower(operand, diagnostics: &diagnostics) else { return nil }
      kind = .unary(operator: lower(operation), operand: loweredOperand)
    case .binary(
      let operation,
      let left,
      let right,
      let requiresOverflowCheck,
      let requiresNonZeroCheck
    ):
      guard let loweredLeft = lower(left, diagnostics: &diagnostics),
        let loweredRight = lower(right, diagnostics: &diagnostics)
      else { return nil }
      kind = .binary(
        operator: lower(operation),
        left: loweredLeft,
        right: loweredRight,
        requiresOverflowCheck: requiresOverflowCheck,
        requiresNonZeroCheck: requiresNonZeroCheck
      )
    case .sequenceCount(let sequence):
      guard let loweredSequence = lower(sequence, diagnostics: &diagnostics) else { return nil }
      kind = .sequenceCount(loweredSequence)
    case .subscriptAccess(let sequence, let index):
      guard let loweredSequence = lower(sequence, diagnostics: &diagnostics),
        let loweredIndex = lower(index, diagnostics: &diagnostics)
      else { return nil }
      kind = .subscriptAccess(sequence: loweredSequence, index: loweredIndex)
    case .call(let call):
      guard let arguments = lowerExpressions(call.arguments, diagnostics: &diagnostics) else { return nil }
      kind = .call(
        symbolID: call.calleeSymbolID,
        kind: call.classification == .verifiedPure ? .verifiedFunction : .externalContract,
        arguments: arguments
      )
    }
    return VerificationExpression(kind: kind, type: lower(expression.type), span: expression.span)
  }

  private func lower(_ type: SemanticType) -> VerificationType {
    switch type {
    case .void: .void
    case .boolean: .boolean
    case .boundedInteger(let bits, let signed): .boundedInteger(bits: bits, signed: signed)
    case .optional(let wrapped): .optional(lower(wrapped))
    case .sequence(let element): .sequence(lower(element))
    case .nominal(let symbolID): .named(symbolID)
    }
  }

  private func lower(_ operation: TypedUnaryOperator) -> VerificationUnaryOperator {
    switch operation {
    case .logicalNot: .logicalNot
    case .negate: .negate
    }
  }

  private func lower(_ operation: TypedBinaryOperator) -> VerificationBinaryOperator {
    switch operation {
    case .add: .add
    case .subtract: .subtract
    case .multiply: .multiply
    case .divide: .divide
    case .remainder: .remainder
    case .lessThan: .lessThan
    case .lessThanOrEqual: .lessThanOrEqual
    case .greaterThan: .greaterThan
    case .greaterThanOrEqual: .greaterThanOrEqual
    case .equal: .equal
    case .notEqual: .notEqual
    case .logicalAnd: .logicalAnd
    case .logicalOr: .logicalOr
    case .implies: .implies
    case .equivalent: .equivalent
    }
  }
}
