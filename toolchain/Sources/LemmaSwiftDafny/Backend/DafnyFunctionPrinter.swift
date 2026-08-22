// One verification function as one Dafny function: its signature, the obligations Swift's
// types imply, the contract the author wrote, and a body reduced to a single expression.

import LemmaSwiftCompiler

struct DafnyFunctionPrinter {
  let callableNames: [String: String]
  let knownDatatypes: Set<String>
  /// A datatype's fields, so a value of that type carries its fields' range obligations.
  let datatypeFields: [String: [VerificationParameter]]
  let statementFormCallees: Set<String>
  let integerModel: VerificationIntegerModel
  var requirements = DafnyPreludeRequirements()

  mutating func render(_ function: VerificationFunction) throws -> String {
    guard let name = DafnyIdentifier.mangled(function.qualifiedName) else {
      throw DafnyBackendError.unrepresentableName(
        qualifiedName: function.qualifiedName,
        span: function.span
      )
    }
    // A function whenever the body allows one: only a function may be named in a contract, so
    // dropping to a method costs the caller something and is never done by preference.
    let needsStatements = statementFormCallees.contains(function.symbolID)
    let resultName = needsStatements ? "lemmaResult" : nil
    let context = DafnyFunctionContext(
      name: name,
      parameterNames: function.parameters.map(\.name),
      resultName: resultName
    )
    var printer = DafnyExpressionPrinter(
      context: context,
      callableNames: callableNames,
      statementFormCallees: statementFormCallees,
      integerModel: integerModel
    )
    printer.requirements = requirements
    defer { requirements = printer.requirements }

    let signature = try renderSignature(
      function, name: name, resultName: resultName, printer: &printer)
    let clauses = try renderClauses(function, context: context, printer: &printer)

    // A trusted callable is emitted as an axiom: signature and contract, no body. `{:axiom}` is
    // what tells Dafny the absence is deliberate rather than an oversight, and it is the only
    // place in a generated proof where something is asserted without being checked.
    if function.isTrusted {
      return "function {:axiom} \(signature.dropFirst("function ".count))\n\(clauses)"
    }

    guard let resultName else {
      let body = try renderBody(function.body, printer: &printer, span: function.span)
      return "\(signature)\n\(clauses){\n\(indented(body))\n}\n"
    }
    var methodPrinter = DafnyMethodPrinter(
      resultName: resultName,
      knownDatatypes: knownDatatypes,
      datatypeFields: datatypeFields,
      printer: printer
    )
    let body = try methodPrinter.render(function.body, indent: "  ")
    printer = methodPrinter.printer
    return "\(signature)\n\(clauses){\n\(body)}\n"
  }

