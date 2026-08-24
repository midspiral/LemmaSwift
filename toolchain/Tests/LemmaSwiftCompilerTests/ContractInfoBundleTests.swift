// ContractInfoBundle is the contract-info view of an extraction bundle, reporting only
// what a file actually declares. A file with neither annotations nor diagnostics has
// nothing to report and must not appear in it at all.

import LemmaSwiftCompiler
import LemmaSwiftHashing
import Testing

@Test
func contractInfoOmitsFilesWithoutAnnotationsOrDiagnostics() {
  let file = RawSourceFile(
    generatorVersion: "test",
    specificationLanguageVersion: "test",
    moduleName: "Core",
    sourcePath: "Empty.swift",
    sourceHash: SourceDigest.sha256(""),
    imports: [],
    declarations: [],
    diagnostics: []
  )

  #expect(ContractInfoBundle(rawBundle: RawExtractionBundle(files: [file])).files.isEmpty)
}
