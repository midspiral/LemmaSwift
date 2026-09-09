// Hand-assembled Raw IR standing in for the frontend's extract stage, so the compiler
// tests can exercise resolve and lower without parsing real Swift source.
// Internal rather than private so the test files in this target share one set of builders.

import LemmaSwiftCompiler
import LemmaSwiftHashing

func bundle(containing declaration: RawDeclaration) -> RawExtractionBundle {
  RawExtractionBundle(files: [sourceFile(path: "Example.swift", declarations: [declaration])])
}

func sourceFile(path: String, declarations: [RawDeclaration]) -> RawSourceFile {
  RawSourceFile(
    generatorVersion: "test",
    specificationLanguageVersion: "test",
    moduleName: "Core",
    sourcePath: path,
    sourceHash: SourceDigest.sha256(path),
    imports: [],
    declarations: declarations,
    compilerBindings: compilerTestBindings(declarations),
    diagnostics: []
  )
}

private func compilerTestBindings(_ declarations: [RawDeclaration]) -> RawCompilerBindings {
  let sites = declarations.flatMap { declaration in
    [declaration.span] + (declaration.callableSignature?.parameters.map(\.span) ?? [])
  }
  let standardTypes = [
    ("Bool", "s:Sb"), ("Int", "s:Si"), ("UInt8", "s:s5UInt8V"),
    ("String", "s:SS"), ("Character", "s:SJ"), ("Void", "s:s4Voida"),
  ]
  let references = sites.flatMap { span in
    standardTypes.map { name, usr in
      RawCompilerReference(
        usr: usr, name: name, kind: "source.lang.swift.ref.struct",
        line: span.start.line, column: span.start.column)
    }
  }
  let facts = declarations.flatMap { declaration in
    (declaration.body.statements ?? []).compactMap { statement -> RawCompilerTypeFact? in
      guard case .local(_, _, _, _, let span) = statement else { return nil }
      return RawCompilerTypeFact(
        kind: .variable,
        utf8Offset: span.start.utf8Offset,
        utf8Length: span.end.utf8Offset - span.start.utf8Offset,
        type: namedType("Int"))
    }
  }
  return RawCompilerBindings(
    references: references, typeFacts: facts)
}

func makeFunction(
  symbolID: String,
  name: String,
  genericParameters: [String] = [],
  parameters: [RawParameter],
  returnType: RawTypeReference,
  annotations: [RawAnnotation],
  body: [ParsedStatement],
  span: SourceSpan = testSpan()
) -> RawDeclaration {
  return RawDeclaration(
    symbolID: symbolID,
    kind: .freeFunction,
    name: name,
    qualifiedName: name,
    parentSymbolID: nil,
    callableSignature: RawCallableSignature(
      parameters: parameters,
      returnType: returnType,
      effects: RawCallableEffects(
        isStatic: false,
        isMutating: false,
        isAsync: false,
        throwsKind: .none,
        thrownType: nil
      ),
      genericParameters: genericParameters
    ),
    annotations: annotations,
    selection: .selected,
    body: RawBody(
      status: .syntaxPreserved,
      syntax: nil,
      unsupportedSyntax: [],
      statements: body
    ),
    span: span
  )
}

func parameter(_ name: String, type: RawTypeReference) -> RawParameter {
  RawParameter(
    externalName: nil,
    localName: name,
    type: type,
    isInOut: false,
    isVariadic: false,
    hasDefaultValue: false,
    span: testSpan()
  )
}

func namedType(_ name: String) -> RawTypeReference {
  RawTypeReference(kind: .named, spelling: name, name: name)
}

func arrayType(_ element: RawTypeReference) -> RawTypeReference {
  RawTypeReference(kind: .array, spelling: "[\(element.spelling)]", children: [element])
}

func annotations(_ lines: String...) throws -> [RawAnnotation] {
  let parser = AnnotationParser()
  return try lines.compactMap { line in
    try parser.parse(line: line, placement: .declarationLeading, span: testSpan())
  }
}

func testSpan(file: String = "Example.swift", startUTF8Offset: Int = 0) -> SourceSpan {
  SourceSpan(
    file: file,
    start: SourcePosition(utf8Offset: startUTF8Offset, line: 1, column: startUTF8Offset + 1),
    end: SourcePosition(utf8Offset: startUTF8Offset + 1, line: 1, column: startUTF8Offset + 2)
  )
}
