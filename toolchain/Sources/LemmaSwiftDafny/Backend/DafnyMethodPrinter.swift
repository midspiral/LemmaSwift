// Bodies that cannot be one expression: reassignment, and later loops. Dafny functions are
// expressions, so these become methods instead — which costs the function its callability from
// a contract, and is why the emitter prefers a function whenever the body allows one.

import LemmaSwiftCompiler

struct DafnyMethodPrinter {
  let resultName: String
  let knownDatatypes: Set<String>
  var printer: DafnyExpressionPrinter

  /// Renders a statement list as Dafny statements. Unlike the function form there is no
  /// tail-position restriction: statements run in order, exactly as the Swift did.
  mutating func render(_ statements: [VerificationStatement], indent: String) throws -> String {
    var output = ""
    for statement in statements {
      output += try render(statement, indent: indent)
    }
    return output
  }

  private mutating func render(
    _ statement: VerificationStatement,
    indent: String
  ) throws -> String {
    switch statement {
    case .local(let name, let type, _, let initializer, let span):
      guard let spelling = DafnyType.spelling(of: type, known: knownDatatypes) else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: type), span: span
        )
      }
      return "\(indent)var \(name): \(spelling) := \(try printer.render(initializer));\n"

    case .assignment(let name, let value, _):
      return "\(indent)\(name) := \(try printer.render(value));\n"

    case .ifElse(let condition, let thenBody, let elseBody, _):
      var output = "\(indent)if \(try printer.render(condition)) {\n"
      output += try render(thenBody, indent: indent + "  ")
      if elseBody.isEmpty {
        output += "\(indent)}\n"
      } else {
        output += "\(indent)} else {\n"
        output += try render(elseBody, indent: indent + "  ")
        output += "\(indent)}\n"
      }
      return output

    case .return(let value, let span):
      guard let value else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a return with no value", span: span
        )
      }
      // Assign then return, so the postcondition — which is written about the result — is
      // established by the same statement that leaves the method.
      return "\(indent)\(resultName) := \(try printer.render(value));\n\(indent)return;\n"

    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      var output = "\(indent)while \(try printer.render(condition))\n"
      for invariant in invariants {
        output += "\(indent)  invariant \(try printer.render(invariant))\n"
      }
      // Emitted only when the author wrote one. Dafny infers a measure for many loops — it does
      // for a simple index walk — so a missing `//@ decreases` is not forced to be an error here;
      // where inference fails, Dafny says so itself, which is a better message than a guess.
      if let decreases {
        output += "\(indent)  decreases \(try printer.render(decreases))\n"
      }
      output += "\(indent){\n"
      output += try render(body, indent: indent + "  ")
      output += "\(indent)}\n"
      return output

    case .proofStep(let step, let claim, _):
      switch step {
      case .assert:
        return "\(indent)assert \(try printer.render(claim));\n"
      case .assume:
        // `{:axiom}` marks this as a deliberate, unproved assumption. Without it Dafny warns,
        // and the workspace runs with warnings as errors — so the attribute is what makes the
        // author's choice explicit rather than making `assume` unusable.
        return "\(indent)assume {:axiom} \(try printer.render(claim));\n"
      }

    case .countedLoop(
      let index, _, let lowerBound, let upperBound, let upperIsInclusive, let element,
      let invariants, let body, _
    ):
      var output = ""
      let lowerText = try printer.render(lowerBound)
      let upperText = try printer.render(upperBound)

      // Swift's `a...b` traps when a > b. Dafny's `for i := a to b + 1` only needs a <= b + 1,
      // which `5...4` satisfies — it verifies clean there and traps in Swift. The stricter bound
      // is asserted so the trap stays a proof obligation.
      if upperIsInclusive {
        output += "\(indent)assert \(lowerText) <= \(upperText);\n"
      }

      // Swift iterates a snapshot: the sequence is read once, before the first iteration.
      if let element {
        output += "\(indent)var \(element.name)Source := \(try printer.render(element.sequence));\n"
      }

      let upperExpression = upperIsInclusive ? "\(upperText) + 1" : upperText
      output += "\(indent)for \(index) := \(lowerText) to \(upperExpression)\n"
      for invariant in invariants {
        output += "\(indent)  invariant \(try printer.render(invariant))\n"
      }
      output += "\(indent){\n"
      if let element {
        output += "\(indent)  var \(element.name) := \(element.name)Source[\(index)];\n"
      }
      output += try render(body, indent: indent + "  ")
      output += "\(indent)}\n"
      return output

    case .repeatLoop(_, _, _, _, let span), .match(_, _, let span), .unreachableThrow(let span),
      .havoc(_, _, _, let span), .ghostBinding(_, _, _, _, let span),
      .ghostAssignment(_, _, let span), .reveal(_, let span), .lemmaCall(_, _, let span):
      throw DafnyBackendError.unsupportedStatement(
        description: "this statement form has no Dafny emission yet", span: span
      )

    case .expression(let expression):
      throw DafnyBackendError.unsupportedStatement(
        description: "a discarded expression", span: expression.span
      )
    }
  }
}

extension Array where Element == VerificationStatement {
  /// Whether anything here needs statements rather than one expression. Reassignment is the
  /// current trigger; loops will be the other once the Raw IR can carry their invariants.
  var requiresStatementForm: Bool {
    contains { statement in
      switch statement {
      // Anything that assigns, or loops, needs statements. `havoc` assigns an arbitrary value and
      // `ghostAssignment` assigns to an existing binding, so both do too.
      case .assignment, .whileLoop, .countedLoop, .repeatLoop, .havoc, .ghostAssignment:
        true

      case .match(_, let arms, _):
        arms.contains { $0.body.requiresStatementForm }

      // Dafny admits these inside a function body, so none of them costs the declaration its
      // callability from a contract.
      case .unreachableThrow, .ghostBinding, .reveal, .lemmaCall:
        false
      // Not a proof step: Dafny admits assert and assume inside a function body, and demoting to
      // a method costs the declaration its callability from every contract.
      case .proofStep:
        false
      case .ifElse(_, let thenBody, let elseBody, _):
        thenBody.requiresStatementForm || elseBody.requiresStatementForm
      case .local, .return, .expression:
        false
      }
    }
  }
}
