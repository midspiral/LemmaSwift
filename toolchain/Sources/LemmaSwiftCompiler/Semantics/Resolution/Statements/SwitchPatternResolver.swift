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
    _ pattern: ParsedCasePattern, context: SwitchPatternContext,
    state: inout SwitchPatternState
  ) -> ResolvedSwitchPattern? {
    guard validQualifier(pattern, context),
      let enumCase = lookup(pattern, context),
      validShape(pattern, enumCase, context, state: &state) else { return nil }
    guard state.covered.insert(pattern.caseName).inserted else {
      return sink.reject(
        code: "semantic.switch.duplicate-case",
        message: "Enum case '.\(pattern.caseName)' appears more than once in this switch.",
        span: pattern.span)
    }
    let parsed = pattern.bindings ?? []
    guard parsed.count == enumCase.parameters.count else {
      return sink.reject(
        code: "semantic.switch.associated-arity",
        message: "Enum case '.\(pattern.caseName)' carries \(enumCase.parameters.count) associated "
          + "value(s), but the pattern has \(parsed.count).", span: pattern.span)
    }
    guard let bindings = SwitchPatternBindingResolver(sink: sink).resolve(
      parsed, parameters: enumCase.parameters, bindingNames: &state.bindingNames)
    else { return nil }
    return ResolvedSwitchPattern(
      constructorQualifiedName: enumCase.qualifiedName, bindings: bindings)
  }

  private func validQualifier(
    _ pattern: ParsedCasePattern, _ context: SwitchPatternContext
  ) -> Bool {
    guard let typeName = pattern.typeName else { return true }
    if let root = DottedName.root(of: typeName), context.genericParameters.contains(root) {
      return sink.fail(
        code: "semantic.generics.metatype-unsupported",
        message: "Generic parameter '\(root)' cannot be used as a constructor, enum type, or "
          + "static member in the current verification subset.", span: pattern.span)
    }
    guard let type = types.resolveNominal(
      named: typeName, from: context.callableSymbolID, span: pattern.span),
      type.symbolID == context.subjectSymbolID else {
      return sink.fail(
        code: "semantic.switch.wrong-enum",
        message: "Qualified case '\(typeName).\(pattern.caseName)' does not belong to "
          + "'\(context.nominal.qualifiedName)'.", span: pattern.span)
    }
    return true
  }

  private func lookup(
    _ pattern: ParsedCasePattern, _ context: SwitchPatternContext
  ) -> TypedEnumCase? {
    guard context.declaredNames.contains(pattern.caseName),
      let enumCase = types.nominals.enumCase(pattern.caseName, of: context.subjectSymbolID)
    else {
      return sink.reject(
        code: "semantic.switch.unknown-case",
        message: "Enum '\(context.nominal.qualifiedName)' has no case named "
          + "'\(pattern.caseName)'.", span: pattern.span)
    }
    return enumCase
  }

  private func validShape(
    _ pattern: ParsedCasePattern, _ enumCase: TypedEnumCase, _ context: SwitchPatternContext,
    state: inout SwitchPatternState
  ) -> Bool {
    if context.patternCount > 1, !enumCase.parameters.isEmpty {
      if !state.reportedGroupedAssociatedPattern {
        sink.diagnostic(
          code: "semantic.switch.grouped-associated-pattern",
          message: "Grouped cases with associated-value bindings are outside the current "
            + "verification subset.", span: context.armSpan)
        state.reportedGroupedAssociatedPattern = true
      }
      return false
    }
    guard pattern.bindings == nil || !enumCase.parameters.isEmpty else {
      return sink.fail(
        code: "semantic.switch.unexpected-associated-pattern",
        message: "Payload-free enum case '.\(pattern.caseName)' must not have an associated-value "
          + "pattern.", span: pattern.span)
    }
    return true
  }
}
