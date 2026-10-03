import SwiftSyntax

struct ExpressionTranslator {
  let session: CompilerSession
  let generics: Set<String>
  let functions: Set<String>
  var variables: [String: VerificationType]
  let nominals: NominalModels
  var aliases: [String: String] = [:]
  var inSpecification = false
  var proofs: ProofContext?
  var pureFunctions: Set<String> = []
  var quantifiers: [String: GeneratedQuantifier] = [:]
  var refinements: [String: VerificationType] = [:]
  var breakTargetsSwitch = false
  var implicitUnwraps: Set<String> = []
  var chainBindings: [SyntaxIdentifier: VerificationExpression] = [:]
  var textProfile = "asciiNoCR"
  var inCollectionCallback = false

  func compilerType(_ expression: ExprSyntax) throws -> VerificationType {
    let start = expression.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = expression.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length) else {
      throw TranslationError("Missing compiler type at byte \(start): \(expression.trimmedDescription)")
    }
    return try verificationType(spelling, generics: generics, nominals: nominals)
  }

  func expression(_ syntax: ExprSyntax) throws -> VerificationExpression {
    if let value = chainBindings[syntax.id] { return value }
    if let chain = firstOptionalChain(syntax) {
      return try optionalChain(syntax, startingAt: chain)
    }
    if let construction = try enumConstruction(syntax) { return construction }
    if let call = syntax.as(FunctionCallExprSyntax.self), let operation = try collectionOperation(call) { return operation }
    if syntax.is(SwitchExprSyntax.self) {
      throw TranslationError(inSpecification
        ? "A specification switch requires a contextual result type"
        : "Switch expressions are currently supported only in specifications")
    }
    if let value = syntax.as(BooleanLiteralExprSyntax.self) {
      if (try? compilerType(syntax)) == .bool { return .boolean(value.literal.text == "true") }
      // Contextual array literals may have an ArrayLiteralElement display type.
      // The cursor still identifies their actual literal type, including custom
      // ExpressibleByBooleanLiteral types, so use that identity directly.
      let binding = try session.symbol(at: value.literal.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift", binding.usr == "s:Sb", binding.kind.hasSuffix(".struct") else {
        throw TranslationError("Boolean literal does not have Swift.Bool type")
      }
      return .boolean(value.literal.text == "true")
    }
    let type = try compilerType(syntax)
    if let forced = syntax.as(ForceUnwrapExprSyntax.self) {
      let value = try expression(forced.expression)
      guard case .optional(let wrapped) = value.type else { throw TranslationError("Unwrapping requires an optional") }
      return .builtin("optional.value", [value], wrapped)
    }
    if syntax.is(NilLiteralExprSyntax.self), case .optional = type {
      return .builtin("optional.none", [], type)
    }
    if let value = syntax.as(StringLiteralExprSyntax.self) {
      guard type == .text else { throw TranslationError("String literal does not have Swift.String type") }
      return .text(try decodeTextLiteral(value, profile: textProfile))
    }
    if let value = syntax.as(IntegerLiteralExprSyntax.self) {
      let text = value.literal.text.replacingOccurrences(of: "_", with: "")
      guard type == .int, text.allSatisfy({ $0.isASCII && $0.isNumber }) else {
        throw TranslationError("Only decimal Int literals are supported")
      }
      return .integer(text)
    }
    if let name = syntax.as(DeclReferenceExprSyntax.self) {
      let binding = try session.symbol(at: name.baseName.positionAfterSkippingLeadingTrivia.utf8Offset,
        contextualParameterLength: inCollectionCallback ? name.baseName.text.utf8.count : nil)
      guard variables[binding.usr] == type else {
        throw TranslationError("Reference is not a compiler-bound local or parameter: \(name.trimmedDescription)")
      }
      return .variable(aliases[binding.usr] ?? binding.usr, type)
    }
    if let tuple = syntax.as(TupleExprSyntax.self), tuple.elements.count == 1,
      let element = tuple.elements.first, element.label == nil {
      return try expression(element.expression)
    }
    if let binary = syntax.as(InfixOperatorExprSyntax.self) { return try binaryExpression(binary, type: type) }
    if let conditional = syntax.as(TernaryExprSyntax.self) {
      let condition = try expression(conditional.condition, expected: .bool)
      let yes = try expression(conditional.thenExpression, expected: type)
      let no = try expression(conditional.elseExpression, expected: type)
      guard condition.type == .bool, yes.type == type, no.type == type else {
        throw TranslationError("Invalid conditional expression types")
      }
      return .conditional(condition, yes, no, type)
    }
    if let prefix = syntax.as(PrefixOperatorExprSyntax.self) {
      // Swift reports a signed literal as one typed constant; its unsigned
      // SwiftSyntax child need not have an independent compiler type fact.
      if prefix.operator.text == "-", type == .int,
        let literal = prefix.expression.as(IntegerLiteralExprSyntax.self) {
        let text = literal.literal.text.replacingOccurrences(of: "_", with: "")
        guard text.allSatisfy({ $0.isASCII && $0.isNumber }) else {
          throw TranslationError("Only decimal Int literals are supported")
        }
        return .unary("-", .integer(text), .int)
      }
      let operand = try expression(prefix.expression, expected: prefix.operator.text == "!" ? .bool : .int)
      guard (prefix.operator.text == "!" && operand.type == .bool && type == .bool)
        || (prefix.operator.text == "-" && operand.type == .int && type == .int) else {
        throw TranslationError("Unsupported prefix operator")
      }
      try requireSwiftOperator(prefix.operator)
      return .unary(prefix.operator.text, operand, type)
    }
    if let call = syntax.as(FunctionCallExprSyntax.self) {
      if let optional = try optionalInitializer(call, type: type) { return optional }
      if let contains = try textSequenceContains(call, type: type) { return contains }
      if case .nominal(let typeID) = type, let construction = try recordConstruction(call, typeID: typeID) {
        return construction
      }
      guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        let callee = call.calledExpression.as(DeclReferenceExprSyntax.self) else {
        throw TranslationError("Only compiler-bound free-function calls in Swift bodies are supported")
      }
      let binding = try session.symbol(at: callee.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let quantifier = quantifiers[binding.usr], inSpecification {
        return try quantifiedExpression(call, kind: quantifier.kind, domain: quantifier.domain)
      }
      guard functions.contains(binding.usr) else {
        throw TranslationError("Call target must be a selected verified function: \(callee.baseName.text)")
      }
      guard !inSpecification || pureFunctions.contains(binding.usr) else {
        throw TranslationError("Only verified pure functions are callable in specifications")
      }
      guard !inCollectionCallback || pureFunctions.contains(binding.usr) else {
        throw TranslationError("Collection callbacks can call only selected pure functions")
      }
      // SourceKit's specialized callee type includes implicit optional argument
      // conversions that are not represented by SwiftSyntax expression nodes.
      let signature = try compilerFunctionType(callee)
      guard signature.parameters.count == call.arguments.count else { throw TranslationError("Call argument count differs from compiler signature") }
      let arguments = try zip(call.arguments, signature.parameters).map { argument, parameter in
        try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
          generics: generics, nominals: nominals))
      }
      return .call(binding.usr, arguments, type)
    }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base {
      let value = try memberReceiver(base)
      if case .nominal(let typeID) = value.type {
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        let model = try nominals.model(typeID)
        guard nominals.catalog.types[typeID]?.kind == .structure,
          let field = model.constructors[0].fields.first(where: { $0.id == binding.usr }) else {
          throw TranslationError("Record access requires a compiler-bound stored field; computed properties are unsupported")
        }
        return .project(value, field.id, field.type)
      }
      if member.declName.baseName.text == "count" {
        guard case .sequence = value.type else { throw TranslationError("Only Array.count is supported") }
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        guard binding.moduleName == "Swift", binding.usr.hasPrefix("s:Sa") else {
          throw TranslationError("count is not Swift.Array.count")
        }
        return .count(value)
      }
    }
    if let subscriptCall = syntax.as(SubscriptCallExprSyntax.self), subscriptCall.arguments.count == 1,
      let argument = subscriptCall.arguments.first, argument.label == nil,
      subscriptCall.trailingClosure == nil, subscriptCall.additionalTrailingClosures.isEmpty {
      let base = try memberReceiver(subscriptCall.calledExpression)
      let index = try expression(argument.expression, expected: .int)
      guard case .sequence(let element) = base.type, index.type == .int else {
        throw TranslationError("Only integer Array subscripts are supported")
      }
      let binding = try session.symbol(at: subscriptCall.leftSquare.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift", binding.usr == "s:SayxSicip" else {
        throw TranslationError("Subscript is not Swift.Array's integer element access")
      }
      return .index(base, index, element)
    }
    if let array = syntax.as(ArrayExprSyntax.self), case .sequence(let element) = type {
      let values = try array.elements.map { try expression($0.expression, expected: element) }
      guard values.allSatisfy({ $0.type == element }) else { throw TranslationError("Array element type mismatch") }
      return .array(values, type)
    }
    throw TranslationError("Unsupported expression: \(syntax.trimmedDescription)")
  }

  func expression(_ syntax: ExprSyntax, expected: VerificationType) throws -> VerificationExpression {
    if inSpecification, let match = syntax.as(SwitchExprSyntax.self) {
      return try specificationSwitchExpression(match, resultType: expected)
    }
    let value = try expression(syntax)
    if value.type != expected, case .optional(let wrapped) = value.type,
      wrapped == expected, try allowsImplicitUnwrap(syntax) {
      return .builtin("optional.value", [value], wrapped)
    }
    return try wrapInOptionalIfNeeded(value, to: expected)
  }

  // The source declaration authorizes IUO conversion; the destination/callee
  // supplies its required type. Ordinary Int? values never acquire this rule.
  private func allowsImplicitUnwrap(_ syntax: ExprSyntax) throws -> Bool {
    if let tuple = syntax.as(TupleExprSyntax.self), tuple.elements.count == 1, let value = tuple.elements.first {
      return try allowsImplicitUnwrap(value.expression)
    }
    let reference = syntax.as(FunctionCallExprSyntax.self)?.calledExpression ?? syntax
    let token = reference.as(DeclReferenceExprSyntax.self)?.baseName
      ?? reference.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token else { return false }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    if implicitUnwraps.contains(aliases[binding.usr] ?? binding.usr) { return true }
    if let owner = nominals.catalog.owners[binding.usr] {
      return try nominals.catalog.shape(for: owner).fields.first(where: { $0.id == binding.usr })?
        .type?.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true
    }
    return false
  }

  private func memberReceiver(_ syntax: ExprSyntax) throws -> VerificationExpression {
    let value = try expression(syntax)
    if case .optional(let wrapped) = value.type, try allowsImplicitUnwrap(syntax) {
      return .builtin("optional.value", [value], wrapped)
    }
    return value
  }

  // Follow only the postfix receiver spine. Parentheses and argument/index
  // expressions start their own chains and must not capture an outer suffix.
  private func firstOptionalChain(_ syntax: ExprSyntax) -> OptionalChainingExprSyntax? {
    if let chain = syntax.as(OptionalChainingExprSyntax.self) {
      return firstOptionalChain(chain.expression) ?? (chainBindings[syntax.id] == nil ? chain : nil)
    }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base { return firstOptionalChain(base) }
    if let subscriptCall = syntax.as(SubscriptCallExprSyntax.self) { return firstOptionalChain(subscriptCall.calledExpression) }
    if let call = syntax.as(FunctionCallExprSyntax.self) { return firstOptionalChain(call.calledExpression) }
    if let forced = syntax.as(ForceUnwrapExprSyntax.self) { return firstOptionalChain(forced.expression) }
    return nil
  }

  private func optionalChain(_ syntax: ExprSyntax, startingAt chain: OptionalChainingExprSyntax) throws -> VerificationExpression {
    let input = try expression(chain.expression)
    guard case .optional(let wrapped) = input.type else { throw TranslationError("Optional chaining requires an optional") }
    let binding = VerificationParameter(id: "chain#\(chain.questionMark.position.utf8Offset)", type: wrapped)
    var branch = self
    branch.chainBindings[chain.id] = .variable(binding.id, wrapped)
    let type = try compilerType(syntax)
    guard case .optional = type else { throw TranslationError("Optional chain requires an optional result") }
    return .optionalMatch(VerificationOptionalMatch(input: input, binding: binding,
      present: try branch.expression(syntax, expected: type), absent: .builtin("optional.none", [], type)))
  }

  private func optionalInitializer(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard case .optional(let wrapped) = type else { return nil }
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    let token = callee.as(DeclReferenceExprSyntax.self)?.baseName ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token else { return nil }
    let location = SourceLocationConverter(fileName: session.sourcePath, tree: call.root)
      .location(for: token.positionAfterSkippingLeadingTrivia)
    let constructors = session.report.references.filter {
      $0.line == location.line && $0.column == location.column && $0.kind.hasSuffix(".function.constructor")
    }
    // These are the Swift 6 Copyable and noncopyable overload identities of
    // Optional.init(_:), not custom extension initializers with the same name.
    let standard: Set<String> = ["s:SqyxSgxcfc", "s:SqsRi_zrlEyxSgxcfc", "s:SqsRi_zRi0_zrlEyxSgxcfc"]
    guard constructors.count == 1, let constructor = constructors.first, standard.contains(constructor.targetUSR) else { return nil }
    if let member = callee.as(MemberAccessExprSyntax.self), let base = member.base {
      guard isStaticTypeQualifier(base) else { throw TranslationError("Optional initialization requires a static type qualifier") }
    }
    guard call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Optional initialization requires one payload")
    }
    return .builtin("optional.some", [try expression(argument.expression, expected: wrapped)], type)
  }

  // Swift.Array.contains uses the element's Equatable implementation. String
  // therefore needs the selected text profile's equality, not Dafny's generic
  // sequence membership by accident.
  private func textSequenceContains(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard type == .bool,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "contains", let base = member.base,
      call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let sequence = try memberReceiver(base)
    guard case .sequence(let element) = sequence.type, element == .text else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else {
      throw TranslationError("contains is not the Swift standard-library Array operation")
    }
    try TextProfile(validating: textProfile).require("text.equal")
    let value = try expression(argument.expression, expected: element)
    return .builtin("text.sequenceContains", [sequence, value], .bool)
  }

  private func collectionOperation(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base else { return nil }
    let kind: CollectionOperationKind
    let declaration: String
    switch member.declName.baseName.identifier?.name {
    case "contains":
      guard call.trailingClosure != nil || call.arguments.first?.label?.text == "where"
        || call.arguments.first?.expression.is(ClosureExprSyntax.self) == true else { return nil }
      kind = .contains
      declaration = "s:STsE8contains5whereS2b7ElementQzKXE_tKF"
    case "allSatisfy":
      kind = .allSatisfy
      declaration = "s:STsE10allSatisfyyS2b7ElementQzKXEKF"
    case "firstIndex":
      kind = .firstIndex
      declaration = "s:SlsE10firstIndex5where0B0QzSgSb7ElementQzKXE_tKF"
    case "map":
      kind = .map
      declaration = "s:SlsE3mapySayqd__Gqd__7ElementQzqd_0_YKXEqd_0_YKs5ErrorRd_0_r0_lF"
    case "filter":
      kind = .filter
      declaration = "s:s14_ArrayProtocolPsE6filterySay7ElementQzGSbAEKXEKF"
    case "reduce":
      kind = .reduce
      declaration = "s:STsE6reduceyqd__qd___qd__qd___7ElementQztKXEtKlF"
    default: return nil
    }
    guard !inSpecification else { throw TranslationError("Collection closures are supported in Swift bodies, not specifications") }
    guard !inCollectionCallback else { throw TranslationError("Nested collection operations in callbacks are unsupported") }
    let input = try memberReceiver(base)
    guard case .sequence(let element) = input.type else { throw TranslationError("Collection operations require a Swift.Array receiver") }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift", binding.usr == declaration + "::SYNTHESIZED::s:Sa" else {
      throw TranslationError("Collection call is not the supported Swift standard-library operation")
    }
    guard call.additionalTrailingClosures.isEmpty else { throw TranslationError("Collection operations require one inline closure") }
    let arguments = Array(call.arguments)
    let initialCount = kind == .reduce ? 1 : 0
    let closure: ClosureExprSyntax
    if let trailing = call.trailingClosure, arguments.count == initialCount { closure = trailing }
    else if call.trailingClosure == nil, arguments.count == initialCount + 1,
      let inline = arguments.last?.expression.as(ClosureExprSyntax.self) { closure = inline }
    else { throw TranslationError("Collection operations require one inline closure") }
    let resultType = try compilerType(ExprSyntax(call))
    let callbackResult: VerificationType
    let parameterTypes: [VerificationType]
    let initial: VerificationExpression?
    switch kind {
    case .map:
      guard case .sequence(let mapped) = resultType else { throw TranslationError("Array.map must return an array") }
      callbackResult = mapped
      parameterTypes = [element]
      initial = nil
    case .reduce:
      callbackResult = resultType
      parameterTypes = [resultType, element]
      initial = try expression(arguments[0].expression, expected: resultType)
    default:
      callbackResult = .bool
      parameterTypes = [element]
      initial = nil
    }
    let callback = try collectionCallback(closure, parameterTypes: parameterTypes, resultType: callbackResult)
    let operation = VerificationCollectionOperation(kind: kind, input: input, callback: callback, initial: initial)
    guard VerificationExpression.collectionOperation(operation).type == resultType else {
      throw TranslationError("Collection result differs from its compiler-selected type")
    }
    return .collectionOperation(operation)
  }

  private func collectionCallback(_ closure: ClosureExprSyntax, parameterTypes: [VerificationType],
    resultType: VerificationType) throws -> VerificationCallback {
    guard closure.signature?.capture == nil, closure.signature?.attributes.isEmpty != false,
      closure.signature?.effectSpecifiers == nil, closure.statements.count == 1,
      let item = closure.statements.first else {
      throw TranslationError("Collection callbacks require one read-only expression without capture lists or effects")
    }
    let bodySyntax = item.item.as(ReturnStmtSyntax.self)?.expression
      ?? item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression
    guard let bodySyntax else { throw TranslationError("Collection callbacks require one read-only expression") }
    let signature = try compilerFunctionType(closure)
    let actualParameters = try signature.parameters.map {
      try verificationType($0.type.trimmedDescription, generics: generics, nominals: nominals)
    }
    guard actualParameters == parameterTypes,
      try verificationType(signature.returnClause.type.trimmedDescription, generics: generics, nominals: nominals) == resultType else {
      throw TranslationError("Collection callback differs from its compiler-selected parameter and result types")
    }
    let references = CallbackReferences()
    references.walk(bodySyntax)
    let offset = closure.leftBrace.positionAfterSkippingLeadingTrivia.utf8Offset
    // Wildcards and unused implicit slots have no Swift references or USR.
    // Their identities belong only to the generated lambda's anonymous binders.
    func unused(_ index: Int) -> VerificationParameter {
      VerificationParameter(id: "#closure:\(session.sourcePath):\(offset):\(index)", type: parameterTypes[index])
    }
    func parameter(_ binding: CompilerSymbol, at index: Int) throws -> VerificationParameter {
      guard try verificationType(binding.type, generics: generics, nominals: nominals) == parameterTypes[index] else {
        throw TranslationError("Closure parameter differs from its compiler-bound type")
      }
      return VerificationParameter(id: binding.usr, type: parameterTypes[index])
    }
    let tokens: [TokenSyntax]?
    if let simple = closure.signature?.parameterClause?.as(ClosureShorthandParameterListSyntax.self) {
      tokens = simple.map(\.name)
    } else if let explicit = closure.signature?.parameterClause?.as(ClosureParameterClauseSyntax.self) {
      tokens = explicit.parameters.map { $0.secondName ?? $0.firstName }
    } else { tokens = nil }
    let parameters: [VerificationParameter]
    if let tokens {
      guard tokens.count == parameterTypes.count else { throw TranslationError("Collection callback parameter count mismatch") }
      parameters = try tokens.enumerated().map { index, token in
        if token.tokenKind == .wildcard { return unused(index) }
        return try parameter(session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset), at: index)
      }
    } else if closure.signature?.parameterClause == nil {
      var implicit: [Int: CompilerSymbol] = [:]
      for token in references.names {
        guard case .dollarIdentifier = token.tokenKind else { continue }
        let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset,
          contextualParameterLength: token.text.utf8.count)
        guard binding.name == token.text, binding.name.hasPrefix("$"),
          let index = Int(binding.name.dropFirst()), parameterTypes.indices.contains(index),
          binding.declarationOffset == offset,
          implicit[index] == nil || implicit[index]?.usr == binding.usr else {
          throw TranslationError("Missing compiler identity for an implicit closure parameter")
        }
        implicit[index] = binding
      }
      parameters = try parameterTypes.indices.map { index in
        if let binding = implicit[index] { return try parameter(binding, at: index) }
        return unused(index)
      }
    } else { throw TranslationError("Unsupported collection callback parameters") }
    let parameterIDs = Set(parameters.map(\.id))
    guard parameterIDs.count == parameters.count else {
      throw TranslationError("Collection callback parameters share a compiler identity")
    }
    var callback = self
    callback.inCollectionCallback = true
    for parameter in parameters { callback.variables[parameter.id] = parameter.type }
    let body = try callback.expression(bodySyntax, expected: resultType)
    var seen = Set<String>()
    var captures: [VerificationParameter] = []
    for token in references.names {
      guard let bound = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset,
        contextualParameterLength: token.text.utf8.count), !parameterIDs.contains(bound.usr),
        let type = variables[bound.usr] else { continue }
      let id = aliases[bound.usr] ?? bound.usr
      if seen.insert(id).inserted { captures.append(VerificationParameter(id: id, type: type)) }
    }
    return VerificationCallback(parameters: parameters, captures: captures, body: body)
  }

  private func compilerFunctionType(_ syntax: some SyntaxProtocol) throws -> FunctionTypeSyntax {
    let start = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = syntax.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length),
      let alias = try parseSwiftSyntax("typealias Call = \(spelling)").statements.first?.item.as(TypeAliasDeclSyntax.self),
      let signature = alias.initializer.value.as(FunctionTypeSyntax.self) else {
      throw TranslationError("Missing compiler-specialized call parameter types")
    }
    return signature
  }

  // Only model the value-to-Optional injections accepted by the compiler. Each
  // layer remains explicit: nil, Some(None), and Some(Some(x)) are distinct.
  func wrapInOptionalIfNeeded(_ value: VerificationExpression, to type: VerificationType) throws -> VerificationExpression {
    if value.type == type { return value }
    if case .optional(let wrapped) = type {
      return .builtin("optional.some", [try wrapInOptionalIfNeeded(value, to: wrapped)], type)
    }
    throw TranslationError("Expression does not match the compiler-required type")
  }

  // These are Swift.Optional cases, not user members that happen to share their
  // spelling. Local enum cases continue through the nominal catalog below.
  func optionalCase(_ binding: CompilerSymbol) -> String? {
    guard binding.moduleName == "Swift", binding.kind.hasSuffix(".enumelement") else { return nil }
    if binding.usr.hasPrefix("s:Sq4some") { return "optional.some" }
    if binding.usr.hasPrefix("s:Sq4none") { return "optional.none" }
    return nil
  }

  private func enumConstruction(_ syntax: ExprSyntax) throws -> VerificationExpression? {
    let call = syntax.as(FunctionCallExprSyntax.self)
    guard let member = (call?.calledExpression ?? syntax).as(MemberAccessExprSyntax.self) else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.kind.hasSuffix(".enumelement") else { return nil }
    if let operation = optionalCase(binding) {
      let type = try compilerType(syntax)
      guard case .optional(let wrapped) = type else { throw TranslationError("Optional case lacks its compiler type") }
      // A computed metatype receiver must not lose its evaluation.
      if let base = member.base {
        guard isStaticTypeQualifier(base) else { throw TranslationError("Optional cases require a static type qualifier") }
      }
      if operation == "optional.none", call == nil { return .builtin(operation, [], type) }
      guard operation == "optional.some", let call, call.arguments.count == 1,
        let argument = call.arguments.first, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
        throw TranslationError("Optional.some requires one payload")
      }
      return .builtin(operation, [try expression(argument.expression, expected: wrapped)], type)
    }
    // A case's declaration identity fixes its result type. SourceKit can spell
    // contextual array elements as Array<E>.ArrayLiteralElement, so do not
    // guess/expand aliases from the expression's display spelling instead.
    guard let typeID = nominals.catalog.owners[binding.usr],
      let constructor = try nominals.enumCase(at: member, typeID: typeID, session: session) else {
      throw TranslationError("Enum construction requires a local compiler-bound case")
    }
    if let call {
      guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
        throw TranslationError("Enum construction does not accept trailing closures")
      }
    } else if !constructor.fields.isEmpty {
      throw TranslationError("Enum construction requires associated values")
    }
    let inputs = call?.arguments ?? []
    guard inputs.count == constructor.fields.count else {
      throw TranslationError("Enum arguments do not match compiler-bound payloads")
    }
    let arguments = try zip(inputs, constructor.fields).map { try expression($0.expression, expected: $1.type) }
    return .construct(constructor.id, arguments, .nominal(typeID))
  }

  private func isStaticTypeQualifier(_ syntax: ExprSyntax) -> Bool {
    let token: TokenSyntax
    if let name = syntax.as(DeclReferenceExprSyntax.self) { token = name.baseName }
    else if let generic = syntax.as(GenericSpecializationExprSyntax.self) { return isStaticTypeQualifier(generic.expression) }
    else if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base, isStaticTypeQualifier(base) {
      token = member.declName.baseName
    } else { return false }
    // Module cursors have no value type; use their compiler index identity.
    let location = SourceLocationConverter(fileName: session.sourcePath, tree: syntax.root)
      .location(for: token.positionAfterSkippingLeadingTrivia)
    if session.report.references.contains(where: {
      $0.line == location.line && $0.column == location.column && $0.kind.hasSuffix(".module")
    }) { return true }
    guard let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset) else { return false }
    return [".enum", ".struct", ".typealias", ".module"].contains { binding.kind.hasSuffix($0) }
  }

  private func recordConstruction(_ call: FunctionCallExprSyntax, typeID: String) throws -> VerificationExpression? {
    let token = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName
      ?? call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token else { return nil }
    let offset = token.positionAfterSkippingLeadingTrivia.utf8Offset
    let binding = try session.symbol(at: offset)
    guard ([binding] + binding.secondarySymbols).contains(where: { $0.kind.hasSuffix(".function.constructor") }) else {
      return nil // A verified free function returning a record is still a call.
    }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Structural construction does not accept trailing closures")
    }
    let construction = try nominals.catalog.construction(at: offset, session: session,
      argumentCount: call.arguments.count, resultTypeID: typeID)
    let constructor = try nominals.model(typeID).constructors[0]
    let arguments = try zip(call.arguments, construction.argumentFieldIDs).map { argument, fieldID in
      guard let field = constructor.fields.first(where: { $0.id == fieldID }) else {
        throw TranslationError("Constructor argument lacks its compiler-bound stored field")
      }
      return try expression(argument.expression, expected: field.type)
    }
    let order = try constructor.fields.map { field in
      guard let index = construction.argumentFieldIDs.firstIndex(of: field.id), arguments[index].type == field.type else {
        throw TranslationError("Constructor arguments do not match compiler-bound stored fields")
      }
      return index
    }
    return .construct(constructor.id, arguments, .nominal(typeID), fieldOrder: order)
  }

  private func binaryExpression(_ syntax: InfixOperatorExprSyntax, type: VerificationType) throws -> VerificationExpression {
    guard let op = syntax.operator.as(BinaryOperatorExprSyntax.self) else {
      throw TranslationError("Unsupported operator expression")
    }
    switch op.operator.text {
    case "??": return try coalescingExpression(syntax, op: op.operator, type: type)
    case "==", "!=": return try equalityExpression(syntax, op: op.operator, type: type)
    default: return try ordinaryBinaryExpression(syntax, op: op.operator, type: type)
    }
  }

  private func coalescingExpression(_ syntax: InfixOperatorExprSyntax, op: TokenSyntax,
    type: VerificationType) throws -> VerificationExpression {
    let binding = try session.symbol(at: op.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift", binding.usr.hasPrefix("s:s2qqoi") else {
      throw TranslationError("Nil coalescing is not the Swift standard-library operation")
    }
    let signature = try compilerFunctionType(op)
    guard let parameter = signature.parameters.first else { throw TranslationError("Missing coalescing input type") }
    // `consuming` is a calling convention, not another value representation.
    let input = parameter.type.as(AttributedTypeSyntax.self)?.baseType ?? parameter.type
    let lhs = try expression(syntax.leftOperand, expected: verificationType(input.trimmedDescription,
      generics: generics, nominals: nominals))
    guard case .optional(let wrapped) = lhs.type, type == wrapped || type == lhs.type else {
      throw TranslationError("Unsupported compiler-selected optional coalescing types")
    }
    let payload = VerificationParameter(id: "coalesce#\(op.position.utf8Offset)", type: wrapped)
    let present = try wrapInOptionalIfNeeded(.variable(payload.id, wrapped), to: type)
    return .optionalMatch(VerificationOptionalMatch(input: lhs, binding: payload,
      present: present, absent: try expression(syntax.rightOperand, expected: type)))
  }

  private func equalityExpression(_ syntax: InfixOperatorExprSyntax, op: TokenSyntax,
    type: VerificationType) throws -> VerificationExpression {
    let spelling = op.text
    if syntax.leftOperand.is(NilLiteralExprSyntax.self) || syntax.rightOperand.is(NilLiteralExprSyntax.self) {
      let binding = try session.symbol(at: op.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { throw TranslationError("Nil comparison is not a Swift standard-library operation") }
      let operand = syntax.leftOperand.is(NilLiteralExprSyntax.self) ? syntax.rightOperand : syntax.leftOperand
      let value = try expression(operand)
      guard case .optional = value.type else { throw TranslationError("Nil comparison requires an Optional") }
      let present = VerificationExpression.builtin("optional.isSome", [value], .bool)
      return spelling == "!=" ? present : .unary("!", present, .bool)
    }
    var lhs = try expression(syntax.leftOperand)
    var rhs = try expression(syntax.rightOperand)
    let isOptional: Bool
    if case .optional = lhs.type { isOptional = true }
    else if case .optional = rhs.type { isOptional = true }
    else { isOptional = false }
    if isOptional, try session.symbol(at: op.positionAfterSkippingLeadingTrivia.utf8Offset).moduleName != "Swift" {
      throw TranslationError("Optional equality is not a Swift standard-library operation")
    }
    if lhs.type != rhs.type {
      let parameters = Array(try compilerFunctionType(op).parameters)
      guard parameters.count == 2 else { throw TranslationError("Missing equality input types") }
      lhs = try wrapInOptionalIfNeeded(lhs, to: verificationType(parameters[0].type.trimmedDescription, generics: generics, nominals: nominals))
      rhs = try wrapInOptionalIfNeeded(rhs, to: verificationType(parameters[1].type.trimmedDescription, generics: generics, nominals: nominals))
    }
    if lhs.type == .text, rhs.type == .text, type == .bool {
      try requireSwiftOperator(op)
      try TextProfile(validating: textProfile).require("text.equal")
      let equal = VerificationExpression.builtin("text.equal", [lhs, rhs], .bool)
      return spelling == "==" ? equal : .unary("!", equal, .bool)
    }
    guard lhs.type == rhs.type, supportsEquality(lhs.type), type == .bool else {
      throw TranslationError("No verification model for operator '\(spelling)'")
    }
    try requireSwiftOperator(op)
    return .binary(spelling, lhs, rhs, type)
  }

  private func ordinaryBinaryExpression(_ syntax: InfixOperatorExprSyntax, op: TokenSyntax,
    type: VerificationType) throws -> VerificationExpression {
    let spelling = op.text
    let operandType: VerificationType = ["&&", "||"].contains(spelling) ? .bool : .int
    let lhs = try expression(syntax.leftOperand, expected: operandType)
    let rhs = try expression(syntax.rightOperand, expected: operandType)
    let accepted: Bool
    switch spelling {
    case "+", "-", "*", "/", "%": accepted = lhs.type == .int && rhs.type == .int && type == .int
    case "<", "<=", ">", ">=": accepted = lhs.type == .int && rhs.type == .int && type == .bool
    case "&&", "||": accepted = lhs.type == .bool && rhs.type == .bool && type == .bool
    default: accepted = false
    }
    guard accepted else { throw TranslationError("No verification model for operator '\(spelling)'") }
    try requireSwiftOperator(op)
    return .binary(spelling, lhs, rhs, type)
  }

  private func requireSwiftOperator(_ token: TokenSyntax) throws {
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    // Extensions of Swift types also have s:S USRs; the declaring module
    // distinguishes an application operator from the standard-library one.
    guard binding.moduleName == "Swift",
      binding.usr.hasPrefix("s:S") || binding.usr.hasPrefix("s:s") else {
      throw TranslationError("Operator is not a supported Swift standard-library operation")
    }
  }
}

private final class CallbackReferences: SyntaxVisitor {
  var names: [TokenSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    names.append(node.baseName)
    return .visitChildren
  }
}

extension ExpressionTranslator {
  func quantifiedExpression(_ call: FunctionCallExprSyntax, kind: QuantifierKind,
    domain: VerificationType) throws -> VerificationExpression {
    guard call.arguments.count == 1,
      let closure = call.arguments.first?.expression.as(ClosureExprSyntax.self),
      let parameters = closure.signature?.parameterClause?.as(ClosureParameterClauseSyntax.self),
      parameters.parameters.count == 1, let parameter = parameters.parameters.first,
      closure.statements.count == 1,
      let returned = closure.statements.first?.item.as(ReturnStmtSyntax.self),
      let expression = returned.expression else {
      throw TranslationError("Malformed compiler-bound quantifier helper")
    }
    let identifier = parameter.secondName ?? parameter.firstName
    let symbol = try session.symbol(at: identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
    var scope = self
    scope.variables[symbol.usr] = .int
    let body = try scope.expression(expression)
    guard body.type == .bool else { throw TranslationError("Quantifier body must be Bool") }
    return .quantified(kind, [VerificationParameter(id: symbol.usr, type: domain)], body)
  }
}
