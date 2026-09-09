// Routes Swift expressions to compiler bindings and `//@` expressions to the specification
// resolver. Lexical-root classification remains verifier policy for local values and unsupported
// generic metatype operations; it is not a replacement for Swift declaration lookup.

extension ExpressionResolver {
  func declarationBinding(
    for expression: ParsedExpression,
    purpose: CompilerBindingPurpose,
    context: ExpressionContext
  ) -> CompilerBindingLookup {
    if bindings.specifications.contains(expression.span),
      let writtenName = Self.dottedName(of: expression)
    {
      let typeOnly: Bool = {
        if case .type = purpose { return true }
        return false
      }()
      return bindings.specificationDeclaration(
        named: writtenName,
        from: context.callableSymbolID,
        typeOnly: typeOnly,
        at: expression.span
      ).map(CompilerBindingLookup.declaration) ?? .missing
    }
    return bindings.lookup(at: expression.span, purpose: purpose)
  }

  /// `WordRules.attemptNumber` from nested member access; nil for anything that is not a plain
  /// dotted name, such as calling the result of another expression.
  static func dottedName(of expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, let member, _): dottedName(of: base).map { "\($0).\(member)" }
    default: nil
    }
  }

  /// The lexical root of a plain dotted expression. Generic names live only at that root: a
  /// module-qualified `Core.Element.make` is not shadowed by a local `Element`, while
  /// `Element.Nested.make` is.
  static func dottedRoot(of expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, _, _): dottedRoot(of: base)
    default: nil
    }
  }

  /// Reports a generic metatype use and returns true when lookup must stop. This one gate is
  /// shared by call and member resolution so constructors, enum cases, static functions, and
  /// static properties cannot diverge on shadowing behavior.
  func rejectGenericMetatypeReference(
    _ expression: ParsedExpression,
    span: SourceSpan,
    context: ExpressionContext
  ) -> Bool {
    guard let root = Self.dottedRoot(of: expression),
      context.genericParameters.contains(root),
      context.bindings[root] == nil
    else { return false }
    sink.diagnostic(
      code: "semantic.generics.metatype-unsupported",
      message:
        "Generic parameter '\(root)' cannot be used as a constructor, enum type, or static "
        + "member in the current verification subset.",
      span: span
    )
    return true
  }
}

extension ExpressionResolver {
  /// SourceKit must confirm that a fixed-width bound uses the standard-library metatype.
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
        requiresNonZeroCheck: false),
      type: .boolean,
      span: span)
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

extension ExpressionResolver {
  /// Admits only the compiler-selected declaration that semantic predeclaration accepted.
  func resolveCompilerSelectedCall(
    named name: String,
    target: RawDeclaration?,
    arguments: [ParsedArgument],
    calleeSpan: SourceSpan,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let target else {
      sink.diagnostic(
        code: "semantic.call.unknown",
        message: "'\(name)' is not a verified function in this compilation.", span: span)
      return nil
    }
    let callable: Callable
    switch callables.lookup(target.symbolID) {
    case .found(let match): callable = match
    case .unavailable:
      sink.diagnostic(
        code: "semantic.call.unverified-lexical-target",
        message:
          "'\(name)' resolves to '\(target.qualifiedName)', which is not an admitted verified "
          + "or trusted callable.",
        span: span)
      return nil
    }
    return applyCallable(
      callable, receiver: nil, arguments: arguments,
      calleeSpan: calleeSpan,
      span: span, expected: expected, context: &context)
  }
}
