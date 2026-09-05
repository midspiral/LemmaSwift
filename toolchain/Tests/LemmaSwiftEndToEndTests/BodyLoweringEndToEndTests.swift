// What lowering bodies from the operator-folded syntax tree buys, pinned. Structure now comes
// from SwiftParser and SwiftOperators, so grouping is Swift's own: precedence cases the
// hand-written token grammar got wrong are correct by construction, idiomatic spellings it
// rejected are accepted, and text Swift itself refuses to group is refused here too instead of
// being assigned an invented meaning.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Body.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

private func firstBody(_ source: String) throws -> [TypedStatement] {
  let result = resolve(source)
  let module = try #require(
    result.module,
    "resolution failed: \(result.diagnostics.map { "\($0.code): \($0.message)" })"
  )
  return try #require(module.functions.first).body
}

private func returnedTopOperator(_ body: String) throws -> TypedBinaryOperator {
  let statements = try firstBody(
    """
    //@ pure
    //@ verify
    //@ ensures \\result >= 0
    public func f(_ a: Int, _ b: Int, _ c: Int) -> Int { return \(body) }
    """
  )
  for statement in statements {
    if case .return(let expression?, _) = statement,
      case .binary(let op, _, _, _, _) = expression.kind
    {
      return op
    }
  }
  throw BodyLoweringTestError.noReturnedBinary(body)
}

private enum BodyLoweringTestError: Error { case noReturnedBinary(String) }

// MARK: - Precedence is Swift's, by construction

@Test
func bitwiseAndSharesMultiplicationPrecedence() throws {
  // Swift folds (a & b) * c — `&` and `*` share MultiplicationPrecedence. The retired token
  // grammar placed `&` between `+` and `*` and silently proved the other tree.
  #expect(try returnedTopOperator("a & b * c") == .multiply)
}

@Test
func unaryBindsTighterThanEveryInfixOperator() throws {
  #expect(try returnedTopOperator("-a & b") == .bitwiseAnd)
  #expect(try returnedTopOperator("-a + b") == .add)
}

@Test
func shiftBindsTighterThanAddition() throws {
  #expect(try returnedTopOperator("a + b << c") == .add)
}

@Test
func nonAssociativeShiftSequenceIsRefusedNotReinterpreted() throws {
  // swiftc rejects `1 << 2 << 3`: BitwiseShiftPrecedence is non-associative. The retired
  // grammar folded it left anyway, assigning a meaning to text Swift refuses.
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f() -> Int { return 1 << 2 << 3 }
    """
  )
  #expect(!result.succeeded)
  let failure = try #require(
    result.diagnostics.first { $0.code == "semantic.expression.unsupported" })
  #expect(failure.message.contains("non-associative"))
}

@Test
func unknownOperatorsAreRefusedWithTheResolverNamingThem() throws {
  // `??` folds — it is a standard Swift operator — so refusal happens at resolution with a
  // diagnostic that names the operator, not as a parse failure.
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ a: Int?, _ b: Int) -> Int { return a ?? b }
    """
  )
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.binary.unsupported" })
}

// MARK: - Idiomatic spellings the token grammar rejected

@Test
func arrayLiteralsAcceptTrailingCommasAndNewlines() throws {
  let statements = try firstBody(
    """
    //@ pure
    //@ verify
    //@ ensures \\result.length == 3
    public func triple() -> [Int] {
      return [
        1,
        2,
        3,
      ]
    }
    """
  )
  guard case .return(let expression?, _) = statements.first,
    case .sequenceLiteral(let elements) = expression.kind
  else {
    Issue.record("Expected a returned array literal.")
    return
  }
  #expect(elements.count == 3)
}

@Test
func directIntMinimumLiteralLowersAsOneLiteral() throws {
  let statements = try firstBody(
    """
    //@ pure
    //@ verify
    public func minimum() -> Int { return -9_223_372_036_854_775_808 }
    """
  )
  guard case .return(let expression?, _) = statements.first,
    case .integerLiteral(let value) = expression.kind
  else {
    Issue.record("Expected Int.min to lower as one integer literal.")
    return
  }
  #expect(value == Int64.min)
}

