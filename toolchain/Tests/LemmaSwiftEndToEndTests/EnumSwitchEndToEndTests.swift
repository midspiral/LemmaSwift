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

private func enumSwitchDafny(_ source: String) throws -> String {
  let result = enumSwitchPipeline(source)
  guard let typed = result.module else {
    throw EnumSwitchTestError.missingModule(
      result.diagnostics.map { "\($0.code): \($0.message)" }
    )
  }
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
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
func rejectsReachableAssociatedAndRawValueEnumsButIgnoresUnreachableOnes() {
  let associated = enumSwitchPipeline(
    """
    enum Event { case value(Int) }
    //@ verify
    func identity(_ event: Event) -> Event { event }
    """
  )
  #expect(associated.diagnostics.contains { $0.code == "semantic.enum.associated-values" })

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

  let unreachable = enumSwitchPipeline(
    """
    enum AppEvent { case value(Int) }
    //@ verify
    func identity(_ value: Int) -> Int { value }
    """
  )
  #expect(unreachable.succeeded)
}

@Test
func reachesAnEnumNamedOnlyByQualifiedCaseExpressions() throws {
  let dafny = try enumSwitchDafny(
    """
    enum Mode: Equatable { case idle, running }
    struct Namespace {
      enum NestedMode: Equatable { case idle, running }
    }
    //@ verify
    func modesDiffer() -> Bool {
      return Mode.idle != Mode.running
    }
    //@ verify
    func nestedModesDiffer() -> Bool {
      return Namespace.NestedMode.idle != Namespace.NestedMode.running
    }
    """
  )
  #expect(dafny.contains("datatype Mode = Mode_idle | Mode_running"))
  #expect(dafny.contains("(Mode_idle() != Mode_running())"))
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
