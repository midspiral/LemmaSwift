public struct SemanticResolver: Sendable {
  public let defaultModuleName: String?

  public init(defaultModuleName: String? = nil) {
    self.defaultModuleName = defaultModuleName
  }

  public func resolve(_ rawBundle: RawExtractionBundle) -> SemanticResolutionResult {
    var engine = SemanticResolverEngine(
      rawBundle: rawBundle,
      defaultModuleName: defaultModuleName
    )
    return engine.resolve()
  }

  public func resolveOrThrow(_ rawBundle: RawExtractionBundle) throws -> TypedModule {
    let result = resolve(rawBundle)
    guard let module = result.module, result.succeeded else {
      throw SemanticResolutionError(diagnostics: result.diagnostics)
    }
    return module
  }
}

private struct ResolvedFunctionSignature: Sendable {
  let file: RawSourceFile
  let declaration: RawDeclaration
  let parameters: [TypedParameter]
  let returnType: SemanticType
}

private struct LocalBinding: Sendable {
  let type: SemanticType
  let isMutable: Bool
  let span: SourceSpan
}

private struct ExpressionContext: Sendable {
  var bindings: [String: LocalBinding]
  let returnType: SemanticType
  let permitsResult: Bool
  let inContract: Bool
}

private struct SemanticResolverEngine {
  let rawBundle: RawExtractionBundle
  let defaultModuleName: String?
  var diagnostics: [CompilerDiagnostic] = []

  mutating func resolve() -> SemanticResolutionResult {
    validateBundleSchema()
    appendRawDiagnostics()
    let moduleName = resolveModuleName()
    let signatures = predeclareSelectedFunctions()
    let duplicateIDs = Set(
      signatures.map(\.declaration.symbolID).filter { id in
        signatures.filter { $0.declaration.symbolID == id }.count > 1
      }
    )
    for symbolID in duplicateIDs.sorted() {
      let duplicate = signatures.filter { $0.declaration.symbolID == symbolID }
      diagnostic(
        code: "semantic.duplicate-symbol",
        message: "Selected declarations share the stable symbol ID '\(symbolID)'.",
        span: duplicate.dropFirst().first?.declaration.span
      )
    }

    var functions: [TypedFunction] = []
    for signature in signatures.sorted(by: Self.signatureOrder) where !duplicateIDs.contains(signature.declaration.symbolID) {
      if let function = resolveFunction(signature) {
        functions.append(function)
      }
    }

    let orderedDiagnostics = sortedDiagnostics()
    guard !orderedDiagnostics.contains(where: { $0.severity == .error }) else {
      return SemanticResolutionResult(module: nil, diagnostics: orderedDiagnostics)
    }

    let sourceFiles = rawBundle.files.map {
      TypedSourceFile(sourcePath: $0.sourcePath, sourceHash: $0.sourceHash)
    }
    return SemanticResolutionResult(
      module: TypedModule(name: moduleName, sourceFiles: sourceFiles, functions: functions),
      diagnostics: orderedDiagnostics
    )
  }

  private mutating func validateBundleSchema() {
    guard rawBundle.schemaVersion == RawSourceFile.schemaVersion else {
      diagnostic(
        code: "semantic.unsupported-raw-schema",
        message: "Raw IR schema v\(rawBundle.schemaVersion) is unsupported; expected v\(RawSourceFile.schemaVersion).",
        span: nil
      )
      return
    }
    for file in rawBundle.files where file.schemaVersion != RawSourceFile.schemaVersion {
      diagnostic(
        code: "semantic.unsupported-raw-file-schema",
        message: "Raw source '\(file.sourcePath)' uses schema v\(file.schemaVersion); expected v\(RawSourceFile.schemaVersion).",
        span: nil
      )
    }
  }

  private mutating func appendRawDiagnostics() {
    diagnostics += rawBundle.files.flatMap(\.diagnostics)
  }

  private mutating func resolveModuleName() -> String {
    let names = Set(rawBundle.files.compactMap(\.moduleName))
    if names.count > 1 {
      diagnostic(
        code: "semantic.mixed-modules",
        message: "A semantic compilation accepts one module at a time; found \(names.sorted().joined(separator: ", ")).",
        span: nil
      )
    }
    if let defaultModuleName { return defaultModuleName }
    return names.sorted().first ?? "Main"
  }

