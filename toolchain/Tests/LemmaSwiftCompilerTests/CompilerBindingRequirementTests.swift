import LemmaSwiftCompiler
import LemmaSwiftHashing
import Testing

@Test
func semanticResolutionRejectsRawIRWithoutCompilerBindings() throws {
  let function = makeFunction(
    symbolID: "Core::identity(_:Int)",
    name: "identity",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ pure", "//@ verify"),
    body: [.return(.identifier("value", testSpan()), testSpan())]
  )
  let file = RawSourceFile(
    generatorVersion: "test",
    specificationLanguageVersion: "test",
    moduleName: "Core",
    sourcePath: "Input.swift",
    sourceHash: SourceDigest.sha256("Input.swift"),
    imports: [],
    declarations: [function],
    diagnostics: []
  )

  let result = SemanticResolver().resolve(RawExtractionBundle(files: [file]))

  #expect(result.module == nil)
  #expect(result.diagnostics.contains { $0.code == "semantic.compiler-bindings-unavailable" })
}
