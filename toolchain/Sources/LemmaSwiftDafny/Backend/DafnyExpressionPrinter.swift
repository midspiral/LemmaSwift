// Verification IR expressions as Dafny expression text. Executable arithmetic follows the
// module's integer model, while contracts, invariants, proof steps, and decreases clauses always
// denote mathematical arithmetic. Fixed-width and truncating operations retain their own exact
// encodings where native Dafny operators have different semantics.

import LemmaSwiftCompiler

/// What `\result` refers to, and what a recursive mention of the function looks like.
/// A Dafny function has no result variable, so `\result` in an `ensures` clause has to be
/// rendered as a call to the function itself with its own parameters.
struct DafnyFunctionContext {
  let name: String
  let parameterNames: [String]
  /// Methods name their result; functions have none and refer to themselves instead.
  let resultName: String?

  /// How `\result` is spelled. A Dafny function has no result variable, so a postcondition has
  /// to name the function applied to its own parameters; a method names its out-parameter.
  var selfApplication: String {
    if let resultName { return resultName }
    return "\(name)(\(parameterNames.joined(separator: ", ")))"
  }
}

struct DafnyExpressionPrinter {
  private enum Purpose {
    case executable
    case specification
  }

  let context: DafnyFunctionContext
  /// Maps a callee's stable symbol ID to the Dafny name its function was emitted under. A symbol
  /// ID is not an identifier — `Core::Rules.f(x:Int)` — so it can never be mangled directly.
  let callableNames: [String: String]
  /// Callees emitted as methods. A Dafny method cannot appear in an expression, so calling one
  /// is refused here rather than emitted as Dafny that would not resolve.
  let statementFormCallees: Set<String>
  let integerModel: VerificationIntegerModel
  var requirements = DafnyPreludeRequirements()
  private var purpose = Purpose.executable

  init(
    context: DafnyFunctionContext,
    callableNames: [String: String],
    statementFormCallees: Set<String>,
    integerModel: VerificationIntegerModel
  ) {
    self.context = context
    self.callableNames = callableNames
    self.statementFormCallees = statementFormCallees
    self.integerModel = integerModel
  }

  /// Contracts are mathematical even in `swiftChecked`: only operations the Swift body executes
  /// can overflow. Recursive rendering observes this purpose until the complete clause is done.
  mutating func renderSpecification(_ expression: VerificationExpression) throws -> String {
    let previous = purpose
    purpose = .specification
    defer { purpose = previous }
    return try render(expression)
  }

  /// Dafny accepts one clause per top-level conjunct. Flatten only the outer logical-and spine:
  /// conjunctions nested under implication, quantification, disjunction, or negation keep their
  /// source meaning and remain one expression. Recursing left before right preserves source order
  /// and the well-formedness dependencies Dafny allows between successive clauses.
  mutating func renderSpecificationConjuncts(
    _ expression: VerificationExpression
  ) throws -> [String] {
    var rendered: [String] = []
    for conjunct in expression.topLevelConjuncts {
      rendered.append(try renderSpecification(conjunct))
    }
    return rendered
  }