  private mutating func predeclareSelectedFunctions() -> [ResolvedFunctionSignature] {
    var results: [ResolvedFunctionSignature] = []
    let files = rawBundle.files.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
    for file in files {
      let declarations = file.declarations.sorted { left, right in
        left.symbolID == right.symbolID
          ? left.span.start.utf8Offset < right.span.start.utf8Offset
          : left.symbolID < right.symbolID
      }
      for declaration in declarations where declaration.selection == .selected {
        guard isSupportedCallableKind(declaration.kind) else {
          diagnostic(
            code: "semantic.declaration.unsupported-kind",
            message: "Selected declaration kind '\(declaration.kind.rawValue)' is outside the pure scalar/sequence subset.",
            span: declaration.span
          )
          continue
        }
        guard let signature = declaration.callableSignature else {
          diagnostic(
            code: "semantic.signature.missing",
            message: "Selected declaration '\(declaration.qualifiedName)' has no callable signature.",
            span: declaration.span
          )
          continue
        }
        guard validateDeclaration(declaration, signature: signature) else { continue }

        var parameters: [TypedParameter] = []
        var valid = true
        var names: Set<String> = []
        for parameter in signature.parameters {
          guard names.insert(parameter.localName).inserted else {
            diagnostic(
              code: "semantic.parameter.duplicate-name",
              message: "Parameter '\(parameter.localName)' appears more than once.",
              span: parameter.span
            )
            valid = false
            continue
          }
          guard let type = resolveType(parameter.type, span: parameter.span) else {
            valid = false
            continue
          }
          parameters.append(
            TypedParameter(
              externalName: parameter.externalName,
              localName: parameter.localName,
              type: type,
              span: parameter.span
            )
          )
        }
        guard let returnType = resolveType(signature.returnType, span: declaration.span) else {
          valid = false
          continue
        }
        guard valid else { continue }
        results.append(
          ResolvedFunctionSignature(
            file: file,
            declaration: declaration,
            parameters: parameters,
            returnType: returnType
          )
        )
      }
    }
    return results
  }

  private func isSupportedCallableKind(_ kind: RawDeclarationKind) -> Bool {
    kind == .freeFunction || kind == .staticMethod
  }

  private mutating func validateDeclaration(
    _ declaration: RawDeclaration,
    signature: RawCallableSignature
  ) -> Bool {
    var valid = true
    for issue in declaration.eligibilityIssues {
      diagnostic(
        code: "semantic.eligibility.\(issue.code)",
        message: issue.message,
        span: issue.span ?? declaration.span
      )
      valid = false
    }
    if declaration.body.status != .syntaxPreserved || declaration.body.syntax == nil {
      diagnostic(
        code: "semantic.body.absent",
        message: "Selected declaration '\(declaration.qualifiedName)' requires a Swift implementation body.",
        span: declaration.span
      )
      valid = false
    }
    if !signature.genericParameters.isEmpty {
      diagnostic(
        code: "semantic.generics.unsupported",
        message: "Generic parameters are outside the initial verification subset.",
        span: declaration.span
      )
      valid = false
    }
    if signature.effects.isAsync || signature.effects.throwsKind != .none || signature.effects.isMutating {
      diagnostic(
        code: "semantic.effects.unsupported",
        message: "Async, throwing, and mutating declarations are outside the pure verification subset.",
        span: declaration.span
      )
      valid = false
    }
    for parameter in signature.parameters where parameter.isInOut || parameter.isVariadic || parameter.hasDefaultValue {
      diagnostic(
        code: "semantic.parameter.unsupported-modifier",
        message: "Inout, variadic, and defaulted parameters are outside the pure verification subset.",
        span: parameter.span
      )
      valid = false
    }
    return valid
  }

