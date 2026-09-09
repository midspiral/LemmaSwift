// Chooses the declarations semantic resolution is allowed to see from a complete Swift module.
// Every source file remains in the bundle for provenance and freshness, but unrelated application
// declarations must not enlarge the verification subset merely because they share that module.

struct VerificationReachability {
  private struct LocatedDeclaration {
    let fileIndex: Int
    let declarationIndex: Int
    let declaration: RawDeclaration
  }

  let rawBundle: RawExtractionBundle
  private let declarations: [LocatedDeclaration]
  private let bindings: CompilerBindingIndex

  init(rawBundle: RawExtractionBundle) {
    self.rawBundle = rawBundle
    self.bindings = CompilerBindingIndex(in: rawBundle)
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

  /// Selected callables are roots. Trusted callables join the compilation only when a reachable
  /// body or specification calls them. Structs and enums join when a reachable signature, local
  /// type, or constructor names them; their complete shape is then followed transitively.
  func reachableDeclarationIndices() -> Set<Int> {
    let callableCandidates = declarations.filter {
      $0.declaration.selection == .selected || $0.declaration.selection == .external
    }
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
      let index = locationKey(located.fileIndex, located.declarationIndex)
      guard included.insert(index).inserted else { return }

      let nominal = located.declaration
      for candidate in declarations {
        let declaration = candidate.declaration
        let candidateIndex = locationKey(candidate.fileIndex, candidate.declarationIndex)
        if nominal.kind == .structure, declaration.kind == .storedProperty,
          declaration.parentSymbolID == nominal.symbolID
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

    func includeTarget(_ target: RawDeclaration) {
      guard let located = declarations.first(where: { $0.declaration.symbolID == target.symbolID })
      else { return }
      if target.kind == .structure || target.kind == .enumeration {
        includeNominal(located)
        return
      }
      if target.kind == .enumCase,
        let ownerID = target.parentSymbolID,
        let owner = declarations.first(where: { $0.declaration.symbolID == ownerID })
      {
        includeNominal(owner)
        return
      }
      if target.kind == .initializer,
        let ownerDeclaration = bindings.nominalDeclaration(owning: target),
        let owner = declarations.first(where: {
          $0.declaration.symbolID == ownerDeclaration.symbolID
        })
      {
        includeNominal(owner)
        return
      }
      if target.kind == .storedProperty,
        let ownerDeclaration = bindings.nominalDeclaration(owning: target),
        let owner = declarations.first(where: {
          $0.declaration.symbolID == ownerDeclaration.symbolID
        })
      {
        includeNominal(owner)
        return
      }
      if carriesReceiver(target),
        let ownerDeclaration = bindings.nominalDeclaration(owning: target),
        let owner = declarations.first(where: {
          $0.declaration.symbolID == ownerDeclaration.symbolID
        })
      {
        includeNominal(owner)
      }
      if target.selection == .external || target.selection == .selected {
        include(locationKey(located.fileIndex, located.declarationIndex))
      }
    }

    for root in callableCandidates where root.declaration.selection == .selected {
      include(locationKey(root.fileIndex, root.declarationIndex))
      if carriesReceiver(root.declaration),
        let ownerDeclaration = bindings.nominalDeclaration(owning: root.declaration),
        let owner = declarations.first(where: {
          $0.declaration.symbolID == ownerDeclaration.symbolID
        })
      {
        includeNominal(owner)
      }
    }

    var cursor = 0
    while cursor < worklist.count {
      let index = worklist[cursor]
      cursor += 1
      guard let located = declaration(at: index) else { continue }
      let declaration = located.declaration

      for symbolID in bindings.referencedSymbolIDs(in: declaration.span).sorted() {
        if let target = bindings.declaration(symbolID: symbolID) { includeTarget(target) }
      }

      let references = VerificationReferenceCollector.references(in: declaration)
      for name in references.specificationCallableNames.sorted() {
        if let target = bindings.specificationDeclaration(
          named: name, from: declaration.symbolID)
        {
          includeTarget(target)
        }
      }
      for name in references.specificationTypeNames.sorted() {
        if let target = bindings.specificationDeclaration(
          named: name, from: declaration.symbolID, typeOnly: true)
        {
          includeTarget(target)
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
