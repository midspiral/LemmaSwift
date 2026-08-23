// Chooses the declarations semantic resolution is allowed to see from a complete Swift module.
// Every source file remains in the bundle for provenance and freshness, but unrelated application
// declarations must not enlarge the verification subset merely because they share that module.

struct VerificationReachability {
  private struct LocatedDeclaration {
    let fileIndex: Int
    let declarationIndex: Int
    let declaration: RawDeclaration
  }

  private let rawBundle: RawExtractionBundle
  private let declarations: [LocatedDeclaration]

  init(rawBundle: RawExtractionBundle) {
    self.rawBundle = rawBundle
    self.declarations = rawBundle.files.enumerated().flatMap { fileIndex, file in
      file.declarations.enumerated().map { declarationIndex, declaration in
        LocatedDeclaration(
          fileIndex: fileIndex,
          declarationIndex: declarationIndex,
          declaration: declaration
        )
      }
    }
  }

  /// The files are deliberately not pruned. Their paths and hashes describe the complete Swift
  /// module that produced the proof even when most files contain no verification declaration.
  func filteredBundle() -> RawExtractionBundle {
    let included = reachableDeclarationIndices()
    let files = rawBundle.files.enumerated().map { fileIndex, file in
      RawSourceFile(
        generatorVersion: file.generatorVersion,
        specificationLanguageVersion: file.specificationLanguageVersion,
        moduleName: file.moduleName,
        sourcePath: file.sourcePath,
        sourceHash: file.sourceHash,
        imports: file.imports,
        declarations: file.declarations.enumerated().compactMap { declarationIndex, declaration in
          included.contains(locationKey(fileIndex, declarationIndex)) ? declaration : nil
        },
        diagnostics: file.diagnostics
      )
    }
    return RawExtractionBundle(files: files)
  }

  /// Selected callables are roots. Trusted callables join the compilation only when a reachable
  /// body or specification calls them. Structs join when a reachable signature, local type, or
  /// constructor names them; their complete stored shape is then followed transitively.
  private func reachableDeclarationIndices() -> Set<Int> {
    let callableCandidates = declarations.filter {
      $0.declaration.selection == .selected || $0.declaration.selection == .external
    }
    let structures = declarations.filter { $0.declaration.kind == .structure }

    var included: Set<Int> = []
    var worklist: [Int] = []

    func include(_ index: Int, forProcessing: Bool = true) {
      guard included.insert(index).inserted else { return }
      if forProcessing { worklist.append(index) }
    }

    func includeStructure(_ located: LocatedDeclaration) {
      let index = locationKey(located.fileIndex, located.declarationIndex)
      guard included.insert(index).inserted else { return }

      let structure = located.declaration
      for candidate in declarations {
        let declaration = candidate.declaration
        let candidateIndex = locationKey(candidate.fileIndex, candidate.declarationIndex)
        if declaration.kind == .storedProperty,
          declaration.qualifiedName.hasPrefix(structure.qualifiedName + ".")
        {
          include(candidateIndex)
        } else if declaration.kind == .initializer,
          declaration.parentSymbolID == structure.symbolID
            || declaration.qualifiedName == structure.qualifiedName + ".init"
        {
          // Initializers affect whether the structural Dafny constructor is sound, but their
          // executable bodies are not themselves verification dependencies.
          include(candidateIndex, forProcessing: false)
        } else if declaration.qualifiedName == structure.qualifiedName + ".==" {
          // Custom equality likewise changes the model without becoming a proved callable.
          include(candidateIndex, forProcessing: false)
        }
      }
    }

    for root in callableCandidates where root.declaration.selection == .selected {
      include(locationKey(root.fileIndex, root.declarationIndex))
    }

    var cursor = 0
    while cursor < worklist.count {
      let index = worklist[cursor]
      cursor += 1
      guard let located = declaration(at: index) else { continue }
      let declaration = located.declaration

      var references = VerificationReferenceCollector.references(in: declaration)
      if carriesReceiver(declaration) {
        references.typeNames.insert(ownerName(of: declaration.qualifiedName))
      }

      for name in references.callableNames.sorted() {
        for match in lookup(name, among: callableCandidates)
        where match.declaration.selection == .external {
          include(locationKey(match.fileIndex, match.declarationIndex))
        }
        // A call whose callee is a struct name is a synthesized memberwise constructor.
        for match in lookup(name, among: structures) { includeStructure(match) }
      }
      for name in references.typeNames.sorted() {
        for match in lookup(name, among: structures) { includeStructure(match) }
      }
    }

    return included
  }

  /// Matches the resolver's lookup rule: an exact qualified spelling wins; otherwise every
  /// suffix match is retained. Retaining all suffix matches is important because ambiguity must
  /// remain an error after filtering instead of accidentally becoming a unique lookup.
  private func lookup(
    _ name: String,
    among candidates: [LocatedDeclaration]
  ) -> [LocatedDeclaration] {
    let exact = candidates.filter { $0.declaration.qualifiedName == name }
    if !exact.isEmpty { return exact }
    let suffix = "." + name
    return candidates.filter { $0.declaration.qualifiedName.hasSuffix(suffix) }
  }

  private func carriesReceiver(_ declaration: RawDeclaration) -> Bool {
    declaration.kind == .instanceMethod
      || (declaration.kind == .computedProperty
        && declaration.callableSignature?.effects.isStatic == false)
  }

  private func ownerName(of qualifiedName: String) -> String {
    qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
  }

  /// The declarations array is flattened once in stable file/declaration order. This reversible
  /// key avoids relying on symbol IDs, because duplicate IDs must survive to semantic diagnostics.
  private func locationKey(_ fileIndex: Int, _ declarationIndex: Int) -> Int {
    var preceding = 0
    for index in 0..<fileIndex { preceding += rawBundle.files[index].declarations.count }
    return preceding + declarationIndex
  }

  private func declaration(at index: Int) -> LocatedDeclaration? {
    declarations.indices.contains(index) ? declarations[index] : nil
  }
}
