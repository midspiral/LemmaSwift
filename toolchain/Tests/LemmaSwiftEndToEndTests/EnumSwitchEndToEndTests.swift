import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func enumSwitchPipeline(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "Mode.swift",
    moduleName: "Core"
  )
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

private func enumSwitchDafny(
  _ source: String,
  integerModel: VerificationIntegerModel = .mathematical
) throws -> String {
  let result = enumSwitchPipeline(source)
  guard let typed = result.module else {
    throw EnumSwitchTestError.missingModule(
      result.diagnostics.map { "\($0.code): \($0.message)" }
    )
  }
  let lowered = try VerificationLowerer(integerModel: integerModel).lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

@Test
func emitsAssociatedValueConstructorsAndPatternBindings() throws {
  let dafny = try enumSwitchDafny(
    """
    public enum Event: Equatable, Sendable {
      case idle
      case value(Int)
      case pair(left: Int, right: Int)
      case ignored(Int, Int)
    }

    public enum OtherEvent: Equatable, Sendable {
      case count(Int)
    }

    //@ contract Constructs a context-typed associated-value case.
    //@ pure
    //@ verify
    //@ ensures \\result == Event.value(value)
    public func valueEvent(_ value: Int) -> Event {
      return .value(value)
    }

    //@ contract Constructs a qualified case with argument labels.
    //@ pure
    //@ verify
    public func pairEvent(_ left: Int, _ right: Int) -> Event {
      return Event.pair(left: left, right: right)
    }

    //@ contract Destructures every associated-value spelling in the supported subset.
    //@ pure
    //@ verify
    public func eventScore(_ event: Event) -> Int {
      switch event {
      case .idle:
        return 0
      case .value(let value):
        return value
      case let .pair(left: left, right: right):
        return left + right
      case .ignored(_, let value):
        return value
      }
    }

    //@ contract Exercises statement-form payload pattern emission.
    //@ verify
    public func mutableEventScore(_ event: Event) -> Int {
      var score = 0
      switch event {
      case .idle:
        score = 0
      case .value(let value):
        score = value
      case let .pair(left, right):
        score = left + right
      case .ignored(_, let value):
        score = value
      }
      return score
    }

    //@ contract Ensures constructor field names remain scoped across enum datatypes.
    //@ pure
    //@ verify
    public func otherEventScore(_ event: OtherEvent) -> Int {
      switch event {
      case .count(let value):
        return value
      }
    }
    """
  )

  #expect(dafny.contains("Event_value(case1Value0: int)"))
  #expect(dafny.contains("Event_pair(case2Value0: int, case2Value1: int)"))
  #expect(dafny.contains("Event_value(value)"))
  #expect(dafny.contains("Event_pair(left, right)"))
  #expect(dafny.contains("Event_ignored(_, value)"))
  #expect(dafny.contains("method mutableEventScore"))
  #expect(dafny.contains("OtherEvent_count(case0Value0: int)"))
  let verification = try verifyEnumSwitchDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func preservesCheckedIntegerBoundsAcrossAssociatedValues() throws {
  let dafny = try enumSwitchDafny(
    """
    public enum ByteEvent: Equatable, Sendable {
      case idle
      case byte(UInt8)
    }

    //@ contract Wraps a bounded Swift integer.
    //@ pure
    //@ verify
    public func byteEvent(_ value: UInt8) -> ByteEvent {
      return .byte(value)
    }

    //@ contract Recovers the payload without widening its Swift type.
    //@ pure
    //@ verify
    public func byteValue(_ event: ByteEvent) -> UInt8 {
      switch event {
      case .idle:
        return 0
      case .byte(let value):
        return value
      }
    }
    """,
    integerModel: .swiftChecked
  )

  #expect(dafny.contains("least predicate ValidByteEvent(subject: ByteEvent)"))
  #expect(dafny.contains("case ByteEvent_byte(case1Value0) =>"))
  #expect(dafny.contains("InUInt8(case1Value0)"))
  #expect(dafny.contains("requires (ValidByteEvent(event))"))
  let verification = try verifyEnumSwitchDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

private func verifyEnumSwitchDafny(_ text: String) throws -> DafnyProcessResult {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-enum-switch-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try text.write(
    to: root.appendingPathComponent("Generated.dfy"),
    atomically: true,
    encoding: .utf8
  )
  let configuration = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Generated.dfy"]

  [options]
  allow-warnings = false
  """.write(to: configuration, atomically: true, encoding: .utf8)
  return try DafnyRunner().verify(configurationURL: configuration)
}

@Test
func injectsNonOptionalValuesIntoOptionalContexts() throws {
  let source = """
    public enum Mode: Equatable, Sendable {
      case idle
      case active
    }

    //@ contract Promotes an integer literal into the optional result.
    //@ pure
    //@ verify
    //@ ensures \\result == 1
    public func optionalInteger() -> Int? {
      return 1
    }

    //@ contract Promotes through every optional layer in the contextual result type.
    //@ pure
    //@ verify
    //@ ensures \\result == 3
    public func doublyOptionalInteger() -> Int?? {
      return 3
    }

    //@ contract Promotes a context-typed enum case into the optional result.
    //@ pure
    //@ verify
    //@ ensures \\result == Mode.active
    public func optionalImplicitMode() -> Mode? {
      return .active
    }

    //@ contract Promotes a qualified enum case into the optional result.
    //@ pure
    //@ verify
    //@ ensures \\result == Mode.idle
    public func optionalQualifiedMode() -> Mode? {
      return Mode.idle
    }

    //@ contract Leaves an already-optional value unchanged.
    //@ pure
    //@ verify
    //@ ensures \\result == value
    public func preservedOptional(_ value: Int?) -> Int? {
      return value
    }

    //@ contract Keeps nil as the absent optional value.
    //@ pure
    //@ verify
    //@ ensures \\result == nil
    public func absentInteger() -> Int? {
      return nil
    }

    //@ contract Promotes a single-expression body after implicit-return normalization.
    //@ pure
    //@ verify
    //@ ensures \\result == 2
    public func implicitOptionalInteger() -> Int? {
      2
    }
    """

  let resolution = enumSwitchPipeline(source)
  let typed = try #require(
    resolution.module,
    Comment(rawValue: resolution.diagnostics.map { "\($0.code): \($0.message)" }.joined(separator: "\n"))
  )
  let encodedTyped = try JSONEncoder().encode(typed)
  #expect(try JSONDecoder().decode(TypedModule.self, from: encodedTyped) == typed)

  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  let encodedVerification = try JSONEncoder().encode(lowered)
  #expect(try JSONDecoder().decode(VerificationModule.self, from: encodedVerification) == lowered)

  let dafny = try DafnyBackend().emit(lowered)
  #expect(dafny.contains("Some(1)"))
  #expect(dafny.contains("Some(Some(3))"))
  #expect(dafny.contains("Some(Mode_active())"))
  #expect(dafny.contains("Some(Mode_idle())"))
  #expect(dafny.contains("Some(2)"))
  #expect(dafny.contains("function preservedOptional(value: Option<int>): Option<int>"))
  #expect(dafny.contains("function absentInteger(): Option<int>"))
  let verification = try verifyEnumSwitchDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func emitsPayloadFreeEnumsCasesAndExhaustiveSwitches() throws {
  let dafny = try enumSwitchDafny(
    """
    public enum Mode: Equatable, Sendable {
      case idle
      case running
      case paused
    }

    //@ contract Classifies every mode through an exhaustive switch.
    //@ pure
    //@ verify
    //@ ensures \\result >= 0 && \\result <= 1
    public func modeScore(_ mode: Mode) -> Int {
      switch mode {
      case .idle:
        return 0
      case .running, Mode.paused:
        return 1
      }
    }

    //@ contract Constructs a context-typed enum case.
    //@ pure
    //@ verify
    //@ ensures \\result == Mode.idle
    public func idleMode() -> Mode {
      return .idle
    }

    //@ contract Exercises statement-form match emission.
    //@ verify
    //@ ensures \\result >= 1 && \\result <= 2
    public func mutableModeScore(_ mode: Mode) -> Int {
      var score = 1
      switch mode {
      case .idle:
        score = 1
      default:
        score = 2
      }
      return score
    }
    """
  )

  #expect(
    dafny.contains(
      "datatype Mode = Mode_idle | Mode_running | Mode_paused"
    )
  )
  #expect(dafny.contains("match mode {"))
  #expect(dafny.contains("case Mode_idle =>"))
  #expect(dafny.contains("case Mode_running =>"))
  #expect(dafny.contains("case Mode_paused =>"))
  #expect(dafny.contains("function idleMode(): Mode"))
  #expect(dafny.contains("Mode_idle"))
  #expect(dafny.contains("method mutableModeScore"))
  #expect(dafny.contains("case _ =>"))
  let verification = try verifyEnumSwitchDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func resolvesIntegerRawValuesAndVerifiesSynthesizedOperations() throws {
  let source = """
    public enum Status: Int, Equatable, Sendable {
      case missing = -1,
           idle,
           active = 4,
           paused
    }

    //@ contract Projects the exact integer assigned by Swift.
    //@ pure
    //@ verify
    //@ ensures \\result == status.rawValue
    public func statusRawValue(_ status: Status) -> Int {
      return status.rawValue
    }

    //@ contract Reconstructs every existing case through Swift's failable initializer.
    //@ pure
    //@ verify
    //@ ensures \\result == Status(status.rawValue)
    public func rebuildStatus(_ status: Status) -> Status? {
      return Status(rawValue: status.rawValue)
    }

    //@ contract Projects a qualified case directly.
    //@ pure
    //@ verify
    //@ ensures \\result == -1
    public func missingRawValue() -> Int {
      return Status.missing.rawValue
    }
    """

  let resolution = enumSwitchPipeline(source)
  let typed = try #require(resolution.module)
  let status = try #require(typed.datatypes.first { $0.qualifiedName == "Status" })
  #expect(status.rawType == .swiftInt)
  #expect(status.enumCases.map(\.rawValue) == [.integer(-1), .integer(0), .integer(4), .integer(5)])
  let encodedTyped = try JSONEncoder().encode(typed)
  #expect(try JSONDecoder().decode(TypedModule.self, from: encodedTyped) == typed)

  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  let loweredStatus = try #require(
    lowered.datatypes.first { $0.qualifiedName == "Status" }
  )
  #expect(loweredStatus.rawType == .boundedInteger(bits: 64, signed: true))
  #expect(
    loweredStatus.enumCases.map(\.rawValue) == [.integer(-1), .integer(0), .integer(4), .integer(5)])
  let encodedVerification = try JSONEncoder().encode(lowered)
  #expect(
    try JSONDecoder().decode(VerificationModule.self, from: encodedVerification) == lowered
  )

  let dafny = try DafnyBackend().emit(lowered)
  #expect(dafny.contains("match status { case Status_missing => (-1)"))
  #expect(dafny.contains("then Some(Status_missing)"))
  #expect(dafny.contains("then Some(Status_paused) else None"))
  let verification = try verifyEnumSwitchDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func verifiesUInt8RawEnumsUnderCheckedIntegerSemantics() throws {
  let dafny = try enumSwitchDafny(
    """
    enum ByteCode: UInt8, Equatable {
      case zero
      case high = 255
    }

    //@ contract Projects a bounded raw value.
    //@ pure
    //@ verify
    //@ ensures \\result >= 0 && \\result <= 255
    func byteRawValue(_ code: ByteCode) -> UInt8 {
      return code.rawValue
    }

    //@ contract Applies the synthesized failable initializer.
    //@ pure
    //@ verify
    func byteCode(_ raw: UInt8) -> ByteCode? {
      return ByteCode(rawValue: raw)
    }
    """,
    integerModel: .swiftChecked
  )

  #expect(dafny.contains("datatype ByteCode = ByteCode_zero | ByteCode_high"))
  #expect(dafny.contains("case ByteCode_high => 255"))
  #expect(dafny.contains("InUInt8"))
  let verification = try verifyEnumSwitchDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func reachesRawEnumNamedOnlyBySynthesizedInitializer() throws {
  let dafny = try enumSwitchDafny(
    """
    enum Code: Swift.Int { case zero, one }

    //@ contract Recognizes exactly the integers assigned to Code.
    //@ pure
    //@ verify
    func isCode(_ raw: Int) -> Bool {
      return Code(rawValue: raw) != nil
    }
    """
  )

  #expect(dafny.contains("datatype Code = Code_zero | Code_one"))
  #expect(dafny.contains("then Some(Code_zero)"))
  let verification = try verifyEnumSwitchDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func rejectsRawEnumFormsWhoseSwiftMeaningIsNotRepresented() {
  let expression = enumSwitchPipeline(
    """
    enum Code: Int { case answer = 40 + 2 }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(expression.diagnostics.contains { $0.code == "semantic.enum.raw-value-expression" })

  let hexadecimal = enumSwitchPipeline(
    """
    enum Code: Int { case answer = 0x2A; case zero = 0 }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(hexadecimal.diagnostics.contains { $0.code == "semantic.enum.raw-value-expression" })

  let duplicate = enumSwitchPipeline(
    """
    enum Code: Int { case first = 1; case second = 1 }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(duplicate.diagnostics.contains { $0.code == "semantic.enum.duplicate-raw-value" })

  let outOfRange = enumSwitchPipeline(
    """
    enum Code: UInt8 { case tooLarge = 256 }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(outOfRange.diagnostics.contains { $0.code == "semantic.enum.raw-value-range" })

  let overflow = enumSwitchPipeline(
    """
    enum Code: Int { case maximum = 9223372036854775807; case overflow }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(overflow.diagnostics.contains { $0.code == "semantic.enum.raw-value-overflow" })

  let associatedValue = enumSwitchPipeline(
    """
    enum Code: Int { case payload(Int) }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(
    associatedValue.diagnostics.contains { $0.code == "semantic.enum.raw-associated-value" }
  )

  let wrongInitializerLabel = enumSwitchPipeline(
    """
    enum Code: Int { case zero }
    //@ verify
    func code(_ raw: Int) -> Code? { Code(value: raw) }
    """
  )
  #expect(
    wrongInitializerLabel.diagnostics.contains {
      $0.code == "semantic.enum.raw-initializer-label"
    }
  )

  let wrongInitializerType = enumSwitchPipeline(
    """
    enum Code: Int { case zero }
    //@ verify
    func code(_ raw: Bool) -> Code? { Code(rawValue: raw) }
    """
  )
  #expect(wrongInitializerType.diagnostics.contains { $0.code == "semantic.type.mismatch" })
}

@Test
func rejectsNonExhaustiveAndDuplicateEnumSwitchCases() {
  let nonExhaustive = enumSwitchPipeline(
    """
    enum Mode { case idle, running }
    //@ verify
    func score(_ mode: Mode) -> Int {
      switch mode {
      case .idle: return 0
      }
    }
    """
  )
  #expect(nonExhaustive.diagnostics.contains { $0.code == "semantic.switch.non-exhaustive" })

  let duplicate = enumSwitchPipeline(
    """
    enum Mode { case idle, running }
    //@ verify
    func score(_ mode: Mode) -> Int {
      switch mode {
      case .idle: return 0
      case .idle: return 1
      case .running: return 2
      }
    }
    """
  )
  #expect(duplicate.diagnostics.contains { $0.code == "semantic.switch.duplicate-case" })

  let wrongEnum = enumSwitchPipeline(
    """
    enum Mode { case idle, running }
    enum Other { case idle }
    //@ verify
    func score(_ mode: Mode) -> Int {
      switch mode {
      case Other.idle: return 0
      case .running: return 1
      }
    }
    """
  )
  #expect(wrongEnum.diagnostics.contains { $0.code == "semantic.switch.wrong-enum" })

  let bareBinding = enumSwitchPipeline(
    """
    enum Mode { case idle }
    //@ verify
    func score(_ mode: Mode) -> Int {
      switch mode {
      case idle: return 0
      }
    }
    """
  )
  #expect(
    bareBinding.diagnostics.contains { $0.code == "semantic.switch.bare-binding-pattern" }
  )
}

@Test
func rejectsUnsupportedEnumFormsButIgnoresUnreachableOnes() {
  let unsupportedRawType = enumSwitchPipeline(
    """
    enum Code: Character { case ok = "o" }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(
    unsupportedRawType.diagnostics.contains { $0.code == "semantic.enum.raw-type" }
  )

  let generic = enumSwitchPipeline(
    """
    enum Box<Value> { case value(Value) }
    //@ verify
    func identity(_ box: Box<Int>) -> Box<Int> { box }
    """
  )
  #expect(!generic.succeeded)

  let indirect = enumSwitchPipeline(
    """
    indirect enum List { case end; case next(Int, List) }
    //@ verify
    func identity(_ list: List) -> List { list }
    """
  )
  #expect(indirect.diagnostics.contains { $0.code == "semantic.enum.indirect" })

  let defaulted = enumSwitchPipeline(
    """
    enum Event { case value(Int = 0) }
    //@ verify
    func identity(_ event: Event) -> Event { event }
    """
  )
  #expect(defaulted.diagnostics.contains { $0.code == "semantic.enum.associated-default" })

  let unreachable = enumSwitchPipeline(
    """
    enum AppEvent<Value> { case value(Value) }
    //@ verify
    func identity(_ value: Int) -> Int { value }
    """
  )
  #expect(unreachable.succeeded)
}

@Test
func diagnosesInvalidAssociatedValueConstructionAndPatterns() {
  let missingArguments = enumSwitchPipeline(
    """
    enum Event { case value(Int) }
    //@ verify
    func event() -> Event { return .value }
    """
  )
  #expect(
    missingArguments.diagnostics.contains { $0.code == "semantic.enum-case.missing-arguments" }
  )

  let wrongConstructor = enumSwitchPipeline(
    """
    enum Event { case pair(left: Int, right: Int) }
    //@ verify
    func event() -> Event { Event.pair(wrong: 1) }
    """
  )
  #expect(wrongConstructor.diagnostics.contains { $0.code == "semantic.enum-case.arity" })

  let wrongLabel = enumSwitchPipeline(
    """
    enum Event { case value(number: Int) }
    //@ verify
    func event() -> Event { Event.value(wrong: 1) }
    """
  )
  #expect(wrongLabel.diagnostics.contains { $0.code == "semantic.enum-case.argument-label" })

  let wrongPayloadType = enumSwitchPipeline(
    """
    enum Event { case value(Int) }
    //@ verify
    func event() -> Event { return .value(true) }
    """
  )
  #expect(wrongPayloadType.diagnostics.contains { $0.code == "semantic.type.mismatch" })

  let wrongPatternArity = enumSwitchPipeline(
    """
    enum Event { case value(Int) }
    //@ verify
    func score(_ event: Event) -> Int {
      switch event { case .value: return 0 }
    }
    """
  )
  #expect(
    wrongPatternArity.diagnostics.contains { $0.code == "semantic.switch.associated-arity" }
  )

  let calledPayloadFreeCase = enumSwitchPipeline(
    """
    enum Event { case idle }
    //@ verify
    func event() -> Event { return Event.idle() }
    """
  )
  #expect(
    calledPayloadFreeCase.diagnostics.contains {
      $0.code == "semantic.enum-case.unexpected-call"
    }
  )

  let payloadPatternOnPayloadFreeCase = enumSwitchPipeline(
    """
    enum Event { case idle }
    //@ verify
    func score(_ event: Event) -> Int {
      switch event { case .idle(): return 0 }
    }
    """
  )
  #expect(
    payloadPatternOnPayloadFreeCase.diagnostics.contains {
      $0.code == "semantic.switch.unexpected-associated-pattern"
    }
  )

  let wrongPatternLabel = enumSwitchPipeline(
    """
    enum Event { case value(number: Int) }
    //@ verify
    func score(_ event: Event) -> Int {
      switch event { case .value(wrong: let value): return value }
    }
    """
  )
  #expect(
    wrongPatternLabel.diagnostics.contains { $0.code == "semantic.switch.associated-label" }
  )

  let mutablePattern = enumSwitchPipeline(
    """
    enum Event { case value(Int) }
    //@ verify
    func score(_ event: Event) -> Int {
      switch event { case .value(var value): return value }
    }
    """
  )
  #expect(mutablePattern.diagnostics.contains { $0.code == "semantic.switch.mutable-binding" })

  let valuePattern = enumSwitchPipeline(
    """
    enum Event { case value(Int) }
    //@ verify
    func score(_ event: Event) -> Int {
      switch event { case .value(value): return value }
    }
    """
  )
  #expect(valuePattern.diagnostics.contains { $0.code == "semantic.switch.value-pattern" })

  let nestedBinding = enumSwitchPipeline(
    """
    enum Event { case value(Int) }
    //@ verify
    func score(_ event: Event) -> Int {
      switch event { case let .value(let value): return value }
    }
    """
  )
  #expect(nestedBinding.diagnostics.contains { $0.code == "semantic.switch.nested-binding" })

  let groupedPattern = enumSwitchPipeline(
    """
    enum Event { case idle; case value(Int) }
    //@ verify
    func score(_ event: Event) -> Int {
      switch event { case .value(let value), .idle: return value }
    }
    """
  )
  #expect(
    groupedPattern.diagnostics.contains {
      $0.code == "semantic.switch.grouped-associated-pattern"
    }
  )
}

