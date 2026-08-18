import LemmaSwiftCompiler
import Testing

@Test
func parsesCurrentQuantifierAndResultSyntax() throws {
  let expression = try SpecificationParser().parse(
    #"forall(i, 0 <= i && i < \result.letters.length ==> \result.letters[i].mark === "correct")"#
  )

  #expect(expression.kind == .quantifier)
  #expect(expression.value == "forall")
  #expect(expression.names == ["i"])
  #expect(expression.containsResult)
}

@Test
func parsesNestedArrowLambdas() throws {
  let expression = try SpecificationParser().parse(
    #"evaluations.some((evaluation) => evaluation.letters.some((entry) => entry.mark === "correct"))"#
  )

  #expect(expression.kind == .call)
  #expect(expression.children.contains { $0.kind == .lambda })
}

@Test
func rejectsResultOutsideEnsures() throws {
  let span = SourceSpan(
    file: "Example.swift",
    start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
    end: SourcePosition(utf8Offset: 20, line: 1, column: 21)
  )

  #expect(throws: AnnotationParseError.self) {
    _ = try AnnotationParser().parse(
      line: "//@ requires \\result > 0",
      placement: .declarationLeading,
      span: span
    )
  }
}

@Test
func computesStandardSHA256() {
  #expect(
    SourceDigest.sha256("abc")
      == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  )
}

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
