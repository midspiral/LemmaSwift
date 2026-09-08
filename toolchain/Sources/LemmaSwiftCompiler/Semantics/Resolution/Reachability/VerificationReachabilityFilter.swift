// Rebuilds the Raw bundle with only declarations reached by the verification roots. Files remain
// present because their paths and hashes describe the complete Swift module that produced proof.

extension VerificationReachability {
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
