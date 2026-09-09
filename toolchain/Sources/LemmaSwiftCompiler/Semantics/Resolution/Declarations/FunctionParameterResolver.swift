struct FunctionParameterResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver

  func resolve(
    _ parameters: [RawParameter],
    refinements: [String: RawTypeRefinement],
    genericParameters: Set<String>,
    declarationSymbolID: String
  ) -> ResolvedParameterList {
    var result = ResolvedParameterList()
    var names: Set<String> = []
    for parameter in parameters {
      if rejectReservedName(parameter.localName, span: parameter.span) {
        result.isComplete = false
        continue
      }
      guard names.insert(parameter.localName).inserted else {
        _ = sink.fail(
          "semantic.parameter.duplicate-name",
          "Parameter '\(parameter.localName)' appears more than once.", at: parameter.span)
        result.isComplete = false
        continue
      }
      guard
        let type = types.resolveType(
          parameter.type,
          span: parameter.span,
          genericParameters: genericParameters,
          from: declarationSymbolID
        )
      else {
        result.isComplete = false
        continue
      }
      result.resolved.append(
        TypedParameter(
          externalName: parameter.externalName,
          localName: parameter.localName,
          type: type,
          integerType: refinements[parameter.localName]?.type,
          span: parameter.span
        )
      )
    }
    return result
  }

  private func rejectReservedName(_ name: String, span: SourceSpan) -> Bool {
    guard ReservedNames.isReserved(name) else { return false }
    _ = sink.fail("semantic.name.reserved", ReservedNames.message(for: name), at: span)
    return true
  }
}

struct ResolvedParameterList {
  var resolved: [TypedParameter] = []
  var isComplete = true
}