  private mutating func resolveFunction(_ signature: ResolvedFunctionSignature) -> TypedFunction? {
    let declaration = signature.declaration
    let parsedStatements: [ParsedStatement]
    do {
      var parser = try RawBodyParser(body: declaration.body)
      parsedStatements = try parser.parse()
    } catch let error as RawBodyParseError {
      diagnostic(code: error.code, message: error.message, span: error.span)
      return nil
    } catch {
      diagnostic(
        code: "semantic.body.invalid",
        message: "Could not parse the preserved Swift body: \(error).",
        span: declaration.span
      )
      return nil
    }

    var bindings: [String: LocalBinding] = [:]
    for parameter in signature.parameters {
      bindings[parameter.localName] = LocalBinding(
        type: parameter.type,
        isMutable: false,
        span: parameter.span
      )
    }
    var bodyContext = ExpressionContext(
      bindings: bindings,
      returnType: signature.returnType,
      permitsResult: false,
      inContract: false
    )
    let bodyDiagnosticCount = diagnostics.count
    var typedBody = resolveStatements(parsedStatements, context: &bodyContext)
    if diagnostics.count == bodyDiagnosticCount {
      typedBody = normalizeBody(typedBody, returnType: signature.returnType, declaration: declaration)
    }

    var contractContext = ExpressionContext(
      bindings: bindings,
      returnType: signature.returnType,
      permitsResult: false,
      inContract: true
    )
    guard let contract = resolveContract(declaration.annotations, context: &contractContext) else {
      return nil
    }
    return TypedFunction(
      symbolID: declaration.symbolID,
      qualifiedName: declaration.qualifiedName,
      parameters: signature.parameters,
      returnType: signature.returnType,
      contract: contract,
      body: typedBody,
      sourcePath: signature.file.sourcePath,
      sourceHash: signature.file.sourceHash,
      span: declaration.span
    )
  }

  private mutating func resolveStatements(
    _ statements: [ParsedStatement],
    context: inout ExpressionContext
  ) -> [TypedStatement] {
    var results: [TypedStatement] = []
    for statement in statements {
      switch statement {
      case .local(let name, let isMutable, let annotation, let initializer, let span):
        if context.bindings[name] != nil {
          diagnostic(
            code: "semantic.local.duplicate-name",
            message: "Local name '\(name)' is already in scope.",
            span: span
          )
          continue
        }
        let annotatedType = annotation.flatMap { resolveType($0, span: span) }
        guard let typedInitializer = resolveExpression(
          initializer,
          expected: annotatedType,
          context: &context
        ) else { continue }
        let type = annotatedType ?? typedInitializer.type
        guard requireType(typedInitializer.type, equals: type, span: typedInitializer.span) else { continue }
        let local = TypedLocalDeclaration(
          name: name,
          type: type,
          isMutable: isMutable,
          initializer: typedInitializer,
          span: span
        )
        context.bindings[name] = LocalBinding(type: type, isMutable: isMutable, span: span)
        results.append(.local(local))
      case .assignment(let name, let value, let span):
        guard let binding = context.bindings[name] else {
          diagnostic(
            code: "semantic.assignment.unknown-name",
            message: "Cannot assign to unknown name '\(name)'.",
            span: span
          )
          continue
        }
        guard binding.isMutable else {
          diagnostic(
            code: "semantic.assignment.immutable",
            message: "Cannot assign to immutable binding '\(name)'.",
            span: span
          )
          continue
        }
        guard let typedValue = resolveExpression(value, expected: binding.type, context: &context),
          requireType(typedValue.type, equals: binding.type, span: typedValue.span)
        else { continue }
        results.append(.assignment(name: name, value: typedValue, span: span))
      case .ifElse(let condition, let thenBody, let elseBody, let span):
        guard let typedCondition = resolveExpression(
          condition,
          expected: .boolean,
          context: &context
        ), requireType(typedCondition.type, equals: .boolean, span: typedCondition.span)
        else { continue }
        var thenContext = context
        var elseContext = context
        let typedThen = resolveStatements(thenBody, context: &thenContext)
        let typedElse = resolveStatements(elseBody, context: &elseContext)
        results.append(
          .ifElse(
            condition: typedCondition,
            thenBody: typedThen,
            elseBody: typedElse,
            span: span
          )
        )
      case .return(let expression, let span):
        switch (context.returnType, expression) {
        case (.void, nil):
          results.append(.return(nil, span: span))
        case (.void, .some):
          diagnostic(
            code: "semantic.return.unexpected-value",
            message: "A Void function cannot return a value.",
            span: span
          )
        case (_, nil):
          diagnostic(
            code: "semantic.return.missing-value",
            message: "A non-Void function must return a value.",
            span: span
          )
        case (_, .some(let expression)):
          guard let typedExpression = resolveExpression(
            expression,
            expected: context.returnType,
            context: &context
          ), requireType(typedExpression.type, equals: context.returnType, span: typedExpression.span)
          else { continue }
          results.append(.return(typedExpression, span: span))
        }
      case .expression(let expression):
        guard let typedExpression = resolveExpression(expression, expected: nil, context: &context) else {
          continue
        }
        results.append(.expression(typedExpression))
      }
    }
    return results
  }

