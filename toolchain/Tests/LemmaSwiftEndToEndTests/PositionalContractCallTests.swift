// Specification calls are positional (LS-05). The dialect is shared with LemmaScript, which has
// no argument labels, so a contract names a Swift function by position and the label of each
// argument is read from the declaration — while a body call must still write the label, exactly
// as Swift requires. These pin both halves: the positional contract forms that must resolve
// (calls, enum payloads, memberwise construction), the body strictness that must survive, and
// the signpost a written contract label gets instead of a dead-end parse error.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Spec.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

private let labeledHelper = """
  //@ pure
  //@ verify
  //@ ensures \\result == (a == b)
  public func matches(_ a: Int, to b: Int) -> Bool { return a == b }
  """

@Test
func positionalContractCallToALabeledHelperResolves() {
  // The LS-05 dead end, opened: the helper keeps its idiomatic Swift label, and the contract
  // names it positionally, as the shared dialect writes every call.
  let result = resolve(
    """
    \(labeledHelper)

    //@ pure
    //@ verify
    //@ ensures matches(x, x)
    public func reflexive(_ x: Int) -> Bool { return matches(x, to: x) }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
  #expect(!result.diagnostics.contains { $0.code == "semantic.call.argument-label" })
}

@Test
func bodyCallsStillRequireTheSwiftLabel() {
  // The leniency is contract-only. A body call missing its label is not valid Swift, and the
  // resolver keeps saying so.
  let result = resolve(
    """
    \(labeledHelper)

    //@ pure
    //@ verify
    public func reflexive(_ x: Int) -> Bool { return matches(x, x) }
    """
  )
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.call.argument-label" })
}

@Test
func writtenContractLabelGetsTheSignpostNotADeadEnd() {
  // Before, `matches(x, to: x)` in a contract died as `Expected ')'`. The rule deserves a
  // diagnostic that states it.
  let result = resolve(
    """
    \(labeledHelper)

    //@ pure
    //@ verify
    //@ ensures matches(x, to: x)
    public func reflexive(_ x: Int) -> Bool { return matches(x, to: x) }
    """
  )
  #expect(!result.succeeded)
  let diagnostic = result.diagnostics.first { $0.message.contains("positional") }
  #expect(diagnostic != nil, "\(result.diagnostics.map(\.message))")
  #expect(diagnostic?.message.contains("read from the Swift declaration") == true)
}

@Test
func contractArityAndTypesStayChecked() {
  // Positional does not mean unchecked: the argument count and every argument's type still
  // resolve against the declaration.
  let wrongArity = resolve(
    """
    \(labeledHelper)

    //@ pure
    //@ verify
    //@ ensures matches(x)
    public func reflexive(_ x: Int) -> Bool { return matches(x, to: x) }
    """
  )
  #expect(wrongArity.diagnostics.contains { $0.code == "semantic.call.arity" })

  let wrongType = resolve(
    """
    \(labeledHelper)

    //@ pure
    //@ verify
    //@ ensures matches(x, true)
    public func reflexive(_ x: Int) -> Bool { return matches(x, to: x) }
    """
  )
  #expect(!wrongType.succeeded)
}

@Test
func positionalEnumPayloadInAContractResolves() {
  // Site two: a labeled associated-value payload, named positionally from the contract while
  // the body constructs it with Swift's labels.
  let result = resolve(
    """
    public enum Event: Equatable, Sendable {
      case idle
      case pair(left: Int, right: Int)
    }

    //@ pure
    //@ verify
    //@ ensures \\result === Event.pair(a, b)
    public func paired(_ a: Int, _ b: Int) -> Event { return Event.pair(left: a, right: b) }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
  #expect(!result.diagnostics.contains { $0.code == "semantic.enum-case.argument-label" })
}

@Test
func positionalMemberwiseConstructionInAContractResolves() {
  // Site three: memberwise construction named positionally from the contract. Field order is
  // the datatype constructor's order, so position is exactly the construction's meaning.
  let result = resolve(
    """
    public struct Span {
      public let start: Int
      public let end: Int
    }

    //@ pure
    //@ verify
    //@ ensures \\result === Span(a, b)
    public func spanned(_ a: Int, _ b: Int) -> Span { return Span(start: a, end: b) }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
  #expect(!result.diagnostics.contains { $0.code == "semantic.constructor.argument-label" })
}

@Test
func bodyEnumAndConstructorCallsStillRequireLabels() {
  let enumResult = resolve(
    """
    public enum Event: Equatable, Sendable {
      case idle
      case pair(left: Int, right: Int)
    }

    //@ pure
    //@ verify
    public func paired(_ a: Int, _ b: Int) -> Event { return Event.pair(a, b) }
    """
  )
  #expect(enumResult.diagnostics.contains { $0.code == "semantic.enum-case.argument-label" })

  let constructorResult = resolve(
    """
    public struct Span {
      public let start: Int
      public let end: Int
    }

    //@ pure
    //@ verify
    public func spanned(_ a: Int, _ b: Int) -> Span { return Span(a, b) }
    """
  )
  #expect(
    constructorResult.diagnostics.contains { $0.code == "semantic.constructor.argument-label" })
}

@Test
func loopInvariantCallsAreSpecificationsToo() {
  // Invariants are parsed by the same dialect, so they name helpers positionally as well.
  let result = resolve(
    """
    \(labeledHelper)

    //@ pure
    //@ verify
    //@ requires bound >= 0
    public func count(_ bound: Int) -> Int {
      var index = 0
      //@ invariant index <= bound
      //@ invariant matches(index, index) || index >= 0
      //@ decreases bound - index
      while index < bound {
        index = index + 1
      }
      return index
    }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
}
