// Precedence the body parser must match Swift on, because a disagreement is a silent
// reinterpretation, not a rejection: both parses stay Int-typed, so no type error catches it and
// a proof would be about a tree the program does not execute. These pin the cases the hand-written
// precedence table got wrong or nearly wrong (`&` misgrouped, and the unary cutoff coupled to it).
// The durable fix is to fold operators with SwiftOperators rather than maintain the table; these
// are its acceptance tests. They assert the resolved tree shape directly rather than a value, so a
// regression is caught structurally without running Dafny.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

private func topLevelOperator(of body: String) throws -> TypedBinaryOperator {
  let source = """
    //@ pure
    //@ verify
    //@ ensures \\result >= 0
    public func f(_ a: Int, _ b: Int, _ c: Int) -> Int { return \(body) }
    """
  let raw = SwiftSourceFrontend().parse(source: source, sourcePath: "F.swift", moduleName: "Core")
  let result = SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
  let module = try #require(result.module, "resolution failed for '\(body)'")
  let function = try #require(module.functions.first)
  for statement in function.body {
    if case .return(let expression?, _) = statement,
      case .binary(let op, _, _, _, _) = expression.kind
    {
      return op
    }
  }
  throw PrecedenceTestError.noReturnedBinary(body)
}

private enum PrecedenceTestError: Error { case noReturnedBinary(String) }

@Test
func bitwiseAndSharesMultiplicationPrecedence() throws {
  // Swift: `&` and `*` are one precedence group, left-associative → (a & b) * c, so the outer
  // operator is `*`. The table once placed `&` between `+` and `*`, folding a & (b * c) with `&`
  // outermost — a silent reinterpretation, since both trees are Int-typed.
  #expect(try topLevelOperator(of: "a & b * c") == .multiply)
}

@Test
func unaryBindsTighterThanBitwiseAnd() throws {
  // Swift: prefix `-` binds tighter than every infix → (-a) & b, so `&` is outermost. This is the
  // case that breaks if `&` moves up in precedence without raising the unary cutoff above it.
  #expect(try topLevelOperator(of: "-a & b") == .bitwiseAnd)
}

@Test
func shiftBindsTighterThanAddition() throws {
  // Swift: BitwiseShiftPrecedence is above AdditionPrecedence → a + (b << c), so `+` is outermost.
  #expect(try topLevelOperator(of: "a + b << c") == .add)
}

@Test
func multiplicationBindsTighterThanAddition() throws {
  #expect(try topLevelOperator(of: "a + b * c") == .add)
}
