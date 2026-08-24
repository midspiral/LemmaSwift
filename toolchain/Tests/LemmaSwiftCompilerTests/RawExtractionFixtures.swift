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
    diagnostics: []
  )
}

func makeFunction(
  symbolID: String,
  name: String,
  parameters: [RawParameter],
  returnType: RawTypeReference,
  annotations: [RawAnnotation],
  bodyTokens: [String],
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
      )
    ),
    annotations: annotations,
    selection: .selected,
    body: RawBody(
      status: .syntaxPreserved,
      syntax: syntax(for: bodyTokens),
      unsupportedSyntax: []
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

func syntax(for tokens: [String]) -> RawSyntaxNode {
  RawSyntaxNode(
    kind: "codeBlock",
    token: nil,
    children: tokens.enumerated().map { index, text in
      let span = SourceSpan(
        file: "Example.swift",
        start: SourcePosition(utf8Offset: index, line: 1, column: index + 1),
        end: SourcePosition(utf8Offset: index + text.utf8.count, line: 1, column: index + text.utf8.count + 1)
      )
      return RawSyntaxNode(
        kind: "token",
        token: RawSyntaxToken(kind: "token", text: text, isMissing: false),
        children: [],
        span: span
      )
    },
    span: testSpan()
  )
}

func testSpan(file: String = "Example.swift", startUTF8Offset: Int = 0) -> SourceSpan {
  SourceSpan(
    file: file,
    start: SourcePosition(utf8Offset: startUTF8Offset, line: 1, column: startUTF8Offset + 1),
    end: SourcePosition(utf8Offset: startUTF8Offset + 1, line: 1, column: startUTF8Offset + 2)
  )
}
