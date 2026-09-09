extension ExpressionResolver {
  func resolveNominalConstruction(
    _ nominal: NominalType, selectedTarget: RawDeclaration, arguments: [ParsedArgument],
    span: SourceSpan, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    if nominal.rawType != nil {
      return resolveRawEnumInitializer(
        nominal, arguments: arguments, span: span, expected: expected, context: &context)
    }
    return resolveMemberwiseConstructor(
      nominal, selectedTarget: selectedTarget, arguments: arguments, span: span,
      expected: expected, context: &context)
  }

  private func resolveRawEnumInitializer(
    _ nominal: NominalType, arguments: [ParsedArgument], span: SourceSpan,
    expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard nominal.isEnumeration, let rawType = nominal.rawType else { return nil }
    guard arguments.count == 1 else {
      return sink.reject(
        code: "semantic.enum.raw-initializer-arity",
        message: "'\(nominal.qualifiedName)(rawValue:)' takes exactly one argument.", span: span)
    }
    let argument = arguments[0]
    guard CallableArgumentLabels.matches(
      argument.label, expected: "rawValue", inContract: context.inContract)
    else {
      return sink.reject(
        code: "semantic.enum.raw-initializer-label",
        message: CallableArgumentLabels.mismatch(expected: "rawValue", found: argument.label),
        span: argument.value.span)
    }
    guard let rawValue = resolveExpression(argument.value, expected: rawType, context: &context)
    else { return nil }
    guard nominal.rawValueCases.count == nominal.enumCases.count else {
      return sink.reject(
        code: "semantic.enum.incomplete-raw-mapping",
        message: "Enum '\(nominal.qualifiedName)' does not have a complete raw-value mapping.",
        span: span)
    }
    let result = SemanticType.optional(.nominal(symbolID: nominal.symbolID))
    guard types.requireExpected(result, expected: expected, span: span) else { return nil }
    return TypedExpression(
      kind: .rawEnumInitialization(rawValue: rawValue, cases: nominal.rawValueCases),
      type: result, span: span)
  }

  private func resolveMemberwiseConstructor(
    _ nominal: NominalType, selectedTarget: RawDeclaration, arguments: [ParsedArgument],
    span: SourceSpan, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard !nominal.isEnumeration else {
      return sink.reject(
        code: "semantic.enum.invalid-construction",
        message: "Construct enum '\(nominal.qualifiedName)' with one of its cases.", span: span)
    }
    guard nominal.isComplete else {
      return sink.reject(
        code: "semantic.constructor.incomplete-type",
        message: "'\(nominal.qualifiedName)' does not have a fully representable stored-property shape.",
        span: span)
    }
    let structural = bindings.specifications.contains(span)
      ? nominal.permitsStructuralConstruction
      : compilerSelectedInitializerIsStructural(selectedTarget, nominal: nominal)
    guard structural else {
      return sink.reject(
        code: "semantic.constructor.custom-initializer",
        message: "Swift initializer dispatch for '\(nominal.qualifiedName)' is not guaranteed to "
          + "be plain memberwise assignment; only structurally unambiguous construction has "
          + "verified semantics.", span: span)
    }
    guard arguments.count == nominal.fields.count else {
      return sink.reject(
        code: "semantic.constructor.arity",
        message: "Structural construction of '\(nominal.qualifiedName)' takes "
          + "\(nominal.fields.count) argument(s), not \(arguments.count).", span: span)
    }
    var values: [TypedExpression] = []
    for (field, argument) in zip(nominal.fields, arguments) {
      guard CallableArgumentLabels.matches(
        argument.label, expected: field.localName, inContract: context.inContract)
      else {
        return sink.reject(
          code: "semantic.constructor.argument-label",
          message: CallableArgumentLabels.mismatch(
            expected: field.localName, found: argument.label), span: argument.value.span)
      }
      guard let value = resolveExpression(argument.value, expected: field.type, context: &context)
      else { return nil }
      values.append(value)
    }
    let result = SemanticType.nominal(symbolID: nominal.symbolID)
    guard types.requireExpected(result, expected: expected, span: span) else { return nil }
    return TypedExpression(
      kind: .enumCase(
        datatypeSymbolID: nominal.symbolID,
        constructorQualifiedName: nominal.qualifiedName,
        arguments: values),
      type: result, span: span)
  }

  private func compilerSelectedInitializerIsStructural(
    _ target: RawDeclaration, nominal: NominalType
  ) -> Bool {
    if target.symbolID == nominal.symbolID { return true }
    guard target.kind == .initializer,
      let structure = bindings.nominalDeclaration(owning: target),
      structure.symbolID == nominal.symbolID else { return false }
    let fields = nominal.fields.map {
      StructuralConstructionAnalyzer.Field(name: $0.localName, type: $0.type)
    }
    return StructuralConstructionAnalyzer(
      structure: structure, fields: fields, declarations: [], types: types)
      .isExactlyMemberwise(target)
  }
}
