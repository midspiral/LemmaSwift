// The resolve and lower stages read end to end: raw declarations become typed IR and
// then verification IR, together with the fail-closed paths that stop unusable input.
// The raw input is assembled by the builders in RawExtractionFixtures.swift.

import Foundation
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
    body: [
      .local(
        name: "next",
        isMutable: false,
        annotation: namedType("Int"),
        initializer: .binary(
          "+", .identifier("value", testSpan()), .integer(1, testSpan()), testSpan()),
        span: testSpan()
      ),
      .return(.identifier("next", testSpan()), testSpan()),
    ]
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
  #expect(verification.integerModel == .mathematical)
  #expect(verification.textProfile == .swiftStringASCIIWithoutCRV1)
  let verificationFunction = try #require(verification.functions.first)
  guard case .local(_, _, _, _, let initializer, _) = verificationFunction.body[0],
    case .binary(_, _, _, let requiresOverflowCheck, _) = initializer.kind
  else {
    Issue.record("Expected the local initializer to retain its checked arithmetic semantics.")
    return
  }
  #expect(requiresOverflowCheck)

  let checked = try VerificationLowerer(integerModel: .swiftChecked).lowerOrThrow(module)
  #expect(checked.integerModel == .swiftChecked)
  #expect(checked.textProfile == .swiftStringASCIIWithoutCRV1)
}

@Test
func carriesTheDirectSignedMinimumAsALiteralThroughTypedAndVerificationIR() throws {
  let function = makeFunction(
    symbolID: "Core::minimum()",
    name: "minimum",
    parameters: [],
    returnType: namedType("Int"),
    annotations: try annotations(
      "//@ pure",
      "//@ verify",
      "//@ ensures \\result == -9223372036854775808"
    ),
    body: [.return(.integer(Int64.min, testSpan()), testSpan())]
  )

  let typed = try SemanticResolver().resolveOrThrow(bundle(containing: function))
  let typedFunction = try #require(typed.functions.first)
  guard case .return(.some(let typedResult), _) = typedFunction.body.first,
    case .integerLiteral(let typedValue) = typedResult.kind
  else {
    Issue.record("Expected Int.min to reach Typed IR as one integer literal.")
    return
  }
  #expect(typedValue == Int64.min)

  let verification = try VerificationLowerer(integerModel: .swiftChecked).lowerOrThrow(typed)
  let verificationFunction = try #require(verification.functions.first)
  guard case .return(.some(let verificationResult), _) = verificationFunction.body.first,
    case .integerLiteral(let verificationValue) = verificationResult.kind
  else {
    Issue.record("Expected Int.min to reach Verification IR as one integer literal.")
    return
  }
  #expect(verificationValue == Int64.min)
}

@Test
func resolvesStaticIntegerBoundsAsFixedTypeLiterals() throws {
  let cases: [(typeName: String, member: String, value: Int64, type: SemanticType)] = [
    ("Int", "min", Int64.min, .swiftInt),
    ("Int", "max", Int64.max, .swiftInt),
    ("UInt8", "min", 0, .swiftUInt8),
    ("UInt8", "max", Int64(UInt8.max), .swiftUInt8),
  ]

  for boundary in cases {
    let spelling = "\(boundary.typeName).\(boundary.member)"
    let function = makeFunction(
      symbolID: "Core::\(boundary.typeName)\(boundary.member)()",
      name: "boundary",
      parameters: [],
      returnType: namedType(boundary.typeName),
      annotations: try annotations(
        "//@ verify",
        "//@ ensures \\result == \(spelling)"
      ),
      body: [
        .return(
          .member(.identifier(boundary.typeName, testSpan()), boundary.member, testSpan()),
          testSpan())
      ]
    )
    let typed = try SemanticResolver().resolveOrThrow(bundle(containing: function))
    let typedFunction = try #require(typed.functions.first)
    guard case .return(.some(let result), _) = typedFunction.body.first,
      case .integerLiteral(let value) = result.kind
    else {
      Issue.record("Expected \(spelling) to resolve as an integer literal.")
      continue
    }
    #expect(value == boundary.value)
    #expect(result.type == boundary.type)
  }
}

@Test
func rejectsStaticIntegerBoundWhenItsFixedTypeDoesNotMatchTheContext() throws {
  let function = makeFunction(
    symbolID: "Core::wrongBound()",
    name: "wrongBound",
    parameters: [],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    body: [
      .return(.member(.identifier("UInt8", testSpan()), "max", testSpan()), testSpan())
    ]
  )

  let result = SemanticResolver().resolve(bundle(containing: function))
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.type.mismatch" })
  #expect(!result.diagnostics.contains { $0.code == "semantic.name.unresolved" })
}

