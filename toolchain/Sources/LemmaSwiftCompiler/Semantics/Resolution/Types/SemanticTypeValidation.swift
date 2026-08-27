// Validation over already resolved semantic types. Keeping these rules beside, but separate from,
// raw type-reference resolution makes expression checking reusable without enlarging the public
// surface of SemanticTypeResolver.

extension SemanticTypeResolver {
  /// The no-expectation case succeeds silently: an expression resolved without a type
  /// context is free to be whatever it is.
  func requireExpected(
    _ actual: SemanticType,
    expected: SemanticType?,
    span: SourceSpan
  ) -> Bool {
    guard let expected else { return true }
    return requireType(actual, equals: expected, span: span)
  }

  func requireType(
    _ actual: SemanticType,
    equals expected: SemanticType,
    span: SourceSpan
  ) -> Bool {
    guard actual == expected else {
      sink.diagnostic(
        code: "semantic.type.mismatch",
        message: "Expected \(expected.displayName), found \(actual.displayName).",
        span: span
      )
      return false
    }
    return true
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
