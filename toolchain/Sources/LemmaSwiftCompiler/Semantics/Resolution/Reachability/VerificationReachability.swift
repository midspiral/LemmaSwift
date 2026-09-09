// Chooses the declarations semantic resolution is allowed to see from a complete Swift module.
// Every source file remains in the bundle for provenance and freshness, but unrelated application
// declarations must not enlarge the verification subset merely because they share that module.

struct VerificationReachability {
  private struct LocatedDeclaration {
    let index: Int
    let declaration: RawDeclaration
  }

  let rawBundle: RawExtractionBundle
  private let declarations: [LocatedDeclaration]
  private let bindings: CompilerBindingIndex

  init(rawBundle: RawExtractionBundle) {
    self.rawBundle = rawBundle
    self.bindings = CompilerBindingIndex(in: rawBundle)
    self.declarations = rawBundle.files.flatMap(\.declarations).enumerated().map {
      LocatedDeclaration(index: $0.offset, declaration: $0.element)
    }
  }

  /// Selected callables are roots. Trusted callables join the compilation only when a reachable
  /// body or specification calls them. Structs and enums join when a reachable signature, local
  /// type, or constructor names them; their complete shape is then followed transitively.
  func reachableDeclarationIndices() -> Set<Int> {
    var included: Set<Int> = []
    var worklist: [Int] = []

    func include(_ index: Int, forProcessing: Bool = true) {
      guard included.insert(index).inserted else { return }
      if forProcessing { worklist.append(index) }
    }

    func includeNominal(_ located: LocatedDeclaration) {
      if located.declaration.kind == .enumeration,
        !declarations.contains(where: {
          $0.declaration.kind == .enumCase
            && $0.declaration.parentSymbolID == located.declaration.symbolID
        })
      {
        // An empty enum used only as a static namespace has no verification value to model.
        return
      }
      guard included.insert(located.index).inserted else { return }

      let nominal = located.declaration
      for candidate in declarations {
        let declaration = candidate.declaration
        if nominal.kind == .structure, declaration.kind == .storedProperty,
          declaration.parentSymbolID == nominal.symbolID
        {
          include(candidate.index)
        } else if nominal.kind == .enumeration, declaration.kind == .enumCase,
          declaration.parentSymbolID == nominal.symbolID
        {
          // Associated-value types are part of the enum's complete shape and must be followed.
          include(candidate.index)
        } else if nominal.kind == .structure, declaration.kind == .initializer,
          declaration.parentSymbolID == nominal.symbolID
            || declaration.qualifiedName == nominal.qualifiedName + ".init"
        {
          // Initializers affect whether the structural Dafny constructor is sound, but their
          // executable bodies are not themselves verification dependencies.
          include(candidate.index, forProcessing: false)
        } else if declaration.qualifiedName == nominal.qualifiedName + ".==" {
          // Custom equality likewise changes the model without becoming a proved callable.
          include(candidate.index, forProcessing: false)
        }
      }
    }

    func includeTarget(_ target: RawDeclaration) {
      guard let targetLocation = located(symbolID: target.symbolID) else { return }
      if target.kind == .structure || target.kind == .enumeration {
        includeNominal(targetLocation)
        return
      }
      if target.kind == .enumCase,
        let ownerID = target.parentSymbolID,
        let owner = located(symbolID: ownerID)
      {
        includeNominal(owner)
        return
      }
      if target.kind == .initializer || target.kind == .storedProperty,
        let ownerDeclaration = bindings.nominalDeclaration(owning: target),
        let owner = located(symbolID: ownerDeclaration.symbolID)
      {
        includeNominal(owner)
        return
      }
      if carriesReceiver(target),
        let ownerDeclaration = bindings.nominalDeclaration(owning: target),
        let owner = located(symbolID: ownerDeclaration.symbolID)
      {
        includeNominal(owner)
      }
      if target.selection == .external || target.selection == .selected {
        include(targetLocation.index)
      }
    }

    for root in declarations where root.declaration.selection == .selected {
      include(root.index)
      if carriesReceiver(root.declaration),
        let ownerDeclaration = bindings.nominalDeclaration(owning: root.declaration),
        let owner = located(symbolID: ownerDeclaration.symbolID)
      {
        includeNominal(owner)
      }
    }

    var cursor = 0
    while cursor < worklist.count {
      let index = worklist[cursor]
      cursor += 1
      guard declarations.indices.contains(index) else { continue }
      let declaration = declarations[index].declaration

      for symbolID in bindings.referencedSymbolIDs(in: declaration.span).sorted() {
        if let target = bindings.declaration(symbolID: symbolID) { includeTarget(target) }
      }

      let references = SpecificationReferenceCollector.references(in: declaration)
      for (names, typeOnly) in [(references.callableNames, false), (references.typeNames, true)] {
        for name in names.sorted() {
          if let target = bindings.specificationDeclaration(
            named: name, from: declaration.symbolID, typeOnly: typeOnly)
          {
            includeTarget(target)
          }
        }
      }
    }

    return included
  }

  private func carriesReceiver(_ declaration: RawDeclaration) -> Bool {
    declaration.kind == .instanceMethod
      || (declaration.kind == .computedProperty
        && declaration.callableSignature?.effects.isStatic == false)
  }

  private func located(symbolID: String) -> LocatedDeclaration? {
    declarations.first { $0.declaration.symbolID == symbolID }
  }

  func filteredBundle() -> RawExtractionBundle {
    let included = reachableDeclarationIndices()
    var precedingDeclarations = 0
    let files = rawBundle.files.map { file in
      defer { precedingDeclarations += file.declarations.count }
      return RawSourceFile(
        generatorVersion: file.generatorVersion,
        specificationLanguageVersion: file.specificationLanguageVersion,
        moduleName: file.moduleName,
        sourcePath: file.sourcePath,
        sourceHash: file.sourceHash,
        hasPotentialDeclarationMacros: file.hasPotentialDeclarationMacros,
        imports: file.imports,
        declarations: file.declarations.enumerated().compactMap { index, declaration in
          included.contains(precedingDeclarations + index) ? declaration : nil
        },
        compilerBindings: file.compilerBindings,
        diagnostics: file.diagnostics)
    }
    return RawExtractionBundle(files: files)
  }
}