  /// Expressions are fully parenthesised rather than emitted at minimum precedence: the text
  /// is read by a prover, not a person, and a missing parenthesis changes what is proved.
  mutating func render(_ expression: VerificationExpression) throws -> String {
    switch expression.kind {
    case .booleanLiteral(let value):
      return value ? "true" : "false"

    case .integerLiteral(let value):
      return value < 0 ? "(\(value))" : "\(value)"

    case .optionalInjection(let value):
      requirements.requireOptional()
      return "Some(\(try render(value)))"

    case .variable(let name):
      return name

    case .result:
      return context.selfApplication

    case .unary(let operation, let operand):
      return try render(operation, operand: operand, resultType: expression.type)

    case .binary(let operation, let left, let right, _, _):
      return try render(operation, left: left, right: right)

    case .conditional(let condition, let thenValue, let elseValue):
      // Dafny's conditional expression, parenthesised like every composite here: its else-arm
      // extends as far right as it can, which would otherwise capture a following operator.
      return "(if \(try render(condition)) then \(try render(thenValue)) else \(try render(elseValue)))"

    case .quantifier(let quantifier, let binder, let binderType, let body):
      // Parenthesised because Dafny's `::` extends as far right as it can, which would otherwise
      // swallow a following conjunct.
      let keyword = quantifier == .forAll ? "forall" : "exists"
      return "(\(keyword) \(binder): \(binderType.rawValue) :: \(try render(body)))"

    case .fieldAccess(let base, let field):
      // A Swift struct becomes a datatype with one constructor, so its stored properties are
      // that constructor's destructors and are read with the same dot.
      return "\(try render(base)).\(field)"

    case .text(let operation, let operands):
      return try render(textOperation: operation, operands: operands, at: expression.span)

    case .stringLiteral(let value):
      guard ASCII.isTextDomainValue(value) else {
        throw DafnyBackendError.unsupportedExpression(
          description: "a string literal outside the asciiNoCR text domain",
          span: expression.span
        )
      }
      return DafnyStringEscaping.literal(value)

    case .constructor(let name, let arguments):
      guard let constructor = DafnyIdentifier.mangled(name) else {
        throw DafnyBackendError.unrepresentableName(
          qualifiedName: name,
          span: expression.span
        )
      }
      return "\(constructor)(\(try arguments.map { try render($0) }.joined(separator: ", ")))"

    case .enumRawValue(let base, let cases):
      let subject = try render(base)
      let arms = try cases.map { mapping -> String in
        guard let constructor = DafnyIdentifier.mangled(mapping.constructorName) else {
          throw DafnyBackendError.unrepresentableName(
            qualifiedName: mapping.constructorName,
            span: expression.span
          )
        }
        return "case \(constructor) => \(renderedInteger(mapping.rawValue))"
      }
      return "(match \(subject) { \(arms.joined(separator: " ")) })"

    case .rawEnumInitialization(let rawValue, let cases):
      requirements.requireOptional()
      let candidate = try render(rawValue)
      var result = "None"
      for mapping in cases.reversed() {
        guard let constructor = DafnyIdentifier.mangled(mapping.constructorName) else {
          throw DafnyBackendError.unrepresentableName(
            qualifiedName: mapping.constructorName,
            span: expression.span
          )
        }
        result =
          "(if (\(candidate) == \(renderedInteger(mapping.rawValue))) "
          + "then Some(\(constructor)) else \(result))"
      }
      return result

    case .setLiteral(let elements):
      return "{\(try elements.map { try render($0) }.joined(separator: ", "))}"

    case .dictionaryLiteral(let entries):
      let rendered = try entries.map { entry in
        "\(try render(entry.key)) := \(try render(entry.value))"
      }
      return "map[\(rendered.joined(separator: ", "))]"

    case .dictionaryLookup(let dictionary, let key, let fallback):
      // Swift's `d[k]` is total: absent keys answer nil. Dafny's `m[k]` demands presence, so
      // the emission carries the membership test and the Option the type already promises.
      let renderedDictionary = try render(dictionary)
      let renderedKey = try render(key)
      requirements.requireOptional()
      let absent = try fallback.map { try render($0) } ?? "None"
      let present = fallback == nil
        ? "Some(\(renderedDictionary)[\(renderedKey)])"
        : "\(renderedDictionary)[\(renderedKey)]"
      return "(if \(renderedKey) in \(renderedDictionary) then \(present) else \(absent))"

    case .dictionaryKeys(let dictionary):
      return "\(try render(dictionary)).Keys"

    case .collectionContains(let collection, let element):
      return "(\(try render(element)) in \(try render(collection)))"

    case .characterLiteral, .sequenceQuantifier:
      // Unreachable in a correct pipeline: nothing constructs these until their feature lands.
      // Present so a feature applied halfway fails loudly rather than emitting nothing.
      throw DafnyBackendError.unsupportedExpression(
        description: "this expression form has no Dafny emission yet",
        span: expression.span
      )

    case .call(let symbolID, let kind, let arguments):
      return try render(symbolID: symbolID, kind: kind, arguments: arguments, at: expression.span)

    case .nilLiteral:
      requirements.requireOptional()
      return "None"

    case .sequenceLiteral(let elements):
      let rendered = try elements.map { try render($0) }
      return "[\(rendered.joined(separator: ", "))]"

    case .sequenceCount(let sequence):
      return "|\(try render(sequence))|"

    case .subscriptAccess(let sequence, let index):
      // Dafny's native sequence access has the same in-range proof obligation as Swift's
      // trapping subscript, so no semantic wrapper is needed.
      return "\(try render(sequence))[\(try render(index))]"
    }
  }

