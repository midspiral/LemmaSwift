// Validation over already resolved semantic types. Keeping these rules beside, but separate from,
// raw type-reference resolution makes expression checking reusable without enlarging the public
// surface of SemanticTypeResolver.

extension SemanticTypeResolver {
  /// Applies Swift's optional promotions at the expression boundary. Keeping the
  /// conversion as an expression node distinguishes `Some(value)` from `None` all the way to
  /// Dafny and prevents an already-optional expression from being wrapped twice accidentally.
  func coerceToExpected(
    _ expression: TypedExpression,
    expected: SemanticType?
  ) -> TypedExpression? {
    guard let expected else { return expression }
    guard let depth = optionalInjectionDepth(from: expression.type, to: expected) else {
      return sink.reject(
        "semantic.type.mismatch",
        "Expected \(expected.displayName), found \(expression.type.displayName).",
        at: expression.span)
    }
    var result = expression
    for _ in 0..<depth {
      result = TypedExpression(
        kind: .optionalInjection(result),
        type: .optional(result.type),
        span: expression.span
      )
    }
    return result
  }

  /// Literal and leading-dot expressions need the innermost contextual value type in order to
  /// choose their own type before optional promotion is represented explicitly.
  func optionalInjectionSourceType(for expected: SemanticType?) -> SemanticType? {
    guard var result = expected else { return nil }
    while case .optional(let wrapped) = result { result = wrapped }
    return result
  }

  private func optionalInjectionDepth(
    from actual: SemanticType,
    to expected: SemanticType
  ) -> Int? {
    if actual == expected { return 0 }
    guard case .optional(let wrapped) = expected,
      let innerDepth = optionalInjectionDepth(from: actual, to: wrapped)
    else { return nil }
    return innerDepth + 1
  }

  func isSignedInteger(_ type: SemanticType) -> Bool {
    if case .boundedInteger(_, let signed) = type { return signed }
    return false
  }

  /// Widths outside 1...64 are rejected outright, and the 64- and 63-bit cases short-circuit
  /// because computing their bound would overflow Int64 itself.
  func integerIsRepresentable(_ value: Int64, in type: SemanticType) -> Bool {
    guard case .boundedInteger(let bits, let signed) = type, bits > 0, bits <= 64 else {
      return false
    }
    if signed {
      guard bits < 64 else { return true }
      let limit = Int64(1) << Int64(bits - 1)
      return value >= -limit && value < limit
    }
    guard value >= 0 else { return false }
    guard bits < 63 else { return true }
    return value <= (Int64(1) << Int64(bits)) - 1
  }
}
