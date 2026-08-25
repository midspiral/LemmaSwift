// Types a function's parameters as a unit. Keeping this separate from signature orchestration
// makes the all-errors-in-one-pass policy reusable without obscuring declaration ordering.

struct FunctionParameterResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver

  /// Every parameter is visited even after one fails, so a declaration with several bad
  /// parameters reports all of them in one run.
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
        sink.diagnostic(
          code: "semantic.parameter.duplicate-name",
          message: "Parameter '\(parameter.localName)' appears more than once.",
          span: parameter.span
        )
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

  /// Rejects a parameter whose name the emitter would collide with. Checked here rather than at
  /// emission because the useful message names the Swift parameter, not the generated one.
  private func rejectReservedName(_ name: String, span: SourceSpan) -> Bool {
    guard ReservedNames.isReserved(name) else { return false }
    sink.diagnostic(
      code: "semantic.name.reserved", message: ReservedNames.message(for: name), span: span)
    return true
  }
}

/// The outcome of typing a parameter list. `resolved` deliberately omits the parameters that
/// failed, so `isComplete` — not the count — says whether a signature can be built.
struct ResolvedParameterList {
  var resolved: [TypedParameter] = []
  var isComplete = true
}