  private func renderedInteger(_ value: Int64) -> String {
    value < 0 ? "(\(value))" : "\(value)"
  }

  /// A value-returning Dafny method can be invoked only as a statement. Nil means this expression
  /// is not a whole call to one; arguments still go through ordinary expression rendering, which
  /// deliberately rejects a nested method call rather than changing Swift evaluation order.
  mutating func renderStatementFormCall(
    _ expression: VerificationExpression
  ) throws -> String? {
    guard case .call(let symbolID, _, let arguments) = expression.kind,
      statementFormCallees.contains(symbolID)
    else { return nil }
    guard let name = callableNames[symbolID] else {
      throw DafnyBackendError.calleeOutsideModule(symbolID: symbolID, span: expression.span)
    }
    let rendered = try arguments.map { try render($0) }
    return "\(name)(\(rendered.joined(separator: ", ")))"
  }

  private mutating func render(
    _ operation: VerificationUnaryOperator,
    operand: VerificationExpression,
    resultType: VerificationType
  ) throws -> String {
    let inner = try render(operand)
    switch operation {
    case .logicalNot:
      return "(!\(inner))"
    case .negate:
      guard integerModel == .swiftChecked, purpose == .executable else {
        return "(-\(inner))"
      }
      // Negating the minimum value of a signed type overflows in Swift-checked mode, so this is
      // checked rather than emitted as a bare `-`.
      guard let type = DafnyType.integer(resultType) else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: resultType),
          span: operand.span
        )
      }
      let checked = DafnyCheckedOperator(operation: .negate, type: type)
      requirements.require(checked)
      return "\(checked.name)(\(inner))"
    }
  }

  private mutating func render(
    _ operation: VerificationBinaryOperator,
    left: VerificationExpression,
    right: VerificationExpression
  ) throws -> String {
    let lhs = try render(left)
    let rhs = try render(right)

    if shouldUseCheckedOperation(operation), let checkedOperation = Self.checkedOperation(operation)
    {
      // Swift traps on overflow unconditionally, so the checked form is used regardless of
      // the IR's hint flags: the flags say where the resolver expected a check, not where
      // Swift performs one.
      guard let type = DafnyType.integer(left.type) else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: left.type),
          span: left.span
        )
      }
      let checked = DafnyCheckedOperator(operation: checkedOperation, type: type)
      requirements.require(checked)
      return "\(checked.name)(\(lhs), \(rhs))"
    }

    switch operation {
    case .divide:
      requirements.requireTruncatingDivision()
      return "JSTruncDiv(\(lhs), \(rhs))"
    case .remainder:
      requirements.requireTruncatingRemainder()
      return "JSRem(\(lhs), \(rhs))"
    default:
      break
    }

    return "(\(lhs) \(Self.symbol(operation)) \(rhs))"
  }

  private func shouldUseCheckedOperation(_ operation: VerificationBinaryOperator) -> Bool {
    switch operation {
    case .bitwiseAnd, .shiftLeft:
      return true
    case .add, .subtract, .multiply, .divide, .remainder:
      return integerModel == .swiftChecked && purpose == .executable
    default:
      return false
    }
  }

  private mutating func render(
    symbolID: String,
    kind: VerificationCallKind,
    arguments: [VerificationExpression],
    at span: SourceSpan
  ) throws -> String {
    // Both kinds are callable. A trusted callee is emitted as an axiom carrying its contract, so
    // the caller still has to discharge its preconditions — what is not checked is whether the
    // Swift implementation honours the postconditions it claims.

    guard !statementFormCallees.contains(symbolID) else {
      throw DafnyBackendError.calleeIsStatementForm(symbolID: symbolID, span: span)
    }
    guard let name = callableNames[symbolID] else {
      // The complete configured module is named before emission. A missing entry therefore means
      // the callee lies outside that compilation unit; inventing an import or an assumption would
      // silently change the proof claim.
      throw DafnyBackendError.calleeOutsideModule(symbolID: symbolID, span: span)
    }
    let rendered = try arguments.map { try render($0) }
    return "\(name)(\(rendered.joined(separator: ", ")))"
  }

  private static func checkedOperation(
    _ operation: VerificationBinaryOperator
  ) -> DafnyCheckedOperator.Operation? {
    switch operation {
    case .add: .add
    case .subtract: .subtract
    case .multiply: .multiply
    case .divide: .divide
    case .remainder: .remainder
    case .bitwiseAnd: .bitwiseAnd
    case .shiftLeft: .shiftLeft
    default: nil
    }
  }

  private static func symbol(_ operation: VerificationBinaryOperator) -> String {
    switch operation {
    case .lessThan: "<"
    case .lessThanOrEqual: "<="
    case .greaterThan: ">"
    case .greaterThanOrEqual: ">="
    case .equal: "=="
    case .notEqual: "!="
    case .logicalAnd: "&&"
    case .logicalOr: "||"
    case .implies: "==>"
    case .equivalent: "<==>"
    case .add: "+"
    case .subtract: "-"
    case .multiply: "*"
    case .divide, .remainder, .bitwiseAnd, .shiftLeft: ""
    }
  }
}

