// Resolves one switch arm's patterns, then introduces their bindings in an isolated body scope.

extension StatementResolver {
  func resolveSwitchArm(
    _ item: ParsedCase,
    subjectSymbolID: String,
    nominal: NominalType,
    declaredNames: Set<String>,
    covered: inout Set<String>,
    context: ExpressionContext
  ) -> TypedMatchArm? {
    var constructors: [String] = []
    var resolvedBindings: [TypedCaseBinding] = []
    var armIsValid = true
    var patternState = SwitchPatternState(covered: covered)
    let patternContext = SwitchPatternContext(
      subjectSymbolID: subjectSymbolID,
      nominal: nominal,
      declaredNames: declaredNames,
      patternCount: item.patterns.count,
      armSpan: item.span,
      genericParameters: context.genericParameters,
      callableSymbolID: context.callableSymbolID
    )
    let patternResolver = SwitchPatternResolver(sink: sink, types: types)

    for pattern in item.patterns {
      guard
        let resolved = patternResolver.resolve(
          pattern,
          context: patternContext,
          state: &patternState
        )
      else {
        armIsValid = false
        continue
      }
      constructors.append(resolved.constructorQualifiedName)
      resolvedBindings += resolved.bindings
    }
    covered = patternState.covered

    var armContext = context
    for binding in resolvedBindings {
      guard let name = binding.name else { continue }
      armContext.bindings[name] = LocalBinding(
        type: binding.type,
        isMutable: false,
        span: item.span
      )
    }
    let body = resolveStatements(item.body, context: &armContext)
    guard armIsValid, !constructors.isEmpty else { return nil }
    return TypedMatchArm(
      constructorQualifiedNames: constructors,
      bindings: resolvedBindings,
      body: body,
      span: item.span
    )
  }
}