  private mutating func renderSignature(
    _ function: VerificationFunction,
    name: String,
    resultName: String?,
    printer: inout DafnyExpressionPrinter
  ) throws -> String {
    let parameters = try function.parameters.map { parameter -> String in
      guard let spelling = DafnyType.spelling(of: parameter.type, known: knownDatatypes) else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: parameter.type),
          span: parameter.span
        )
      }
      return "\(parameter.name): \(spelling)"
    }
    guard
      let returnSpelling = DafnyType.spelling(
        of: function.returnType,
        known: knownDatatypes
      )
    else {
      throw DafnyBackendError.unsupportedType(
        description: DafnyType.description(of: function.returnType),
        span: function.span
      )
    }
    let arguments = parameters.joined(separator: ", ")
    guard let resultName else {
      return "function \(name)(\(arguments)): \(returnSpelling)"
    }
    return "method \(name)(\(arguments)) returns (\(resultName): \(returnSpelling))"
  }

  /// Range obligations come first and the author's contract second, so a reader sees what
  /// the Swift type system guaranteed before what the author claimed on top of it.
  private mutating func renderClauses(
    _ function: VerificationFunction,
    context: DafnyFunctionContext,
    printer: inout DafnyExpressionPrinter
  ) throws -> String {
    var clauses = ""

    for parameter in function.parameters {
      register(parameter.type, in: &printer.requirements)
      // A sequence of bounded integers constrains every element, so this is a quantified
      // formula rather than a single predicate call.
      if let obligation = DafnyType.rangeObligation(
        for: parameter.type,
        about: parameter.name,
        datatypes: datatypeFields,
        integerModel: integerModel
      ) {
        clauses += "  requires \(obligation)\n"
      }
    }
    for requirement in function.contract.requires {
      clauses += "  requires \(try printer.renderSpecification(requirement))\n"
    }
    if let decreases = function.contract.decreases {
      clauses += "  decreases \(try printer.renderSpecification(decreases))\n"
    }
    register(function.returnType, in: &printer.requirements)
    if let obligation = DafnyType.rangeObligation(
      for: function.returnType,
      about: context.selfApplication,
      datatypes: datatypeFields,
      integerModel: integerModel
    ) {
      clauses += "  ensures \(obligation)\n"
    }
    for guarantee in function.contract.ensures {
      clauses += "  ensures \(try printer.renderSpecification(guarantee))\n"
    }

    return clauses
  }

  /// A Dafny function body is one expression, so the statement list has to reduce to one.
  /// Anything that cannot — an assignment, a bare expression statement, a branch that is not
  /// in tail position — is refused rather than approximated.
  private mutating func renderBody(
    _ statements: [VerificationStatement],
    printer: inout DafnyExpressionPrinter,
    span: SourceSpan
  ) throws -> String {
    guard let first = statements.first else {
      throw DafnyBackendError.unsupportedStatement(description: "an empty body", span: span)
    }
    let rest = Array(statements.dropFirst())

    switch first {
    case .return(let value, let returnSpan):
      guard let value else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a return with no value",
          span: returnSpan
        )
      }
      guard rest.isEmpty else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a statement after a return",
          span: returnSpan
        )
      }
      return try printer.render(value)

    case .local(let name, _, _, let initializer, _):
      let bound = try printer.render(initializer)
      let remainder = try renderBody(rest, printer: &printer, span: span)
      return "var \(name) := \(bound);\n\(remainder)"

    case .ifElse(let condition, let thenBody, let elseBody, let branchSpan):
      // Early return: `if c { return a }` followed by more statements is the guard shape Swift
      // is written in. It is the same value as `if c then a else <the rest>`, provided the
      // taken branch really does return — so the remaining statements become the else.
      if rest.isEmpty == false, elseBody.isEmpty, thenBody.returnsOnEveryPath {
        let test = try printer.render(condition)
        let taken = try renderBody(thenBody, printer: &printer, span: branchSpan)
        let remainder = try renderBody(rest, printer: &printer, span: span)
        return "if \(test) then\n\(indented(taken))\nelse\n\(indented(remainder))"
      }
      guard rest.isEmpty else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a statement after an if/else that does not return",
          span: branchSpan
        )
      }
      guard !thenBody.isEmpty, !elseBody.isEmpty else {
        throw DafnyBackendError.unsupportedStatement(
          description: "an if without an else",
          span: branchSpan
        )
      }
      let test = try printer.render(condition)
      let thenText = try renderBody(thenBody, printer: &printer, span: branchSpan)
      let elseText = try renderBody(elseBody, printer: &printer, span: branchSpan)
      return "if \(test) then\n\(indented(thenText))\nelse\n\(indented(elseText))"

    case .proofStep(let step, let claim, _):
      // Dafny allows a statement to prefix an expression in a function body, which is how a proof
      // step survives without forcing the whole declaration into method form.
      let keyword = step == .assert ? "assert" : "assume {:axiom}"
      let rendered = try printer.render(claim)
      let remainder = try renderBody(rest, printer: &printer, span: span)
      return "\(keyword) \(rendered);\n\(remainder)"

    case .whileLoop(_, _, _, _, let loopSpan):
      throw DafnyBackendError.unsupportedStatement(description: "a loop", span: loopSpan)

    case .countedLoop(_, _, _, _, _, _, _, _, let span),
      .repeatLoop(_, _, _, _, let span), .match(_, _, let span), .unreachableThrow(let span),
      .havoc(_, _, _, let span), .ghostBinding(_, _, _, _, let span),
      .ghostAssignment(_, _, let span), .reveal(_, let span), .lemmaCall(_, _, let span):
      throw DafnyBackendError.unsupportedStatement(
        description: "this statement form has no Dafny emission yet", span: span
      )

    case .assignment(_, _, let assignmentSpan):
      throw DafnyBackendError.unsupportedStatement(
        description: "an assignment", span: assignmentSpan
      )

    case .sequenceAppend(_, _, let appendSpan):
      throw DafnyBackendError.unsupportedStatement(
        description: "an array append", span: appendSpan
      )

    case .expression(let expression):
      throw DafnyBackendError.unsupportedStatement(
        description: "a discarded expression", span: expression.span
      )
    }
  }

  /// Declares whatever the prelude must define for a type to be spelled and constrained.
  private func register(_ type: VerificationType, in requirements: inout DafnyPreludeRequirements) {
    if integerModel == .swiftChecked {
      for integer in DafnyType.integerTypes(in: type, datatypes: datatypeFields) {
        requirements.require(integer)
      }
    }
    if DafnyType.mentionsOptional(type) { requirements.requireOptional() }
    if DafnyType.mentionsSequence(type, datatypes: datatypeFields) {
      requirements.requireSequenceIndex()
    }
  }

  private func indented(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? "" : "  \($0)" }
      .joined(separator: "\n")
  }
}