  private mutating func normalizeBody(
    _ body: [TypedStatement],
    returnType: SemanticType,
    declaration: RawDeclaration
  ) -> [TypedStatement] {
    if returnType != .void, body.count == 1, case .expression(let expression) = body[0] {
      guard requireType(expression.type, equals: returnType, span: expression.span) else { return body }
      return [.return(expression, span: expression.span)]
    }
    for statement in body {
      if case .expression = statement {
        diagnostic(
          code: "semantic.statement.expression",
          message: "Only a single-expression function body may contain a bare expression.",
          span: statement.span
        )
      }
    }
    if returnType != .void, !guaranteesReturn(body) {
      diagnostic(
        code: "semantic.return.not-guaranteed",
        message: "Not every path in '\(declaration.qualifiedName)' returns a value.",
        span: declaration.span
      )
    }
    return body
  }

  private func guaranteesReturn(_ body: [TypedStatement]) -> Bool {
    guard let last = body.last else { return false }
    switch last {
    case .return: return true
    case .ifElse(_, let thenBody, let elseBody, _):
      return !elseBody.isEmpty && guaranteesReturn(thenBody) && guaranteesReturn(elseBody)
    default: return false
    }
  }

  private mutating func resolveContract(
    _ annotations: [RawAnnotation],
    context: inout ExpressionContext
  ) -> TypedContract? {
    var requires: [TypedExpression] = []
    var ensures: [TypedExpression] = []
    for annotation in annotations.sorted(by: Self.annotationOrder) {
      switch annotation.kind {
      case .contract, .verify, .pure:
        continue
      case .requires, .ensures:
        guard let specification = annotation.expression else {
          diagnostic(
            code: "semantic.contract.missing-expression",
            message: "The '\(annotation.kind.rawValue)' contract has no parsed expression.",
            span: annotation.span
          )
          continue
        }
        context = ExpressionContext(
          bindings: context.bindings,
          returnType: context.returnType,
          permitsResult: annotation.kind == .ensures,
          inContract: true
        )
        let expression = ParsedExpression.fromSpecification(specification, span: annotation.span)
        guard let typed = resolveExpression(
          expression,
          expected: .boolean,
          context: &context
        ), requireType(typed.type, equals: .boolean, span: typed.span)
        else { continue }
        if annotation.kind == .requires {
          requires.append(typed)
        } else {
          ensures.append(typed)
        }
      case .invariant, .decreases, .assert, .assume, .extern:
        diagnostic(
          code: "semantic.contract.unsupported-directive",
          message: "Contract directive '\(annotation.kind.rawValue)' is outside the M2 semantic subset.",
          span: annotation.span
        )
      }
    }
    return TypedContract(requires: requires, ensures: ensures)
  }

