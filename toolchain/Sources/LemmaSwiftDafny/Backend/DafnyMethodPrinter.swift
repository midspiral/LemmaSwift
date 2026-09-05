// Bodies that cannot be one expression: reassignment, and later loops. Dafny functions are
// expressions, so these become methods instead — which costs the function its callability from
// a contract, and is why the emitter prefers a function whenever the body allows one.

import LemmaSwiftCompiler

struct DafnyMethodPrinter {
  let resultName: String
  /// Non-nil inside `function by method`, whose implementation has no named out-parameter.
  /// A returned method call therefore needs a local before it can be returned as a value.
  let byMethodResultType: String?
  let knownDatatypes: Set<String>
  let datatypeFields: [String: [VerificationParameter]]
  let datatypeValidityPredicates: [String: String]
  var temporaryNames: DafnyTemporaryNameGenerator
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
    case .local(let name, let type, let integerType, let isMutable, let initializer, let span):
      register(type)
      guard
        let spelling = integerType?.rawValue
          ?? DafnyType.spelling(of: type, known: knownDatatypes)
      else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: type), span: span
        )
      }
      let normalized = try normalizeAssignable(initializer, indent: indent)
      let rendered: String
      if let call = try printer.renderStatementFormCall(normalized.expression) {
        rendered =
          normalized.prefix
          + "\(indent)var \(name): \(spelling);\n\(indent)\(name) := \(call);\n"
      } else {
        rendered =
          normalized.prefix
          + "\(indent)var \(name): \(spelling) := "
          + "\(try printer.render(normalized.expression));\n"
      }
      if isMutable { mutableLocals[name] = type }
      return rendered

    case .assignment(let name, let value, _):
      let normalized = try normalizeAssignable(value, indent: indent)
      if let call = try printer.renderStatementFormCall(normalized.expression) {
        return normalized.prefix + "\(indent)\(name) := \(call);\n"
      }
      return normalized.prefix
        + "\(indent)\(name) := \(try printer.render(normalized.expression));\n"

    case .sequenceAssignment(let name, let index, let value, _):
      let normalizedIndex = try normalize(index, indent: indent)
      let normalizedValue = try normalize(value, indent: indent)
      let renderedIndex = try printer.render(normalizedIndex.expression)
      let renderedValue = try printer.render(normalizedValue.expression)
      // Dafny's sequence update is immutable, exactly matching Array's value semantics once the
      // local is rebound. Spell the range check explicitly so Swift's subscript trap is visible as
      // a source-local proof obligation instead of being hidden in Dafny's update well-formedness.
      return normalizedIndex.prefix + normalizedValue.prefix
        + "\(indent)assert 0 <= \(renderedIndex) < |\(name)|;\n"
        + "\(indent)\(name) := \(name)[\(renderedIndex) := \(renderedValue)];\n"

    case .sequenceAppend(let name, let value, _):
      let normalized = try normalize(value, indent: indent)
      let renderedValue = try printer.render(normalized.expression)
      var output = normalized.prefix
      if printer.integerModel == .swiftChecked {
        // Dafny sequences are unbounded, while Swift Array.count is an Int. Keep that mismatch a
        // local proof obligation without hiding the native concatenation behind a helper term.
        let int64 = DafnyIntegerType(bits: 64, isSigned: true)
        printer.requirements.require(int64)
        output += "\(indent)assert InInt64(|\(name)| + 1);\n"
      }
      output += "\(indent)\(name) := \(name) + [\(renderedValue)];\n"
      return output

    case .setInsert(let name, let value, _):
      let normalized = try normalize(value, indent: indent)
      let renderedValue = try printer.render(normalized.expression)
      var output = normalized.prefix
      if printer.integerModel == .swiftChecked {
        // Inserting grows the set by at most one, so the same conservative bound `append`
        // asserts keeps `Set.count` representable as a Swift Int.
        let int64 = DafnyIntegerType(bits: 64, isSigned: true)
        printer.requirements.require(int64)
        output += "\(indent)assert InInt64(|\(name)| + 1);\n"
      }
      output += "\(indent)\(name) := \(name) + {\(renderedValue)};\n"
      return output

    case .setRemove(let name, let value, _):
      let normalized = try normalize(value, indent: indent)
      let renderedValue = try printer.render(normalized.expression)
      return normalized.prefix + "\(indent)\(name) := \(name) - {\(renderedValue)};\n"

    case .dictionaryAssignment(let name, let key, let value, _):
      let normalizedKey = try normalize(key, indent: indent)
      let renderedKey = try printer.render(normalizedKey.expression)
      guard let value else {
        // Swift defines `dictionary[key] = nil` as removal.
        return normalizedKey.prefix + "\(indent)\(name) := \(name) - {\(renderedKey)};\n"
      }
      let normalizedValue = try normalize(value, indent: indent)
      let renderedValue = try printer.render(normalizedValue.expression)
      var output = normalizedKey.prefix + normalizedValue.prefix
      if printer.integerModel == .swiftChecked {
        let int64 = DafnyIntegerType(bits: 64, isSigned: true)
        printer.requirements.require(int64)
        output += "\(indent)assert InInt64(|\(name)| + 1);\n"
      }
      output += "\(indent)\(name) := \(name)[\(renderedKey) := \(renderedValue)];\n"
      return output

    case .ifElse(let condition, let thenBody, let elseBody, _):
      let normalized = try normalize(condition, indent: indent)
      var output =
        normalized.prefix
        + "\(indent)if \(try printer.render(normalized.expression)) {\n"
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
      let normalized = try normalizeAssignable(value, indent: indent)
      if let call = try printer.renderStatementFormCall(normalized.expression) {
        if let resultType = byMethodResultType {
          return normalized.prefix
            + "\(indent)var \(resultName): \(resultType);\n"
            + "\(indent)\(resultName) := \(call);\n"
            + "\(indent)return \(resultName);\n"
        }
        return normalized.prefix
          + "\(indent)\(resultName) := \(call);\n\(indent)return;\n"
      }
      // Dafny assigns the single out-parameter from the return expression. Keeping the source
      // return intact is both simpler and the shape LemmaScript emits. A method call is the one
      // exception above: calls are statements in Dafny and therefore still need an assignment.
      return normalized.prefix
        + "\(indent)return \(try printer.render(normalized.expression));\n"

    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      let normalizedCondition = try normalize(condition, indent: indent + "  ")
      let liftsCondition = !normalizedCondition.prefix.isEmpty
      var output =
        liftsCondition
        ? "\(indent)while true\n"
        : "\(indent)while \(try printer.render(normalizedCondition.expression))\n"
      output += automaticTypeInvariants(for: mutableLocals, indent: indent + "  ")
      for invariant in invariants {
        for conjunct in try printer.renderSpecificationConjuncts(invariant) {
          output += "\(indent)  invariant \(conjunct)\n"
        }
      }
      // Emitted only when the author wrote one. Dafny infers a measure for many loops — it does
      // for a simple index walk — so a missing `//@ decreases` is not forced to be an error here;
      // where inference fails, Dafny says so itself, which is a better message than a guess.
      if let decreases {
        output += "\(indent)  decreases \(try printer.renderSpecification(decreases))\n"
      }
      output += "\(indent){\n"
      if liftsCondition {
        // The condition is evaluated inside the iteration so the callee's postcondition remains
        // available to the body. Hoisting it into a loop guard variable would cross an invariant
        // boundary and Dafny would correctly forget the relationship the method just proved.
        output += normalizedCondition.prefix
        output += "\(indent)  if !(\(try printer.render(normalizedCondition.expression))) {\n"
        output += "\(indent)    break;\n"
        output += "\(indent)  }\n"
      }
      var bodyLocals = mutableLocals
      output += try render(body, indent: indent + "  ", mutableLocals: &bodyLocals)
      output += "\(indent)}\n"
      return output

    case .proofStep(let step, let claim, _):
      switch step {
      case .assert:
        return "\(indent)assert \(try printer.renderSpecification(claim));\n"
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
      let normalizedLower = try normalize(lowerBound, indent: indent)
      let normalizedUpper = try normalize(upperBound, indent: indent)
      var output = normalizedLower.prefix + normalizedUpper.prefix
      let lowerText = try printer.render(normalizedLower.expression)
      let upperText = try printer.render(normalizedUpper.expression)

      // Swift's `a...b` traps when a > b. Dafny's `for i := a to b + 1` only needs a <= b + 1,
      // which `5...4` satisfies — it verifies clean there and traps in Swift. The stricter bound
      // is asserted so the trap stays a proof obligation.
      if upperIsInclusive {
        output += "\(indent)assert \(lowerText) <= \(upperText);\n"
      }

      // Swift iterates a snapshot: the sequence is read once, before the first iteration.
      if let element {
        let normalizedSequence = try normalize(element.sequence, indent: indent)
        output += normalizedSequence.prefix
        output +=
          "\(indent)var \(element.name)Source := "
          + "\(try printer.render(normalizedSequence.expression));\n"
      }

      let upperExpression = upperIsInclusive ? "\(upperText) + 1" : upperText
      output += "\(indent)for \(index) := \(lowerText) to \(upperExpression)\n"
      output += automaticTypeInvariants(for: mutableLocals, indent: indent + "  ")
      for invariant in invariants {
        for conjunct in try printer.renderSpecificationConjuncts(invariant) {
          output += "\(indent)  invariant \(conjunct)\n"
        }
      }
      output += "\(indent){\n"
      if let element {
        output += "\(indent)  var \(element.name) := \(element.name)Source[\(index)];\n"
      }
      var bodyLocals = mutableLocals
      output += try render(body, indent: indent + "  ", mutableLocals: &bodyLocals)
      output += "\(indent)}\n"
      return output

    case .match(let subject, let arms, let matchSpan):
      guard !arms.isEmpty else {
        throw DafnyBackendError.unsupportedStatement(
          description: "a switch with no reachable arms",
          span: matchSpan
        )
      }
      let normalized = try normalize(subject, indent: indent)
      var output = normalized.prefix
        + "\(indent)match \(try printer.render(normalized.expression)) {\n"
      for arm in arms {
        let patterns = try matchPatterns(for: arm)
        for pattern in patterns {
          output += "\(indent)  case \(pattern) =>\n"
          var armLocals = mutableLocals
          output += try render(
            arm.body,
            indent: indent + "    ",
            mutableLocals: &armLocals
          )
        }
      }
      output += "\(indent)}\n"
      return output

    case .repeatLoop(_, _, _, _, let span), .unreachableThrow(let span),
      .havoc(_, _, _, let span), .ghostBinding(_, _, _, _, let span),
      .ghostAssignment(_, _, let span), .reveal(_, let span), .lemmaCall(_, _, let span):
      throw DafnyBackendError.unsupportedStatement(
        description: "this statement form has no Dafny emission yet", span: span
      )

    case .expression(let expression):
      let normalized = try normalize(expression, indent: indent)
      if !normalized.prefix.isEmpty {
        // Capturing the final value in a generated local preserves every call and its order. The
        // value is deliberately unused, exactly like the source expression statement.
        return normalized.prefix
      }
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

  /// Leaves a root method call available for direct assignment to the statement's destination,
  /// while still lifting any method calls nested inside its arguments. Every other expression is
  /// fully normalized.
  private mutating func normalizeAssignable(
    _ expression: VerificationExpression,
    indent: String
  ) throws -> NormalizedExecutableExpression {
    guard case .call(let symbolID, let kind, let arguments) = expression.kind,
      printer.statementFormCallees.contains(symbolID)
    else { return try normalize(expression, indent: indent) }

    let normalized = try normalize(arguments, indent: indent)
    return NormalizedExecutableExpression(
      prefix: normalized.prefix,
      expression: VerificationExpression(
        kind: .call(symbolID: symbolID, kind: kind, arguments: normalized.expressions),
        type: expression.type,
        span: expression.span
      )
    )
  }

  /// Converts nested calls to Dafny methods into ordered statement temporaries and returns a pure
  /// expression over those temporaries. Traversal order is Swift evaluation order. Logical `&&`
  /// and `||` retain short-circuiting by evaluating a lifted right side inside a generated branch.
  private mutating func normalize(
    _ expression: VerificationExpression,
    indent: String
  ) throws -> NormalizedExecutableExpression {
    func rebuilt(_ kind: VerificationExpressionKind) -> VerificationExpression {
      VerificationExpression(kind: kind, type: expression.type, span: expression.span)
    }

    switch expression.kind {
    case .booleanLiteral, .integerLiteral, .nilLiteral, .variable, .result, .stringLiteral,
      .characterLiteral:
      return NormalizedExecutableExpression(prefix: "", expression: expression)

    case .sequenceLiteral(let elements):
      let normalized = try normalize(elements, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.sequenceLiteral(normalized.expressions))
      )

    case .setLiteral(let elements):
      let normalized = try normalize(elements, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.setLiteral(normalized.expressions))
      )

    case .unary(let operation, let operand):
      let normalized = try normalize(operand, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.unary(operator: operation, operand: normalized.expression))
      )

    case .optionalInjection(let value):
      let normalized = try normalize(value, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.optionalInjection(normalized.expression))
      )

    case .binary(
      let operation, let left, let right, let requiresOverflowCheck, let requiresNonZeroCheck
    ):
      if operation == .logicalAnd || operation == .logicalOr {
        return try normalizeShortCircuit(
          expression,
          operation: operation,
          left: left,
          right: right,
          requiresOverflowCheck: requiresOverflowCheck,
          requiresNonZeroCheck: requiresNonZeroCheck,
          indent: indent
        )
      }
      let normalizedLeft = try normalize(left, indent: indent)
      let normalizedRight = try normalize(right, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalizedLeft.prefix + normalizedRight.prefix,
        expression: rebuilt(
          .binary(
            operator: operation,
            left: normalizedLeft.expression,
            right: normalizedRight.expression,
            requiresOverflowCheck: requiresOverflowCheck,
            requiresNonZeroCheck: requiresNonZeroCheck
          )
        )
      )

    case .conditional(let condition, let thenValue, let elseValue):
      return try normalizeConditional(
        expression, condition: condition, thenValue: thenValue, elseValue: elseValue,
        indent: indent, rebuilt: rebuilt)

    case .sequenceCount(let sequence):
      let normalized = try normalize(sequence, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.sequenceCount(normalized.expression))
      )

    case .subscriptAccess(let sequence, let index):
      let normalizedSequence = try normalize(sequence, indent: indent)
      let normalizedIndex = try normalize(index, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalizedSequence.prefix + normalizedIndex.prefix,
        expression: rebuilt(
          .subscriptAccess(
            sequence: normalizedSequence.expression,
            index: normalizedIndex.expression
          )
        )
      )

    case .call(let symbolID, let kind, let arguments):
      let normalized = try normalize(arguments, indent: indent)
      let call = rebuilt(
        .call(symbolID: symbolID, kind: kind, arguments: normalized.expressions)
      )
      guard printer.statementFormCallees.contains(symbolID) else {
        return NormalizedExecutableExpression(prefix: normalized.prefix, expression: call)
      }
      return try capture(call, after: normalized.prefix, indent: indent)

    case .fieldAccess(let base, let field):
      let normalized = try normalize(base, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.fieldAccess(base: normalized.expression, field: field))
      )

    case .text(let operation, let operands):
      let normalized = try normalize(operands, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.text(operation, operands: normalized.expressions))
      )

    case .constructor(let name, let arguments):
      let normalized = try normalize(arguments, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.constructor(name: name, arguments: normalized.expressions))
      )

    case .enumRawValue(let base, let cases):
      let normalized = try normalize(base, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.enumRawValue(base: normalized.expression, cases: cases))
      )

    case .rawEnumInitialization(let rawValue, let cases):
      let normalized = try normalize(rawValue, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(
          .rawEnumInitialization(rawValue: normalized.expression, cases: cases)
        )
      )

    case .dictionaryLiteral(let entries):
      var prefix = ""
      var normalizedEntries: [VerificationDictionaryEntry] = []
      for entry in entries {
        let key = try normalize(entry.key, indent: indent)
        let value = try normalize(entry.value, indent: indent)
        prefix += key.prefix + value.prefix
        normalizedEntries.append(
          VerificationDictionaryEntry(key: key.expression, value: value.expression)
        )
      }
      return NormalizedExecutableExpression(
        prefix: prefix,
        expression: rebuilt(.dictionaryLiteral(normalizedEntries))
      )

    case .dictionaryLookup(let dictionary, let key, let fallback):
      let normalizedDictionary = try normalize(dictionary, indent: indent)
      let normalizedKey = try normalize(key, indent: indent)
      let normalizedFallback = try fallback.map { try normalize($0, indent: indent) }
      return NormalizedExecutableExpression(
        prefix: normalizedDictionary.prefix + normalizedKey.prefix
          + (normalizedFallback?.prefix ?? ""),
        expression: rebuilt(
          .dictionaryLookup(
            dictionary: normalizedDictionary.expression,
            key: normalizedKey.expression,
            default: normalizedFallback?.expression
          )
        )
      )

    case .dictionaryKeys(let dictionary):
      let normalized = try normalize(dictionary, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalized.prefix,
        expression: rebuilt(.dictionaryKeys(normalized.expression))
      )

    case .collectionContains(let collection, let element):
      let normalizedCollection = try normalize(collection, indent: indent)
      let normalizedElement = try normalize(element, indent: indent)
      return NormalizedExecutableExpression(
        prefix: normalizedCollection.prefix + normalizedElement.prefix,
        expression: rebuilt(
          .collectionContains(
            collection: normalizedCollection.expression,
            element: normalizedElement.expression
          )
        )
      )

    case .quantifier, .sequenceQuantifier:
      // A call under a binder cannot be hoisted outside that binder. These forms are
      // specification-only in the accepted Swift subset; ordinary rendering diagnoses any
      // statement-form callee rather than changing its quantifier semantics.
      return NormalizedExecutableExpression(prefix: "", expression: expression)
    }
  }

  private mutating func normalize(
    _ expressions: [VerificationExpression],
    indent: String
  ) throws -> (prefix: String, expressions: [VerificationExpression]) {
    var prefix = ""
    var result: [VerificationExpression] = []
    for expression in expressions {
      let normalized = try normalize(expression, indent: indent)
      prefix += normalized.prefix
      result.append(normalized.expression)
    }
    return (prefix, result)
  }

  /// A conditional whose branch needs statement-form work cannot hoist that work out of the
  /// expression: hoisting runs it unconditionally, while Swift evaluates only the taken branch.
  /// The same guarded-temporary shape as short-circuit `&&`/`||` keeps evaluation conditional —
  /// and a conditional with pure branches stays the Dafny expression it lowered to.
  private mutating func normalizeConditional(
    _ original: VerificationExpression,
    condition: VerificationExpression,
    thenValue: VerificationExpression,
    elseValue: VerificationExpression,
    indent: String,
    rebuilt: (VerificationExpressionKind) -> VerificationExpression
  ) throws -> NormalizedExecutableExpression {
    let normalizedCondition = try normalize(condition, indent: indent)
    let normalizedThen = try normalize(thenValue, indent: indent + "  ")
    let normalizedElse = try normalize(elseValue, indent: indent + "  ")
    guard !normalizedThen.prefix.isEmpty || !normalizedElse.prefix.isEmpty else {
      return NormalizedExecutableExpression(
        prefix: normalizedCondition.prefix,
        expression: rebuilt(
          .conditional(
            condition: normalizedCondition.expression,
            thenValue: normalizedThen.expression,
            elseValue: normalizedElse.expression
          )
        )
      )
    }

    register(original.type)
    guard let spelling = DafnyType.spelling(of: original.type, known: knownDatatypes) else {
      throw DafnyBackendError.unsupportedType(
        description: DafnyType.description(of: original.type),
        span: original.span
      )
    }
    let temporary = temporaryNames.next()
    var prefix = normalizedCondition.prefix
    prefix += "\(indent)var \(temporary): \(spelling);\n"
    prefix += "\(indent)if \(try printer.render(normalizedCondition.expression)) {\n"
    prefix += normalizedThen.prefix
    prefix += "\(indent)  \(temporary) := \(try printer.render(normalizedThen.expression));\n"
    prefix += "\(indent)} else {\n"
    prefix += normalizedElse.prefix
    prefix += "\(indent)  \(temporary) := \(try printer.render(normalizedElse.expression));\n"
    prefix += "\(indent)}\n"
    return NormalizedExecutableExpression(
      prefix: prefix,
      expression: rebuilt(.variable(temporary))
    )
  }

  private mutating func normalizeShortCircuit(
    _ original: VerificationExpression,
    operation: VerificationBinaryOperator,
    left: VerificationExpression,
    right: VerificationExpression,
    requiresOverflowCheck: Bool,
    requiresNonZeroCheck: Bool,
    indent: String
  ) throws -> NormalizedExecutableExpression {
    let normalizedLeft = try normalize(left, indent: indent)
    let normalizedRight = try normalize(right, indent: indent + "  ")
    guard !normalizedRight.prefix.isEmpty else {
      return NormalizedExecutableExpression(
        prefix: normalizedLeft.prefix,
        expression: VerificationExpression(
          kind: .binary(
            operator: operation,
            left: normalizedLeft.expression,
            right: normalizedRight.expression,
            requiresOverflowCheck: requiresOverflowCheck,
            requiresNonZeroCheck: requiresNonZeroCheck
          ),
          type: original.type,
          span: original.span
        )
      )
    }

    let temporary = temporaryNames.next()
    let test = operation == .logicalAnd ? temporary : "!\(temporary)"
    var prefix = normalizedLeft.prefix
    prefix +=
      "\(indent)var \(temporary): bool := "
      + "\(try printer.render(normalizedLeft.expression));\n"
    prefix += "\(indent)if \(test) {\n"
    prefix += normalizedRight.prefix
    prefix += "\(indent)  \(temporary) := \(try printer.render(normalizedRight.expression));\n"
    prefix += "\(indent)}\n"
    return NormalizedExecutableExpression(
      prefix: prefix,
      expression: VerificationExpression(
        kind: .variable(temporary),
        type: original.type,
        span: original.span
      )
    )
  }

  private mutating func capture(
    _ call: VerificationExpression,
    after prefix: String,
    indent: String
  ) throws -> NormalizedExecutableExpression {
    register(call.type)
    guard let spelling = DafnyType.spelling(of: call.type, known: knownDatatypes) else {
      throw DafnyBackendError.unsupportedType(
        description: DafnyType.description(of: call.type),
        span: call.span
      )
    }
    guard let renderedCall = try printer.renderStatementFormCall(call) else {
      throw DafnyBackendError.unsupportedExpression(
        description: "a statement-form call temporary",
        span: call.span
      )
    }
    let temporary = temporaryNames.next()
    return NormalizedExecutableExpression(
      prefix: prefix
        + "\(indent)var \(temporary): \(spelling);\n"
        + "\(indent)\(temporary) := \(renderedCall);\n",
      expression: VerificationExpression(
        kind: .variable(temporary),
        type: call.type,
        span: call.span
      )
    )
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
      for obligation in DafnyType.rangeObligations(
        for: type,
        about: name,
        datatypes: datatypeFields,
        datatypeValidityPredicates: datatypeValidityPredicates,
        integerModel: printer.integerModel,
        textProfile: printer.textProfile
      ) {
        output += "\(indent)invariant \(obligation)\n"
      }
    }
    return output
  }

  private mutating func register(_ type: VerificationType) {
    printer.requirements.register(
      type, datatypes: datatypeFields, integerModel: printer.integerModel,
      textProfile: printer.textProfile)
  }
}

private struct NormalizedExecutableExpression {
  let prefix: String
  let expression: VerificationExpression
}

extension Array where Element == VerificationStatement {
  /// Whether anything here needs statements rather than one expression. Reassignment is the
  /// current trigger; loops will be the other once the Raw IR can carry their invariants.
  var requiresStatementForm: Bool {
    contains { statement in
      switch statement {
      // Anything that assigns, or loops, needs statements. `havoc` assigns an arbitrary value and
      // `ghostAssignment` assigns to an existing binding, so both do too.
      case .assignment, .sequenceAssignment, .sequenceAppend, .setInsert, .setRemove,
        .dictionaryAssignment,
        .whileLoop, .countedLoop, .repeatLoop, .havoc,
        .ghostAssignment:
        true

      case .match(_, let arms, _):
        !arms.allSatisfy { $0.body.returnsOnEveryPath }
          || arms.contains { $0.body.requiresStatementForm }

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
