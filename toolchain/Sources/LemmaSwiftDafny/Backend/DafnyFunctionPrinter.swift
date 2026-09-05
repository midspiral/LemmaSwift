// One verification callable in the Dafny shape its Swift body and annotations select: a
// function, a function-by-method, a method, or a trusted axiom function.

import LemmaSwiftCompiler

struct DafnyFunctionPrinter {
  let callableNames: [String: String]
  let companionNames: [String: String]
  /// The `<name>_pure` logical-slot function backing each `function by method`.
  let pureSlotNames: [String: String]
  let knownDatatypes: Set<String>
  /// A datatype's fields, so a value of that type carries its fields' range obligations.
  let datatypeFields: [String: [VerificationParameter]]
  /// Recursive datatypes carry their descendant obligations through named least predicates
  /// instead of an impossible infinite expansion of field paths.
  let datatypeValidityPredicates: [String: String]
  let statementFormCallees: Set<String>
  let integerModel: VerificationIntegerModel
  let textProfile: VerificationTextProfile
  var requirements = DafnyPreludeRequirements()

  mutating func render(_ function: VerificationFunction) throws -> String {
    guard let name = DafnyIdentifier.mangled(function.qualifiedName) else {
      throw DafnyBackendError.unrepresentableName(
        qualifiedName: function.qualifiedName,
        span: function.span
      )
    }
    let shape = function.dafnyDeclarationShape(statementFormCallees: statementFormCallees)
    let resultName =
      shape == .method
      ? function.methodResultName(callableNames: callableNames)
      : nil
    let context = DafnyFunctionContext(
      name: name,
      parameterNames: function.parameters.map(\.name),
      resultName: resultName
    )
    var printer = DafnyExpressionPrinter(
      context: context,
      callableNames: callableNames,
      statementFormCallees: statementFormCallees,
      integerModel: integerModel,
      textProfile: textProfile
    )
    printer.requirements = requirements
    defer { requirements = printer.requirements }

    let genericParameters = try DafnyGenericParameterList.render(
      function.genericParameters,
      disallowing: unavailableGenericTypeNames,
      span: function.span
    )
    let parameters = try renderParameters(function)
    let returnSpelling = try renderReturnType(function)
    let signature = renderSignature(
      name: name,
      genericParameters: genericParameters,
      parameters: parameters,
      returnSpelling: returnSpelling,
      resultName: resultName
    )
    let clauses = try renderClauses(
      function,
      context: context,
      includeAuthoredEnsures: shape == .axiomFunction || shape == .method,
      printer: &printer
    )

    // A trusted callable is emitted as an axiom: signature and contract, no body. `{:axiom}` is
    // what tells Dafny the absence is deliberate rather than an oversight, and it is the only
    // place in a generated proof where something is asserted without being checked.
    if shape == .axiomFunction {
      return "function {:axiom} \(signature.dropFirst("function ".count))\n\(clauses)"
    }

    if shape == .function {
      let body = try renderBody(function.body, printer: &printer, span: function.span)
      var output = "\(signature)\n\(clauses){\n\(indented(body))\n}\n"
      if let companionName = companionNames[function.symbolID] {
        output += "\n"
        output += try renderCompanionLemma(
          function,
          name: companionName,
          parameters: parameters,
          printer: &printer
        )
      }
      return output
    }

    let implementationResultName =
      resultName ?? function.methodResultName(callableNames: callableNames)
    var methodPrinter = DafnyMethodPrinter(
      resultName: implementationResultName,
      byMethodResultType: shape == .functionByMethod ? returnSpelling : nil,
      knownDatatypes: knownDatatypes,
      datatypeFields: datatypeFields,
      datatypeValidityPredicates: datatypeValidityPredicates,
      temporaryNames: DafnyTemporaryNameGenerator(
        function: function,
        callableNames: callableNames
      ),
      printer: printer
    )
    let body = try methodPrinter.render(function.body, indent: "  ")
    printer = methodPrinter.printer
    if shape == .functionByMethod {
      // The logical body is a delegation to a named slot function, generated bodyless below.
      // The file parses whether or not the author has defined the slot yet: while it is
      // pending, the by-method agreement and the companion lemma are the located open
      // obligations, and everything else in the module still verifies.
      guard let slotName = pureSlotNames[function.symbolID] else {
        throw DafnyBackendError.unrepresentableName(
          qualifiedName: function.qualifiedName,
          span: function.span
        )
      }
      let application = "\(slotName)(\(function.parameters.map(\.name).joined(separator: ", ")))"
      var output = "\(signature)\n\(clauses){\n  \(application)\n}\nby method {\n\(body)}\n"
      output += "\n"
      output += "function \(slotName)\(genericParameters)(\(parameters)): \(returnSpelling)\n"
      output += try renderRequirements(function, includeDecreases: false, printer: &printer)
      if let companionName = companionNames[function.symbolID] {
        output += "\n"
        output += try renderCompanionLemma(
          function,
          name: companionName,
          parameters: parameters,
          printer: &printer
        )
      }
      return output
    }
    return "\(signature)\n\(clauses){\n\(body)}\n"
  }

