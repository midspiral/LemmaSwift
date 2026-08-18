import LemmaSwiftCompiler
import Testing

@Test
func resolvesPureScalarContractsAndLowersOverflowChecks() throws {
  let function = makeFunction(
    symbolID: "Core::increment(_:Int)",
    name: "increment",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations(
      "//@ verify",
      "//@ requires value >= 0",
      "//@ ensures \\result == value + 1"
    ),
    bodyTokens: ["{", "let", "next", ":", "Int", "=", "value", "+", "1", "return", "next", "}"]
  )

  let result = SemanticResolver().resolve(bundle(containing: function))
  #expect(result.succeeded)
  let module = try #require(result.module)
  let typedFunction = try #require(module.functions.first)
  #expect(typedFunction.returnType == .swiftInt)
  #expect(typedFunction.contract.requires.count == 1)
  #expect(typedFunction.contract.ensures.count == 1)
  #expect(typedFunction.body.count == 2)

  let lowered = VerificationLowerer().lower(module)
  #expect(lowered.succeeded)
  let verification = try #require(lowered.module)
  let verificationFunction = try #require(verification.functions.first)
  guard case .local(_, _, _, let initializer, _) = verificationFunction.body[0],
    case .binary(_, _, _, let requiresOverflowCheck, _) = initializer.kind
  else {
    Issue.record("Expected the local initializer to retain its checked arithmetic semantics.")
    return
  }
  #expect(requiresOverflowCheck)
}

@Test
func resolvesSequenceCountAndSubscriptInContractsAndBodies() throws {
  let function = makeFunction(
    symbolID: "Core::at(_:_:)",
    name: "at",
    parameters: [
      parameter("values", type: arrayType(namedType("UInt8"))),
      parameter("index", type: namedType("Int")),
    ],
    returnType: namedType("UInt8"),
    annotations: try annotations(
      "//@ verify",
      "//@ requires index >= 0 && index < values.count",
      "//@ ensures \\result == values[index]"
    ),
    bodyTokens: ["{", "return", "values", "[", "index", "]", "}"]
  )

  let result = SemanticResolver().resolve(bundle(containing: function))
  #expect(result.succeeded)
  let functionIR = try #require(result.module?.functions.first)
  guard case .return(.some(let expression), _) = functionIR.body.first,
    case .subscriptAccess(let sequence, let index) = expression.kind
  else {
    Issue.record("Expected the selected function to resolve an immutable sequence subscript.")
    return
  }
  #expect(sequence.type == .sequence(.swiftUInt8))
  #expect(index.type == .swiftInt)
}

@Test
func failsClosedForUnresolvedNamesAndUnsupportedCalls() throws {
  let unknownName = makeFunction(
    symbolID: "Core::broken(_:Int)",
    name: "broken",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    bodyTokens: ["{", "return", "missing", "}"]
  )
  let call = makeFunction(
    symbolID: "Core::called(_:Int)",
    name: "called",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    bodyTokens: ["{", "return", "helper", "(", "value", ")", "}"]
  )

  let result = SemanticResolver().resolve(
    RawExtractionBundle(files: [sourceFile(path: "Broken.swift", declarations: [call, unknownName])])
  )
  #expect(result.module == nil)
  #expect(result.diagnostics.map(\.code) == [
    "semantic.call.unsupported",
    "semantic.name.unresolved",
  ])
  #expect(throws: SemanticResolutionError.self) {
    _ = try SemanticResolver().resolveOrThrow(bundle(containing: unknownName))
  }
}

@Test
func failsClosedForFrontendEligibilityIssues() throws {
  var function = makeFunction(
    symbolID: "Core::deferred(_:Int)",
    name: "deferred",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    bodyTokens: ["{", "return", "value", "}"]
  )
  function = RawDeclaration(
    symbolID: function.symbolID,
    kind: function.kind,
    name: function.name,
    qualifiedName: function.qualifiedName,
    parentSymbolID: function.parentSymbolID,
    callableSignature: function.callableSignature,
    annotations: function.annotations,
    selection: function.selection,
    body: function.body,
    eligibilityIssues: [
      RawEligibilityIssue(
        code: "syntax.deferStmt",
        message: "Deferred execution is outside the verification subset.",
        span: testSpan()
      )
    ],
    span: function.span
  )

  let result = SemanticResolver().resolve(bundle(containing: function))
  #expect(result.module == nil)
  #expect(result.diagnostics.map(\.code) == ["semantic.eligibility.syntax.deferStmt"])
}

@Test
func producesDeterministicSourceAndFunctionOrdering() throws {
  let alpha = makeFunction(
    symbolID: "Core::alpha(_:Int)",
    name: "alpha",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    bodyTokens: ["{", "return", "value", "}"]
  )
  let zeta = makeFunction(
    symbolID: "Core::zeta(_:Int)",
    name: "zeta",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    bodyTokens: ["{", "return", "value", "}"]
  )
  let raw = RawExtractionBundle(files: [
    sourceFile(path: "Zeta.swift", declarations: [zeta]),
    sourceFile(path: "Alpha.swift", declarations: [alpha]),
  ])

  let typed = try SemanticResolver().resolveOrThrow(raw)
  #expect(typed.sourceFiles.map(\.sourcePath) == ["Alpha.swift", "Zeta.swift"])
  #expect(typed.functions.map(\.symbolID) == ["Core::alpha(_:Int)", "Core::zeta(_:Int)"])

  let verification = try VerificationLowerer().lowerOrThrow(typed)
  #expect(verification.sourceFiles.map(\.sourcePath) == ["Alpha.swift", "Zeta.swift"])
  #expect(verification.functions.map(\.symbolID) == ["Core::alpha(_:Int)", "Core::zeta(_:Int)"])
}

private func bundle(containing declaration: RawDeclaration) -> RawExtractionBundle {
  RawExtractionBundle(files: [sourceFile(path: "Example.swift", declarations: [declaration])])
}

private func sourceFile(path: String, declarations: [RawDeclaration]) -> RawSourceFile {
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

private func makeFunction(
  symbolID: String,
  name: String,
  parameters: [RawParameter],
  returnType: RawTypeReference,
  annotations: [RawAnnotation],
  bodyTokens: [String]
) -> RawDeclaration {
  let span = testSpan()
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

private func parameter(_ name: String, type: RawTypeReference) -> RawParameter {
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

private func namedType(_ name: String) -> RawTypeReference {
  RawTypeReference(kind: .named, spelling: name, name: name)
}

private func arrayType(_ element: RawTypeReference) -> RawTypeReference {
  RawTypeReference(kind: .array, spelling: "[\(element.spelling)]", children: [element])
}

private func annotations(_ lines: String...) throws -> [RawAnnotation] {
  let parser = AnnotationParser()
  return try lines.compactMap { line in
    try parser.parse(line: line, placement: .declarationLeading, span: testSpan())
  }
}

private func syntax(for tokens: [String]) -> RawSyntaxNode {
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

private func testSpan() -> SourceSpan {
  SourceSpan(
    file: "Example.swift",
    start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
    end: SourcePosition(utf8Offset: 1, line: 1, column: 2)
  )
}
