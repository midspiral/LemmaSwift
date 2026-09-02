// The expression half of the lower stage: one typed expression becomes one verification
// expression, including the expressions of a function's requires/ensures contract.
// A nil result means some nested step refused; it is propagated, never swallowed.
// The `lower` overloads taking a type or an operator are the leaf maps in
// VerificationLowerer+TypeAndOperatorMapping.swift.

extension VerificationLowerer {
  /// Refuses the whole list as soon as one element refuses, so a contract clause is never
  /// lowered to fewer conjuncts than the source declared.
  func lowerExpressions(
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

  /// The span is carried over verbatim rather than recomputed: it is the only thing that ties a
  /// prover complaint back to the Swift the reader wrote.
  func lower(
    _ expression: TypedExpression,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationExpression? {
    guard let kind = lower(expression.kind, diagnostics: &diagnostics) else { return nil }
    return VerificationExpression(kind: kind, type: lower(expression.type), span: expression.span)
  }

  // One exhaustive dispatch over the closed set of expression shapes, kept whole: every arm is
  // the construction of the one IR node that matches it, and the arms that carry a decision of
  // their own are the methods below. There is no `default`, so a new shape fails the build.
  private func lower(
    _ kind: TypedExpressionKind,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationExpressionKind? {
    switch kind {
    case .booleanLiteral(let value): return .booleanLiteral(value)
    case .integerLiteral(let value): return .integerLiteral(value)
    case .nilLiteral: return .nilLiteral
    case .optionalInjection(let value):
      guard let loweredValue = lower(value, diagnostics: &diagnostics) else { return nil }
      return .optionalInjection(loweredValue)
    case .identifier(let name): return .variable(name)
    case .result: return .result
    case .sequenceLiteral(let elements):
      guard let lowered = lowerExpressions(elements, diagnostics: &diagnostics) else { return nil }
      return .sequenceLiteral(lowered)
    case .unary(let operation, let operand):
      guard let loweredOperand = lower(operand, diagnostics: &diagnostics) else { return nil }
      return .unary(operator: lower(operation), operand: loweredOperand)
    case .binary(let operation, let left, let right, let requiresOverflow, let requiresNonZero):
      guard let loweredLeft = lower(left, diagnostics: &diagnostics),
        let loweredRight = lower(right, diagnostics: &diagnostics)
      else { return nil }
      return .binary(
        operator: lower(operation),
        left: loweredLeft,
        right: loweredRight,
        requiresOverflowCheck: requiresOverflow,
        requiresNonZeroCheck: requiresNonZero
      )
    case .sequenceCount(let sequence):
      guard let loweredSequence = lower(sequence, diagnostics: &diagnostics) else { return nil }
      return .sequenceCount(loweredSequence)
    case .subscriptAccess(let sequence, let index):
      return lowerSubscriptAccess(sequence: sequence, index: index, diagnostics: &diagnostics)
    case .enumCase(_, let constructorQualifiedName, let arguments):
      guard let loweredArguments = lowerExpressions(arguments, diagnostics: &diagnostics)
      else { return nil }
      return .constructor(name: constructorQualifiedName, arguments: loweredArguments)
    case .enumRawValue(let base, let cases):
      guard let loweredBase = lower(base, diagnostics: &diagnostics) else { return nil }
      return .enumRawValue(
        base: loweredBase,
        cases: cases.map {
          VerificationRawEnumCase(
            constructorName: $0.constructorQualifiedName,
            rawValue: lower($0.rawValue)
          )
        }
      )
    case .rawEnumInitialization(let rawValue, let cases):
      guard let loweredRawValue = lower(rawValue, diagnostics: &diagnostics) else { return nil }
      return .rawEnumInitialization(
        rawValue: loweredRawValue,
        cases: cases.map {
          VerificationRawEnumCase(
            constructorName: $0.constructorQualifiedName,
            rawValue: lower($0.rawValue)
          )
        }
      )
    case .stringLiteral(let value): return .stringLiteral(value)
    case .text(let operation, let operands):
      var lowered: [VerificationExpression] = []
      for operand in operands {
        guard let expression = lower(operand, diagnostics: &diagnostics) else { return nil }
        lowered.append(expression)
      }
      guard let verificationOperation = VerificationTextOperation(rawValue: operation.rawValue)
      else { return nil }
      return .text(verificationOperation, operands: lowered)
    case .setLiteral(let elements):
      var lowered: [VerificationExpression] = []
      for element in elements {
        guard let expression = lower(element, diagnostics: &diagnostics) else { return nil }
        lowered.append(expression)
      }
      return .setLiteral(lowered)
    case .dictionaryLiteral(let entries):
      var lowered: [VerificationDictionaryEntry] = []
      for entry in entries {
        guard let key = lower(entry.key, diagnostics: &diagnostics),
          let value = lower(entry.value, diagnostics: &diagnostics)
        else { return nil }
        lowered.append(VerificationDictionaryEntry(key: key, value: value))
      }
      return .dictionaryLiteral(lowered)
    case .dictionaryLookup(let dictionary, let key, let fallback):
      guard let loweredDictionary = lower(dictionary, diagnostics: &diagnostics),
        let loweredKey = lower(key, diagnostics: &diagnostics)
      else { return nil }
      guard let fallback else {
        return .dictionaryLookup(dictionary: loweredDictionary, key: loweredKey, default: nil)
      }
      guard let loweredFallback = lower(fallback, diagnostics: &diagnostics) else { return nil }
      return .dictionaryLookup(
        dictionary: loweredDictionary, key: loweredKey, default: loweredFallback)
    case .dictionaryKeys(let dictionary):
      guard let lowered = lower(dictionary, diagnostics: &diagnostics) else { return nil }
      return .dictionaryKeys(lowered)
    case .collectionContains(let collection, let element):
      guard let loweredCollection = lower(collection, diagnostics: &diagnostics),
        let loweredElement = lower(element, diagnostics: &diagnostics)
      else { return nil }
      return .collectionContains(collection: loweredCollection, element: loweredElement)

    case .characterLiteral, .sequenceQuantifier:
      // Reachable only if a resolver arm lands before its lowering arm does. Reported rather than
      // dropped so a half-applied feature fails loudly.
      diagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "lowering.expression.unimplemented",
          message: "This expression form has no lowering yet.",
          // This dispatch sees a kind, not a node, so it has no span to offer. Reachable only
          // through a half-applied feature, where the missing arm is the thing to fix.
          span: nil
        )
      )
      return nil

    case .quantifier(let quantifier, let binder, let binderType, let body):
      guard let loweredBody = lower(body, diagnostics: &diagnostics) else { return nil }
      return .quantifier(
        quantifier == .forAll ? .forAll : .exists,
        binder: binder,
        binderType: binderType,
        body: loweredBody
      )
    case .fieldAccess(let base, let field):
      guard let loweredBase = lower(base, diagnostics: &diagnostics) else { return nil }
      return .fieldAccess(base: loweredBase, field: field)
    case .conditional(let condition, let thenValue, let elseValue):
      guard let loweredCondition = lower(condition, diagnostics: &diagnostics),
        let loweredThen = lower(thenValue, diagnostics: &diagnostics),
        let loweredElse = lower(elseValue, diagnostics: &diagnostics)
      else { return nil }
      return .conditional(
        condition: loweredCondition, thenValue: loweredThen, elseValue: loweredElse)
    case .call(let call):
      return lowerCall(call, diagnostics: &diagnostics)
    }
  }

  /// The sequence is lowered before the index, matching the order the source reads in, so a
  /// refusal in the sequence hides any later refusal in the index.
  private func lowerSubscriptAccess(
    sequence: TypedExpression,
    index: TypedExpression,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationExpressionKind? {
    guard let loweredSequence = lower(sequence, diagnostics: &diagnostics),
      let loweredIndex = lower(index, diagnostics: &diagnostics)
    else { return nil }
    return .subscriptAccess(sequence: loweredSequence, index: loweredIndex)
  }

  /// The callee's resolved classification decides what the prover is allowed to look at: a
  /// verified function may be unfolded to its body, anything else is only its contract.
  private func lowerCall(
    _ call: TypedCall,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationExpressionKind? {
    guard let arguments = lowerExpressions(call.arguments, diagnostics: &diagnostics)
    else { return nil }
    return .call(
      symbolID: call.calleeSymbolID,
      kind: call.classification == .verifiedPure ? .verifiedFunction : .externalContract,
      arguments: arguments
    )
  }
}