@Test
func surfacesARecordedLoweringFailureOnlyForSelectedDeclarations() throws {
  // Int.min magnitude folding is the frontend lowerer's job now; what the resolver owns is
  // surfacing a recorded failure at the selected declaration and nowhere else.
  let failure = CompilerDiagnostic(
    severity: .error,
    code: "semantic.expression.unsupported",
    message: "Expression token '9223372036854775809' is outside the verification subset.",
    span: testSpan()
  )
  var function = makeFunction(
    symbolID: "Core::tooSmall()",
    name: "tooSmall",
    parameters: [],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    body: []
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
    body: RawBody(status: .syntaxPreserved, syntax: nil, loweringFailure: failure),
    span: function.span
  )

  let result = SemanticResolver().resolve(bundle(containing: function))
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.expression.unsupported" })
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
    body: [
      .return(
        .subscriptAccess(
          .identifier("values", testSpan()), .identifier("index", testSpan()), testSpan()),
        testSpan())
    ]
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
    body: [.return(.identifier("missing", testSpan()), testSpan())]
  )
  let call = makeFunction(
    symbolID: "Core::called(_:Int)",
    name: "called",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    body: [
      .return(
        .call(
          .identifier("helper", testSpan()),
          [ParsedArgument(label: nil, value: .identifier("value", testSpan()))],
          testSpan()),
        testSpan())
    ]
  )

  let result = SemanticResolver().resolve(
    RawExtractionBundle(files: [
      sourceFile(path: "Broken.swift", declarations: [call, unknownName])
    ])
  )
  #expect(result.module == nil)
  #expect(
    result.diagnostics.map(\.code) == [
      "semantic.call.unknown",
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
    body: [.return(.identifier("value", testSpan()), testSpan())]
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
  #expect(result.diagnostics.map(\.code) == ["semantic.syntax.deferStmt"])
}

@Test
func preservesSourceDeclarationOrderWithinDeterministicFileOrder() throws {
  let alpha = makeFunction(
    symbolID: "Core::alpha(_:Int)",
    name: "alpha",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    body: [.return(.identifier("value", testSpan()), testSpan())],
    span: testSpan(file: "Alpha.swift", startUTF8Offset: 20)
  )
  let zeta = makeFunction(
    symbolID: "Core::zeta(_:Int)",
    name: "zeta",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    body: [.return(.identifier("value", testSpan()), testSpan())],
    span: testSpan(file: "Alpha.swift", startUTF8Offset: 10)
  )
  let omega = makeFunction(
    symbolID: "Core::omega(_:Int)",
    name: "omega",
    parameters: [parameter("value", type: namedType("Int"))],
    returnType: namedType("Int"),
    annotations: try annotations("//@ verify"),
    body: [.return(.identifier("value", testSpan()), testSpan())],
    span: testSpan(file: "Zeta.swift", startUTF8Offset: 10)
  )
  let raw = RawExtractionBundle(files: [
    sourceFile(path: "Zeta.swift", declarations: [omega]),
    // Raw fixtures need not arrive ordered; source offsets, rather than symbol spelling or array
    // insertion order, define the declaration order that semantic resolution restores.
    sourceFile(path: "Alpha.swift", declarations: [alpha, zeta]),
  ])

  let typed = try SemanticResolver().resolveOrThrow(raw)
  #expect(typed.sourceFiles.map(\.sourcePath) == ["Alpha.swift", "Zeta.swift"])
  #expect(typed.schemaVersion == 13)
  #expect(
    typed.functions.map(\.symbolID) == [
      "Core::zeta(_:Int)", "Core::alpha(_:Int)", "Core::omega(_:Int)",
    ]
  )
  let encodedTyped = try JSONEncoder().encode(typed)
  #expect(try JSONDecoder().decode(TypedModule.self, from: encodedTyped) == typed)
  let typedJSON = String(decoding: encodedTyped, as: UTF8.self)
  #expect(typedJSON.contains("\"declarations\""))
  #expect(!typedJSON.contains("\"datatypes\""))
  #expect(!typedJSON.contains("\"functions\""))

  let verification = try VerificationLowerer().lowerOrThrow(typed)
  #expect(verification.sourceFiles.map(\.sourcePath) == ["Alpha.swift", "Zeta.swift"])
  #expect(verification.schemaVersion == 15)
  #expect(
    verification.functions.map(\.symbolID) == [
      "Core::zeta(_:Int)", "Core::alpha(_:Int)", "Core::omega(_:Int)",
    ]
  )
  let encodedVerification = try JSONEncoder().encode(verification)
  #expect(
    try JSONDecoder().decode(VerificationModule.self, from: encodedVerification) == verification
  )
  let verificationJSON = String(decoding: encodedVerification, as: UTF8.self)
  #expect(verificationJSON.contains("\"declarations\""))
  #expect(!verificationJSON.contains("\"datatypes\""))
  #expect(!verificationJSON.contains("\"functions\""))
}
