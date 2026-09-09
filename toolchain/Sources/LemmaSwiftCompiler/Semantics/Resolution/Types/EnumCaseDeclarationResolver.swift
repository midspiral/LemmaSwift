struct EnumCaseDeclarationResolver {
  private let sink: DiagnosticSink
  private let types: SemanticTypeResolver

  init(sink: DiagnosticSink, types: SemanticTypeResolver) {
    self.sink = sink
    self.types = types
  }

  func resolve(
    _ cases: [RawDeclaration], for enumeration: RawDeclaration, rawValuesByCaseSymbolID: [String: TypedRawValue]
  ) -> [TypedEnumCase]? {
    var result: [TypedEnumCase] = []
    var complete = true
    for enumCase in cases {
      guard
        let parameters = resolveParameters(
          enumCase.callableSignature?.parameters ?? [], enclosing: enumeration.symbolID, from: enumCase.symbolID)
      else {
        complete = false
        continue
      }
      result.append(
        TypedEnumCase(
          qualifiedName: enumCase.qualifiedName, parameters: parameters,
          rawValue: rawValuesByCaseSymbolID[enumCase.symbolID], span: enumCase.span))
    }
    return complete && result.count == cases.count ? result : nil
  }

  private func resolveParameters(_ raw: [RawParameter], enclosing symbolID: String, from declarationID: String)
    -> [TypedParameter]?
  {
    var result: [TypedParameter] = []
    var complete = true
    for parameter in raw {
      guard supports(parameter) else {
        complete = false
        continue
      }
      guard let type = types.resolveType(parameter.type, span: parameter.span, from: declarationID) else {
        complete = false
        continue
      }
      if type == .void {
        sink.diagnostic(
          code: "semantic.enum.void-associated-value",
          message: "Void enum associated values are outside the current verification subset.", span: parameter.span)
        complete = false
      } else if contains(symbolID, in: type) {
        sink.diagnostic(
          code: "semantic.enum.recursive-associated-value",
          message: "Recursive enum associated values require 'indirect', which is not supported.", span: parameter.span)
        complete = false
      } else {
        result.append(
          TypedParameter(
            externalName: parameter.externalName, localName: parameter.localName, type: type, span: parameter.span))
      }
    }
    return complete && result.count == raw.count ? result : nil
  }

  private func supports(_ parameter: RawParameter) -> Bool {
    guard !parameter.isInOut, !parameter.isVariadic, !parameter.hasDefaultValue else {
      return sink.fail(
        code: "semantic.enum.associated-parameter",
        message: "Inout, variadic, and defaulted enum associated values are outside the current "
          + "verification subset.", span: parameter.span)
    }
    return true
  }

  private func contains(_ symbolID: String, in type: SemanticType) -> Bool {
    switch type {
    case .nominal(let candidate): candidate == symbolID
    case .optional(let value), .sequence(let value), .set(let value): contains(symbolID, in: value)
    case .dictionary(let key, let value): contains(symbolID, in: key) || contains(symbolID, in: value)
    default: false
    }
  }
}
