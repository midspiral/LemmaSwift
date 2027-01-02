import SwiftParser
import SwiftSyntax

struct LocalFunctionDef {
  let id: String
  let syntax: FunctionDeclSyntax
  let params: [(id: String, type: VerificationType)]
}

struct TranslationModuleContext {
  let nominals: NominalModels
  let functions: Set<String>
  let signaturesByID: [String: FunctionSignature]
  let pureFunctions: Set<String>
  let implicitUnwraps: Set<String>
  let textProfile: String
  let displayPath: String
  let quantifiers: [String: GeneratedQuantifier]
  let impliesHelperUSR: String?
  let iffHelperUSR: String?
  let permHelperUSR: String?
  let oldHelperUSR: String?
  let indexHelperUSR: String?
  let specLengthUSRs: Set<String>
}

struct TranslationFunctionContext {
  var generics: Set<String> = []
  var equatableGenerics: Set<String> = []
  var hashableGenerics: Set<String> = []
  var proofs: ProofContext? = nil
  var initialParameterIDs: Set<String> = []
}

struct StructInitContext {
  let ownerTypeID: String
  let constructor: VerificationConstructor
  let selfType: VerificationType
  let fieldLocals: [String: String]
  let isFailable: Bool

  func constructedSelf() -> VerificationExpression {
    .construct(constructor.id,
      constructor.fields.map { .variable(fieldLocals[$0.id]!, $0.type) },
      selfType)
  }

  func unpack(_ value: VerificationExpression, offset: Int) -> [VerificationStatement] {
    let tmpID = "#init_unpack:\(offset)"
    let tmpVar = VerificationExpression.variable(tmpID, selfType)
    return [.bind(tmpID, selfType, value)] + constructor.fields.map { field in
      .assign(fieldLocals[field.id]!, .project(tmpVar, field.id, field.type))
    }
  }
}

struct ExpressionTranslator {
  let session: CompilerSession
  let module: TranslationModuleContext
  let function: TranslationFunctionContext

  // Lexical scope bindings
  var variables: [String: VerificationType]
  var aliases: [String: String] = [:]
  var refinements: [String: VerificationType] = [:]
  var implicitUnwraps: Set<String>
  var ghostNames: [String: String] = [:]
  var initFieldNames: [String: String] = [:]
  var localFunctions: [String: LocalFunctionDef] = [:]
  var activeLocalFunctions: Set<String> = []

  // Receiver, specification, closure, and initializer context
  var selfParam: (id: String, ownerTypeID: String, type: VerificationType)? = nil
  var inSpecification = false
  var allowOld = false
  var shorthandClosureParam: (id: String, type: VerificationType)? = nil
  var shorthandClosureParam2: (id: String, type: VerificationType)? = nil
  var chainBindings: [SyntaxIdentifier: VerificationExpression] = [:]
  var visitedConstants: Set<String> = []
  var ghostIDsByName: [String: String] = [:]
  var structInitContext: StructInitContext? = nil
  var enumInitTarget: (ownerTypeID: String, receiverID: String, selfType: VerificationType, isFailable: Bool)? = nil
  var dataInitTarget: (receiverID: String, isFailable: Bool)? = nil

  // Control flow and error propagation state
  var breakTargetsSwitch = false
  var activeForIndexID: String? = nil
  var iifeTarget: (varID: String?, label: String)? = nil
  var currentErrorType: VerificationType? = nil
  var implicitCatchError: (id: String, type: VerificationType)? = nil
  var inTryContext = false
  var inTryOptional = false

  init(
    session: CompilerSession,
    module: TranslationModuleContext,
    function: TranslationFunctionContext,
    variables: [String: VerificationType] = [:]
  ) {
    self.session = session
    self.module = module
    self.function = function
    self.variables = variables
    self.implicitUnwraps = module.implicitUnwraps
  }

  func subtranslator(
    session: CompilerSession? = nil,
    generics: Set<String>? = nil
  ) -> ExpressionTranslator {
    let fn = generics.map {
      TranslationFunctionContext(generics: $0, equatableGenerics: function.equatableGenerics,
        hashableGenerics: function.hashableGenerics)
    } ?? function
    return ExpressionTranslator(session: session ?? self.session, module: module, function: fn)
  }

  var nominals: NominalModels { module.nominals }
  var functions: Set<String> { module.functions }
  var signaturesByID: [String: FunctionSignature] { module.signaturesByID }
  var pureFunctions: Set<String> { module.pureFunctions }
  var textProfile: String { module.textProfile }
  var displayPath: String { module.displayPath }
  var quantifiers: [String: GeneratedQuantifier] { module.quantifiers }
  var impliesHelperUSR: String? { module.impliesHelperUSR }
  var iffHelperUSR: String? { module.iffHelperUSR }
  var permHelperUSR: String? { module.permHelperUSR }
  var oldHelperUSR: String? { module.oldHelperUSR }
  var indexHelperUSR: String? { module.indexHelperUSR }
  var specLengthUSRs: Set<String> { module.specLengthUSRs }
  var generics: Set<String> { function.generics }
  var equatableGenerics: Set<String> { function.equatableGenerics }
  var hashableGenerics: Set<String> { function.hashableGenerics }
  var proofs: ProofContext? { function.proofs }
  var initialParameterIDs: Set<String> { function.initialParameterIDs }

