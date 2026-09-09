extension ExpressionResolver {
  /// Source syntax uses SourceKit; only `//@` syntax uses lexical specification lookup.
  func declarationBinding(
    for expression: ParsedExpression, purpose: CompilerBindingPurpose, context: ExpressionContext
  ) -> CompilerBindingLookup {
    guard bindings.specifications.contains(expression.span),
      let name = Self.dottedName(of: expression)
    else { return bindings.lookup(at: expression.span, purpose: purpose) }
    let typeOnly: Bool = { if case .type = purpose { true } else { false } }()
    return bindings.specificationDeclaration(
      named: name, from: context.callableSymbolID, typeOnly: typeOnly, at: expression.span
    ).map(CompilerBindingLookup.declaration) ?? .missing
  }

  static func dottedName(of expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, let member, _): dottedName(of: base).map { "\($0).\(member)" }
    default: nil
    }
  }

  static func dottedRoot(of expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, _, _): dottedRoot(of: base)
    default: nil
    }
  }

  func rejectGenericMetatypeReference(
    _ expression: ParsedExpression, span: SourceSpan, context: ExpressionContext
  ) -> Bool {
    guard let root = Self.dottedRoot(of: expression),
      context.genericParameters.contains(root), context.bindings[root] == nil
    else { return false }
    sink.diagnostic(
      code: "semantic.generics.metatype-unsupported",
      message: "Generic parameter '\(root)' cannot be used as a constructor, enum type, or "
        + "static member in the current verification subset.", span: span)
    return true
  }

  func isStandardIntegerMetatype(
    _ name: String, span: SourceSpan, context: ExpressionContext
  ) -> Bool {
    if bindings.specifications.contains(span) {
      return ["Int", "Swift.Int", "UInt8", "Swift.UInt8"].contains(name)
        && bindings.specificationDeclaration(
          named: name, from: context.callableSymbolID, typeOnly: true, at: span) == nil
    }
    guard case .external(let reference) = bindings.lookup(
      at: span, purpose: .type, writtenName: name) else { return false }
    return ["s:Si", "s:s5UInt8V"].contains(reference.usr)
  }

  func emptinessComparison(of base: TypedExpression, span: SourceSpan) -> TypedExpression {
    let count = TypedExpression(kind: .sequenceCount(base), type: .swiftInt, span: span)
    let zero = TypedExpression(kind: .integerLiteral(0), type: .swiftInt, span: span)
    return TypedExpression(
      kind: .binary(
        operator: .equal, left: count, right: zero,
        requiresOverflowCheck: false, requiresNonZeroCheck: false),
      type: .boolean, span: span)
  }

  static func integerBound(
    typeName: String, member: String
  ) -> (value: Int64, type: SemanticType)? {
    switch (typeName, member) {
    case ("Int", "min"): (Int64.min, .swiftInt)
    case ("Int", "max"): (Int64.max, .swiftInt)
    case ("UInt8", "min"): (0, .swiftUInt8)
    case ("UInt8", "max"): (Int64(UInt8.max), .swiftUInt8)
    default: nil
    }
  }

  func resolveCompilerSelectedCall(
    named name: String, target: RawDeclaration?, arguments: [ParsedArgument],
    calleeSpan: SourceSpan, span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let target else {
      return sink.reject(
        code: "semantic.call.unknown",
        message: "'\(name)' is not a verified function in this compilation.", span: span)
    }
    guard case .found(let callable) = callables.lookup(target.symbolID) else {
      return sink.reject(
        code: "semantic.call.unverified-lexical-target",
        message: "'\(name)' resolves to '\(target.qualifiedName)', which is not an admitted "
          + "verified or trusted callable.", span: span)
    }
    return applyCallable(
      callable, receiver: nil, arguments: arguments, calleeSpan: calleeSpan,
      span: span, expected: expected, context: &context)
  }
}
