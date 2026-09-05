// Completes enum case declarations by validating and resolving their associated-value types.
// The enclosing enum resolver remains responsible for enum admission and raw-value semantics.

struct EnumCaseDeclarationResolver {
  private let sink: DiagnosticSink
  private let types: SemanticTypeResolver

  init(sink: DiagnosticSink, types: SemanticTypeResolver) {
    self.sink = sink
    self.types = types
  }

  func resolve(
    _ cases: [RawDeclaration],
    for enumeration: RawDeclaration,
    rawValuesByCaseSymbolID: [String: TypedRawValue]
  ) -> [TypedEnumCase]? {
    var typedCases: [TypedEnumCase] = []
    var casesAreComplete = true

    for enumCase in cases {
      let rawParameters = enumCase.callableSignature?.parameters ?? []
      guard
        let parameters = resolveParameters(
          rawParameters,
          enclosingEnumSymbolID: enumeration.symbolID,
          declarationSymbolID: enumCase.symbolID
        )
      else {
        casesAreComplete = false
        continue
      }
      typedCases.append(
        TypedEnumCase(
          qualifiedName: enumCase.qualifiedName,
          parameters: parameters,
          rawValue: rawValuesByCaseSymbolID[enumCase.symbolID],
          span: enumCase.span
        )
      )
    }

    guard casesAreComplete, typedCases.count == cases.count else { return nil }
    return typedCases
  }

  private func resolveParameters(
    _ rawParameters: [RawParameter],
    enclosingEnumSymbolID: String,
    declarationSymbolID: String
  ) -> [TypedParameter]? {
    var parameters: [TypedParameter] = []
    var parametersAreComplete = true

    for parameter in rawParameters {
      guard supports(parameter) else {
        parametersAreComplete = false
        continue
      }
      guard
        let type = types.resolveType(
          parameter.type, span: parameter.span, from: declarationSymbolID)
      else {
        parametersAreComplete = false
        continue
      }
      guard type != .void else {
        sink.diagnostic(
          code: "semantic.enum.void-associated-value",
          message: "Void enum associated values are outside the current verification subset.",
          span: parameter.span
        )
        parametersAreComplete = false
        continue
      }
      guard !containsNominal(enclosingEnumSymbolID, in: type) else {
        sink.diagnostic(
          code: "semantic.enum.recursive-associated-value",
          message: "Recursive enum associated values require 'indirect', which is not supported.",
          span: parameter.span
        )
        parametersAreComplete = false
        continue
      }
      parameters.append(
        TypedParameter(
          externalName: parameter.externalName,
          localName: parameter.localName,
          type: type,
          span: parameter.span
        )
      )
    }

    guard parametersAreComplete, parameters.count == rawParameters.count else { return nil }
    return parameters
  }

  private func supports(_ parameter: RawParameter) -> Bool {
    guard !parameter.isInOut, !parameter.isVariadic, !parameter.hasDefaultValue else {
      sink.diagnostic(
        code: "semantic.enum.associated-parameter",
        message:
          "Inout, variadic, and defaulted enum associated values are outside the "
          + "current verification subset.",
        span: parameter.span
      )
      return false
    }
    return true
  }

  private func containsNominal(_ symbolID: String, in type: SemanticType) -> Bool {
    switch type {
    case .nominal(let candidate): candidate == symbolID
    case .optional(let wrapped), .sequence(let wrapped), .set(let wrapped):
      containsNominal(symbolID, in: wrapped)
    case .dictionary(let key, let value):
      containsNominal(symbolID, in: key) || containsNominal(symbolID, in: value)
    case .void, .boolean, .boundedInteger, .genericParameter, .string, .character:
      false
    }
  }
}
