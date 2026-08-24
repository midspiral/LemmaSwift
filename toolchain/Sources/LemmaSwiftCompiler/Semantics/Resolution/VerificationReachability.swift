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
  /// body or specification calls them. Structs and enums join when a reachable signature, local
  /// type, or constructor names them; their complete shape is then followed transitively.
  private func reachableDeclarationIndices() -> Set<Int> {
    let callableCandidates = declarations.filter {
      $0.declaration.selection == .selected || $0.declaration.selection == .external
    }
    let nominalTypes = declarations.filter {
      $0.declaration.kind == .structure || $0.declaration.kind == .enumeration
    }

    var included: Set<Int> = []
    var worklist: [Int] = []

    func include(_ index: Int, forProcessing: Bool = true) {
      guard included.insert(index).inserted else { return }
      if forProcessing { worklist.append(index) }
    }

    func includeNominal(_ located: LocatedDeclaration) {
      let index = locationKey(located.fileIndex, located.declarationIndex)
      guard included.insert(index).inserted else { return }

      let nominal = located.declaration
      for candidate in declarations {
        let declaration = candidate.declaration
        let candidateIndex = locationKey(candidate.fileIndex, candidate.declarationIndex)
        if nominal.kind == .structure, declaration.kind == .storedProperty,
          declaration.qualifiedName.hasPrefix(nominal.qualifiedName + ".")
        {
          include(candidateIndex)
        } else if nominal.kind == .enumeration, declaration.kind == .enumCase,
          declaration.parentSymbolID == nominal.symbolID
        {
          // Associated-value types are part of the enum's complete shape and must be followed.
          include(candidateIndex)
        } else if nominal.kind == .structure, declaration.kind == .initializer,
          declaration.parentSymbolID == nominal.symbolID
            || declaration.qualifiedName == nominal.qualifiedName + ".init"
        {
          // Initializers affect whether the structural Dafny constructor is sound, but their
          // executable bodies are not themselves verification dependencies.
          include(candidateIndex, forProcessing: false)
        } else if declaration.qualifiedName == nominal.qualifiedName + ".==" {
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
        // A call whose callee is a struct name may be structural construction. Include the type's
        // complete initializer set so later analysis can prove that dispatch is memberwise.
        for match in lookup(name, among: nominalTypes) where match.declaration.kind == .structure {
          includeNominal(match)
        }
      }
      for name in references.typeNames.sorted() {
        for match in lookup(name, among: nominalTypes) { includeNominal(match) }
      }
      for reference in references.potentialEnumConstructors.sorted(by: {
        ($0.callableName, $0.typeName) < ($1.callableName, $1.typeName)
      }) where lookup(reference.callableName, among: callableCandidates).isEmpty {
        for match in lookup(reference.typeName, among: nominalTypes)
        where match.declaration.kind == .enumeration {
          includeNominal(match)
        }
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
