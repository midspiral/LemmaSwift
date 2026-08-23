import LemmaSwiftCompiler
import LemmaSwiftDafny
import Testing

private let span = SourceSpan(
  file: "Rules.swift",
  start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
  end: SourcePosition(utf8Offset: 1, line: 1, column: 2)
)

@Test
func pinsTheDafnyReleaseItEmitsFor() {
  #expect(DafnyBackend.supportedDafnyVersion == "4.11.0")
}

@Test
func emitsOnlyProvenanceForAModuleWithNothingToProve() throws {
  let dafny = try DafnyBackend().emit(VerificationModule(name: "Core", sourceFiles: []))

  #expect(dafny.contains("// Module: Core"))
  // No functions means no obligations, so nothing beyond the header may be emitted —
  // in particular no prelude, which would imply operations nobody performs.
  #expect(!dafny.contains("function "))
  #expect(!dafny.contains("ghost predicate"))
}

@Test
func refusesTypesWithNoVerifiedDafnyMeaning() {
  // `String` reaches the backend as a named type. Emitting it as some Dafny string would
  // claim Swift's semantics for it, which nothing here has established.
  let function = VerificationFunction(
    symbolID: "Rules.name",
    qualifiedName: "Rules.name",
    parameters: [VerificationParameter(name: "value", type: .named("String"), span: span)],
    returnType: .boolean,
    contract: VerificationContract(requires: [], ensures: []),
    body: [.return(
      VerificationExpression(kind: .booleanLiteral(true), type: .boolean, span: span),
      span: span
    )],
    sourcePath: "Rules.swift",
    sourceHash: "hash",
    span: span
  )

  #expect(throws: DafnyBackendError.self) {
    _ = try DafnyBackend().emit(
      VerificationModule(name: "Core", sourceFiles: [], declarations: [.function(function)])
    )
  }
}