@Test
func reachesAnEnumNamedOnlyByQualifiedCaseExpressions() throws {
  let dafny = try enumSwitchDafny(
    """
    enum Mode: Equatable {
      case idle, running
      //@ verify
      static func score(_ value: Int) -> Int { return value }
    }
    struct Namespace {
      enum NestedMode: Equatable { case idle, running }
    }
    //@ verify
    func modesDiffer() -> Bool {
      return Mode.idle != Mode.running
    }
    //@ verify
    func callsEnumStaticMethod() -> Int {
      return Mode.score(1)
    }
    //@ verify
    func nestedModesDiffer() -> Bool {
      return Namespace.NestedMode.idle != Namespace.NestedMode.running
    }
    """
  )
  #expect(dafny.contains("datatype Mode = Mode_idle | Mode_running"))
  #expect(dafny.contains("(Mode_idle() != Mode_running())"))
  #expect(dafny.contains("function Mode_score(value: int): int"))
  #expect(
    dafny.contains(
      "(Namespace_NestedMode_idle() != Namespace_NestedMode_running())"
    )
  )
}

private enum EnumSwitchTestError: Error, CustomStringConvertible {
  case missingModule([String])

  var description: String {
    switch self {
    case .missingModule(let diagnostics): diagnostics.joined(separator: " | ")
    }
  }
}