extension VerificationExpression {
  fileprivate var topLevelConjuncts: [VerificationExpression] {
    guard case .binary(let operation, let left, let right, _, _) = kind,
      operation == .logicalAnd
    else { return [self] }
    return left.topLevelConjuncts + right.topLevelConjuncts
  }
}


extension DafnyExpressionPrinter {
  /// The Stage 2 text operations, each exact on the asciiNoCR domain. Concatenation under
  /// `swiftChecked` routes through the prelude's `ConcatString`, whose precondition is the
  /// combined-length bound Swift's `Int` count imposes; mathematical mode emits Dafny's own
  /// sequence `+`. Prefix is Dafny's sequence-prefix `<=`; suffix compares the tail slice.
  mutating func render(
    textOperation: VerificationTextOperation,
    operands: [VerificationExpression],
    at span: SourceSpan
  ) throws -> String {
    func operand(_ index: Int) throws -> String {
      guard operands.indices.contains(index) else {
        throw DafnyBackendError.unsupportedExpression(
          description: "a text operation with missing operands", span: span)
      }
      return try render(operands[index])
    }
    switch textOperation {
    case .concat:
      let left = try operand(0)
      let right = try operand(1)
      guard integerModel == .swiftChecked else { return "(\(left) + \(right))" }
      requirements.requireCheckedTextConcat()
      return "ConcatString(\(left), \(right))"
    case .isEmpty:
      return "(|\(try operand(0))| == 0)"
    case .hasPrefix:
      return "(\(try operand(1)) <= \(try operand(0)))"
    case .hasSuffix:
      let base = try operand(0)
      let suffix = try operand(1)
      return "(|\(suffix)| <= |\(base)| && \(base)[|\(base)| - |\(suffix)|..] == \(suffix))"
    case .less, .lessOrEqual, .greater, .greaterOrEqual:
      throw DafnyBackendError.unsupportedExpression(
        description: "string ordering, which is outside the current text profile's operations",
        span: span
      )
    }
  }
}