  private mutating func resolveExpression(
    _ expression: ParsedExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    switch expression {
    case .boolean(let value, let span):
      guard requireExpected(.boolean, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .booleanLiteral(value), type: .boolean, span: span)
    case .integer(let value, let span):
      let type = expected?.isInteger == true ? expected! : .swiftInt
      guard type.isInteger, requireExpected(type, expected: expected, span: span),
        integerIsRepresentable(value, in: type)
      else {
        if !integerIsRepresentable(value, in: type) {
          diagnostic(
            code: "semantic.integer.out-of-range",
            message: "Integer literal \(value) is outside \(type.displayName).",
            span: span
          )
        }
        return nil
      }
      return TypedExpression(kind: .integerLiteral(value), type: type, span: span)
    case .nilLiteral(let span):
      guard let expected, case .optional = expected else {
        diagnostic(
          code: "semantic.nil.ambiguous",
          message: "'nil' requires an explicit optional type context.",
          span: span
        )
        return nil
      }
      return TypedExpression(kind: .nilLiteral, type: expected, span: span)
    case .identifier(let name, let span):
      guard let binding = context.bindings[name] else {
        diagnostic(
          code: "semantic.name.unresolved",
          message: "Cannot resolve name '\(name)' in this lexical scope.",
          span: span
        )
        return nil
      }
      guard requireExpected(binding.type, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .identifier(name), type: binding.type, span: span)
    case .result(let span):
      guard context.permitsResult else {
        diagnostic(
          code: "semantic.result.unavailable",
          message: "\\result is only available in an ensures contract.",
          span: span
        )
        return nil
      }
      guard context.returnType != .void else {
        diagnostic(
          code: "semantic.result.void",
          message: "\\result is unavailable for a Void function.",
          span: span
        )
        return nil
      }
      guard requireExpected(context.returnType, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .result, type: context.returnType, span: span)
    case .unsupported(let reason, let span):
      diagnostic(code: "semantic.expression.unsupported", message: reason, span: span)
      return nil
    case .sequence(let elements, let span):
      let expectedElement: SemanticType?
      if let expected, case .sequence(let element) = expected {
        expectedElement = element
      } else {
        expectedElement = nil
      }
      if elements.isEmpty, expectedElement == nil {
        diagnostic(
          code: "semantic.sequence.empty-ambiguous",
          message: "An empty array literal requires an explicit sequence type context.",
          span: span
        )
        return nil
      }
      var typedElements: [TypedExpression] = []
      var elementType = expectedElement
      for element in elements {
        guard let typedElement = resolveExpression(
          element,
          expected: elementType,
          context: &context
        ) else { return nil }
        if elementType == nil { elementType = typedElement.type }
        guard let elementType, requireType(typedElement.type, equals: elementType, span: typedElement.span)
        else { return nil }
        typedElements.append(typedElement)
      }
      guard let elementType else { return nil }
      let type = SemanticType.sequence(elementType)
      guard requireExpected(type, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .sequenceLiteral(typedElements), type: type, span: span)
    case .unary(let operation, let operand, let span):
      switch operation {
      case "!":
        guard let typedOperand = resolveExpression(
          operand,
          expected: .boolean,
          context: &context
        ), requireExpected(.boolean, expected: expected, span: span),
          requireType(typedOperand.type, equals: .boolean, span: typedOperand.span)
        else { return nil }
        return TypedExpression(
          kind: .unary(operator: .logicalNot, operand: typedOperand),
          type: .boolean,
          span: span
        )
      case "-":
        let expectedInteger = expected?.isInteger == true ? expected : nil
        guard let typedOperand = resolveExpression(
          operand,
          expected: expectedInteger,
          context: &context
        ), typedOperand.type.isInteger,
          isSignedInteger(typedOperand.type),
          requireExpected(typedOperand.type, expected: expected, span: span)
        else {
          diagnostic(
            code: "semantic.unary.unsupported",
            message: "Unary '-' requires a signed bounded integer.",
            span: span
          )
          return nil
        }
        return TypedExpression(
          kind: .unary(operator: .negate, operand: typedOperand),
          type: typedOperand.type,
          span: span
        )
      default:
        diagnostic(
          code: "semantic.unary.unsupported",
          message: "Unary operator '\(operation)' is unsupported.",
          span: span
        )
        return nil
      }
    case .binary(let operation, let left, let right, let span):
      return resolveBinary(
        operation,
        left: left,
        right: right,
        span: span,
        expected: expected,
        context: &context
      )
    case .member(let base, let member, let span):
      guard member == "count" else {
        diagnostic(
          code: "semantic.member.unsupported",
          message: "Member '\(member)' is outside the scalar/sequence subset.",
          span: span
        )
        return nil
      }
      guard let typedBase = resolveExpression(base, expected: nil, context: &context),
        case .sequence = typedBase.type,
        requireExpected(.swiftInt, expected: expected, span: span)
      else {
        diagnostic(
          code: "semantic.member.invalid-base",
          message: "'.count' is available only on immutable sequences.",
          span: span
        )
        return nil
      }
      return TypedExpression(kind: .sequenceCount(typedBase), type: .swiftInt, span: span)
    case .subscriptAccess(let sequence, let index, let span):
      guard let typedSequence = resolveExpression(sequence, expected: nil, context: &context),
        case .sequence(let elementType) = typedSequence.type,
        let typedIndex = resolveExpression(index, expected: .swiftInt, context: &context),
        requireType(typedIndex.type, equals: .swiftInt, span: typedIndex.span),
        requireExpected(elementType, expected: expected, span: span)
      else {
        diagnostic(
          code: "semantic.subscript.invalid",
          message: "Subscripts require a sequence and an Int index.",
          span: span
        )
        return nil
      }
      return TypedExpression(
        kind: .subscriptAccess(sequence: typedSequence, index: typedIndex),
        type: elementType,
        span: span
      )
    case .call(_, _, let span):
      diagnostic(
        code: "semantic.call.unsupported",
        message: "Function calls are deferred until dependency and termination semantics are available.",
        span: span
      )
      return nil
    }
  }