@Test
func parenthesizedOrOverflowingMagnitudesStayRefused() {
  for body in ["-(9223372036854775808)", "-9223372036854775809"] {
    let result = resolve(
      """
      //@ pure
      //@ verify
      public func f() -> Int { return \(body) }
      """
    )
    #expect(!result.succeeded, "expected \(body) to be refused")
    #expect(result.diagnostics.contains { $0.code == "semantic.expression.unsupported" })
  }
}

// MARK: - Statement directives keep their placement rules

@Test
func loopClausesAttachInBothSharedPlacements() throws {
  let above = try firstBody(
    """
    //@ pure
    //@ verify
    //@ requires bound >= 0
    public func count(_ bound: Int) -> Int {
      var index = 0
      //@ invariant index <= bound
      //@ decreases bound - index
      while index < bound {
        index = index + 1
      }
      return index
    }
    """
  )
  let prefix = try firstBody(
    """
    //@ pure
    //@ verify
    //@ requires bound >= 0
    public func count(_ bound: Int) -> Int {
      var index = 0
      while index < bound {
        //@ invariant index <= bound
        //@ decreases bound - index
        index = index + 1
      }
      return index
    }
    """
  )
  for body in [above, prefix] {
    guard case .whileLoop(_, let invariants, let decreases, _, _) = body[1] else {
      Issue.record("Expected the second statement to be the while loop.")
      return
    }
    #expect(invariants.count == 1)
    #expect(decreases != nil)
  }
}

@Test
func invariantWithoutALoopIsRefused() {
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ value: Int) -> Int {
      //@ invariant value >= 0
      return value
    }
    """
  )
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.body.directive-without-loop" })
}

@Test
func declarationDirectiveMidBodyIsRefused() {
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ value: Int) -> Int {
      let doubled = value + value
      //@ requires value >= 0
      return doubled
    }
    """
  )
  #expect(!result.succeeded)
  #expect(
    result.diagnostics.contains { $0.code == "semantic.body.declaration-directive-mid-body" })
}

// MARK: - Constructs without a verified meaning stay refused

@Test
func arrayElementAssignmentHasItsOwnTypedStatement() throws {
  let body = try firstBody(
    """
    //@ pure
    //@ verify
    //@ requires 0 <= index && index < values.length
    public func replacing(_ values: [Int], _ index: Int, _ replacement: Int) -> [Int] {
      var result = values
      result[index] = replacement
      return result
    }
    """
  )
  guard case .sequenceAssignment(let name, let index, let value, _) = body[1] else {
    Issue.record("Expected a typed sequence assignment.")
    return
  }
  #expect(name == "result")
  #expect(index.type == .swiftInt)
  #expect(value.type == .swiftInt)
}

@Test
func arrayAssignmentRefusesWritebackThroughAnOwnerOrNestedSubscript() {
  for source in [
    """
    public struct Box { public var values: [Int] }

    //@ verify
    public func replacing(_ box: Box) -> Int {
      var copy = box
      copy.values[0] = 1
      return 0
    }
    """,
    """
    //@ verify
    public func replacing() -> Int {
      var rows = [[0]]
      rows[0][0] = 1
      return 0
    }
    """,
  ] {
    let result = resolve(source)
    #expect(!result.succeeded)
    #expect(result.diagnostics.contains { $0.code == "semantic.expression.unsupported" })
  }
}

@Test
func memberTargetAssignmentIsRefused() {
  let result = resolve(
    """
    public struct Box { public var value: Int }

    //@ verify
    public func f(_ box: Box) -> Int {
      box.value = 1
      return 0
    }
    """
  )
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.expression.unsupported" })
}

@Test
func optionalBindingConditionsAreRefused() {
  let result = resolve(
    """
    //@ verify
    public func f(_ value: Int?) -> Int {
      if let value {
        return value
      }
      return 0
    }
    """
  )
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.if.unsupported-condition" })
}
