// First-pass nominal declarations. Their names must exist before fields and associated values are
// resolved so mutually recursive structure references can use the shared nominal table.

enum NominalDeclarationStubs {
  static func make(
    from declarations: [RawDeclaration], witnesses: [RawDeclaration],
    namespace: RawDeclarationNamespace
  ) -> [NominalType] {
    declarations.filter { $0.kind == .structure || $0.kind == .enumeration }.map { nominal in
      NominalType(
        symbolID: nominal.symbolID,
        qualifiedName: nominal.qualifiedName,
        fields: [],
        enumCases: [],
        rawType: nil,
        span: nominal.span,
        isComplete: false,
        permitsStructuralConstruction: false,
        customEqualityReason: CustomWitnesses(declarations: witnesses, namespace: namespace)
          .equalityIssue(for: nominal)
      )
    }
  }
}
