// The compiler-binding plan is the executable contract for the SourceKit/swiftc
// handoff: it says what semantic evidence future stages should collect, while
// today's resolver behavior stays unchanged.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftHashing
import Testing

@Test
func plansDeclarationTypeAndCallBindingQueries() throws {
  let callee = ParsedExpression.identifier("identity", span(80))
  let argument = ParsedExpression.identifier("values", span(90))
  let call = ParsedExpression.call(callee, [ParsedArgument(label: nil, value: argument)], span(70))

  let generic = makeFunction(
    symbolID: "Core::identity(_:Element)",
    name: "identity",
    genericParameters: ["Element"],
    parameters: [parameter("values", type: arrayType(namedType("Element")))],
    returnType: namedType("Element"),
    annotations: try annotations("//@ pure", "//@ verify"),
    body: [.return(call, span(100))],
    span: span(10)
  )

  let plan = CompilerBindingPlanner().plan(rawBundle: bundle(containing: generic))

  #expect(plan.schemaVersion == CompilerBindingPlan.schemaVersion)
  #expect(plan.producer.rawIRSchemaVersion == RawSourceFile.schemaVersion)
  #expect(plan.summary.inputCount == 1)
  #expect(hasQuery(plan, kind: .cursorInfo, reason: .declarationIdentity, name: "identity"))
  #expect(hasQuery(plan, kind: .cursorInfo, reason: .genericParameterIdentity, name: "Element"))
  #expect(hasQuery(plan, kind: .cursorInfo, reason: .typeReference, name: "Element"))
  #expect(hasQuery(plan, kind: .cursorInfo, reason: .callTarget, name: "identity"))
  #expect(hasQuery(plan, kind: .cursorInfo, reason: .valueReference, name: "values"))
  #expect(hasQuery(plan, kind: .expressionType, reason: .expressionResultType, name: "identity"))

  let encoded = try JSONEncoder().encode(plan)
  #expect(try JSONDecoder().decode(CompilerBindingPlan.self, from: encoded) == plan)
}

@Test
func plansMacroImportAndConformanceQueries() {
  let declaration = RawDeclaration(
    symbolID: "Core::Box",
    kind: .structure,
    name: "Box",
    qualifiedName: "Box",
    parentSymbolID: nil,
    attributes: ["CodableBox"],
    nominalSignature: RawNominalSignature(
      inheritedTypes: [namedType("Hashable")],
      genericParameters: ["Element"]
    ),
    selection: .unannotated,
    span: span(20)
  )
  let file = RawSourceFile(
    generatorVersion: "test",
    specificationLanguageVersion: "test",
    moduleName: "Core",
    sourcePath: "Box.swift",
    sourceHash: SourceDigest.sha256("Box.swift"),
    hasPotentialDeclarationMacros: true,
    imports: [RawImport(path: "Foundation", span: span(1, file: "Box.swift"))],
    declarations: [declaration],
    diagnostics: []
  )

  let plan = CompilerBindingPlanner().plan(rawBundle: RawExtractionBundle(files: [file]))

  #expect(plan.inputs.first?.imports == ["Foundation"])
  #expect(plan.inputs.first?.hasPotentialDeclarationMacros == true)
  #expect(hasQuery(plan, kind: .cursorInfo, reason: .importIdentity, name: "Foundation"))
  #expect(hasQuery(plan, kind: .macroExpansion, reason: .macroExpansion, name: nil))
  #expect(hasQuery(plan, kind: .macroExpansion, reason: .macroExpansion, name: "CodableBox"))
  #expect(hasQuery(plan, kind: .cursorInfo, reason: .inheritedTypeReference, name: "Hashable"))
  #expect(
    hasQuery(plan, kind: .conformanceWitness, reason: .conformanceRequirement, name: "Hashable")
  )
}

private func hasQuery(
  _ plan: CompilerBindingPlan,
  kind: CompilerBindingQueryKind,
  reason: CompilerBindingQueryReason,
  name: String?
) -> Bool {
  plan.queries.contains { query in
    query.kind == kind && query.reason == reason && query.writtenName == name
  }
}

private func span(_ startUTF8Offset: Int, file: String = "Example.swift") -> SourceSpan {
  SourceSpan(
    file: file,
    start: SourcePosition(
      utf8Offset: startUTF8Offset,
      line: 1,
      column: startUTF8Offset + 1
    ),
    end: SourcePosition(
      utf8Offset: startUTF8Offset + 1,
      line: 1,
      column: startUTF8Offset + 2
    )
  )
}
