// Resolves one enum-case pattern independently from the arm body. It keeps lookup and shape
// checks in semantic order, then delegates associated-value bindings to their focused resolver.

struct SwitchPatternContext {
  let subjectSymbolID: String
  let nominal: NominalType
  let declaredNames: Set<String>
  let patternCount: Int
  let armSpan: SourceSpan
  let genericParameters: Set<String>
  let callableSymbolID: String
}

struct SwitchPatternState {
  var covered: Set<String>
  var bindingNames: Set<String> = []
  var reportedGroupedAssociatedPattern = false
}

struct ResolvedSwitchPattern {
  let constructorQualifiedName: String
  let bindings: [TypedCaseBinding]
}

struct SwitchPatternResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver

  func resolve(
    _ pattern: ParsedCasePattern,
    context: SwitchPatternContext,
    state: inout SwitchPatternState
  ) -> ResolvedSwitchPattern? {
    guard qualifierIsValid(pattern, context: context) else { return nil }
    guard let enumCase = lookupCase(pattern, context: context) else { return nil }
    guard patternShapeIsValid(pattern, enumCase: enumCase, context: context, state: &state)
    else { return nil }
    guard state.covered.insert(pattern.caseName).inserted else {
      reportDuplicateCase(pattern)
      return nil
    }
    let parsedBindings = pattern.bindings ?? []
    guard parsedBindings.count == enumCase.parameters.count else {
      reportArityMismatch(
        pattern,
        expected: enumCase.parameters.count,
        actual: parsedBindings.count
      )
      return nil
    }
    guard
      let bindings = SwitchPatternBindingResolver(sink: sink).resolve(
        parsedBindings,
        parameters: enumCase.parameters,
        bindingNames: &state.bindingNames
      )
    else { return nil }
    return ResolvedSwitchPattern(
      constructorQualifiedName: enumCase.qualifiedName,
      bindings: bindings
    )
  }

  private func qualifierIsValid(
    _ pattern: ParsedCasePattern,
    context: SwitchPatternContext
  ) -> Bool {
    guard let typeName = pattern.typeName else { return true }
    if let root = DottedName.root(of: typeName), context.genericParameters.contains(root) {
      sink.diagnostic(
        code: "semantic.generics.metatype-unsupported",
        message:
          "Generic parameter '\(root)' cannot be used as a constructor, enum type, or static "
          + "member in the current verification subset.",
        span: pattern.span
      )
      return false
    }
    guard
      let patternType = types.resolveNominal(
        named: typeName, from: context.callableSymbolID, span: pattern.span),
      patternType.symbolID == context.subjectSymbolID
    else {
      sink.diagnostic(
        code: "semantic.switch.wrong-enum",
        message:
          "Qualified case '\(typeName).\(pattern.caseName)' does not belong to "
          + "'\(context.nominal.qualifiedName)'.",
        span: pattern.span
      )
      return false
    }
    return true
  }

  private func lookupCase(
    _ pattern: ParsedCasePattern,
    context: SwitchPatternContext
  ) -> TypedEnumCase? {
    guard
      context.declaredNames.contains(pattern.caseName),
      let enumCase = types.nominals.enumCase(pattern.caseName, of: context.subjectSymbolID)
    else {
      sink.diagnostic(
        code: "semantic.switch.unknown-case",
        message:
          "Enum '\(context.nominal.qualifiedName)' has no case named '\(pattern.caseName)'.",
        span: pattern.span
      )
      return nil
    }
    return enumCase
  }

  private func patternShapeIsValid(
    _ pattern: ParsedCasePattern,
    enumCase: TypedEnumCase,
    context: SwitchPatternContext,
    state: inout SwitchPatternState
  ) -> Bool {
    if context.patternCount > 1, !enumCase.parameters.isEmpty {
      if !state.reportedGroupedAssociatedPattern {
        sink.diagnostic(
          code: "semantic.switch.grouped-associated-pattern",
          message:
            "Grouped cases with associated-value bindings are outside the current verification "
            + "subset.",
          span: context.armSpan
        )
        state.reportedGroupedAssociatedPattern = true
      }
      return false
    }
    guard pattern.bindings == nil || !enumCase.parameters.isEmpty else {
      sink.diagnostic(
        code: "semantic.switch.unexpected-associated-pattern",
        message:
          "Payload-free enum case '.\(pattern.caseName)' must not have an associated-value "
          + "pattern.",
        span: pattern.span
      )
      return false
    }
    return true
  }

  private func reportDuplicateCase(_ pattern: ParsedCasePattern) {
    sink.diagnostic(
      code: "semantic.switch.duplicate-case",
      message: "Enum case '.\(pattern.caseName)' appears more than once in this switch.",
      span: pattern.span
    )
  }

  private func reportArityMismatch(
    _ pattern: ParsedCasePattern,
    expected: Int,
    actual: Int
  ) {
    sink.diagnostic(
      code: "semantic.switch.associated-arity",
      message:
        "Enum case '.\(pattern.caseName)' carries \(expected) associated value(s), but the "
        + "pattern has \(actual).",
      span: pattern.span
    )
  }
}
