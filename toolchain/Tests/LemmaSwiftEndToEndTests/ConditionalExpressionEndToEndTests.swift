// The conditional expression `condition ? thenValue : elseValue` (LS-06), in both places it may
// be written: a Swift body, where it lowers from `TernaryExprSyntax`, and a specification, where
// the dialect folds it between implication and disjunction. Both become one Parsed node and emit
// Dafny's identical `if condition then thenValue else elseValue`, so these pin the full path —
// grouping, typing, emission, and the evaluation-order rewrite a statement-form branch needs.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Conditional.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

private func emitDafny(_ source: String) throws -> String {
  let result = resolve(source)
  let typed = try #require(
    result.module, "\(result.diagnostics.map { "\($0.code): \($0.message)" })")
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

@Test
func ternaryInABodyEmitsDafnyIfThenElse() throws {
  // The one-line clamp LS-06 wanted to write, instead of an if/else statement pair.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result >= 0
    public func clampLow(_ x: Int) -> Int { return x >= 0 ? x : 0 }
    """
  )
  #expect(dafny.contains("if (x >= 0) then x else 0"))
}

@Test
func ternaryInAContractResolvesAndVerifiesTheSameShape() throws {
  // The register's own example: `\result == (input >= 0 ? input : 0)`, one ensures instead of
  // two paired implications.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == (x >= 0 ? x : 0)
    public func clampLow(_ x: Int) -> Int {
      if x >= 0 { return x } else { return 0 }
    }
    """
  )
  #expect(dafny.contains("if (x >= 0) then x else 0"))
}

@Test
func conditionalChainsFoldToTheRight() throws {
  // `a ? b : c ? d : e` is `a ? b : (c ? d : e)` — the else-branch owns a trailing conditional.
  let result = resolve(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == (x > 0 ? 1 : x < 0 ? -1 : 0)
    public func signum(_ x: Int) -> Int {
      if x > 0 { return 1 }
      if x < 0 { return -1 }
      return 0
    }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
}

@Test
func implicationBindsLooserThanTheConditional() throws {
  // `p ==> a ? b : c` reads the conditional as the consequent; the implication stays outermost.
  let result = resolve(
    """
    //@ pure
    //@ verify
    //@ ensures x >= 0 ==> (\\result == (x > 5 ? 5 : x))
    public func clampHigh(_ x: Int) -> Int {
      if x > 5 { return 5 }
      return x
    }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
}

@Test
func conditionMustBeBoolean() {
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ x: Int) -> Int { return x ? 1 : 0 }
    """
  )
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.type.mismatch" })
}

@Test
func branchesMustAgreeOnOneType() {
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ flag: Bool) -> Int { return flag ? 1 : true }
    """
  )
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.type.mismatch" })
}

@Test
func literalBranchesInheritTheContextType() throws {
  // Both arms are literals; the expected type from the return context reaches them.
  let result = resolve(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == 1 || \\result == 0
    public func indicator(_ flag: Bool) -> Int { return flag ? 1 : 0 }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
}

@Test
func statementFormBranchesEvaluateOnlyWhenTaken() throws {
  // A branch containing a method-form call cannot be hoisted out of the conditional — that
  // would run it unconditionally. It becomes a guarded temporary, like short-circuit `&&`.
  let dafny = try emitDafny(
    """
    //@ verify
    //@ requires bound >= 0
    public func walked(_ bound: Int) -> Int {
      var index = 0
      //@ invariant index <= bound
      //@ decreases bound - index
      while index < bound {
        index = index + 1
      }
      return index
    }

    //@ verify
    //@ requires bound >= 0
    public func pick(_ flag: Bool, _ bound: Int) -> Int {
      let value = flag ? walked(bound) : 0
      return value
    }
    """
  )
  // walked is a loop-bearing method, so its call is statement-form: the conditional must lower
  // to an if/else assigning a temporary, with the call inside the taken branch only.
  #expect(dafny.contains("if flag {"))
  #expect(!dafny.contains("if flag then"))
}
