// Plain dotted names have two consumers: qualified declaration lookup and lexical-root
// classification. The latter must run first so a value or generic parameter cannot be re-read as
// an unrelated module metatype.

extension ExpressionResolver {
  func declarationLookup(
    for expression: ParsedExpression,
    purpose: CompilerReferencePurpose,
    context: ExpressionContext
  ) -> CompilerNameLookup {
    if names.specifications.contains(expression.span), let writtenName = Self.dottedName(of: expression) {
      let typeOnly: Bool = {
        if case .type = purpose { return true }
        return false
      }()
      return names.specificationDeclaration(
        named: writtenName,
        from: context.callableSymbolID,
        typeOnly: typeOnly,
        at: expression.span
      ).map(CompilerNameLookup.declaration) ?? .missing
    }
    return names.lookup(at: expression.span, purpose: purpose)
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
