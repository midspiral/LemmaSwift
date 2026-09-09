struct EnumDeclarationResolver {
  private let sink: DiagnosticSink
  private let caseDeclarations: EnumCaseDeclarationResolver
  private let rawEnums: RawEnumResolver
  private let bindings: CompilerBindingIndex

  init(sink: DiagnosticSink, types: SemanticTypeResolver) {
    self.sink = sink
    self.caseDeclarations = EnumCaseDeclarationResolver(sink: sink, types: types)
    self.rawEnums = RawEnumResolver(
      sink: sink, bindings: types.bindings, textProfile: types.textProfile)
    self.bindings = types.bindings
  }

  func resolve(in declarations: [RawDeclaration], witnesses: [RawDeclaration]) -> [NominalType] {
    let enumerations = declarations.filter { $0.kind == .enumeration }
    var result: [NominalType] = []

    for enumeration in enumerations {
      guard !enumeration.modifiers.contains("indirect") else {
        _ = sink.fail(
          "semantic.enum.indirect", "Indirect enums are outside the current verification subset.",
          at: enumeration.span)
        continue
      }
      guard enumeration.nominalSignature?.genericParameters.isEmpty ?? true else {
        _ = sink.fail(
          "semantic.enum.generic", "Generic enums are outside the current verification subset.",
          at: enumeration.span)
        continue
      }
      let cases = declarations.filter {
        $0.kind == .enumCase && $0.parentSymbolID == enumeration.symbolID
      }.sorted { $0.span.start.utf8Offset < $1.span.start.utf8Offset }
      guard !cases.isEmpty else {
        _ = sink.fail(
          "semantic.enum.empty", "An enum in the verification subset must declare at least one case.",
          at: enumeration.span)
        continue
      }
      guard let rawInheritance = rawEnums.resolveInheritance(of: enumeration) else { continue }
      let issues = cases.flatMap(\.eligibilityIssues)
      if !issues.isEmpty {
        for issue in issues {
          sink.diagnostic(
            code: issue.code.replacingOccurrences(of: "eligibility.", with: "semantic."),
            message: issue.message,
            span: issue.span ?? enumeration.span
          )
        }
        continue
      }
      guard let rawEnum = rawEnums.resolveCases(cases, inheritance: rawInheritance) else {
        continue
      }
      guard
        let typedCases = caseDeclarations.resolve(
          cases,
          for: enumeration,
          rawValuesByCaseSymbolID: rawEnum.valuesByCaseSymbolID
        )
      else { continue }

      result.append(
        NominalType(
          symbolID: enumeration.symbolID,
          qualifiedName: enumeration.qualifiedName,
          fields: [],
          enumCases: typedCases,
          rawType: rawEnum.type,
          span: enumeration.span,
          isComplete: true,
          permitsStructuralConstruction: false,
          customEqualityReason: CustomWitnesses(declarations: witnesses, bindings: bindings)
            .equalityIssue(for: enumeration)
        )
      )
    }
    return result
  }
}