  private mutating func resolveBinary(
    _ operation: String,
    left: ParsedExpression,
    right: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    switch operation {
    case "&&", "||", "==>", "<==>":
      if (operation == "==>" || operation == "<==>") && !context.inContract {
        diagnostic(
          code: "semantic.operator.contract-only",
          message: "Operator '\(operation)' is available only in contracts.",
          span: span
        )
        return nil
      }
      guard let typedLeft = resolveExpression(left, expected: .boolean, context: &context),
        let typedRight = resolveExpression(right, expected: .boolean, context: &context),
        requireExpected(.boolean, expected: expected, span: span),
        requireType(typedLeft.type, equals: .boolean, span: typedLeft.span),
        requireType(typedRight.type, equals: .boolean, span: typedRight.span)
      else { return nil }
      let typedOperator: TypedBinaryOperator = switch operation {
      case "&&": .logicalAnd
      case "||": .logicalOr
      case "==>": .implies
      default: .equivalent
      }
      return TypedExpression(
        kind: .binary(
          operator: typedOperator,
          left: typedLeft,
          right: typedRight,
          requiresOverflowCheck: false,
          requiresNonZeroCheck: false
        ),
        type: .boolean,
        span: span
      )
    case "==", "!=", "===", "!==":
      if (operation == "===" || operation == "!==") && !context.inContract {
        diagnostic(
          code: "semantic.operator.identity",
          message: "Identity operators are unsupported in executable scalar bodies.",
          span: span
        )
        return nil
      }
      guard let pair = resolveComparablePair(left, right, context: &context),
        requireExpected(.boolean, expected: expected, span: span)
      else { return nil }
      let typedOperator: TypedBinaryOperator = (operation == "!=" || operation == "!==") ? .notEqual : .equal
      return TypedExpression(
        kind: .binary(
          operator: typedOperator,
          left: pair.left,
          right: pair.right,
          requiresOverflowCheck: false,
          requiresNonZeroCheck: false
        ),
        type: .boolean,
        span: span
      )
    case "<", "<=", ">", ">=":
      guard let pair = resolveIntegerPair(left, right, expected: nil, context: &context),
        requireExpected(.boolean, expected: expected, span: span)
      else { return nil }
      let typedOperator: TypedBinaryOperator = switch operation {
      case "<": .lessThan
      case "<=": .lessThanOrEqual
      case ">": .greaterThan
      default: .greaterThanOrEqual
      }
      return TypedExpression(
        kind: .binary(
          operator: typedOperator,
          left: pair.left,
          right: pair.right,
          requiresOverflowCheck: false,
          requiresNonZeroCheck: false
        ),
        type: .boolean,
        span: span
      )
    case "+", "-", "*", "/", "%":
      let expectedInteger = expected?.isInteger == true ? expected : nil
      guard let pair = resolveIntegerPair(
        left,
        right,
        expected: expectedInteger,
        context: &context
      ), requireExpected(pair.left.type, expected: expected, span: span)
      else { return nil }
      let typedOperator: TypedBinaryOperator = switch operation {
      case "+": .add
      case "-": .subtract
      case "*": .multiply
      case "/": .divide
      default: .remainder
      }
      return TypedExpression(
        kind: .binary(
          operator: typedOperator,
          left: pair.left,
          right: pair.right,
          requiresOverflowCheck: true,
          requiresNonZeroCheck: operation == "/" || operation == "%"
        ),
        type: pair.left.type,
        span: span
      )
    default:
      diagnostic(
        code: "semantic.binary.unsupported",
        message: "Binary operator '\(operation)' is unsupported.",
        span: span
      )
      return nil
    }
  }

