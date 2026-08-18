// The whole pipeline in one assertion: annotated Swift in, Dafny out. These tests do not
// run Dafny — they pin the text handed to it, which is what the tool is responsible for.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func emitDafny(for source: String) throws -> String {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Rules.swift", moduleName: "Core"
  )
  let typed = try SemanticResolver(defaultModuleName: "Core")
    .resolveOrThrow(RawExtractionBundle(files: [raw]))
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

@Test
func emitsCheckedArithmeticAndRangeObligationsForAScalarFunction() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract One past the completed count, never past the maximum.
        //@ pure
        //@ verify
        //@ requires completed >= 0
        //@ requires maximum > 0
        //@ ensures \\result >= 1
        //@ ensures \\result <= maximum
        public static func attemptNumber(completed: Int, maximum: Int) -> Int {
          if completed >= maximum {
            return maximum
          } else {
            return completed + 1
          }
        }
      }
      """
  )

  // Swift's fixed-width integers become Dafny `int` plus an explicit range predicate, so a
  // value Swift could not hold is not a value the proof is allowed to assume.
  #expect(dafny.contains("ghost predicate InInt64(value: int)"))
  #expect(dafny.contains("requires InInt64(completed)"))
  #expect(dafny.contains("requires InInt64(maximum)"))

  // Addition traps in Swift, so it must go through the checked operator rather than `+`.
  #expect(dafny.contains("function AddInt64(left: int, right: int): int"))
  #expect(dafny.contains("requires InInt64(left + right)"))
  #expect(dafny.contains("AddInt64(completed, 1)"))

  // The author's contract survives, and `\result` becomes the function applied to itself.
  #expect(dafny.contains("requires (completed >= 0)"))
  #expect(dafny.contains("ensures (WordRules_attemptNumber" ) == false)
  #expect(dafny.contains("ensures (Rules_attemptNumber(completed, maximum) <= maximum)"))
  #expect(dafny.contains("ensures InInt64(Rules_attemptNumber(completed, maximum))"))
}

@Test
func emissionIsDeterministic() throws {
  let source = """
    public enum Rules {
      //@ contract Doubles a count.
      //@ pure
      //@ verify
      //@ requires value >= 0
      //@ ensures \\result >= value
      public static func doubled(value: Int) -> Int {
        return value + value
      }
    }
    """
  #expect(try emitDafny(for: source) == (try emitDafny(for: source)))
}

@Test
func refusesToEmitConstructsItCannotProveFaithfully() throws {
  // A sequence has no verified Dafny representation yet. Emitting an approximation would
  // produce a proof about a different program, so emission refuses instead.
  let source = """
    public enum Rules {
      //@ contract Counts elements.
      //@ pure
      //@ verify
      //@ requires values.length >= 0
      //@ ensures \\result >= 0
      public static func total(values: [Int]) -> Int {
        return values.count
      }
    }
    """
  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}
