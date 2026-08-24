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
  let rawValue = enumSwitchPipeline(
    """
    enum Code: Int { case ok = 200 }
    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(
    rawValue.diagnostics.contains {
      $0.code == "semantic.enum.inheritance" || $0.code == "semantic.enum.raw-value"
    }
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
