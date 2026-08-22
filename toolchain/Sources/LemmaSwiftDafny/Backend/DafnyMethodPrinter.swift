// Bodies that cannot be one expression: reassignment, and later loops. Dafny functions are
// expressions, so these become methods instead — which costs the function its callability from
// a contract, and is why the emitter prefers a function whenever the body allows one.

import LemmaSwiftCompiler

struct DafnyMethodPrinter {
  let resultName: String
  let knownDatatypes: Set<String>
  let datatypeFields: [String: [VerificationParameter]]
  var printer: DafnyExpressionPrinter

  /// Renders a statement list as Dafny statements. Unlike the function form there is no
  /// tail-position restriction: statements run in order, exactly as the Swift did.
  mutating func render(_ statements: [VerificationStatement], indent: String) throws -> String {
    var mutableLocals: [String: VerificationType] = [:]
    return try render(statements, indent: indent, mutableLocals: &mutableLocals)
  }

  /// Local declarations extend the environment for the statements after them. Nested blocks get
  /// a copy, matching Swift scope: their locals do not escape, while mutations of an outer local
  /// still have the same type.
  private mutating func render(
    _ statements: [VerificationStatement],
    indent: String,
    mutableLocals: inout [String: VerificationType]
  ) throws -> String {
    var output = ""
    for statement in statements {
      output += try render(statement, indent: indent, mutableLocals: &mutableLocals)
    }
    return output
  }

  private mutating func render(
    _ statement: VerificationStatement,
    indent: String,
    mutableLocals: inout [String: VerificationType]
  ) throws -> String {
    switch statement {
    case .local(let name, let type, let isMutable, let initializer, let span):
      register(type)
      guard let spelling = DafnyType.spelling(of: type, known: knownDatatypes) else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: type), span: span
        )
      }
      let rendered: String
      if let call = try printer.renderStatementFormCall(initializer) {
        rendered = "\(indent)var \(name): \(spelling);\n\(indent)\(name) := \(call);\n"
      } else {
        rendered = "\(indent)var \(name): \(spelling) := \(try printer.render(initializer));\n"
      }
      if isMutable { mutableLocals[name] = type }
      return rendered

    case .assignment(let name, let value, _):
      if let call = try printer.renderStatementFormCall(value) {
        return "\(indent)\(name) := \(call);\n"
      }
      return "\(indent)\(name) := \(try printer.render(value));\n"

    case .sequenceAppend(let name, let value, _):
      if printer.integerModel == .mathematical {
        return "\(indent)\(name) := \(name) + [\(try printer.render(value))];\n"
      }
      printer.requirements.requireSequenceAppend()
      return "\(indent)\(name) := SeqAppend(\(name), \(try printer.render(value)));\n"

    case .ifElse(let condition, let thenBody, let elseBody, _):
      var output = "\(indent)if \(try printer.render(condition)) {\n"
      var thenLocals = mutableLocals
      output += try render(thenBody, indent: indent + "  ", mutableLocals: &thenLocals)
      if elseBody.isEmpty {
        output += "\(indent)}\n"
      } else {
        output += "\(indent)} else {\n"
        var elseLocals = mutableLocals
        output += try render(elseBody, indent: indent + "  ", mutableLocals: &elseLocals)
        output += "\(indent)}\n"
      }
      return output

    case .return(let value, let span):
      guard let value else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a return with no value", span: span
        )
      }
      if let call = try printer.renderStatementFormCall(value) {
        return "\(indent)\(resultName) := \(call);\n\(indent)return;\n"
      }
      // Assign then return, so the postcondition — which is written about the result — is
      // established by the same statement that leaves the method.
      return "\(indent)\(resultName) := \(try printer.render(value));\n\(indent)return;\n"

    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      var output = "\(indent)while \(try printer.render(condition))\n"
      output += automaticTypeInvariants(for: mutableLocals, indent: indent + "  ")
      for invariant in invariants {
        output += "\(indent)  invariant \(try printer.renderSpecification(invariant))\n"
      }
      // Emitted only when the author wrote one. Dafny infers a measure for many loops — it does
      // for a simple index walk — so a missing `//@ decreases` is not forced to be an error here;
      // where inference fails, Dafny says so itself, which is a better message than a guess.
      if let decreases {
        output += "\(indent)  decreases \(try printer.renderSpecification(decreases))\n"
      }
      output += "\(indent){\n"
      var bodyLocals = mutableLocals
      output += try render(body, indent: indent + "  ", mutableLocals: &bodyLocals)
      output += "\(indent)}\n"
      return output

    case .proofStep(let step, let claim, _):
      switch step {
      case .assert:
        let rendered = try printer.renderSpecification(claim)
        // A pointwise sequence contract is expressed through the checked SeqIndex helper. Invoke
        // the proved bridge before a sequence-equality assertion so Dafny may use its native
        // extensionality rule; the lemma's two requires remain ordinary proof obligations.
        if case .binary(let operation, let left, let right, _, _) = claim.kind,
          operation == .equal,
          case .sequence = left.type,
          case .sequence = right.type
        {
          printer.requirements.requireSequenceIndex()
          let leftText = try printer.renderSpecification(left)
          let rightText = try printer.renderSpecification(right)
          return "\(indent)SeqExtensional(\(leftText), \(rightText));\n"
            + "\(indent)assert \(rendered);\n"
        }
        return "\(indent)assert \(rendered);\n"
      case .assume:
        // `{:axiom}` marks this as a deliberate, unproved assumption. Without it Dafny warns,
        // and the workspace runs with warnings as errors — so the attribute is what makes the
        // author's choice explicit rather than making `assume` unusable.
        return "\(indent)assume {:axiom} \(try printer.renderSpecification(claim));\n"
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
      output += automaticTypeInvariants(for: mutableLocals, indent: indent + "  ")
      for invariant in invariants {
        output += "\(indent)  invariant \(try printer.renderSpecification(invariant))\n"
      }
      output += "\(indent){\n"
      if let element {
        output += "\(indent)  var \(element.name) := \(element.name)Source[\(index)];\n"
      }
      var bodyLocals = mutableLocals
      output += try render(body, indent: indent + "  ", mutableLocals: &bodyLocals)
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

  /// Swift type bounds are invariants of execution, not algorithmic facts an author should have
  /// to restate. Dafny's unbounded representations lose them across a loop unless they are made
  /// explicit, so every mutable local contributes the obligation derived from its verified type.
  private mutating func automaticTypeInvariants(
    for mutableLocals: [String: VerificationType],
    indent: String
  ) -> String {
    var output = ""
    for name in mutableLocals.keys.sorted() {
      guard let type = mutableLocals[name] else { continue }
      register(type)
      guard
        let obligation = DafnyType.rangeObligation(
          for: type,
          about: name,
          datatypes: datatypeFields,
          integerModel: printer.integerModel
        )
      else { continue }
      output += "\(indent)invariant \(obligation)\n"
    }
    return output
  }

  private mutating func register(_ type: VerificationType) {
    if printer.integerModel == .swiftChecked {
      for integer in DafnyType.integerTypes(in: type, datatypes: datatypeFields) {
        printer.requirements.require(integer)
      }
    }
    if DafnyType.mentionsOptional(type) { printer.requirements.requireOptional() }
    if DafnyType.mentionsSequence(type, datatypes: datatypeFields) {
      printer.requirements.requireSequenceIndex()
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
      case .assignment, .sequenceAppend, .whileLoop, .countedLoop, .repeatLoop, .havoc,
        .ghostAssignment:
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
