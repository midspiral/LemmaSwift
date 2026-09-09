// Swift fixed-width integer bounds are static properties. They lower directly to typed literals,
// but only after SourceKit confirms that the receiver is the standard-library type.

extension ExpressionResolver {
  func isStandardIntegerMetatype(
    _ name: String, span: SourceSpan, context: ExpressionContext
  ) -> Bool {
    if bindings.specifications.contains(span) {
      guard ["Int", "Swift.Int", "UInt8", "Swift.UInt8"].contains(name) else { return false }
      return bindings.specificationDeclaration(
        named: name, from: context.callableSymbolID, typeOnly: true, at: span) == nil
    }
    guard
      case .external(let reference) = bindings.lookup(
        at: span, purpose: .type, writtenName: name)
    else { return false }
    return ["s:Si", "s:s5UInt8V"].contains(reference.usr)
  }

  func emptinessComparison(of base: TypedExpression, span: SourceSpan) -> TypedExpression {
    TypedExpression(
      kind: .binary(
        operator: .equal,
        left: TypedExpression(kind: .sequenceCount(base), type: .swiftInt, span: span),
        right: TypedExpression(kind: .integerLiteral(0), type: .swiftInt, span: span),
        requiresOverflowCheck: false,
        requiresNonZeroCheck: false
      ),
      type: .boolean,
      span: span
    )
  }

  static func integerBound(typeName: String, member: String) -> (
    value: Int64, type: SemanticType
  )? {
    switch (typeName, member) {
    case ("Int", "min"): (Int64.min, .swiftInt)
    case ("Int", "max"): (Int64.max, .swiftInt)
    case ("UInt8", "min"): (0, .swiftUInt8)
    case ("UInt8", "max"): (Int64(UInt8.max), .swiftUInt8)
    default: nil
    }
  }
}
