// Completes reachable enum stubs as finite constructor sets, including integer raw-value maps.
// Unsupported enum forms fail closed here before any callable can observe an incomplete datatype.

struct EnumDeclarationResolver {
  private let sink: DiagnosticSink
  private let caseDeclarations: EnumCaseDeclarationResolver
  private let rawEnums: RawEnumResolver
  private let namespace: RawDeclarationNamespace

  init(sink: DiagnosticSink, types: SemanticTypeResolver) {
    self.sink = sink
    self.caseDeclarations = EnumCaseDeclarationResolver(sink: sink, types: types)
    self.rawEnums = RawEnumResolver(
      sink: sink, namespace: types.namespace, textProfile: types.textProfile)
    self.namespace = types.namespace
  }

  func resolve(in declarations: [RawDeclaration], witnesses: [RawDeclaration]) -> [NominalType] {
    let enumerations = declarations.filter { $0.kind == .enumeration }
    var result: [NominalType] = []

    for enumeration in enumerations {
      let signature = enumeration.nominalSignature
      if enumeration.modifiers.contains("indirect") {
        sink.diagnostic(
          code: "semantic.enum.indirect",
          message: "Indirect enums are outside the current verification subset.",
          span: enumeration.span
        )
        continue
      }
      if !(signature?.genericParameters.isEmpty ?? true) {
        sink.diagnostic(
          code: "semantic.enum.generic",
          message: "Generic enums are outside the current verification subset.",
          span: enumeration.span
        )
        continue
      }
      let cases = declarations.filter {
        $0.kind == .enumCase && $0.parentSymbolID == enumeration.symbolID
      }.sorted { $0.span.start.utf8Offset < $1.span.start.utf8Offset }
      if cases.isEmpty {
        sink.diagnostic(
          code: "semantic.enum.empty",
          message: "An enum in the verification subset must declare at least one case.",
          span: enumeration.span
        )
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
          customEqualityReason: CustomWitnesses(declarations: witnesses, namespace: namespace)
            .equalityIssue(for: enumeration)
        )
      )
    }
    return result
  }
}