  private func renderSignature(
    name: String,
    genericParameters: String,
    parameters: String,
    returnSpelling: String,
    resultName: String?
  ) -> String {
    guard let resultName else {
      return "function \(name)\(genericParameters)(\(parameters)): \(returnSpelling)"
    }
    return
      "method \(name)\(genericParameters)(\(parameters)) returns (\(resultName): \(returnSpelling))"
  }

  private func renderParameters(_ function: VerificationFunction) throws -> String {
    try function.parameters.map { parameter -> String in
      guard
        let spelling = parameter.integerType?.rawValue
          ?? DafnyType.spelling(of: parameter.type, known: knownDatatypes)
      else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: parameter.type),
          span: parameter.span
        )
      }
      return "\(parameter.name): \(spelling)"
    }.joined(separator: ", ")
  }

  private func renderReturnType(_ function: VerificationFunction) throws -> String {
    guard
      let returnSpelling = function.returnIntegerType?.rawValue
        ?? DafnyType.spelling(of: function.returnType, known: knownDatatypes)
    else {
      throw DafnyBackendError.unsupportedType(
        description: DafnyType.description(of: function.returnType),
        span: function.span
      )
    }
    return returnSpelling
  }

  /// Range obligations come first and the author's contract second, so a reader sees what
  /// the Swift type system guaranteed before what the author claimed on top of it.
  private mutating func renderClauses(
    _ function: VerificationFunction,
    context: DafnyFunctionContext,
    includeAuthoredEnsures: Bool,
    printer: inout DafnyExpressionPrinter
  ) throws -> String {
    var clauses = try renderRequirements(function, includeDecreases: true, printer: &printer)
    register(function.returnType, in: &printer.requirements)
    for obligation in DafnyType.rangeObligations(
      for: function.returnType,
      about: context.selfApplication,
      datatypes: datatypeFields,
      datatypeValidityPredicates: datatypeValidityPredicates,
      integerModel: integerModel,
      textProfile: textProfile
    ) {
      clauses += "  ensures \(obligation)\n"
    }
    if includeAuthoredEnsures {
      clauses += try renderAuthoredEnsures(function, printer: &printer)
    }
    return clauses
  }

  private mutating func renderRequirements(
    _ function: VerificationFunction,
    includeDecreases: Bool,
    printer: inout DafnyExpressionPrinter
  ) throws -> String {
    var clauses = ""
    for parameter in function.parameters {
      register(parameter.type, in: &printer.requirements)
      // A sequence of bounded integers contributes separate length and per-element clauses.
      for obligation in DafnyType.rangeObligations(
        for: parameter.type,
        about: parameter.name,
        datatypes: datatypeFields,
        datatypeValidityPredicates: datatypeValidityPredicates,
        integerModel: integerModel,
        textProfile: textProfile
      ) {
        clauses += "  requires \(obligation)\n"
      }
    }
    for requirement in function.contract.requires {
      for conjunct in try printer.renderSpecificationConjuncts(requirement) {
        clauses += "  requires \(conjunct)\n"
      }
    }
    if includeDecreases, let decreases = function.contract.decreases {
      clauses += "  decreases \(try printer.renderSpecification(decreases))\n"
    }
    return clauses
  }

  private mutating func renderAuthoredEnsures(
    _ function: VerificationFunction,
    printer: inout DafnyExpressionPrinter
  ) throws -> String {
    var clauses = ""
    for guarantee in function.contract.ensures {
      for conjunct in try printer.renderSpecificationConjuncts(guarantee) {
        clauses += "  ensures \(conjunct)\n"
      }
    }
    return clauses
  }

  /// LemmaScript keeps a pure function's author-written postconditions in an empty companion
  /// lemma. This makes the function definition available to specifications while leaving a stable
  /// additions-only proof target whose `\result` is the function's self-application.
  private mutating func renderCompanionLemma(
    _ function: VerificationFunction,
    name: String,
    parameters: String,
    printer: inout DafnyExpressionPrinter
  ) throws -> String {
    let genericParameters = try DafnyGenericParameterList.render(
      function.genericParameters,
      disallowing: unavailableGenericTypeNames,
      span: function.span
    )
    var output = "lemma \(name)\(genericParameters)(\(parameters))\n"
    output += try renderRequirements(function, includeDecreases: false, printer: &printer)
    output += try renderAuthoredEnsures(function, printer: &printer)
    output += "{\n}\n"
    return output
  }

  private var unavailableGenericTypeNames: Set<String> {
    Set(knownDatatypes.compactMap(DafnyIdentifier.mangled)).union(["Option"])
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

    case .local(let name, _, let integerType, _, let initializer, _):
      let bound = try printer.render(initializer)
      let remainder = try renderBody(rest, printer: &printer, span: span)
      let annotation = integerType.map { ": \($0.rawValue)" } ?? ""
      return "var \(name)\(annotation) := \(bound);\n\(remainder)"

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

    case .match(let subject, let arms, let matchSpan):
      guard rest.isEmpty else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a statement after a value-producing switch",
          span: matchSpan
        )
      }
      guard !arms.isEmpty else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a switch with no reachable arms",
          span: matchSpan
        )
      }
      let subjectText = try printer.render(subject)
      var output = "match \(subjectText) {\n"
      for arm in arms {
        let patterns = try matchPatterns(for: arm)
        let body = try renderBody(arm.body, printer: &printer, span: arm.span)
        for pattern in patterns {
          output += "  case \(pattern) =>\n\(indented(indented(body)))\n"
        }
      }
      output += "}"
      return output

    case .whileLoop(_, _, _, _, let loopSpan):
      throw DafnyBackendError.unsupportedStatement(description: "a loop", span: loopSpan)

    case .countedLoop(_, _, _, _, _, _, _, _, let span),
      .repeatLoop(_, _, _, _, let span), .unreachableThrow(let span),
      .havoc(_, _, _, let span), .ghostBinding(_, _, _, _, let span),
      .ghostAssignment(_, _, let span), .reveal(_, let span), .lemmaCall(_, _, let span):
      throw DafnyBackendError.unsupportedStatement(
        description: "this statement form has no Dafny emission yet", span: span
      )

    case .assignment(_, _, let assignmentSpan):
      throw DafnyBackendError.unsupportedStatement(
        description: "an assignment", span: assignmentSpan
      )

    case .sequenceAssignment(_, _, _, let assignmentSpan):
      throw DafnyBackendError.unsupportedStatement(
        description: "an array element assignment", span: assignmentSpan
      )

    case .sequenceAppend(_, _, let appendSpan):
      throw DafnyBackendError.unsupportedStatement(
        description: "an array append", span: appendSpan
      )

    case .setInsert(_, _, let mutationSpan), .setRemove(_, _, let mutationSpan),
      .dictionaryAssignment(_, _, _, let mutationSpan):
      throw DafnyBackendError.unsupportedStatement(
        description: "a collection mutation", span: mutationSpan
      )

    case .expression(let expression):
      throw DafnyBackendError.unsupportedStatement(
        description: "a discarded expression", span: expression.span
      )
    }
  }

  private func matchPatterns(for arm: VerificationMatchArm) throws -> [String] {
    guard arm.binders.isEmpty || arm.constructorNames.count == 1 else {
      throw DafnyBackendError.unsupportedStatement(
        description: "a grouped enum switch with associated-value bindings",
        span: arm.span
      )
    }
    if arm.constructorNames.isEmpty { return ["_"] }
    return try arm.constructorNames.map { name in
      guard let constructor = DafnyIdentifier.mangled(name) else {
        throw DafnyBackendError.unrepresentableName(qualifiedName: name, span: arm.span)
      }
      guard !arm.binders.isEmpty else { return constructor }
      return "\(constructor)(\(arm.binders.map { $0 ?? "_" }.joined(separator: ", ")))"
    }
  }

  /// Declares whatever the prelude must define for a type to be spelled and constrained.
  private func register(_ type: VerificationType, in requirements: inout DafnyPreludeRequirements) {
    requirements.register(
      type, datatypes: datatypeFields, integerModel: integerModel, textProfile: textProfile)
  }

  private func indented(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? "" : "  \($0)" }
      .joined(separator: "\n")
  }
}