  func tupleSlotIndex(of memberName: String, on base: ExprSyntax, count: Int) throws -> Int? {
    if let index = Int(memberName), index >= 0, index < count { return index }
    let start = base.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = base.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length),
      let alias = Parser.parse(source: "typealias __Tuple = \(spelling)").statements.first?.item.as(TypeAliasDeclSyntax.self) else {
      return nil
    }
    var rawType = alias.initializer.value
    while let attr = rawType.as(AttributedTypeSyntax.self) { rawType = attr.baseType }
    guard let tuple = rawType.as(TupleTypeSyntax.self), tuple.elements.count == count else { return nil }
    for (idx, elem) in tuple.elements.enumerated() {
      if elem.firstName?.text == memberName { return idx }
    }
    return nil
  }

  func compilerType(_ expression: ExprSyntax) throws -> VerificationType {
    let start = expression.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = expression.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length) else {
      throw TranslationError("Missing compiler type at byte \(start): \(expression.trimmedDescription)",
        span: inSpecification ? nil : sourceSpan(of: expression, file: displayPath))
    }
    return try verificationType(spelling, generics: generics, nominals: nominals)
  }

  func expression(_ syntax: ExprSyntax) throws -> VerificationExpression {
    if inSpecification { return try translateExpression(syntax) }
    return try locating(syntax, file: displayPath) { try translateExpression(syntax) }
  }

  private func translateExpression(_ syntax: ExprSyntax) throws -> VerificationExpression {
    if let value = chainBindings[syntax.id] { return value }
    if let chain = firstOptionalChain(syntax) {
      return try optionalChain(syntax, startingAt: chain)
    }
    if let tryExpr = syntax.as(TryExprSyntax.self) {
      return try translateTryExpression(tryExpr)
    }
    if let construction = try enumConstruction(syntax) { return construction }
    if let call = syntax.as(FunctionCallExprSyntax.self), let zipOp = try zipMapExpression(call) { return zipOp }
    if let call = syntax.as(FunctionCallExprSyntax.self), let closureOp = try collectionClosureExpression(call) { return closureOp }
    if let call = syntax.as(FunctionCallExprSyntax.self), let mergeOp = try dictionaryMergeExpression(call) { return mergeOp }
    if let call = syntax.as(FunctionCallExprSyntax.self), let externError = try externErrorInitCall(call) { return externError }
    if let match = syntax.as(SwitchExprSyntax.self) {
      guard let type = try? compilerType(syntax) else {
        throw TranslationError("A switch expression requires a contextual result type")
      }
      return try specificationSwitchExpression(match, resultType: type)
    }
    if let branch = syntax.as(IfExprSyntax.self) {
      let type = try compilerType(syntax)
      return try ifExpression(branch, resultType: type)
    }
    if let call = syntax.as(FunctionCallExprSyntax.self),
      let charLit = try characterLiteralCall(call) {
      return charLit
    }
    if let call = syntax.as(FunctionCallExprSyntax.self),
      (try? compilerType(syntax)) == nil,
      let inferred = swiftIntegerCalleeType(call),
      let converted = try integerConversionCall(call, type: inferred) {
      return converted
    }
    let type = try compilerType(syntax)
    if let forced = syntax.as(ForceUnwrapExprSyntax.self) {
      let value = try expression(forced.expression)
      guard case .optional(let wrapped) = value.type else { throw TranslationError("Unwrapping requires an optional") }
      return .builtin(.optionalValue, [value], wrapped)
    }
    if syntax.is(NilLiteralExprSyntax.self), case .optional = type {
      return .builtin(.optionalNone, [], type)
    }
    if let value = syntax.as(StringLiteralExprSyntax.self) {
      if type == .character { return try decodeCharacterLiteral(value) }
      guard type == .text else { throw TranslationError("String literal does not have Swift.String type") }
      return .text(try decodeTextLiteral(value, profile: textProfile))
    }
    if let intLit = try integerLiteralExpression(syntax, type: type) { return intLit }
    if let value = syntax.as(BooleanLiteralExprSyntax.self) { return .boolean(value.literal.text == "true") }
    if let name = syntax.as(DeclReferenceExprSyntax.self) {
      return try translateDeclReference(name, type: type)
    }
    if let tuple = syntax.as(TupleExprSyntax.self) {
      if tuple.elements.isEmpty, type == .void {
        return .builtin(.voidUnit, [], .void)
      }
      if tuple.elements.count == 1, let element = tuple.elements.first, element.label == nil {
        return try expression(element.expression)
      }
      if case .tuple(let elementTypes) = type, tuple.elements.count == elementTypes.count {
        let elements = try zip(tuple.elements, elementTypes).map { try expression($0.expression, expected: $1) }
        return .builtin(.tupleMake, elements, type)
      }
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
      let expectedOperand: VerificationType = prefix.operator.text == "!" ? .bool : type
      let operand = try expression(prefix.expression, expected: expectedOperand)
      guard (prefix.operator.text == "!" && operand.type == .bool && type == .bool)
        || (prefix.operator.text == "-" && (operand.type == .int || operand.type.fixedBounds?.isSigned == true) && operand.type == type)
        || (prefix.operator.text == "~" && operand.type.isIntegerLike && operand.type == type) else {
        throw TranslationError("Unsupported prefix operator")
      }
      try requireSwiftOperator(prefix.operator)
      return .unary(prefix.operator.text, operand, type)
    }
    if let call = syntax.as(FunctionCallExprSyntax.self) {
      return try translateFunctionCall(call, type: type)
    }
    if let member = syntax.as(MemberAccessExprSyntax.self),
      let translated = try translateMemberAccess(member, type: type) {
      return translated
    }
    if let subscriptCall = syntax.as(SubscriptCallExprSyntax.self), subscriptCall.arguments.count == 1,
      let argument = subscriptCall.arguments.first, argument.label == nil,
      subscriptCall.trailingClosure == nil, subscriptCall.additionalTrailingClosures.isEmpty {
      return try translateSubscript(subscriptCall, argument: argument, type: type)
    }
    if let array = syntax.as(ArrayExprSyntax.self) {
      if case .sequence(let element) = type {
        let values = try array.elements.map { try expression($0.expression, expected: element) }
        guard values.allSatisfy({ $0.type == element }) else { throw TranslationError("Array element type mismatch") }
        return .array(values, type)
      }
      if case .set(let element) = type {
        guard element == .data || supportsHashability(element, nominals: nominals, hashableGenerics: hashableGenerics) else {
          throw TranslationError("Set requires a Hashable element type")
        }
        let values = try array.elements.map { try expression($0.expression, expected: element) }
        return .builtin(.setLiteral, values, type)
      }
    }
    if let dict = syntax.as(DictionaryExprSyntax.self), case .dictionary(let keyType, let valType) = type {
      return try translateDictionaryLiteral(dict, keyType: keyType, valType: valType, type: type)
    }
    throw TranslationError("Unsupported expression: \(syntax.trimmedDescription)")
  }

  private func translateDeclReference(_ name: DeclReferenceExprSyntax, type: VerificationType) throws -> VerificationExpression {
    if name.baseName.text == "$0", let shorthand = shorthandClosureParam {
      return .variable(shorthand.id, shorthand.type)
    }
    if name.baseName.text == "$1", let shorthand2 = shorthandClosureParam2 {
      return .variable(shorthand2.id, shorthand2.type)
    }
    if name.baseName.text == "self", let selfParam {
      if let ctx = structInitContext {
        return ctx.constructedSelf()
      }
      return .variable(selfParam.id, selfParam.type)
    }
    if name.baseName.text == "error", let catchErr = implicitCatchError, type == catchErr.type {
      if let existing = try? session.symbol(at: name.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
        variables[existing.usr] == type {
        return .variable(aliases[existing.usr] ?? existing.usr, type)
      }
      return .variable(catchErr.id, catchErr.type)
    }
    let binding = try session.symbol(at: name.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    if inSpecification, binding.usr == indexHelperUSR {
      guard let activeForIndexID else {
        throw TranslationError("\\index is only valid inside 'for ... in ...' loop invariants and assertions")
      }
      return .variable(activeForIndexID, .int)
    }
    if variables[binding.usr] == type {
      return .variable(aliases[binding.usr] ?? binding.usr, type)
    }
    if let selfParam {
      let selfExpr = structInitContext?.constructedSelf() ?? VerificationExpression.variable(selfParam.id, selfParam.type)
      if case .nominal(let ownerID, let ownerArgs) = selfParam.type,
        nominals.catalog.types[ownerID]?.kind == .structure,
        let constructors = try? nominals.substitutedConstructors(for: ownerID, arguments: ownerArgs),
        let field = constructors[0].fields.first(where: { $0.id == binding.usr }) {
        if let localID = structInitContext?.fieldLocals[field.id] {
          return .variable(localID, field.type)
        }
        return .project(selfExpr, field.id, field.type)
      }
      if case .sequence = selfParam.type,
        ["count", "isEmpty", "startIndex", "endIndex", "indices", "first", "last"].contains(name.baseName.text),
        let prop = try collectionMemberAccess(name.baseName.text, binding: binding, value: selfExpr, type: type) {
        return prop
      }
      if selfParam.type == .data,
        ["count", "isEmpty", "startIndex", "endIndex", "first", "last"].contains(name.baseName.text),
        let prop = try dataMemberAccess(name.baseName.text, binding: binding, value: selfExpr, type: type) {
        return prop
      }
      if selfParam.type == .text,
        let textProp = try textMemberAccess(name.baseName.text, binding: binding, value: selfExpr, type: type) {
        return textProp
      }
      if let sig = signaturesByID[binding.usr], sig.isComputedProperty, sig.ownerTypeID == selfParam.ownerTypeID {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, sig.isStatic ? [] : [selfExpr], type)
      }
      if case .nominal(let ownerID, _) = selfParam.type, name.baseName.text == "rawValue",
        nominals.catalog.members[binding.usr] == nil,
        let rawExpr = try enumRawValueAccess(receiver: selfExpr, typeID: ownerID, expectedType: type) {
        return rawExpr
      }
    }
    if let sig = signaturesByID[binding.usr], sig.isComputedProperty, sig.isStatic {
      guard !inSpecification || pureFunctions.contains(sig.id) else {
        throw TranslationError("Only verified pure properties are callable in specifications")
      }
      return .call(sig.id, [], type)
    }
    if let constant = try staticLetConstant(binding: binding, expected: type) {
      return constant
    }
    if type.isIntegerLike, binding.usr == "c:@macro@\(name.baseName.text)" {
      let siTime: [String: String] = [
        "NSEC_PER_USEC": "1000",
        "NSEC_PER_MSEC": "1000000",
        "NSEC_PER_SEC": "1000000000",
        "USEC_PER_SEC": "1000000",
      ]
      if let literal = siTime[name.baseName.text] {
        return type == .int ? .integer(literal) : .typedInteger(literal, type)
      }
    }
    throw TranslationError("Reference is not a compiler-bound local or parameter: \(name.trimmedDescription)")
  }

  func decodeCharacterLiteral(_ literal: StringLiteralExprSyntax) throws -> VerificationExpression {
    try TextProfile(validating: textProfile).require(.textChars)
    let decoded = try decodeTextLiteral(literal, profile: textProfile)
    guard decoded.unicodeScalars.count == 1 else {
      throw TranslationError("Character literal must be a single ASCII character")
    }
    return .builtin(.charLiteral, [.text(decoded)], .character)
  }

  private func characterLiteralCall(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1,
      let arg = call.arguments.first, arg.label == nil,
      let literal = arg.expression.as(StringLiteralExprSyntax.self),
      let token = staticCalleeToken(call.calledExpression, named: "Character"),
      let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
      binding.moduleName == "Swift" else {
      return nil
    }
    return try decodeCharacterLiteral(literal)
  }

  private func swiftIntegerCalleeType(_ call: FunctionCallExprSyntax) -> VerificationType? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      let token = staticCalleeToken(call.calledExpression) else { return nil }
    let known: [String: VerificationType] = [
      "Int": .int, "UInt8": .uint8,
      "UInt16": .fixedInt(.uint16), "UInt32": .fixedInt(.uint32),
      "UInt64": .fixedInt(.uint64), "Int32": .fixedInt(.int32),
      "Int64": .fixedInt(.int64), "UInt": .fixedInt(.uint),
    ]
    guard let target = known[token.text],
      let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
      binding.moduleName == "Swift" else {
      return nil
    }
    if call.arguments.count == 2,
      call.arguments.dropFirst().first?.label?.text == "radix" {
      return .optional(target)
    }
    if call.arguments.count == 1, call.arguments.first?.label?.text == "exactly" {
      return .optional(target)
    }
    return target
  }

  private func translateFunctionCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression {
    if let optional = try optionalInitializer(call, type: type) { return optional }
    if let converted = try integerConversionCall(call, type: type) { return converted }
    if let randomVal = try integerRandomCall(call, type: type) { return randomVal }
    if let intMethod = try integerMethodCall(call, type: type) { return intMethod }
    if let dataOp = try dataCallExpression(call, type: type) { return dataOp }
    if let setOp = try setOrDictionaryCall(call, type: type) { return setOp }
    if let rangeOp = try rangeMethodCall(call, type: type) { return rangeOp }
    if let sliced = try arraySliceExpression(call, type: type) { return sliced }
    if let contains = try sequenceContains(call, type: type) { return contains }
    if let stringOp = try stringMethodCall(call, type: type) { return stringOp }
    if case .nominal(let typeID, let typeArgs) = type,
      let construction = try recordConstruction(call, typeID: typeID, typeArguments: typeArgs) {
      return construction
    }
    if case .optional(.nominal(let typeID, let typeArgs)) = type,
      let construction = try failableInitCall(call, typeID: typeID, typeArguments: typeArgs) {
      return construction
    }
    if type == .optional(.data),
      let construction = try failableInitCall(call, typeID: "#ext:Foundation.Data", typeArguments: []) {
      return construction
    }
    if let resultGet = try resultGetCall(call, type: type) { return resultGet }
    if let memberCall = try verifiedMemberCall(call, type: type) { return memberCall }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      let callee = call.calledExpression.as(DeclReferenceExprSyntax.self) else {
      throw TranslationError("Only compiler-bound verified function and method calls are supported")
    }
    let binding = try session.symbol(at: callee.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    if let quantifier = quantifiers[binding.usr], inSpecification {
      return try quantifiedExpression(call, kind: quantifier.kind, domain: quantifier.domain)
    }
    if (binding.usr == impliesHelperUSR || binding.usr == iffHelperUSR), inSpecification {
      let op = binding.usr == impliesHelperUSR ? "==>" : "<==>"
      guard call.arguments.count == 2, call.arguments.allSatisfy({ $0.label == nil }) else {
        throw TranslationError("'\(op)' requires two Bool operands")
      }
      let args = Array(call.arguments)
      let lhs = try expression(args[0].expression, expected: .bool)
      let rhs = try expression(args[1].expression, expected: .bool)
      guard lhs.type == .bool && rhs.type == .bool else {
        throw TranslationError("'\(op)' requires two Bool operands")
      }
      return .binary(op, lhs, rhs, .bool)
    }
    if binding.usr == permHelperUSR, inSpecification {
      guard call.arguments.count == 2 else { throw TranslationError("perm requires two array arguments") }
      let args = Array(call.arguments)
      let lhs = try expression(args[0].expression)
      let rhs = try expression(args[1].expression)
      guard case .sequence(let elem) = lhs.type, rhs.type == lhs.type,
        supportsEquality(elem, nominals: nominals, equatableGenerics: equatableGenerics) else {
        throw TranslationError("perm requires two arrays of the same equality-supporting element type")
      }
      return .builtin(.seqPerm, [lhs, rhs], .bool)
    }
    if binding.usr == oldHelperUSR, inSpecification {
      guard allowOld else {
        throw TranslationError("\\old(...) is only supported in ensures clauses and body specifications of mutating methods")
      }
      guard call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else {
        throw TranslationError("\\old(...) requires one unlabeled argument")
      }
      let inner = try expression(arg.expression)
      try validateOldOperand(inner, allowed: initialParameterIDs)
      return .builtin(.specOld, [inner], inner.type)
    }
    if binding.moduleName == "Swift", (callee.baseName.text == "min" || callee.baseName.text == "max"),
      call.arguments.count == 2,
      call.arguments.allSatisfy({ $0.label == nil }) {
      let args = Array(call.arguments)
      let lhs = try expression(args[0].expression, expected: type)
      let rhs = try expression(args[1].expression, expected: type)
      return try evalInOrder([
        OrderedOperand("cmp_x", lhs, alwaysBind: true),
        OrderedOperand("cmp_y", rhs, alwaysBind: true),
      ], offset: call.positionAfterSkippingLeadingTrivia.utf8Offset) { h in
        let xVar = h[0], yVar = h[1]
        let cmp: VerificationExpression
        if type.isIntegerLike {
          cmp = callee.baseName.text == "min"
            ? .binary("<", yVar, xVar, .bool)
            : .binary("<", xVar, yVar, .bool)
        } else if case .nominal(let typeID, _) = type,
          let ltSig = verifiedLessThanSignature(for: typeID) {
          guard !inSpecification || pureFunctions.contains(ltSig.id) else {
            throw TranslationError("Only verified pure '<' operators are callable in specifications")
          }
          cmp = callee.baseName.text == "min"
            ? .call(ltSig.id, [yVar, xVar], .bool)
            : .unary("!", .call(ltSig.id, [yVar, xVar], .bool), .bool)
        } else {
          throw TranslationError("Swift.\(callee.baseName.text) requires a modeled integer or verified Comparable type")
        }
        return .conditional(cmp, yVar, xVar, type)
      }
    }
    if let def = localFunctions[binding.usr] {
      guard !activeLocalFunctions.contains(def.id) else {
        throw TranslationError("Recursive local functions are unsupported")
      }
      guard call.arguments.count == def.params.count else {
        throw TranslationError("Local function call argument count mismatch")
      }
      guard let body = def.syntax.body, body.statements.count == 1, let only = body.statements.first,
        let bodyExprSyntax = only.item.as(ReturnStmtSyntax.self)?.expression
          ?? only.item.as(ExprSyntax.self) ?? only.item.as(ExpressionStmtSyntax.self)?.expression else {
        throw TranslationError("Local function '\(callee.baseName.text)' used inside an expression must have a single-expression body")
      }
      let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
      let argValues = try zip(call.arguments, def.params).map { arg, param in
        try expression(arg.expression, expected: param.type)
      }
      var inner = subtranslator()
      inner.localFunctions = localFunctions
      inner.activeLocalFunctions = activeLocalFunctions.union([def.id])
      inner.refinements = refinements
      inner.ghostNames = ghostNames
      inner.inSpecification = inSpecification
      var letParams: [VerificationParameter] = []
      for (idx, param) in def.params.enumerated() {
        let argID = "#local_arg:\(off):\(idx)"
        letParams.append(VerificationParameter(id: argID, type: param.type))
        inner.variables[param.id] = param.type
        inner.aliases[param.id] = argID
      }
      var result = try inner.expression(bodyExprSyntax, expected: type)
      for (param, value) in zip(letParams, argValues).reversed() {
        result = .letIn(param, value, result)
      }
      return result
    }
    guard functions.contains(binding.usr), let sig = signaturesByID[binding.usr] else {
      throw TranslationError("Call target must be a selected verified function: \(callee.baseName.text)")
    }
    let receiver: VerificationExpression? = (!sig.isStatic && !sig.isInitializer && sig.receiverID != nil)
      ? selfParam.map { .variable($0.id, $0.type) } : nil
    return try invokeVerifiedSignature(sig, call: call, calleeSyntax: callee, receiver: receiver, resultType: type)
  }

  func invokeVerifiedSignature(
    _ sig: FunctionSignature,
    call: FunctionCallExprSyntax,
    calleeSyntax: some SyntaxProtocol,
    receiver: VerificationExpression?,
    resultType: VerificationType
  ) throws -> VerificationExpression {
    guard !sig.isMutating else {
      throw TranslationError("Mutating method calls must appear as statements or direct bindings")
    }
    guard !inSpecification || pureFunctions.contains(sig.id) else {
      throw TranslationError("Only verified pure functions are callable in specifications")
    }
    // SourceKit's specialized callee type includes implicit optional argument
    // conversions that are not represented by SwiftSyntax expression nodes.
    let signature = try? compilerFunctionType(calleeSyntax)
    let args: [VerificationExpression]
    if let externSpecs = sig.externParamSpecs {
      args = try externCallArguments(call, sig: sig, specs: externSpecs)
    } else {
      guard let signature else { throw TranslationError("Missing compiler-specialized call parameter types") }
      args = try matchCallArguments(call, sig: sig, fnType: signature)
    }
    let allArgs = receiver.map { [$0] + args } ?? args
    try checkGenericEquatableBounds(sig: sig, allArgs: allArgs)
    if let calleeErr = sig.errorType {
      return try wrapThrowingCall(calleeID: sig.id, sourceName: sig.sourceName,
        arguments: allArgs, successType: resultType, declaredError: calleeErr, functionType: signature)
    }
    return .call(sig.id, allArgs, resultType)
  }

  private func translateMemberAccess(_ member: MemberAccessExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    if type.isIntegerLike, let boundExpr = try integerStaticBound(member, type: type) {
      return boundExpr
    }
    let memberOffset = member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset
    guard let base = member.base else {
      guard let binding = try? session.symbol(at: memberOffset) else { return nil }
      return try staticMemberAccess(binding: binding, type: type)
    }
    if isStaticTypeQualifier(base) {
      let binding = try session.symbol(at: memberOffset)
      if let expr = try staticMemberAccess(binding: binding, type: type) {
        return expr
      }
    }
    if let ctx = structInitContext,
      let baseRef = base.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self",
      let binding = try? session.symbol(at: memberOffset),
      let field = ctx.constructor.fields.first(where: { $0.id == binding.usr }),
      let localID = ctx.fieldLocals[field.id] {
      return .variable(localID, field.type)
    }
    let value = try memberReceiver(base)
    let propName = member.declName.baseName.text
    switch value.type {
      case .range(let elem), .closedRange(let elem):
        let binding = try session.symbol(at: memberOffset)
        guard binding.moduleName == "Swift" else {
          throw TranslationError("\(propName) is not a Swift.Range property")
        }
        if propName == "lowerBound", type == elem { return .builtin(.rangeLowerBound, [value], elem) }
        if propName == "upperBound", type == elem { return .builtin(.rangeUpperBound, [value], elem) }
        if case .range = value.type {
          if propName == "startIndex", type == elem { return .builtin(.rangeLowerBound, [value], elem) }
          if propName == "endIndex", type == elem { return .builtin(.rangeUpperBound, [value], elem) }
        }
        if propName == "isEmpty", type == .bool {
          if case .range = value.type { return .builtin(.rangeIsEmpty, [value], .bool) }
          return try evalInOrder([OrderedOperand("cr_empty", value, alwaysBind: true)],
            offset: member.positionAfterSkippingLeadingTrivia.utf8Offset) { _ in .boolean(false) }
        }
        return nil
      case .tuple(let elementTypes):
        guard let index = try tupleSlotIndex(of: propName, on: base, count: elementTypes.count) else { return nil }
        return .project(value, "tuple#\(index)", elementTypes[index])
      case .nominal(let typeID, let typeArgs):
        return try nominalMemberAccess(propName, binding: try session.symbol(at: memberOffset),
          value: value, typeID: typeID, typeArgs: typeArgs, type: type)
      case .sequence, .arraySlice, .set, .dictionary:
        return try collectionMemberAccess(propName, binding: try session.symbol(at: memberOffset),
          value: value, type: type)
      case .uuid, .opaque:
        return try verifiedComputedProperty(binding: try session.symbol(at: memberOffset), receiver: value, type: type)
      case .data:
        return try dataMemberAccess(propName, binding: try session.symbol(at: memberOffset), value: value, type: type)
      case .text:
        return try textMemberAccess(propName, binding: try session.symbol(at: memberOffset), value: value, type: type)
      case .fixedInt(.uint16), .fixedInt(.uint32), .fixedInt(.uint64):
        if propName == "bigEndian", type == value.type {
          let binding = try session.symbol(at: memberOffset)
          guard binding.moduleName == "Swift" else { return nil }
          return .builtin(.intBigEndian, [value], type)
        }
        return nil
      default:
        return nil
    }
  }

  private func staticMemberAccess(binding: CompilerSymbol, type: VerificationType) throws -> VerificationExpression? {
    try verifiedComputedProperty(binding: binding, receiver: nil, type: type)
      ?? staticLetConstant(binding: binding, expected: type)
  }

  func verifiedComputedProperty(binding: CompilerSymbol, receiver: VerificationExpression?,
    type: VerificationType) throws -> VerificationExpression? {
    guard let sig = signaturesByID[binding.usr], sig.isComputedProperty, sig.isStatic == (receiver == nil) else {
      return nil
    }
    guard !inSpecification || pureFunctions.contains(sig.id) else {
      throw TranslationError("Only verified pure properties are callable in specifications")
    }
    let allArgs = receiver.map { [$0] } ?? []
    if let calleeErr = sig.errorType {
      return try wrapThrowingCall(calleeID: sig.id, sourceName: sig.sourceName,
        arguments: allArgs, successType: type, declaredError: calleeErr, functionType: nil)
    }
    return .call(sig.id, allArgs, type)
  }

  private func nominalMemberAccess(_ propName: String, binding: CompilerSymbol, value: VerificationExpression,
    typeID: String, typeArgs: [VerificationType], type: VerificationType) throws -> VerificationExpression {
    let constructors = try nominals.substitutedConstructors(for: typeID, arguments: typeArgs)
    if nominals.catalog.types[typeID]?.kind == .structure,
      let field = constructors[0].fields.first(where: { $0.id == binding.usr }) {
      return .project(value, field.id, field.type)
    }
    if let computed = try verifiedComputedProperty(binding: binding, receiver: value, type: type) {
      return computed
    }
    if propName == "rawValue",
      nominals.catalog.members[binding.usr] == nil,
      let rawExpr = try enumRawValueAccess(receiver: value, typeID: typeID, expectedType: type) {
      return rawExpr
    }
    throw TranslationError("Record access requires a compiler-bound stored field; computed properties must be annotated //@ verify")
  }

  private func collectionMemberAccess(_ propName: String, binding: CompilerSymbol,
    value: VerificationExpression, type: VerificationType) throws -> VerificationExpression? {
    switch value.type {
      case .sequence:
        if propName == "count" {
          guard binding.moduleName == "Swift", binding.usr.hasPrefix("s:Sa") else {
            throw TranslationError("count is not Swift.Array.count")
          }
          return .count(value)
        }
        if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
          return .count(value)
        }
        guard binding.moduleName == "Swift" else {
          if ["isEmpty", "first", "last", "startIndex", "endIndex", "indices"].contains(propName) {
            throw TranslationError("\(propName) is not Swift.Array.\(propName)")
          }
          return nil
        }
        return switch propName {
          case "isEmpty": .builtin(.collectionIsEmpty, [value], .bool)
          case "first": .builtin(.arrayFirst, [value], type)
          case "last": .builtin(.arrayLast, [value], type)
          case "startIndex": .builtin(.arrayStartIndex, [value], .int)
          case "endIndex": .count(value)
          case "indices": .builtin(.rangeMake, [.integer("0"), .count(value)], .range(.int))
          default: nil
        }
      case .arraySlice:
        guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.ArraySlice property") }
        return switch propName {
          case "count": .count(value)
          case "isEmpty": .builtin(.collectionIsEmpty, [value], .bool)
          case "first": .builtin(.arrayFirst, [value], type)
          case "last": .builtin(.arrayLast, [value], type)
          default: nil
        }
      case .set, .dictionary:
        if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
          return .builtin(.collectionCount, [value], .int)
        }
        let typeName = if case .set = value.type { "Set" } else { "Dictionary" }
        guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.\(typeName) property") }
        return switch propName {
          case "count": .builtin(.collectionCount, [value], .int)
          case "isEmpty": .builtin(.collectionIsEmpty, [value], .bool)
          default: nil
        }
      default:
        return nil
    }
  }

  private func dataMemberAccess(_ propName: String, binding: CompilerSymbol,
    value: VerificationExpression, type: VerificationType) throws -> VerificationExpression? {
    if let computed = try verifiedComputedProperty(binding: binding, receiver: value, type: type) {
      return computed
    }
    guard binding.moduleName == "Foundation" || binding.moduleName == "Swift" else {
      throw TranslationError("\(propName) is not a Foundation.Data property")
    }
    return switch propName {
      case "count": .builtin(.dataCount, [value], .int)
      case "isEmpty": .builtin(.dataIsEmpty, [value], .bool)
      case "startIndex": .builtin(.dataStartIndex, [value], .int)
      case "endIndex": .builtin(.dataEndIndex, [value], .int)
      case "first" where type == .optional(.uint8):
        .builtin(.arrayFirst, [.builtin(.dataBytes, [value], .sequence(.uint8))], .optional(.uint8))
      case "last" where type == .optional(.uint8):
        .builtin(.arrayLast, [.builtin(.dataBytes, [value], .sequence(.uint8))], .optional(.uint8))
      default: nil
    }
  }

  private func textMemberAccess(_ propName: String, binding: CompilerSymbol,
    value: VerificationExpression, type: VerificationType) throws -> VerificationExpression? {
    if let computed = try verifiedComputedProperty(binding: binding, receiver: value, type: type) {
      return computed
    }
    if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
      try TextProfile(validating: textProfile).require(.textCount)
      return .builtin(.textCount, [value], .int)
    }
    guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.String property") }
    if propName == "last", type == .optional(.character) {
      try TextProfile(validating: textProfile).require(.textChars)
      return .builtin(.arrayLast, [.builtin(.textChars, [value], .sequence(.character))], .optional(.character))
    }
    let matched: (BuiltinOp, VerificationType)? = switch propName {
      case "count": (.textCount, .int)
      case "isEmpty": (.textIsEmpty, .bool)
      case "first" where type == .optional(.character): (.textFirst, .optional(.character))
      case "startIndex" where type == .textIndex: (.textStartIndex, .textIndex)
      case "endIndex" where type == .textIndex: (.textEndIndex, .textIndex)
      default: nil
    }
    guard let (op, resultType) = matched else { return nil }
    try TextProfile(validating: textProfile).require(op)
    return .builtin(op, [value], resultType)
  }

  private enum SubscriptRange {
    case all
    case halfOpen(VerificationExpression, VerificationExpression)
    case closed(VerificationExpression, VerificationExpression)
    case from(VerificationExpression)
    case upTo(VerificationExpression)
  }

  private func parseSubscriptRange(_ expr: ExprSyntax, boundType: VerificationType,
    allowClosed: Bool) throws -> SubscriptRange? {
    if expr.trimmedDescription == "..." { return .all }
    if let infix = expr.as(InfixOperatorExprSyntax.self),
      let op = infix.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
      op == "..<" || (allowClosed && op == "...") {
      let lo = try expression(infix.leftOperand, expected: boundType)
      let hi = try expression(infix.rightOperand, expected: boundType)
      return op == "..<" ? .halfOpen(lo, hi) : .closed(lo, hi)
    }
    if let prefix = expr.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "..<" {
      return .upTo(try expression(prefix.expression, expected: boundType))
    }
    if let postfix = expr.as(PostfixOperatorExprSyntax.self), postfix.operator.text == "..." {
      return .from(try expression(postfix.expression, expected: boundType))
    }
    return nil
  }

  private func translateSubscript(_ subscriptCall: SubscriptCallExprSyntax,
    argument: LabeledExprSyntax, type: VerificationType) throws -> VerificationExpression {
    let base = try memberReceiver(subscriptCall.calledExpression)
    if case .dictionary(let keyType, let valType) = base.type {
      try requireStdlibSymbol(at: subscriptCall.leftSquare, modules: ["Swift"], description: "Dictionary subscript")
      guard keyType == .data || supportsHashability(keyType, nominals: nominals, hashableGenerics: hashableGenerics) else {
        throw TranslationError("Dictionary lookup requires a Hashable key type")
      }
      return .builtin(.dictionaryLookup, [base, try expression(argument.expression, expected: keyType)], .optional(valType))
    }
    if base.type == .text {
      try requireStdlibSymbol(at: subscriptCall.leftSquare, modules: ["Swift"], description: "String subscript")
      if type == .text, let range = try parseSubscriptRange(argument.expression, boundType: .textIndex, allowClosed: false) {
        switch range {
        case .all:
          try TextProfile(validating: textProfile).require(.textCount)
          let sliceID = "#text-slice-all:\(subscriptCall.positionAfterSkippingLeadingTrivia.utf8Offset)"
          return .letIn(VerificationParameter(id: sliceID, type: .text), base, .variable(sliceID, .text))
        case .halfOpen(let lo, let hi):
          try TextProfile(validating: textProfile).require(.textSliceRange)
          return .builtin(.textSliceRange, [base, lo, hi], .text)
        case .upTo(let hi):
          try TextProfile(validating: textProfile).require(.textSlicePrefix)
          return .builtin(.textSlicePrefix, [base, hi], .text)
        case .from(let lo):
          try TextProfile(validating: textProfile).require(.textSliceSuffix)
          return .builtin(.textSliceSuffix, [base, lo], .text)
        case .closed: break
        }
      }
      if type == .character {
        try TextProfile(validating: textProfile).require(.textCharAtIndex)
        return .builtin(.textCharAtIndex, [base, try expression(argument.expression, expected: .textIndex)], .character)
      }
    }
    if base.type == .data {
      try requireStdlibSymbol(at: subscriptCall.leftSquare, modules: ["Foundation", "Swift"], description: "Data subscript")
      if type == .data {
        let baseOff = subscriptCall.positionAfterSkippingLeadingTrivia.utf8Offset
        let argOff = argument.expression.positionAfterSkippingLeadingTrivia.utf8Offset
        if let range = try parseSubscriptRange(argument.expression, boundType: .int, allowClosed: true) {
          switch range {
          case .halfOpen(let lo, let hi): return .builtin(.dataSlice, [base, lo, hi], .data)
          case .closed(let lo, let hi):
            return withOrderedClosedRange(
              base: base,
              range: .builtin(.closedRangeMake, [lo, hi], .closedRange(.int)),
              baseOffset: baseOff,
              rangeID: "#data-crange:\(argOff)"
            ) { b, loBound, hiBound in .builtin(.dataSlice, [b, loBound, hiBound], .data) }
          case .from(let lo): return .builtin(.dataSliceFrom, [base, lo], .data)
          case .upTo(let hi): return .builtin(.dataSliceTo, [base, hi], .data)
          case .all: break
          }
        }
        let rangeVal = try expression(argument.expression)
        let rID = "#data-range:\(argOff)"
        if case .range(.int) = rangeVal.type {
          return try evalInOrder([
            OrderedOperand("base", base),
            OrderedOperand("range", rangeVal, alwaysBind: true),
          ], offset: baseOff) { h in
            .builtin(.dataSlice, [h[0], .builtin(.rangeLowerBound, [h[1]], .int), .builtin(.rangeUpperBound, [h[1]], .int)], .data)
          }
        }
        if case .closedRange(.int) = rangeVal.type {
          return withOrderedClosedRange(base: base, range: rangeVal, baseOffset: baseOff, rangeID: rID) { b, loBound, hiBound in
            .builtin(.dataSlice, [b, loBound, hiBound], .data)
          }
        }
      }
      let index = try expression(argument.expression, expected: .int)
      guard type == .uint8 else { throw TranslationError("Data integer subscript must return UInt8") }
      return .builtin(.dataIndex, [base, index], .uint8)
    }
    if case .sequence(let element) = base.type, case .arraySlice(let sliceElem) = type, sliceElem == element {
      try requireStdlibSymbol(at: subscriptCall.leftSquare, modules: ["Swift"], description: "Array range subscript")
      if let range = try parseSubscriptRange(argument.expression, boundType: .int, allowClosed: true) {
        switch range {
        case .all: return .slice(base, nil, nil, type)
        case .halfOpen(let lo, let hi): return .slice(base, lo, hi, type)
        case .closed(let lo, let hi):
          let rID = "#arr-crange:\(argument.expression.positionAfterSkippingLeadingTrivia.utf8Offset)"
          return withOrderedClosedRange(
            base: base,
            range: .builtin(.closedRangeMake, [lo, hi], .closedRange(.int)),
            baseOffset: subscriptCall.positionAfterSkippingLeadingTrivia.utf8Offset,
            rangeID: rID
          ) { b, loBound, hiBound in .slice(b, loBound, hiBound, type) }
        case .from(let lo): return .slice(base, lo, nil, type)
        case .upTo(let hi): return .slice(base, nil, hi, type)
        }
      }
    }
    let index = try expression(argument.expression, expected: .int)
    guard case .sequence(let element) = base.type, index.type == .int else {
      throw TranslationError("Only integer Array subscripts and Dictionary key lookups are supported")
    }
    let binding = try session.symbol(at: subscriptCall.leftSquare.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift", binding.usr == "s:SayxSicip" else {
      throw TranslationError("Subscript is not Swift.Array's integer element access")
    }
    return .index(base, index, element)
  }

  private func translateDictionaryLiteral(_ dict: DictionaryExprSyntax,
    keyType: VerificationType, valType: VerificationType, type: VerificationType) throws -> VerificationExpression {
    guard keyType == .data || supportsHashability(keyType, nominals: nominals, hashableGenerics: hashableGenerics) else {
      throw TranslationError("Dictionary requires a Hashable key type")
    }
    var pairs: [VerificationExpression] = []
    var literalKeys: Set<String> = []
    var allDistinctLiteralKeys = true
    if let elements = dict.content.as(DictionaryElementListSyntax.self) {
      for element in elements {
        let k = try expression(element.key, expected: keyType)
        let v = try expression(element.value, expected: valType)
        pairs.append(k)
        pairs.append(v)
        let keyTag: String?
        switch k {
        case .text(let s): keyTag = "s:\(s)"
        case .integer(let n):
          let stripped = String(n.drop(while: { $0 == "0" }))
          keyTag = "i:\(stripped.isEmpty ? "0" : stripped)"
        case .typedInteger(let n, _):
          let stripped = String(n.drop(while: { $0 == "0" }))
          keyTag = "t:\(stripped.isEmpty ? "0" : stripped)"
        case .boolean(let b): keyTag = "b:\(b)"
        default: keyTag = nil
        }
        if let keyTag, !literalKeys.contains(keyTag) {
          literalKeys.insert(keyTag)
        } else {
          allDistinctLiteralKeys = false
        }
      }
    }
    let op: BuiltinOp = (allDistinctLiteralKeys && pairs.count >= 4) ? .dictionaryDistinctLiteral : .dictionaryLiteral
    return .builtin(op, pairs, type)
  }

  func expression(_ syntax: ExprSyntax, expected: VerificationType) throws -> VerificationExpression {
    if let match = syntax.as(SwitchExprSyntax.self) {
      return try specificationSwitchExpression(match, resultType: expected)
    }
    if let branch = syntax.as(IfExprSyntax.self) {
      return try ifExpression(branch, resultType: expected)
    }
    if let call = syntax.as(FunctionCallExprSyntax.self),
      let converted = try integerConversionCall(call, type: expected) {
      return converted
    }
    let value = try expression(syntax)
    if value.type != expected, case .optional(let wrapped) = value.type,
      wrapped == expected, try allowsImplicitUnwrap(syntax) {
      return .builtin(.optionalValue, [value], wrapped)
    }
    return try wrapInOptionalIfNeeded(value, to: expected)
  }

  private func singleArmExpression(_ block: CodeBlockSyntax) -> ExprSyntax? {
    guard block.statements.count == 1, let item = block.statements.first else { return nil }
    return item.item.as(ReturnStmtSyntax.self)?.expression
      ?? item.item.as(ExprSyntax.self)
      ?? item.item.as(ExpressionStmtSyntax.self)?.expression
  }

  private func ifExpression(_ branch: IfExprSyntax, resultType: VerificationType) throws -> VerificationExpression {
    guard !branch.conditions.isEmpty,
      let thenSyntax = singleArmExpression(branch.body),
      let elseBody = branch.elseBody else {
      throw TranslationError("if expressions require single-expression arms and an else branch")
    }
    let elseExpr: VerificationExpression
    if let elseIf = elseBody.as(IfExprSyntax.self) {
      elseExpr = try ifExpression(elseIf, resultType: resultType)
    } else if let block = elseBody.as(CodeBlockSyntax.self), let elseSyntax = singleArmExpression(block) {
      elseExpr = try expression(elseSyntax, expected: resultType)
    } else {
      throw TranslationError("if expression else arm must contain one expression")
    }
    return try ifExpressionConditions(Array(branch.conditions)[...], thenSyntax: thenSyntax,
      elseExpr: elseExpr, resultType: resultType)
  }

  private func ifExpressionConditions(
    _ conditions: ArraySlice<ConditionElementSyntax>,
    thenSyntax: ExprSyntax,
    elseExpr: VerificationExpression,
    resultType: VerificationType
  ) throws -> VerificationExpression {
    guard let first = conditions.first else {
      return try expression(thenSyntax, expected: resultType)
    }
    let rest = conditions.dropFirst()
    switch first.condition {
    case .expression(let condExpr):
      let cond = try expression(condExpr, expected: .bool)
      let yes = try ifExpressionConditions(rest, thenSyntax: thenSyntax, elseExpr: elseExpr, resultType: resultType)
      return .conditional(cond, yes, elseExpr, resultType)
    case .optionalBinding(let binding):
      guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self),
        pattern.identifier.identifier != nil else {
        throw TranslationError("if-let expressions require a simple identifier binding")
      }
      let symbol = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
      let wrapped = try verificationType(symbol.type, generics: generics, nominals: nominals)
      let input = try optionalInput(binding, binding: symbol)
      guard input.type == .optional(wrapped) else {
        throw TranslationError("Shorthand if-let expression requires an Optional variable")
      }
      var scope = self
      scope.variables[symbol.usr] = wrapped
      let present = try scope.ifExpressionConditions(rest, thenSyntax: thenSyntax, elseExpr: elseExpr, resultType: resultType)
      return .optionalMatch(VerificationOptionalMatch(
        input: input,
        binding: VerificationParameter(id: symbol.usr, type: wrapped),
        present: present,
        absent: elseExpr
      ))
    default:
      throw TranslationError("Unsupported condition in if expression")
    }
  }

  // The source declaration authorizes IUO conversion; the destination/callee
  // supplies its required type. Ordinary Int? values never acquire this rule.
  private func allowsImplicitUnwrap(_ syntax: ExprSyntax) throws -> Bool {
    if let tuple = syntax.as(TupleExprSyntax.self), tuple.elements.count == 1, let value = tuple.elements.first {
      return try allowsImplicitUnwrap(value.expression)
    }
    let rawRef = syntax.as(FunctionCallExprSyntax.self)?.calledExpression ?? syntax
    let reference = rawRef.as(GenericSpecializationExprSyntax.self)?.expression ?? rawRef
    let token = reference.as(DeclReferenceExprSyntax.self)?.baseName
      ?? reference.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token else { return false }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    if implicitUnwraps.contains(aliases[binding.usr] ?? binding.usr) { return true }
    if syntax.is(FunctionCallExprSyntax.self),
      binding.secondarySymbols.contains(where: { implicitUnwraps.contains($0.usr) }) {
      return true
    }
    if let owner = nominals.catalog.owners[binding.usr] {
      return try nominals.catalog.shape(for: owner).fields.first(where: { $0.id == binding.usr })?
        .type?.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true
    }
    return false
  }

  func memberReceiver(_ syntax: ExprSyntax) throws -> VerificationExpression {
    let value = try expression(syntax)
    if case .optional(let wrapped) = value.type, try allowsImplicitUnwrap(syntax) {
      return .builtin(.optionalValue, [value], wrapped)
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
      present: try branch.expression(syntax, expected: type), absent: .builtin(.optionalNone, [], type)))
  }

  private func optionalInitializer(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard case .optional(let wrapped) = type else { return nil }
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    let token = callee.as(DeclReferenceExprSyntax.self)?.baseName ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token else { return nil }
    let constructors = session.constructorRefUSRs(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    // These are the Swift 6 Copyable and noncopyable overload identities of
    // Optional.init(_:), not custom extension initializers with the same name.
    let standard: Set<String> = ["s:SqyxSgxcfc", "s:SqsRi_zrlEyxSgxcfc", "s:SqsRi_zRi0_zrlEyxSgxcfc"]
    guard constructors.count == 1, let constructor = constructors.first, standard.contains(constructor) else { return nil }
    if let member = callee.as(MemberAccessExprSyntax.self), let base = member.base {
      guard isStaticTypeQualifier(base) else { throw TranslationError("Optional initialization requires a static type qualifier") }
    }
    guard call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Optional initialization requires one payload")
    }
    return .builtin(.optionalSome, [try expression(argument.expression, expected: wrapped)], type)
  }

  func parseIntegerLiteralDigits(_ raw: String) -> String? {
    let text = raw.replacingOccurrences(of: "_", with: "")
    if text.hasPrefix("0x") || text.hasPrefix("0X") {
      return UInt64(text.dropFirst(2), radix: 16).map(String.init)
    }
    if text.hasPrefix("0b") || text.hasPrefix("0B") {
      return UInt64(text.dropFirst(2), radix: 2).map(String.init)
    }
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return text
  }

  /// Parses an unsigned or signed integer literal expression (`42`, `-42`, `0xFF`, `0b1010`).
  func integerLiteralExpression(_ expr: ExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    if let lit = expr.as(IntegerLiteralExprSyntax.self) {
      guard type.isIntegerLike, let digits = parseIntegerLiteralDigits(lit.literal.text) else {
        throw TranslationError("Only decimal, hex, or binary integer literals are supported")
      }
      return type == .int ? .integer(digits) : .typedInteger(digits, type)
    }
    // Swift reports a signed literal as one typed constant; its unsigned
    // SwiftSyntax child need not have an independent compiler type fact.
    if let prefix = expr.as(PrefixOperatorExprSyntax.self),
      prefix.operator.text == "-", (type == .int || type.fixedBounds?.isSigned == true),
      let lit = prefix.expression.as(IntegerLiteralExprSyntax.self) {
      guard let digits = parseIntegerLiteralDigits(lit.literal.text) else {
        throw TranslationError("Only decimal, hex, or binary signed integer literals are supported")
      }
      return .unary("-", type == .int ? .integer(digits) : .typedInteger(digits, type), type)
    }
    return nil
  }

  func staticLetConstant(binding: CompilerSymbol, expected: VerificationType) throws -> VerificationExpression? {
    guard let memberDecl = nominals.catalog.members[binding.usr], memberDecl.isStatic,
      let varDecl = memberDecl.syntax.as(VariableDeclSyntax.self),
      varDecl.bindingSpecifier.tokenKind == .keyword(.let),
      !visitedConstants.contains(binding.usr) else { return nil }
    guard let patBinding = varDecl.bindings.first(where: {
      $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.text == binding.name && $0.accessorBlock == nil
    }), let initExpr = patBinding.initializer?.value else { return nil }
    var constTranslator = subtranslator(session: memberDecl.session, generics: [])
    constTranslator.inSpecification = inSpecification
    constTranslator.visitedConstants = visitedConstants.union([binding.usr])
    return try constTranslator.expression(initExpr, expected: expected)
  }

  private func integerStaticBound(_ member: MemberAccessExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    let propName = member.declName.baseName.text
    guard propName == "min" || propName == "max" else { return nil }
    if let base = member.base { guard isStaticTypeQualifier(base) else { return nil } }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    let literal: String
    if let bounds = type.fixedBounds {
      literal = propName == "min" ? bounds.min : bounds.max
    } else if type == .int {
      literal = propName == "min" ? swiftIntMinimum : swiftIntMaximum
    } else { return nil }
    if literal.hasPrefix("-") {
      let pos = String(literal.dropFirst())
      return .unary("-", type == .int ? .integer(pos) : .typedInteger(pos, type), type)
    }
    return type == .int ? .integer(literal) : .typedInteger(literal, type)
  }

  func matchCallArguments(
    _ call: FunctionCallExprSyntax,
    sig: FunctionSignature?,
    fnType: FunctionTypeSyntax
  ) throws -> [VerificationExpression] {
    let callArgs = Array(call.arguments)
    let fnParams = Array(fnType.parameters)
    if callArgs.count == fnParams.count {
      return try zip(callArgs, fnParams).map { argument, parameter in
        try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
          generics: generics, nominals: nominals))
      }
    }
    guard let sig, sig.paramDefaults.count == fnParams.count, let declSession = sig.declSession else {
      throw TranslationError("Call argument count differs from compiler signature")
    }
    var argIdx = 0
    var result: [VerificationExpression] = []
    for (paramTypeSyntax, defaultSpec) in zip(fnParams, sig.paramDefaults) {
      let expectedType = try verificationType(paramTypeSyntax.type.trimmedDescription,
        generics: generics, nominals: nominals)
      if argIdx < callArgs.count, callArgs[argIdx].label?.text == defaultSpec.label {
        result.append(try expression(callArgs[argIdx].expression, expected: expectedType))
        argIdx += 1
      } else if let defaultExpr = defaultSpec.defaultExpr {
        var defTranslator = subtranslator(session: declSession, generics: [])
        defTranslator.inSpecification = inSpecification
        result.append(try defTranslator.expression(defaultExpr, expected: expectedType))
      } else {
        throw TranslationError("Call argument count differs from compiler signature")
      }
    }
    guard argIdx == callArgs.count else {
      throw TranslationError("Call argument count differs from compiler signature")
    }
    return result
  }

  func compilerFunctionType(_ syntax: some SyntaxProtocol) throws -> FunctionTypeSyntax {
    let start = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = syntax.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length) else {
      throw TranslationError("Missing compiler-specialized call parameter types")
    }
    let parsed = Parser.parse(source: "typealias Call = \(spelling)")
    guard !parsed.hasError,
      let alias = parsed.statements.first?.item.as(TypeAliasDeclSyntax.self),
      let signature = alias.initializer.value.as(FunctionTypeSyntax.self) else {
      throw TranslationError("Missing compiler-specialized call parameter types")
    }
    return signature
  }

  // Only model the value-to-Optional injections accepted by the compiler. Each
  // layer remains explicit: nil, Some(None), and Some(Some(x)) are distinct.
  func wrapInOptionalIfNeeded(_ value: VerificationExpression, to type: VerificationType) throws -> VerificationExpression {
    if value.type == type { return value }
    if type == .anyError {
      return .builtin(.errorErase, [value], .anyError)
    }
    if case .optional(let wrapped) = type {
      return .builtin(.optionalSome, [try wrapInOptionalIfNeeded(value, to: wrapped)], type)
    }
    throw TranslationError("Expression does not match the compiler-required type")
  }

  // These are Swift.Optional cases, not user members that happen to share their
  // spelling. Local enum cases continue through the nominal catalog below.
  func optionalCase(_ binding: CompilerSymbol) -> BuiltinOp? {
    guard binding.moduleName == "Swift", binding.kind.hasSuffix(".enumelement") else { return nil }
    if binding.usr.hasPrefix("s:Sq4some") { return .optionalSome }
    if binding.usr.hasPrefix("s:Sq4none") { return .optionalNone }
    return nil
  }

  func resultCase(_ binding: CompilerSymbol) -> BuiltinOp? {
    guard binding.moduleName == "Swift", binding.kind.hasSuffix(".enumelement") else { return nil }
    if binding.usr.hasPrefix("s:s6ResultO7success") { return .resultSuccess }
    if binding.usr.hasPrefix("s:s6ResultO7failure") { return .resultFailure }
    return nil
  }

  private func enumConstruction(_ syntax: ExprSyntax) throws -> VerificationExpression? {
    let call = syntax.as(FunctionCallExprSyntax.self)
    let callee = call?.calledExpression ?? syntax
    let member = callee.as(MemberAccessExprSyntax.self)
    let token: TokenSyntax
    if let member, member.declName.baseName.identifier != nil {
      token = member.declName.baseName
    } else if let ref = callee.as(DeclReferenceExprSyntax.self), ref.baseName.identifier != nil {
      token = ref.baseName
    } else {
      return nil
    }
    guard let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
      binding.kind.hasSuffix(".enumelement") else { return nil }
    if let operation = optionalCase(binding) {
      let type = try compilerType(syntax)
      guard case .optional(let wrapped) = type else { throw TranslationError("Optional case lacks its compiler type") }
      // A computed metatype receiver must not lose its evaluation.
      if let base = member?.base {
        guard isStaticTypeQualifier(base) else { throw TranslationError("Optional cases require a static type qualifier") }
      }
      if operation == .optionalNone, call == nil { return .builtin(operation, [], type) }
      guard operation == .optionalSome, let call, call.arguments.count == 1,
        let argument = call.arguments.first, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
        throw TranslationError("Optional.some requires one payload")
      }
      return .builtin(operation, [try expression(argument.expression, expected: wrapped)], type)
    }
    if let operation = resultCase(binding) {
      let type = try compilerType(syntax)
      guard case .result(let successType, let failureType) = type else {
        throw TranslationError("Result case lacks its compiler type")
      }
      if let base = member?.base {
        guard isStaticTypeQualifier(base) else { throw TranslationError("Result cases require a static type qualifier") }
      }
      guard let call, call.arguments.count == 1, let argument = call.arguments.first,
        call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
        throw TranslationError("Result case requires one payload")
      }
      let expected = operation == .resultSuccess ? successType : failureType
      return .builtin(operation, [try expression(argument.expression, expected: expected)], type)
    }
    // A case's declaration identity fixes its result type. SourceKit can spell
    // contextual array elements as Array<E>.ArrayLiteralElement, so do not
    // guess/expand aliases from the expression's display spelling instead.
    guard let typeID = nominals.catalog.owners[binding.usr] else {
      throw TranslationError("Enum construction requires a local compiler-bound case")
    }
    let typeArgs: [VerificationType]
    if let resolvedType = try? compilerType(syntax), case .nominal(let resolvedID, let args) = resolvedType, resolvedID == typeID {
      typeArgs = args
    } else {
      typeArgs = []
    }
    let constructor: VerificationConstructor?
    if let member {
      constructor = try nominals.enumCase(at: member, typeID: typeID, arguments: typeArgs, session: session)
    } else {
      constructor = try nominals.enumCase(usr: binding.usr, typeID: typeID, arguments: typeArgs)
    }
    guard let constructor else {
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
    return .construct(constructor.id, arguments, .nominal(typeID, typeArgs))
  }

  func isStaticTypeQualifier(_ syntax: ExprSyntax) -> Bool {
    let token: TokenSyntax
    if let name = syntax.as(DeclReferenceExprSyntax.self) { token = name.baseName }
    else if let generic = syntax.as(GenericSpecializationExprSyntax.self) { return isStaticTypeQualifier(generic.expression) }
    else if let member = syntax.as(MemberAccessExprSyntax.self),
      (member.base == nil || isStaticTypeQualifier(member.base!)) {
      token = member.declName.baseName
    } else { return false }
    // Module cursors have no value type; use their compiler index identity.
    let offset = token.positionAfterSkippingLeadingTrivia.utf8Offset
    if session.hasModuleRef(at: offset) { return true }
    guard let binding = try? session.symbol(at: offset) else { return false }
    return [".enum", ".struct", ".class", ".typealias", ".module"].contains { binding.kind.hasSuffix($0) }
  }

  private func recordConstruction(_ call: FunctionCallExprSyntax, typeID: String,
    typeArguments: [VerificationType] = []) throws -> VerificationExpression? {
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    let token = callee.as(DeclReferenceExprSyntax.self)?.baseName
      ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token else { return nil }
    let offset = token.positionAfterSkippingLeadingTrivia.utf8Offset
    let binding = try session.symbol(at: offset)
    guard ([binding] + binding.secondarySymbols).contains(where: { $0.kind.hasSuffix(".function.constructor") }) else {
      return nil // A verified free function returning a record is still a call.
    }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Structural construction does not accept trailing closures")
    }
    if let ctorSym = ([binding] + binding.secondarySymbols).first(where: { signaturesByID[$0.usr]?.isInitializer == true }),
      let sig = signaturesByID[ctorSym.usr],
      (!sig.isFailableInit || implicitUnwraps.contains(sig.id)) {
      guard !inSpecification || pureFunctions.contains(sig.id) else {
        throw TranslationError("Only verified pure initializers are callable in specifications")
      }
      let fnType = try compilerFunctionType(call.calledExpression)
      let args = try matchCallArguments(call, sig: sig, fnType: fnType)
      let nominalType = VerificationType.nominal(typeID, typeArguments)
      if sig.isFailableInit {
        return .builtin(.optionalValue, [.call(sig.id, args, .optional(nominalType))], nominalType)
      }
      return .call(sig.id, args, nominalType)
    }
    return try memberwiseStructConstruction(call: call, offset: offset, typeID: typeID, typeArguments: typeArguments)
  }

  func memberwiseStructConstruction(call: FunctionCallExprSyntax, offset: Int, typeID: String,
    typeArguments: [VerificationType] = []) throws -> VerificationExpression {
    let construction = try nominals.catalog.construction(at: offset, session: session,
      argumentCount: call.arguments.count, resultTypeID: typeID)
    let constructor = try nominals.substitutedConstructors(for: typeID, arguments: typeArguments)[0]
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
    return .construct(constructor.id, arguments, .nominal(typeID, typeArguments), fieldOrder: order)
  }

  func stdlibDataInitExpression(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    if call.arguments.isEmpty { return .builtin(.dataEmpty, [], .data) }
    guard call.arguments.count == 1, let arg = call.arguments.first else { return nil }
    if arg.label?.text == "count" {
      return .builtin(.dataZeroFilled, [try expression(arg.expression, expected: .int)], .data)
    }
    if arg.label?.text == "capacity" {
      let cap = try expression(arg.expression, expected: .int)
      return try evalInOrder([OrderedOperand("data_cap", cap, alwaysBind: true)],
        offset: call.positionAfterSkippingLeadingTrivia.utf8Offset) { _ in .builtin(.dataEmpty, [], .data) }
    }
    if arg.label == nil {
      let inner = try expression(arg.expression)
      if inner.type == .sequence(.uint8) { return .builtin(.dataFromBytes, [inner], .data) }
      if inner.type == .arraySlice(.uint8) {
        return .builtin(.dataFromBytes, [.builtin(.arrayFromSlice, [inner], .sequence(.uint8))], .data)
      }
      if inner.type == .data { return .builtin(.dataFromBytes, [.builtin(.dataBytes, [inner], .sequence(.uint8))], .data) }
    }
    return nil
  }

  func enumRawValues(for typeID: String) throws -> (rawType: VerificationType, pairs: [(caseID: String, expr: VerificationExpression)])? {
    guard let shape = try? nominals.catalog.shape(for: typeID),
      shape.declaration.kind == .enumeration,
      let rawSyntax = shape.rawType,
      shape.cases.allSatisfy({ $0.payloads.isEmpty }) else { return nil }
    let rawName = rawSyntax.trimmedDescription.replacingOccurrences(of: "Swift.", with: "")
    let supportedRaw: [String: VerificationType] = [
      "Int": .int, "UInt8": .uint8, "UInt16": .fixedInt(.uint16), "UInt32": .fixedInt(.uint32),
      "UInt64": .fixedInt(.uint64), "Int32": .fixedInt(.int32), "Int64": .fixedInt(.int64),
      "UInt": .fixedInt(.uint), "String": .text,
    ]
    guard let rawType = supportedRaw[rawName] else { return nil }
    if rawType == .text {
      let profile = try TextProfile(validating: textProfile)
      let pairs = try shape.cases.map { c -> (String, VerificationExpression) in
        if let rawExpr = c.rawValue {
          guard let lit = rawExpr.as(StringLiteralExprSyntax.self) else {
            throw TranslationError("String raw-value enum cases require string literals")
          }
          return (c.id, .text(try decodeTextLiteral(lit, profile: textProfile)))
        }
        try profile.validate(c.name)
        return (c.id, .text(profile.normalizeLiteral(c.name)))
      }
      return (rawType, pairs)
    }
    var pairs: [(String, VerificationExpression)] = []
    if rawType == .uint8 || rawType.fixedBounds?.isSigned == false {
      var next: UInt64 = 0
      for c in shape.cases {
        let value: UInt64
        if let rawExpr = c.rawValue {
          guard let lit = rawExpr.as(IntegerLiteralExprSyntax.self),
            let parsed = UInt64(parseIntegerLiteralDigits(lit.literal.text) ?? "") else {
            throw TranslationError("Unsigned raw-value enum cases require integer literals")
          }
          value = parsed
        } else { value = next }
        next = value &+ 1
        pairs.append((c.id, .typedInteger(String(value), rawType)))
      }
    } else {
      var next: Int64 = 0
      for c in shape.cases {
        let value: Int64
        if let rawExpr = c.rawValue {
          let litExpr = try integerLiteralExpression(rawExpr, type: rawType)
          switch litExpr {
          case .integer(let d), .typedInteger(let d, _):
            guard let p = Int64(d) else { throw TranslationError("Integer raw-value enum cases require integer literals") }
            value = p
          case .unary("-", .integer(let d), _), .unary("-", .typedInteger(let d, _), _):
            guard let p = Int64("-\(d)") else { throw TranslationError("Integer raw-value enum cases require integer literals") }
            value = p
          default: throw TranslationError("Integer raw-value enum cases require integer literals")
          }
        } else { value = next }
        next = value &+ 1
        let expr: VerificationExpression
        if value < 0 {
          let absDigits = value == Int64.min ? "9223372036854775808" : String(-value)
          expr = .unary("-", rawType == .int ? .integer(absDigits) : .typedInteger(absDigits, rawType), rawType)
        } else {
          expr = rawType == .int ? .integer(String(value)) : .typedInteger(String(value), rawType)
        }
        pairs.append((c.id, expr))
      }
    }
    return (rawType, pairs)
  }

  private func enumRawValueAccess(receiver: VerificationExpression, typeID: String,
    expectedType: VerificationType) throws -> VerificationExpression? {
    guard let (rawType, pairs) = try enumRawValues(for: typeID), rawType == expectedType else { return nil }
    let cases = pairs.map { VerificationMatchCase(constructorID: $0.caseID, bindings: [], body: $0.expr) }
    return .matched(VerificationMatch(input: receiver, cases: cases), rawType)
  }

  func rawValueInitExpression(rawArg: VerificationExpression, rawType: VerificationType,
    pairs: [(caseID: String, expr: VerificationExpression)], enumType: VerificationType,
    offset: Int, useLetIn: Bool = false) throws -> VerificationExpression {
    if rawType == .text { try TextProfile(validating: textProfile).require(.textEqual) }
    let optEnumType = VerificationType.optional(enumType)
    let tmpID = useLetIn ? "#enum_self_raw:\(offset)" : "#raw_init:\(offset)"
    let tmpParam = VerificationParameter(id: tmpID, type: rawType)
    let tmpRef = VerificationExpression.variable(tmpID, rawType)
    var chain = VerificationExpression.builtin(.optionalNone, [], optEnumType)
    for (caseID, rawExpr) in pairs.reversed() {
      let eq: VerificationExpression = rawType == .text
        ? .builtin(.textEqual, [tmpRef, rawExpr], .bool)
        : .binary("==", tmpRef, rawExpr, .bool)
      let someCase = VerificationExpression.builtin(.optionalSome, [.construct(caseID, [], enumType)], optEnumType)
      chain = .conditional(eq, someCase, chain, optEnumType)
    }
    if useLetIn { return .letIn(tmpParam, rawArg, chain) }
    return .optionalMatch(VerificationOptionalMatch(
      input: .builtin(.optionalSome, [rawArg], .optional(rawType)),
      binding: tmpParam, present: chain, absent: .builtin(.optionalNone, [], optEnumType)))
  }

  private func failableInitCall(_ call: FunctionCallExprSyntax, typeID: String,
    typeArguments: [VerificationType]) throws -> VerificationExpression? {
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    let token = callee.as(DeclReferenceExprSyntax.self)?.baseName
      ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    let isInitCallee = binding.usr == typeID
      || binding.kind.hasSuffix(".constructor")
      || binding.secondarySymbols.contains(where: { $0.kind.hasSuffix(".constructor") })
    let hasCustomInit = ([binding] + binding.secondarySymbols).contains(where: {
      $0.kind.hasSuffix(".constructor") && !$0.isSynthesized
    })
    if isInitCallee, !hasCustomInit, typeArguments.isEmpty,
      call.arguments.count == 1, let arg = call.arguments.first, arg.label?.text == "rawValue",
      let (rawType, pairs) = try enumRawValues(for: typeID) {
      let rawArg = try expression(arg.expression, expected: rawType)
      return try rawValueInitExpression(rawArg: rawArg, rawType: rawType, pairs: pairs,
        enumType: .nominal(typeID, []), offset: call.positionAfterSkippingLeadingTrivia.utf8Offset)
    }
    guard let ctorSym = ([binding] + binding.secondarySymbols).first(where: { signaturesByID[$0.usr]?.isInitializer == true }),
      let sig = signaturesByID[ctorSym.usr], sig.isFailableInit, sig.ownerTypeID == typeID else { return nil }
    guard !inSpecification || pureFunctions.contains(sig.id) else {
      throw TranslationError("Only verified pure initializers are callable in specifications")
    }
    let fnType = try compilerFunctionType(call.calledExpression)
    let args = try matchCallArguments(call, sig: sig, fnType: fnType)
    let retType: VerificationType = typeID == "#ext:Foundation.Data" ? .optional(.data) : .optional(.nominal(typeID, typeArguments))
    return .call(sig.id, args, retType)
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
      let present = VerificationExpression.builtin(.optionalIsSome, [value], .bool)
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
      if lhs.type.isIntegerLike && rhs.type.isIntegerLike, type == .bool {
        try requireSwiftOperator(op)
        return .binary(spelling, lhs, rhs, type)
      }
      let parameters = Array(try compilerFunctionType(op).parameters)
      guard parameters.count == 2 else { throw TranslationError("Missing equality input types") }
      lhs = try wrapInOptionalIfNeeded(lhs, to: verificationType(parameters[0].type.trimmedDescription, generics: generics, nominals: nominals))
      rhs = try wrapInOptionalIfNeeded(rhs, to: verificationType(parameters[1].type.trimmedDescription, generics: generics, nominals: nominals))
    }
    if lhs.type == .data, rhs.type == .data, type == .bool {
      let opBinding = try session.symbol(at: op.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard opBinding.moduleName == "Foundation" || opBinding.moduleName == "Swift" else {
        throw TranslationError("Equality on Foundation.Data must use Foundation/Swift equality")
      }
      let equal = VerificationExpression.builtin(.dataEqual, [lhs, rhs], .bool)
      return spelling == "==" ? equal : .unary("!", equal, .bool)
    }
    if lhs.type == .text, rhs.type == .text, type == .bool {
      try requireSwiftOperator(op)
      try TextProfile(validating: textProfile).require(.textEqual)
      let equal = VerificationExpression.builtin(.textEqual, [lhs, rhs], .bool)
      return spelling == "==" ? equal : .unary("!", equal, .bool)
    }
    if lhs.type == .textIndex, rhs.type == .textIndex, type == .bool {
      try requireSwiftOperator(op)
      try TextProfile(validating: textProfile).require(.textIndexEqual)
      let equal = VerificationExpression.builtin(.textIndexEqual, [lhs, rhs], .bool)
      return spelling == "==" ? equal : .unary("!", equal, .bool)
    }
    guard lhs.type == rhs.type,
      supportsEquality(lhs.type, nominals: nominals, equatableGenerics: equatableGenerics),
      type == .bool else {
      if lhs.type == rhs.type, case .nominal(let typeID, _) = lhs.type,
        let shape = try? nominals.catalog.shape(for: typeID),
        let reason = shape.equalityReason ?? shape.protocolWitnessReason {
        throw TranslationError("No verification model for operator '\(spelling)': \(reason)")
      }
      throw TranslationError("No verification model for operator '\(spelling)'")
    }
    let opBinding = try session.symbol(at: op.positionAfterSkippingLeadingTrivia.utf8Offset)
    if case .nominal = lhs.type {
      guard opBinding.moduleName == "Swift" || opBinding.isSynthesized else {
        throw TranslationError("Custom equality operator is not supported; use compiler-synthesized Equatable")
      }
    } else if lhs.type == .uuid {
      guard opBinding.moduleName == "Swift" || opBinding.moduleName == "Foundation" else {
        throw TranslationError("Equality on Foundation.UUID must use Foundation/Swift equality")
      }
    } else if case .opaque = lhs.type {
      // Equality on opaque(equatable) / opaque(hashable) is explicitly audited via `type {:axiom} T(==, !new)`.
    } else {
      try requireSwiftOperator(op)
    }
    return .binary(spelling, lhs, rhs, type)
  }

  private func verifiedLessThanSignature(for typeID: String) -> FunctionSignature? {
    let matches = signaturesByID.values.filter { sig in
      guard sig.ownerTypeID == typeID, sig.isStatic, sig.sourceName == "op_lt",
        sig.parameters.count == 2, sig.resultType == .bool, sig.errorType == nil else { return false }
      if case .nominal(let lhsID, _) = sig.parameters[0].type,
         case .nominal(let rhsID, _) = sig.parameters[1].type {
        return lhsID == typeID && rhsID == typeID
      }
      return false
    }
    guard matches.count == 1, let ltSig = matches.first,
      nominals.verifyComparableDefaultWitnesses(for: typeID, ltUSR: ltSig.id) else {
      return nil
    }
    return ltSig
  }

  private func ordinaryBinaryExpression(_ syntax: InfixOperatorExprSyntax, op: TokenSyntax,
    type: VerificationType) throws -> VerificationExpression {
    let spelling = op.text
    if let opBinding = try? session.symbol(at: op.positionAfterSkippingLeadingTrivia.utf8Offset),
      functions.contains(opBinding.usr),
      let sig = signaturesByID[opBinding.usr],
      sig.parameters.count == 2 {
      guard !inSpecification || pureFunctions.contains(sig.id) else {
        throw TranslationError("Only verified pure operators are callable in specifications")
      }
      let lhs = try expression(syntax.leftOperand, expected: sig.parameters[0].type)
      let rhs = try expression(syntax.rightOperand, expected: sig.parameters[1].type)
      if let calleeErr = sig.errorType {
        return try wrapThrowingCall(calleeID: sig.id, sourceName: sig.sourceName,
          arguments: [lhs, rhs], successType: type, declaredError: calleeErr, functionType: nil)
      }
      return .call(sig.id, [lhs, rhs], type)
    }
    if spelling == "+" {
      let elemType: VerificationType?
      switch type {
      case .sequence(let e), .arraySlice(let e): elemType = e
      default: elemType = nil
      }
      if let elemType {
        let lhs = try expression(syntax.leftOperand)
        let rhs = try expression(syntax.rightOperand)
        let lhsOK = lhs.type == .sequence(elemType) || lhs.type == .arraySlice(elemType)
        let rhsOK = rhs.type == .sequence(elemType) || rhs.type == .arraySlice(elemType)
        guard lhsOK && rhsOK else {
          throw TranslationError("Array/ArraySlice concatenation requires matching element types")
        }
        try requireSwiftOperator(op)
        return .builtin(.arrayConcat, [lhs, rhs], type)
      }
    }
    if spelling == "+", type == .data {
      try requireStdlibSymbol(at: op, modules: ["Foundation", "Swift"], description: "Data '+' operator")
      let lhs = try expression(syntax.leftOperand)
      let rhs = try expression(syntax.rightOperand)
      if lhs.type == .data && rhs.type == .data {
        return .builtin(.dataConcat, [lhs, rhs], .data)
      }
      if lhs.type == .data && rhs.type == .sequence(.uint8) {
        return .builtin(.dataConcatSeq, [lhs, rhs], .data)
      }
      if lhs.type == .sequence(.uint8) && rhs.type == .data {
        return .builtin(.dataConcat, [.builtin(.dataFromBytes, [lhs], .data), rhs], .data)
      }
      throw TranslationError("Unsupported Data concatenation operand types")
    }
    if spelling == "+", type == .text {
      let lhs = try expression(syntax.leftOperand, expected: .text)
      let rhs = try expression(syntax.rightOperand, expected: .text)
      try requireSwiftOperator(op)
      try TextProfile(validating: textProfile).require(.textConcat)
      return .builtin(.textConcat, [lhs, rhs], .text)
    }
    if let (rangeOp, elem): (BuiltinOp, VerificationType) = switch (spelling, type) {
      case ("..<", .range(let e)) where e.isIntegerLike: (.rangeMake, e)
      case ("...", .closedRange(let e)) where e.isIntegerLike: (.closedRangeMake, e)
      default: nil
    } {
      let lhs = try expression(syntax.leftOperand, expected: elem)
      let rhs = try expression(syntax.rightOperand, expected: elem)
      try requireSwiftOperator(op)
      return .builtin(rangeOp, [lhs, rhs], type)
    }
    if ["<", "<=", ">", ">="].contains(spelling), type == .bool {
      let lhs = try expression(syntax.leftOperand)
      let rhs = try expression(syntax.rightOperand)
      if lhs.type.isIntegerLike && rhs.type.isIntegerLike {
        try requireSwiftOperator(op)
        return .binary(spelling, lhs, rhs, type)
      }
      if lhs.type == .text && rhs.type == .text {
        try requireSwiftOperator(op)
        let textCmp: [String: BuiltinOp] = ["<": .textLess, "<=": .textLessOrEqual, ">": .textGreater, ">=": .textGreaterOrEqual]
        let builtinOp = textCmp[spelling]!
        try TextProfile(validating: textProfile).require(builtinOp)
        return .builtin(builtinOp, [lhs, rhs], .bool)
      }
      if ["<=", ">", ">="].contains(spelling), lhs.type == rhs.type,
        case .nominal(let typeID, _) = lhs.type,
        let ltSig = verifiedLessThanSignature(for: typeID) {
        try requireSwiftOperator(op)
        guard !inSpecification || pureFunctions.contains(ltSig.id) else {
          throw TranslationError("Only verified pure '<' operators are callable in specifications")
        }
        return try evalInOrder([
          OrderedOperand("cmp_x", lhs, alwaysBind: true),
          OrderedOperand("cmp_y", rhs, alwaysBind: true),
        ], offset: op.positionAfterSkippingLeadingTrivia.utf8Offset) { h in
          let xVar = h[0], yVar = h[1]
          switch spelling {
          case ">": return .call(ltSig.id, [yVar, xVar], .bool)
          case "<=": return .unary("!", .call(ltSig.id, [yVar, xVar], .bool), .bool)
          default: return .unary("!", .call(ltSig.id, [xVar, yVar], .bool), .bool)
          }
        }
      }
      throw TranslationError("No verification model for operator '\(spelling)'")
    }
    if (spelling == "<<" || spelling == ">>"), type.isIntegerLike {
      let lhs = try expression(syntax.leftOperand, expected: type)
      let rhs = try expression(syntax.rightOperand)
      guard rhs.type.isIntegerLike else {
        throw TranslationError("Shift count must be a modeled integer")
      }
      try requireSwiftOperator(op)
      return .binary(spelling, lhs, rhs, type)
    }
    let isBoolOp = spelling == "&&" || spelling == "||"
    let isIntOp = ["+", "-", "*", "/", "%", "&", "|", "^"].contains(spelling)
    let operandType: VerificationType = isBoolOp ? .bool : (isIntOp && type.isIntegerLike ? type : .int)
    let lhs = try expression(syntax.leftOperand, expected: operandType)
    let rhs = try expression(syntax.rightOperand, expected: operandType)
    let accepted = (isIntOp && lhs.type.isIntegerLike && lhs.type == rhs.type && lhs.type == type)
      || (isBoolOp && lhs.type == .bool && rhs.type == .bool && type == .bool)
    guard accepted else { throw TranslationError("No verification model for operator '\(spelling)'") }
    try requireSwiftOperator(op)
    return .binary(spelling, lhs, rhs, type)
  }

  func requireSwiftOperator(_ token: TokenSyntax) throws {
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    // Extensions of Swift types also have s:S USRs; the declaring module
    // distinguishes an application operator from the standard-library one.
    guard binding.moduleName == "Swift",
      binding.usr.hasPrefix("s:S") || binding.usr.hasPrefix("s:s") else {
      throw TranslationError("Operator is not a supported Swift standard-library operation")
    }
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

  func checkGenericEquatableBounds(sig: FunctionSignature, allArgs: [VerificationExpression]) throws {
    guard !sig.equatableGenerics.isEmpty else { return }
    var bindings: [String: VerificationType] = [:]
    func unify(_ formal: VerificationType, _ actual: VerificationType) {
      switch (formal, actual) {
      case (.parameter(let name), _):
        if bindings[name] == nil { bindings[name] = actual }
      case (.sequence(let a), .sequence(let b)),
        (.arraySlice(let a), .arraySlice(let b)),
        (.optional(let a), .optional(let b)),
        (.set(let a), .set(let b)),
        (.range(let a), .range(let b)),
        (.closedRange(let a), .closedRange(let b)):
        unify(a, b)
      case (.dictionary(let ak, let av), .dictionary(let bk, let bv)):
        unify(ak, bk); unify(av, bv)
      case (.result(let asuc, let afail), .result(let bsuc, let bfail)):
        unify(asuc, bsuc); unify(afail, bfail)
      case (.tuple(let xs), .tuple(let ys)) where xs.count == ys.count:
        for (x, y) in zip(xs, ys) { unify(x, y) }
      case (.nominal(let id1, let xs), .nominal(let id2, let ys)) where id1 == id2 && xs.count == ys.count:
        for (x, y) in zip(xs, ys) { unify(x, y) }
      default:
        break
      }
    }
    for (param, arg) in zip(sig.parameters, allArgs) {
      unify(param.type, arg.type)
    }
    for gp in sig.equatableGenerics.sorted() {
      if let concrete = bindings[gp] {
        if sig.hashableGenerics.contains(gp) {
          if !supportsHashability(concrete, nominals: nominals, hashableGenerics: hashableGenerics) {
            throw TranslationError("Generic type argument for Hashable parameter '\(gp)' does not support modeled structural Hashable")
          }
        } else if !supportsEquality(concrete, nominals: nominals, equatableGenerics: equatableGenerics) {
          throw TranslationError("Generic type argument for Equatable parameter '\(gp)' does not support modeled structural equality")
        }
      }
    }
  }
}

private func validateOldOperand(_ expr: VerificationExpression, allowed: Set<String>, bound: Set<String> = []) throws {
  if case .variable(let id, _) = expr {
    guard bound.contains(id) || allowed.contains(id) else {
      throw TranslationError("\\old(...) may only reference self and function parameters, not local or ghost variables")
    }
    return
  }
  try expr.forEachChild { child, binders in
    try validateOldOperand(child, allowed: allowed, bound: binders.isEmpty ? bound : bound.union(binders.map(\.id)))
  }
}
