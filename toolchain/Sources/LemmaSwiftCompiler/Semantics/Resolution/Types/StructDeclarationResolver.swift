// Completes reachable structure stubs from their stored-property declarations and decides whether
// their full initializer set permits structural Dafny construction.

struct StructDeclarationResolver {
  private let types: SemanticTypeResolver

  init(types: SemanticTypeResolver) {
    self.types = types
  }

  /// A field whose type is unsupported, or whose annotation is absent, drops the whole structure.
  /// Emitting a datatype with a missing Swift field would make construction and equality unsound.
  func resolve(in declarations: [RawDeclaration], witnesses: [RawDeclaration]) -> [NominalType] {
    let structures = declarations.filter { $0.kind == .structure }
    let properties = declarations.filter { $0.kind == .storedProperty }

    return structures.compactMap { structure in
      let owned = properties.filter { $0.parentSymbolID == structure.symbolID }
      if let conditional = owned.first(where: \.isConditionallyCompiled) {
        types.sink.diagnostic(
          code: "semantic.conditional-compilation",
          message:
            "Stored properties under '#if' cannot define one build-independent verification "
            + "datatype shape.",
          span: conditional.span
        )
        return nil
      }
      var fields: [TypedParameter] = []
      var structuralFields: [StructuralConstructionAnalyzer.Field] = []
      for property in owned.sorted(by: { $0.span.start.utf8Offset < $1.span.start.utf8Offset }) {
        guard let rawType = property.callableSignature?.returnType,
          let type = types.resolveType(rawType, span: property.span, from: property.symbolID)
        else { return nil }
        let name = String(property.qualifiedName.dropFirst(structure.qualifiedName.count + 1))
        fields.append(
          TypedParameter(externalName: name, localName: name, type: type, span: property.span)
        )
        structuralFields.append(StructuralConstructionAnalyzer.Field(name: name, type: type))
      }
      guard !fields.isEmpty else { return nil }
      return NominalType(
        symbolID: structure.symbolID,
        qualifiedName: structure.qualifiedName,
        fields: fields,
        enumCases: [],
        rawType: nil,
        span: structure.span,
        isComplete: true,
        permitsStructuralConstruction: StructuralConstructionAnalyzer(
          structure: structure,
          fields: structuralFields,
          declarations: declarations,
          types: types
        ).permitsStructuralConstruction(),
        customEqualityReason: CustomWitnesses(
          declarations: witnesses, bindings: types.bindings
        )
        .equalityIssue(for: structure)
      )
    }
  }
}