  private mutating func resolveComparablePair(
    _ left: ParsedExpression,
    _ right: ParsedExpression,
    context: inout ExpressionContext
  ) -> (left: TypedExpression, right: TypedExpression)? {
    if left.isIntegerLiteral, !right.isIntegerLiteral {
      guard let typedRight = resolveExpression(right, expected: nil, context: &context),
        let typedLeft = resolveExpression(left, expected: typedRight.type, context: &context),
        requireType(typedLeft.type, equals: typedRight.type, span: typedLeft.span)
      else { return nil }
      return (typedLeft, typedRight)
    }
    guard let typedLeft = resolveExpression(left, expected: nil, context: &context),
      let typedRight = resolveExpression(right, expected: typedLeft.type, context: &context),
      requireType(typedRight.type, equals: typedLeft.type, span: typedRight.span)
    else { return nil }
    return (typedLeft, typedRight)
  }

  private mutating func resolveIntegerPair(
    _ left: ParsedExpression,
    _ right: ParsedExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> (left: TypedExpression, right: TypedExpression)? {
    if let expected {
      guard expected.isInteger,
        let typedLeft = resolveExpression(left, expected: expected, context: &context),
        let typedRight = resolveExpression(right, expected: expected, context: &context),
        requireType(typedLeft.type, equals: expected, span: typedLeft.span),
        requireType(typedRight.type, equals: expected, span: typedRight.span)
      else { return nil }
      return (typedLeft, typedRight)
    }
    if left.isIntegerLiteral, !right.isIntegerLiteral {
      guard let typedRight = resolveExpression(right, expected: nil, context: &context),
        typedRight.type.isInteger,
        let typedLeft = resolveExpression(left, expected: typedRight.type, context: &context)
      else {
        diagnostic(
          code: "semantic.integer.required",
          message: "Arithmetic and ordered comparison require matching bounded integer operands.",
          span: left.span
        )
        return nil
      }
      return (typedLeft, typedRight)
    }
    guard let typedLeft = resolveExpression(left, expected: nil, context: &context),
      typedLeft.type.isInteger,
      let typedRight = resolveExpression(right, expected: typedLeft.type, context: &context),
      requireType(typedRight.type, equals: typedLeft.type, span: typedRight.span)
    else {
      diagnostic(
        code: "semantic.integer.required",
        message: "Arithmetic and ordered comparison require matching bounded integer operands.",
        span: left.span
      )
      return nil
    }
    return (typedLeft, typedRight)
  }

  private mutating func resolveType(_ rawType: RawTypeReference, span: SourceSpan) -> SemanticType? {
    switch rawType.kind {
    case .named:
      let name = rawType.name ?? rawType.spelling
      switch name {
      case "Bool", "Swift.Bool": return .boolean
      case "Int", "Swift.Int": return .swiftInt
      case "UInt8", "Swift.UInt8": return .swiftUInt8
      case "Void", "Swift.Void", "()": return .void
      default:
        diagnostic(
          code: "semantic.type.unsupported",
          message: "Type '\(rawType.spelling)' is outside the scalar/sequence subset.",
          span: span
        )
        return nil
      }
    case .optional:
      guard rawType.children.count == 1, let wrapped = resolveType(rawType.children[0], span: span) else {
        diagnostic(
          code: "semantic.type.invalid-optional",
          message: "Optional type '\(rawType.spelling)' must have one supported wrapped type.",
          span: span
        )
        return nil
      }
      guard wrapped != .void else {
        diagnostic(
          code: "semantic.type.optional-void",
          message: "Void cannot be wrapped in an optional type.",
          span: span
        )
        return nil
      }
      return .optional(wrapped)
    case .array:
      guard rawType.children.count == 1, let element = resolveType(rawType.children[0], span: span) else {
        diagnostic(
          code: "semantic.type.invalid-array",
          message: "Array type '\(rawType.spelling)' must have one supported element type.",
          span: span
        )
        return nil
      }
      guard element != .void else {
        diagnostic(
          code: "semantic.type.sequence-void",
          message: "Void cannot be an array element type.",
          span: span
        )
        return nil
      }
      return .sequence(element)
    case .dictionary, .tuple, .function, .unsupported:
      diagnostic(
        code: "semantic.type.unsupported",
        message: "Type '\(rawType.spelling)' is outside the scalar/sequence subset.",
        span: span
      )
      return nil
    }
  }

  private mutating func requireExpected(
    _ actual: SemanticType,
    expected: SemanticType?,
    span: SourceSpan
  ) -> Bool {
    guard let expected else { return true }
    return requireType(actual, equals: expected, span: span)
  }

  private mutating func requireType(
    _ actual: SemanticType,
    equals expected: SemanticType,
    span: SourceSpan
  ) -> Bool {
    guard actual == expected else {
      diagnostic(
        code: "semantic.type.mismatch",
        message: "Expected \(expected.displayName), found \(actual.displayName).",
        span: span
      )
      return false
    }
    return true
  }

  private func isSignedInteger(_ type: SemanticType) -> Bool {
    if case .boundedInteger(_, let signed) = type { return signed }
    return false
  }

  private func integerIsRepresentable(_ value: Int64, in type: SemanticType) -> Bool {
    guard case .boundedInteger(let bits, let signed) = type, bits > 0, bits <= 64 else {
      return false
    }
    if signed {
      guard bits < 64 else { return true }
      let limit = Int64(1) << Int64(bits - 1)
      return value >= -limit && value < limit
    }
    guard value >= 0 else { return false }
    guard bits < 63 else { return true }
    return value <= (Int64(1) << Int64(bits)) - 1
  }

  private mutating func diagnostic(code: String, message: String, span: SourceSpan?) {
    diagnostics.append(
      CompilerDiagnostic(severity: .error, code: code, message: message, span: span)
    )
  }

  private func sortedDiagnostics() -> [CompilerDiagnostic] {
    diagnostics.sorted { left, right in
      let leftFile = left.span?.file ?? ""
      let rightFile = right.span?.file ?? ""
      if leftFile != rightFile { return leftFile < rightFile }
      let leftOffset = left.span?.start.utf8Offset ?? -1
      let rightOffset = right.span?.start.utf8Offset ?? -1
      if leftOffset != rightOffset { return leftOffset < rightOffset }
      if left.code != right.code { return left.code < right.code }
      return left.message < right.message
    }
  }

  private static func signatureOrder(
    _ left: ResolvedFunctionSignature,
    _ right: ResolvedFunctionSignature
  ) -> Bool {
    left.declaration.symbolID == right.declaration.symbolID
      ? left.file.sourcePath < right.file.sourcePath
      : left.declaration.symbolID < right.declaration.symbolID
  }

  private static func annotationOrder(_ left: RawAnnotation, _ right: RawAnnotation) -> Bool {
    left.span.start.utf8Offset == right.span.start.utf8Offset
      ? left.kind.rawValue < right.kind.rawValue
      : left.span.start.utf8Offset < right.span.start.utf8Offset
  }
}

private extension ParsedExpression {
  static func fromSpecification(_ expression: SpecificationExpression, span: SourceSpan) -> ParsedExpression {
    switch expression.kind {
    case .identifier:
      return .identifier(expression.value ?? "<missing>", span)
    case .integerLiteral:
      if let value = expression.value.flatMap(Int64.init) { return .integer(value, span) }
      return .unsupported("Invalid integer literal in specification.", span)
    case .booleanLiteral:
      return .boolean(expression.value == "true", span)
    case .undefinedLiteral:
      return .nilLiteral(span)
    case .result:
      return .result(span)
    case .unary:
      guard let operation = expression.value, let operand = expression.children.first else {
        return .unsupported("Malformed unary specification expression.", span)
      }
      return .unary(operation, fromSpecification(operand, span: span), span)
    case .binary:
      guard let operation = expression.value, expression.children.count == 2 else {
        return .unsupported("Malformed binary specification expression.", span)
      }
      return .binary(
        operation,
        fromSpecification(expression.children[0], span: span),
        fromSpecification(expression.children[1], span: span),
        span
      )
    case .memberAccess:
      guard let member = expression.value, let base = expression.children.first else {
        return .unsupported("Malformed member specification expression.", span)
      }
      return .member(fromSpecification(base, span: span), member, span)
    case .subscriptAccess:
      guard expression.children.count == 2 else {
        return .unsupported("Malformed subscript specification expression.", span)
      }
      return .subscriptAccess(
        fromSpecification(expression.children[0], span: span),
        fromSpecification(expression.children[1], span: span),
        span
      )
    case .call:
      guard let callee = expression.children.first else {
        return .unsupported("Malformed call specification expression.", span)
      }
      return .call(
        fromSpecification(callee, span: span),
        expression.children.dropFirst().map { fromSpecification($0, span: span) },
        span
      )
    case .stringLiteral:
      return .unsupported("String literals are outside the scalar/sequence subset.", span)
    case .lambda, .quantifier:
      return .unsupported("Lambdas and quantifiers are outside the M2 semantic subset.", span)
    }
  }
}
