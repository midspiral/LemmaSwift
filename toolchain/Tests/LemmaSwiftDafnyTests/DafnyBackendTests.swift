import LemmaSwiftCompiler
import Testing

@testable import LemmaSwiftDafny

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
func sharedPreludeDefinitionsMatchLemmaScriptNamesAndContracts() {
  var requirements = DafnyPreludeRequirements()
  requirements.requireOptional()
  requirements.requireTruncatingDivision()
  requirements.requireTruncatingRemainder()

  let prelude = DafnyPrelude.render(requirements)
  #expect(prelude.contains("datatype Option<T> = None | Some(value: T)"))
  #expect(
    prelude.contains(
      """
      function JSTruncDiv(a: int, b: int): int
        requires b != 0
      {
        var q := (if a < 0 then -a else a) / (if b < 0 then -b else b);
        if (a < 0) != (b < 0) then -q else q
      }
      """
    ))
  #expect(
    prelude.contains(
      """
      function JSRem(a: int, b: int): int
        requires b != 0
      {
        var r := (if a < 0 then -a else a) % (if b < 0 then -b else b);
        if a < 0 then -r else r
      }
      """
    ))
}

@Test
func ordinaryCheckedHelpersConstrainEveryOperandAndTheirResult() {
  let int64 = DafnyIntegerType(bits: 64, isSigned: true)
  var requirements = DafnyPreludeRequirements()
  for operation in [
    DafnyCheckedOperator.Operation.add,
    .subtract,
    .multiply,
    .negate,
  ] {
    requirements.require(DafnyCheckedOperator(operation: operation, type: int64))
  }

  let prelude = DafnyPrelude.render(requirements)
  for (name, symbol) in [("Add", "+"), ("Subtract", "-"), ("Multiply", "*")] {
    #expect(
      prelude.contains(
        """
        function \(name)Int64(left: int, right: int): int
          requires InInt64(left)
          requires InInt64(right)
          requires InInt64(left \(symbol) right)
        """
      )
    )
  }
  #expect(
    prelude.contains(
      """
      function NegateInt64(value: int): int
        requires InInt64(value)
        requires InInt64(-value)
      """
    )
  )
}

@Test
func checkedDivisionAndRemainderWrapTheSharedSwiftSemantics() {
  let int64 = DafnyIntegerType(bits: 64, isSigned: true)
  var requirements = DafnyPreludeRequirements()
  requirements.require(DafnyCheckedOperator(operation: .divide, type: int64))
  requirements.require(DafnyCheckedOperator(operation: .remainder, type: int64))

  let prelude = DafnyPrelude.render(requirements)
  #expect(prelude.contains("function JSTruncDiv(a: int, b: int): int"))
  #expect(prelude.contains("function JSRem(a: int, b: int): int"))
  #expect(prelude.contains("JSTruncDiv(left, right)"))
  #expect(prelude.contains("JSRem(left, right)"))
  #expect(!prelude.contains("function AbsInt"))
}

@Test
func emitsOnlyProvenanceForAModuleWithNothingToProve() throws {
  let module = VerificationModule(name: "Core", sourceFiles: [])
  let dafny = try DafnyBackend().emit(module)
  let plan = try DafnyBackend().emissionPlan(module)

  #expect(dafny.contains("// Module: Core"))
  #expect(dafny.contains("// Text profile: swiftStringASCIIWithoutCRV1."))
  #expect(plan.textProfile == .swiftStringASCIIWithoutCRV1)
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
    body: [
      .return(
        VerificationExpression(kind: .booleanLiteral(true), type: .boolean, span: span),
        span: span
      )
    ],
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
