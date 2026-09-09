/// Retains selected roots and the declarations their compiler/specification bindings reach.
struct VerificationReachability {
  private let bundle: RawExtractionBundle
  private let declarations: [RawDeclaration]
  private let bindings: CompilerBindingIndex

  init(rawBundle: RawExtractionBundle) {
    bundle = rawBundle
    declarations = rawBundle.files.flatMap(\.declarations)
    bindings = CompilerBindingIndex(in: rawBundle)
  }

  func reachableDeclarationIndices() -> Set<Int> {
    var included: Set<Int> = []
    var worklist: [Int] = []

    func include(_ index: Int, process: Bool = true) {
      if included.insert(index).inserted, process { worklist.append(index) }
    }
    func index(of symbolID: String) -> Int? {
      declarations.firstIndex { $0.symbolID == symbolID }
    }
    func nominalIndex(owning declaration: RawDeclaration) -> Int? {
      bindings.nominalDeclaration(owning: declaration).flatMap { index(of: $0.symbolID) }
    }
    func includeNominal(_ index: Int) {
      let nominal = declarations[index]
      let members = declarations.indices.filter { declarations[$0].parentSymbolID == nominal.symbolID }
      if nominal.kind == .enumeration && !members.contains(where: {
        declarations[$0].kind == .enumCase
      }) { return }
      guard included.insert(index).inserted else { return }
      for member in members {
        switch (nominal.kind, declarations[member].kind) {
        case (.structure, .storedProperty), (.enumeration, .enumCase): include(member)
        case (.structure, .initializer): include(member, process: false)
        default: break
        }
      }
      for candidate in declarations.indices {
        let declaration = declarations[candidate]
        if nominal.kind == .structure,
          declaration.kind == .initializer,
          declaration.qualifiedName == nominal.qualifiedName + ".init"
        { include(candidate, process: false) }
        if declaration.qualifiedName == nominal.qualifiedName + ".==" {
          include(candidate, process: false)
        }
      }
    }
    func includeTarget(_ declaration: RawDeclaration) {
      if declaration.kind == .structure || declaration.kind == .enumeration,
        let target = index(of: declaration.symbolID)
      { includeNominal(target); return }
      if declaration.kind == .enumCase, let owner = declaration.parentSymbolID.flatMap(index(of:)) {
        includeNominal(owner); return
      }
      if declaration.kind == .initializer || declaration.kind == .storedProperty
        || carriesReceiver(declaration), let owner = nominalIndex(owning: declaration)
      { includeNominal(owner) }
      if declaration.selection == .external || declaration.selection == .selected,
        let target = index(of: declaration.symbolID)
      { include(target) }
    }

    for index in declarations.indices where declarations[index].selection == .selected {
      include(index)
      if carriesReceiver(declarations[index]), let owner = nominalIndex(owning: declarations[index]) {
        includeNominal(owner)
      }
    }
    var cursor = 0
    while cursor < worklist.count {
      let declaration = declarations[worklist[cursor]]
      cursor += 1
      for id in bindings.referencedSymbolIDs(in: declaration.span).sorted() {
        bindings.declaration(symbolID: id).map(includeTarget)
      }
      let references = SpecificationReferenceCollector.references(in: declaration)
      for (names, typesOnly) in [(references.callableNames, false), (references.typeNames, true)] {
        for name in names.sorted() {
          bindings.specificationDeclaration(
            named: name, from: declaration.symbolID, typeOnly: typesOnly
          ).map(includeTarget)
        }
      }
    }
    return included
  }

  private func carriesReceiver(_ declaration: RawDeclaration) -> Bool {
    declaration.kind == .instanceMethod
      || declaration.kind == .computedProperty
        && declaration.callableSignature?.effects.isStatic == false
  }

  func filteredBundle() -> RawExtractionBundle {
    let included = reachableDeclarationIndices()
    var offset = 0
    return RawExtractionBundle(files: bundle.files.map { file in
      defer { offset += file.declarations.count }
      return RawSourceFile(
        generatorVersion: file.generatorVersion,
        specificationLanguageVersion: file.specificationLanguageVersion,
        moduleName: file.moduleName,
        sourcePath: file.sourcePath,
        sourceHash: file.sourceHash,
        hasPotentialDeclarationMacros: file.hasPotentialDeclarationMacros,
        imports: file.imports,
        declarations: file.declarations.enumerated().compactMap {
          included.contains(offset + $0.offset) ? $0.element : nil
        },
        compilerBindings: file.compilerBindings,
        diagnostics: file.diagnostics)
    })
  }
}
