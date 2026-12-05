import SwiftSyntax

struct LocalFunctionDef {
  let id: String
  let syntax: FunctionDeclSyntax
  let params: [(id: String, type: VerificationType)]
}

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
  var displayPath = "<input>"
  var signaturesByID: [String: FunctionSignature] = [:]
  var selfParam: (id: String, ownerTypeID: String, type: VerificationType)? = nil
  var equatableGenerics: Set<String> = []
  var shorthandClosureParam: (id: String, type: VerificationType)? = nil
  var shorthandClosureParam2: (id: String, type: VerificationType)? = nil
  var permHelperUSR: String? = nil
  var oldHelperUSR: String? = nil
  var indexHelperUSR: String? = nil
  var activeForIndexID: String? = nil
  var allowOld = false
  var initialParameterIDs: Set<String> = []
  var substringIndexOwners: [String: (varID: String, gen: Int)] = [:]
  var varGenerations: [String: Int] = [:]
  var specLengthUSRs: Set<String> = []
  var ghostNames: [String: String] = [:]
  var currentErrorType: VerificationType? = nil
  var implicitCatchError: (id: String, type: VerificationType)? = nil
  var inTryContext = false
  var inTryOptional = false
  var visitedConstants: Set<String> = []
  var iifeTarget: (varID: String, label: String)? = nil
  var initFieldLocals: [String: String] = [:]
  var dataInitTarget: (receiverID: String, isFailable: Bool)? = nil
  var localFunctions: [String: LocalFunctionDef] = [:]
  var activeLocalFunctions: Set<String> = []

  func tupleSlotIndex(of memberName: String, on base: ExprSyntax, count: Int) throws -> Int? {
    if let index = Int(memberName), index >= 0, index < count { return index }
    let start = base.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = base.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length),
      let alias = try? parseSwiftSyntax("typealias __Tuple = \(spelling)").statements.first?.item.as(TypeAliasDeclSyntax.self) else {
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
      if type == .character {
        try TextProfile(validating: textProfile).require("text.chars")
        let decoded = try decodeTextLiteral(value, profile: textProfile)
        guard decoded.unicodeScalars.count == 1 else {
          throw TranslationError("Character literal must be a single ASCII character")
        }
        return .builtin(.charLiteral, [.text(decoded)], .character)
      }
      guard type == .text else { throw TranslationError("String literal does not have Swift.String type") }
      return .text(try decodeTextLiteral(value, profile: textProfile))
    }
    if let value = syntax.as(IntegerLiteralExprSyntax.self) {
      guard type.isIntegerLike,
        let digits = parseIntegerLiteralDigits(value.literal.text) else {
        throw TranslationError("Only decimal, hex, or binary integer literals are supported")
      }
      return type == .int ? .integer(digits) : .typedInteger(digits, type)
    }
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
      // Swift reports a signed literal as one typed constant; its unsigned
      // SwiftSyntax child need not have an independent compiler type fact.
      if prefix.operator.text == "-", (type == .int || type.fixedBounds?.isSigned == true),
        let literal = prefix.expression.as(IntegerLiteralExprSyntax.self) {
        guard let digits = parseIntegerLiteralDigits(literal.literal.text) else {
          throw TranslationError("Only decimal, hex, or binary signed integer literals are supported")
        }
        return .unary("-", type == .int ? .integer(digits) : .typedInteger(digits, type), type)
      }
      let expectedOperand: VerificationType = prefix.operator.text == "!" ? .bool : type
      let operand = try expression(prefix.expression, expected: expectedOperand)
      guard (prefix.operator.text == "!" && operand.type == .bool && type == .bool)
        || (prefix.operator.text == "-" && (operand.type == .int || operand.type.fixedBounds?.isSigned == true) && operand.type == type) else {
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
        guard element == .data || supportsHashability(element, nominals: nominals, equatableGenerics: equatableGenerics) else {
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
        throw TranslationError("\\index is only valid inside 'for ... in ...' sequence loop invariants and assertions")
      }
      return .variable(activeForIndexID, .int)
    }
    if variables[binding.usr] == type {
      return .variable(aliases[binding.usr] ?? binding.usr, type)
    }
    if let selfParam {
      let selfExpr = VerificationExpression.variable(selfParam.id, selfParam.type)
      if case .nominal(let ownerID, let ownerArgs) = selfParam.type,
        nominals.catalog.types[ownerID]?.kind == .structure,
        let constructors = try? nominals.substitutedConstructors(for: ownerID, arguments: ownerArgs),
        let field = constructors[0].fields.first(where: { $0.id == binding.usr }) {
        if let localID = initFieldLocals[field.id] {
          return .variable(localID, field.type)
        }
        return .project(selfExpr, field.id, field.type)
      }
      if selfParam.type == .data {
        if name.baseName.text == "count", type == .int { return .builtin(.dataCount, [selfExpr], .int) }
        if name.baseName.text == "isEmpty", type == .bool { return .builtin(.dataIsEmpty, [selfExpr], .bool) }
        if name.baseName.text == "startIndex", type == .int { return .builtin(.dataStartIndex, [selfExpr], .int) }
        if name.baseName.text == "endIndex", type == .int { return .builtin(.dataEndIndex, [selfExpr], .int) }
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
      let offset = call.positionAfterSkippingLeadingTrivia.utf8Offset
      let xParam = VerificationParameter(id: "cmp_x#\(offset)", type: type)
      let yParam = VerificationParameter(id: "cmp_y#\(offset)", type: type)
      let xVar = VerificationExpression.variable(xParam.id, type)
      let yVar = VerificationExpression.variable(yParam.id, type)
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
      return .letIn(xParam, lhs, .letIn(yParam, rhs, .conditional(cmp, yVar, xVar, type)))
    }
    guard functions.contains(binding.usr) else {
      throw TranslationError("Call target must be a selected verified function: \(callee.baseName.text)")
    }
    guard !inSpecification || pureFunctions.contains(binding.usr) else {
      throw TranslationError("Only verified pure functions are callable in specifications")
    }
    if let sig = signaturesByID[binding.usr], sig.isMutating {
      throw TranslationError("Mutating method calls must appear as statements or direct bindings")
    }
    // SourceKit's specialized callee type includes implicit optional argument
    // conversions that are not represented by SwiftSyntax expression nodes.
    let arguments: [VerificationExpression]
    let signature = try? compilerFunctionType(callee)
    if let sig = signaturesByID[binding.usr], let externSpecs = sig.externParamSpecs {
      arguments = try externCallArguments(call, specs: externSpecs)
    } else {
      guard let signature else { throw TranslationError("Missing compiler-specialized call parameter types") }
      guard signature.parameters.count == call.arguments.count else { throw TranslationError("Call argument count differs from compiler signature") }
      arguments = try zip(call.arguments, signature.parameters).map { argument, parameter in
        try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
          generics: generics, nominals: nominals))
      }
    }
    let allArgs: [VerificationExpression]
    if let sig = signaturesByID[binding.usr], !sig.isStatic, !sig.isInitializer, sig.receiverID != nil, let selfParam {
      let selfExpr = VerificationExpression.variable(selfParam.id, selfParam.type)
      allArgs = [selfExpr] + arguments
    } else {
      allArgs = arguments
    }
    if let sig = signaturesByID[binding.usr] {
      try checkGenericEquatableBounds(sig: sig, allArgs: allArgs)
    }
    if let sig = signaturesByID[binding.usr], let calleeErr = sig.errorType {
      return try wrapThrowingCall(calleeID: binding.usr, sourceName: sig.sourceName,
        arguments: allArgs, successType: type, declaredError: calleeErr, functionType: signature)
    }
    return .call(binding.usr, allArgs, type)
  }

  private func translateMemberAccess(_ member: MemberAccessExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    if type.isIntegerLike, let boundExpr = try integerStaticBound(member, type: type) {
      return boundExpr
    }
    if member.base == nil {
      if let binding = try? session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset) {
        if let sig = signaturesByID[binding.usr], sig.isComputedProperty, sig.isStatic {
          guard !inSpecification || pureFunctions.contains(sig.id) else {
            throw TranslationError("Only verified pure properties are callable in specifications")
          }
          return .call(sig.id, [], type)
        }
        if let constant = try staticLetConstant(binding: binding, expected: type) {
          return constant
        }
      }
    }
    guard let base = member.base else { return nil }
    if isStaticTypeQualifier(base) {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let sig = signaturesByID[binding.usr], sig.isComputedProperty, sig.isStatic {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, [], type)
      }
      if let constant = try staticLetConstant(binding: binding, expected: type) {
        return constant
      }
    }
    let value = try memberReceiver(base)
    if case .range(let elem) = value.type {
      let propName = member.declName.baseName.text
      if propName == "lowerBound", type == elem { return .builtin(.rangeLowerBound, [value], elem) }
      if propName == "upperBound", type == elem { return .builtin(.rangeUpperBound, [value], elem) }
      if propName == "isEmpty", type == .bool { return .builtin(.rangeIsEmpty, [value], .bool) }
    }
    if case .closedRange(let elem) = value.type {
      let propName = member.declName.baseName.text
      if propName == "lowerBound", type == elem { return .builtin(.rangeLowerBound, [value], elem) }
      if propName == "upperBound", type == elem { return .builtin(.rangeUpperBound, [value], elem) }
      if propName == "isEmpty", type == .bool {
        let crID = "#cr_empty:\(member.positionAfterSkippingLeadingTrivia.utf8Offset)"
        return .letIn(VerificationParameter(id: crID, type: value.type), value, .boolean(false))
      }
    }
    if case .tuple(let elementTypes) = value.type,
      let index = try tupleSlotIndex(of: member.declName.baseName.text, on: base, count: elementTypes.count) {
      return .project(value, "tuple#\(index)", elementTypes[index])
    }
    if case .nominal(let typeID, let typeArgs) = value.type {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      let constructors = try nominals.substitutedConstructors(for: typeID, arguments: typeArgs)
      if nominals.catalog.types[typeID]?.kind == .structure,
        let field = constructors[0].fields.first(where: { $0.id == binding.usr }) {
        return .project(value, field.id, field.type)
      }
      if let sig = signaturesByID[binding.usr], sig.isComputedProperty, !sig.isStatic {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, [value], type)
      }
      if member.declName.baseName.text == "rawValue",
        nominals.catalog.members[binding.usr] == nil,
        let rawExpr = try enumRawValueAccess(receiver: value, typeID: typeID, expectedType: type) {
        return rawExpr
      }
      throw TranslationError("Record access requires a compiler-bound stored field; computed properties must be annotated //@ verify")
    }
    let propName = member.declName.baseName.text
    if case .sequence = value.type {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if propName == "count" {
        guard binding.moduleName == "Swift", binding.usr.hasPrefix("s:Sa") else {
          throw TranslationError("count is not Swift.Array.count")
        }
        return .count(value)
      }
      if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
        return .count(value)
      }
      if propName == "isEmpty" {
        guard binding.moduleName == "Swift" else { throw TranslationError("isEmpty is not Swift.Array.isEmpty") }
        return .builtin(.collectionIsEmpty, [value], .bool)
      }
      if propName == "first" {
        guard binding.moduleName == "Swift" else { throw TranslationError("first is not Swift.Array.first") }
        return .builtin(.arrayFirst, [value], type)
      }
      if propName == "last" {
        guard binding.moduleName == "Swift" else { throw TranslationError("last is not Swift.Array.last") }
        return .builtin(.arrayLast, [value], type)
      }
    }
    if case .arraySlice = value.type {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.ArraySlice property") }
      if propName == "count" { return .count(value) }
      if propName == "isEmpty" { return .builtin(.collectionIsEmpty, [value], .bool) }
    }
    if case .set = value.type {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
        return .builtin(.collectionCount, [value], .int)
      }
      guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.Set property") }
      if propName == "count" { return .builtin(.collectionCount, [value], .int) }
      if propName == "isEmpty" { return .builtin(.collectionIsEmpty, [value], .bool) }
    }
    if case .dictionary = value.type {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
        return .builtin(.collectionCount, [value], .int)
      }
      guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.Dictionary property") }
      if propName == "count" { return .builtin(.collectionCount, [value], .int) }
      if propName == "isEmpty" { return .builtin(.collectionIsEmpty, [value], .bool) }
    }
    if value.type == .uuid {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let sig = signaturesByID[binding.usr], sig.isComputedProperty, !sig.isStatic {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, [value], type)
      }
    }
    if case .opaque = value.type {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let sig = signaturesByID[binding.usr], sig.isComputedProperty, !sig.isStatic {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, [value], type)
      }
    }
    if value.type == .data {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let sig = signaturesByID[binding.usr], sig.isComputedProperty, !sig.isStatic {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, [value], type)
      }
      if propName == "count" { return .builtin(.dataCount, [value], .int) }
      if propName == "isEmpty" { return .builtin(.dataIsEmpty, [value], .bool) }
      if propName == "startIndex" { return .builtin(.dataStartIndex, [value], .int) }
      if propName == "endIndex" { return .builtin(.dataEndIndex, [value], .int) }
    }
    if value.type == .text {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let sig = signaturesByID[binding.usr], sig.isComputedProperty, !sig.isStatic {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, [value], type)
      }
      if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
        try TextProfile(validating: textProfile).require(.textCount)
        return .builtin(.textCount, [value], .int)
      }
      guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.String property") }
      if propName == "count" {
        try TextProfile(validating: textProfile).require(.textCount)
        return .builtin(.textCount, [value], .int)
      }
      if propName == "isEmpty" {
        try TextProfile(validating: textProfile).require(.textIsEmpty)
        return .builtin(.textIsEmpty, [value], .bool)
      }
      if propName == "first", type == .optional(.character) {
        try TextProfile(validating: textProfile).require(.textFirst)
        return .builtin(.textFirst, [value], .optional(.character))
      }
      if propName == "startIndex", type == .textIndex {
        try TextProfile(validating: textProfile).require(.textStartIndex)
        return .builtin(.textStartIndex, [value], .textIndex)
      }
      if propName == "endIndex", type == .textIndex {
        try TextProfile(validating: textProfile).require(.textEndIndex)
        return .builtin(.textEndIndex, [value], .textIndex)
      }
    }
    return nil
  }

  private func translateSubscript(_ subscriptCall: SubscriptCallExprSyntax,
    argument: LabeledExprSyntax, type: VerificationType) throws -> VerificationExpression {
    let base = try memberReceiver(subscriptCall.calledExpression)
    if case .dictionary(let keyType, let valType) = base.type {
      guard keyType == .data || supportsHashability(keyType, nominals: nominals, equatableGenerics: equatableGenerics) else {
        throw TranslationError("Dictionary lookup requires a Hashable key type")
      }
      let key = try expression(argument.expression, expected: keyType)
      return .builtin(.dictionaryLookup, [base, key], .optional(valType))
    }
    if base.type == .text {
      if type == .text {
        if argument.expression.trimmedDescription == "..." {
          try TextProfile(validating: textProfile).require(.textCount)
          return base
        }
        if let rangeExpr = argument.expression.as(InfixOperatorExprSyntax.self),
          let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
          rangeOp == "..<" {
          try validateTextIndexUse(receiver: subscriptCall.calledExpression, indexExpr: rangeExpr.leftOperand, operation: "String.Index slicing")
          try validateTextIndexUse(receiver: subscriptCall.calledExpression, indexExpr: rangeExpr.rightOperand, operation: "String.Index slicing")
          try TextProfile(validating: textProfile).require(.textSliceRange)
          let lo = try expression(rangeExpr.leftOperand, expected: .textIndex)
          let hi = try expression(rangeExpr.rightOperand, expected: .textIndex)
          return .builtin(.textSliceRange, [base, lo, hi], .text)
        }
        if let prefix = argument.expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "..<" {
          try validateTextIndexUse(receiver: subscriptCall.calledExpression, indexExpr: prefix.expression, operation: "String.Index slicing")
          try TextProfile(validating: textProfile).require(.textSlicePrefix)
          let hi = try expression(prefix.expression, expected: .textIndex)
          return .builtin(.textSlicePrefix, [base, hi], .text)
        }
        if let postfix = argument.expression.as(PostfixOperatorExprSyntax.self), postfix.operator.text == "..." {
          try validateTextIndexUse(receiver: subscriptCall.calledExpression, indexExpr: postfix.expression, operation: "String.Index slicing")
          try TextProfile(validating: textProfile).require(.textSliceSuffix)
          let lo = try expression(postfix.expression, expected: .textIndex)
          return .builtin(.textSliceSuffix, [base, lo], .text)
        }
      }
      if type == .character {
        try validateTextIndexUse(receiver: subscriptCall.calledExpression, indexExpr: argument.expression, operation: "String.Index subscripting")
        try TextProfile(validating: textProfile).require(.textCharAtIndex)
        let idx = try expression(argument.expression, expected: .textIndex)
        return .builtin(.textCharAtIndex, [base, idx], .character)
      }
    }
    if base.type == .data {
      if type == .data {
        if let rangeExpr = argument.expression.as(InfixOperatorExprSyntax.self),
          let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
          rangeOp == "..<" || rangeOp == "..." {
          let lo = try expression(rangeExpr.leftOperand, expected: .int)
          let hiRaw = try expression(rangeExpr.rightOperand, expected: .int)
          if rangeOp == "..." {
            let rID = "#data-crange:\(argument.expression.positionAfterSkippingLeadingTrivia.utf8Offset)"
            let rParam = VerificationParameter(id: rID, type: .closedRange(.int))
            let rVar = VerificationExpression.variable(rID, .closedRange(.int))
            let cr = VerificationExpression.builtin(.closedRangeMake, [lo, hiRaw], .closedRange(.int))
            let loBound = VerificationExpression.builtin(.rangeLowerBound, [rVar], .int)
            let hiBound = VerificationExpression.binary("+", .builtin(.rangeUpperBound, [rVar], .int), .integer("1"), .int)
            return .letIn(rParam, cr, .builtin(.dataSlice, [base, loBound, hiBound], .data))
          }
          return .builtin(.dataSlice, [base, lo, hiRaw], .data)
        }
        if let postfix = argument.expression.as(PostfixOperatorExprSyntax.self), postfix.operator.text == "..." {
          let lo = try expression(postfix.expression, expected: .int)
          return .builtin(.dataSliceFrom, [base, lo], .data)
        }
        if let prefix = argument.expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "..<" {
          let hi = try expression(prefix.expression, expected: .int)
          return .builtin(.dataSliceTo, [base, hi], .data)
        }
        let rangeVal = try expression(argument.expression)
        let rID = "#data-range:\(argument.expression.positionAfterSkippingLeadingTrivia.utf8Offset)"
        if case .range(.int) = rangeVal.type {
          let rParam = VerificationParameter(id: rID, type: .range(.int))
          let rVar = VerificationExpression.variable(rID, .range(.int))
          return .letIn(rParam, rangeVal,
            .builtin(.dataSlice, [base, .builtin(.rangeLowerBound, [rVar], .int), .builtin(.rangeUpperBound, [rVar], .int)], .data))
        }
        if case .closedRange(.int) = rangeVal.type {
          let rParam = VerificationParameter(id: rID, type: .closedRange(.int))
          let rVar = VerificationExpression.variable(rID, .closedRange(.int))
          let lo = VerificationExpression.builtin(.rangeLowerBound, [rVar], .int)
          let hi = VerificationExpression.binary("+", .builtin(.rangeUpperBound, [rVar], .int), .integer("1"), .int)
          return .letIn(rParam, rangeVal, .builtin(.dataSlice, [base, lo, hi], .data))
        }
      }
      let index = try expression(argument.expression, expected: .int)
      guard type == .uint8 else { throw TranslationError("Data integer subscript must return UInt8") }
      return .builtin(.dataIndex, [base, index], .uint8)
    }
    if case .sequence(let element) = base.type, case .arraySlice(let sliceElem) = type, sliceElem == element {
      if let rangeExpr = argument.expression.as(InfixOperatorExprSyntax.self),
        let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
        rangeOp == "..<" || rangeOp == "..." {
        let lo = try expression(rangeExpr.leftOperand, expected: .int)
        let hiRaw = try expression(rangeExpr.rightOperand, expected: .int)
        if rangeOp == "..." {
          let rID = "#arr-crange:\(argument.expression.positionAfterSkippingLeadingTrivia.utf8Offset)"
          let rParam = VerificationParameter(id: rID, type: .closedRange(.int))
          let rVar = VerificationExpression.variable(rID, .closedRange(.int))
          let cr = VerificationExpression.builtin(.closedRangeMake, [lo, hiRaw], .closedRange(.int))
          let loBound = VerificationExpression.builtin(.rangeLowerBound, [rVar], .int)
          let hiBound = VerificationExpression.binary("+", .builtin(.rangeUpperBound, [rVar], .int), .integer("1"), .int)
          return .letIn(rParam, cr, .slice(base, loBound, hiBound, type))
        }
        return .slice(base, lo, hiRaw, type)
      }
      if let postfix = argument.expression.as(PostfixOperatorExprSyntax.self), postfix.operator.text == "..." {
        let lo = try expression(postfix.expression, expected: .int)
        return .slice(base, lo, nil, type)
      }
      if let prefix = argument.expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "..<" {
        let hi = try expression(prefix.expression, expected: .int)
        return .slice(base, nil, hi, type)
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
    guard keyType == .data || supportsHashability(keyType, nominals: nominals, equatableGenerics: equatableGenerics) else {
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

  private func staticLetConstant(binding: CompilerSymbol, expected: VerificationType) throws -> VerificationExpression? {
    guard let memberDecl = nominals.catalog.members[binding.usr], memberDecl.isStatic,
      let varDecl = memberDecl.syntax.as(VariableDeclSyntax.self),
      varDecl.bindingSpecifier.tokenKind == .keyword(.let),
      !visitedConstants.contains(binding.usr) else { return nil }
    guard let patBinding = varDecl.bindings.first(where: {
      $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.text == binding.name && $0.accessorBlock == nil
    }), let initExpr = patBinding.initializer?.value else { return nil }
    var constTranslator = ExpressionTranslator(session: memberDecl.session, generics: [],
      functions: functions, variables: [:], nominals: nominals)
    constTranslator.textProfile = textProfile
    constTranslator.displayPath = displayPath
    constTranslator.signaturesByID = signaturesByID
    constTranslator.pureFunctions = pureFunctions
    constTranslator.equatableGenerics = equatableGenerics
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

  func compilerFunctionType(_ syntax: some SyntaxProtocol) throws -> FunctionTypeSyntax {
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
    guard let member = (call?.calledExpression ?? syntax).as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier != nil else { return nil }
    guard let binding = try? session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
      binding.kind.hasSuffix(".enumelement") else { return nil }
    if let operation = optionalCase(binding) {
      let type = try compilerType(syntax)
      guard case .optional(let wrapped) = type else { throw TranslationError("Optional case lacks its compiler type") }
      // A computed metatype receiver must not lose its evaluation.
      if let base = member.base {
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
      if let base = member.base {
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
    guard let constructor = try nominals.enumCase(at: member, typeID: typeID, arguments: typeArgs, session: session) else {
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
      let sig = signaturesByID[ctorSym.usr], !sig.isFailableInit {
      guard !inSpecification || pureFunctions.contains(sig.id) else {
        throw TranslationError("Only verified pure initializers are callable in specifications")
      }
      let fnType = try compilerFunctionType(call.calledExpression)
      guard fnType.parameters.count == call.arguments.count else {
        throw TranslationError("Initializer argument count differs from compiler signature")
      }
      let args = try zip(call.arguments, fnType.parameters).map { argument, parameter in
        try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
          generics: generics, nominals: nominals))
      }
      return .call(sig.id, args, .nominal(typeID, typeArguments))
    }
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

  private func enumRawValues(for typeID: String) throws -> (rawType: VerificationType, pairs: [(caseID: String, expr: VerificationExpression)])? {
    guard let shape = try? nominals.catalog.shape(for: typeID),
      shape.declaration.kind == .enumeration,
      let rawSyntax = shape.rawType,
      shape.cases.allSatisfy({ $0.payloads.isEmpty }) else { return nil }
    let rawName = rawSyntax.trimmedDescription
    let rawType: VerificationType
    switch rawName {
    case "Int", "Swift.Int": rawType = .int
    case "UInt8", "Swift.UInt8": rawType = .uint8
    case "UInt16", "Swift.UInt16": rawType = .fixedInt(.uint16)
    case "UInt32", "Swift.UInt32": rawType = .fixedInt(.uint32)
    case "UInt64", "Swift.UInt64": rawType = .fixedInt(.uint64)
    case "Int32", "Swift.Int32": rawType = .fixedInt(.int32)
    case "Int64", "Swift.Int64": rawType = .fixedInt(.int64)
    case "UInt", "Swift.UInt": rawType = .fixedInt(.uint)
    case "String", "Swift.String": rawType = .text
    default: return nil
    }
    var pairs: [(String, VerificationExpression)] = []
    if rawType == .text {
      let profile = try TextProfile(validating: textProfile)
      for c in shape.cases {
        let value: String
        if let rawExpr = c.rawValue {
          guard let lit = rawExpr.as(StringLiteralExprSyntax.self) else {
            throw TranslationError("String raw-value enum cases require string literals")
          }
          value = try decodeTextLiteral(lit, profile: textProfile)
        } else {
          try profile.validate(c.name)
          value = profile.normalizeLiteral(c.name)
        }
        pairs.append((c.id, .text(value)))
      }
      return (rawType, pairs)
    }
    var nextUnsigned: UInt64 = 0
    var nextSigned: Int64 = 0
    let isUnsigned = rawType == .uint8 || rawType.fixedBounds?.isSigned == false
    for c in shape.cases {
      if isUnsigned {
        let value: UInt64
        if let rawExpr = c.rawValue {
          guard let lit = rawExpr.as(IntegerLiteralExprSyntax.self),
            let parsed = UInt64(parseIntegerLiteralDigits(lit.literal.text) ?? "") else {
            throw TranslationError("Unsigned raw-value enum cases require integer literals")
          }
          value = parsed
        } else {
          value = nextUnsigned
        }
        nextUnsigned = value &+ 1
        pairs.append((c.id, .typedInteger(String(value), rawType)))
      } else {
        let value: Int64
        if let rawExpr = c.rawValue {
          if let prefix = rawExpr.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "-",
            let lit = prefix.expression.as(IntegerLiteralExprSyntax.self),
            let digits = parseIntegerLiteralDigits(lit.literal.text),
            let parsed = Int64("-\(digits)") {
            value = parsed
          } else if let lit = rawExpr.as(IntegerLiteralExprSyntax.self),
            let digits = parseIntegerLiteralDigits(lit.literal.text),
            let parsed = Int64(digits) {
            value = parsed
          } else {
            throw TranslationError("Integer raw-value enum cases require integer literals")
          }
        } else {
          value = nextSigned
        }
        nextSigned = value &+ 1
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
      let enumType = VerificationType.nominal(typeID, [])
      let optEnumType = VerificationType.optional(enumType)
      let rawArg = try expression(arg.expression, expected: rawType)
      if rawType == .text { try TextProfile(validating: textProfile).require("text.equal") }
      let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
      let tmpID = "#raw_init:\(off)"
      let tmpRef = VerificationExpression.variable(tmpID, rawType)
      var chain = VerificationExpression.builtin(.optionalNone, [], optEnumType)
      for (caseID, rawExpr) in pairs.reversed() {
        let eq = rawType == .text
          ? VerificationExpression.builtin(.textEqual, [tmpRef, rawExpr], .bool)
          : VerificationExpression.binary("==", tmpRef, rawExpr, .bool)
        let someCase = VerificationExpression.builtin(.optionalSome, [.construct(caseID, [], enumType)], optEnumType)
        chain = .conditional(eq, someCase, chain, optEnumType)
      }
      return .optionalMatch(VerificationOptionalMatch(
        input: .builtin(.optionalSome, [rawArg], .optional(rawType)),
        binding: VerificationParameter(id: tmpID, type: rawType),
        present: chain,
        absent: .builtin(.optionalNone, [], optEnumType)))
    }
    guard let ctorSym = ([binding] + binding.secondarySymbols).first(where: { signaturesByID[$0.usr]?.isInitializer == true }),
      let sig = signaturesByID[ctorSym.usr], sig.isFailableInit, sig.ownerTypeID == typeID else { return nil }
    guard !inSpecification || pureFunctions.contains(sig.id) else {
      throw TranslationError("Only verified pure initializers are callable in specifications")
    }
    let fnType = try compilerFunctionType(call.calledExpression)
    guard fnType.parameters.count == call.arguments.count else {
      throw TranslationError("Initializer argument count differs from compiler signature")
    }
    let args = try zip(call.arguments, fnType.parameters).map { argument, parameter in
      try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
        generics: generics, nominals: nominals))
    }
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
      try TextProfile(validating: textProfile).require("text.equal")
      let equal = VerificationExpression.builtin(.textEqual, [lhs, rhs], .bool)
      return spelling == "==" ? equal : .unary("!", equal, .bool)
    }
    if lhs.type == .textIndex, rhs.type == .textIndex, type == .bool {
      let lOwner = textIndexOwner(syntax.leftOperand)
      let rOwner = textIndexOwner(syntax.rightOperand)
      if lOwner != nil || rOwner != nil {
        guard let lo = lOwner, let ro = rOwner, lo.gen >= 0, lo == ro else {
          throw TranslationError("Comparing String.Index across distinct Substring/String values is unsupported")
        }
      }
    }
    let resultFailureOnlyEq: Bool
    if case .result(_, let failure) = lhs.type, rhs.type == lhs.type,
      ({ if case .builtin(.resultFailure, _, _) = lhs { return true }
         if case .builtin(.resultFailure, _, _) = rhs { return true }
         return false }()),
      supportsEquality(failure, nominals: nominals, equatableGenerics: equatableGenerics) {
      resultFailureOnlyEq = true
    } else {
      resultFailureOnlyEq = false
    }
    guard lhs.type == rhs.type,
      (resultFailureOnlyEq || supportsEquality(lhs.type, nominals: nominals, equatableGenerics: equatableGenerics)),
      type == .bool else {
      if lhs.type == rhs.type, case .nominal(let typeID, _) = lhs.type,
        let shape = try? nominals.catalog.shape(for: typeID),
        let reason = shape.equalityReason {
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
    return matches.count == 1 ? matches.first : nil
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
      try TextProfile(validating: textProfile).require("text.concat")
      return .builtin(.textConcat, [lhs, rhs], .text)
    }
    if spelling == "..<", case .range(let elem) = type, elem.isIntegerLike {
      let lhs = try expression(syntax.leftOperand, expected: elem)
      let rhs = try expression(syntax.rightOperand, expected: elem)
      try requireSwiftOperator(op)
      return .builtin(.rangeMake, [lhs, rhs], type)
    }
    if spelling == "...", case .closedRange(let elem) = type, elem.isIntegerLike {
      let lhs = try expression(syntax.leftOperand, expected: elem)
      let rhs = try expression(syntax.rightOperand, expected: elem)
      try requireSwiftOperator(op)
      return .builtin(.closedRangeMake, [lhs, rhs], type)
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
        let builtinOp: BuiltinOp
        switch spelling {
        case "<": builtinOp = .textLess
        case "<=": builtinOp = .textLessOrEqual
        case ">": builtinOp = .textGreater
        default: builtinOp = .textGreaterOrEqual
        }
        try TextProfile(validating: textProfile).require("text.compare")
        return .builtin(builtinOp, [lhs, rhs], .bool)
      }
      if ["<=", ">", ">="].contains(spelling), lhs.type == rhs.type,
        case .nominal(let typeID, _) = lhs.type,
        let ltSig = verifiedLessThanSignature(for: typeID) {
        try requireSwiftOperator(op)
        guard !inSpecification || pureFunctions.contains(ltSig.id) else {
          throw TranslationError("Only verified pure '<' operators are callable in specifications")
        }
        let offset = op.positionAfterSkippingLeadingTrivia.utf8Offset
        let xParam = VerificationParameter(id: "cmp_x#\(offset)", type: lhs.type)
        let yParam = VerificationParameter(id: "cmp_y#\(offset)", type: rhs.type)
        let xVar = VerificationExpression.variable(xParam.id, lhs.type)
        let yVar = VerificationExpression.variable(yParam.id, rhs.type)
        let body: VerificationExpression
        switch spelling {
        case ">": body = .call(ltSig.id, [yVar, xVar], .bool)
        case "<=": body = .unary("!", .call(ltSig.id, [yVar, xVar], .bool), .bool)
        default: body = .unary("!", .call(ltSig.id, [xVar, yVar], .bool), .bool)
        }
        return .letIn(xParam, lhs, .letIn(yParam, rhs, body))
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
    let operandType: VerificationType
    if ["&&", "||"].contains(spelling) {
      operandType = .bool
    } else if ["+", "-", "*", "/", "%", "&", "|", "^"].contains(spelling) {
      operandType = type.isIntegerLike ? type : .int
    } else {
      operandType = .int
    }
    let lhs = try expression(syntax.leftOperand, expected: operandType)
    let rhs = try expression(syntax.rightOperand, expected: operandType)
    let accepted: Bool
    switch spelling {
    case "+", "-", "*", "/", "%", "&", "|", "^":
      accepted = lhs.type.isIntegerLike && lhs.type == rhs.type && lhs.type == type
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
  func isSubstringExpr(_ expr: ExprSyntax) -> Bool {
    let start = expr.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = expr.trimmedLength.utf8Length
    let raw = session.type(at: start, length: length)
      ?? (expr.as(DeclReferenceExprSyntax.self).flatMap { try? session.symbol(at: $0.baseName.positionAfterSkippingLeadingTrivia.utf8Offset).type })
    guard let raw else { return false }
    return raw != "Swift.String" && raw != "String"
  }

  func substringVarOwner(_ expr: ExprSyntax) -> (varID: String, gen: Int)? {
    guard let ref = expr.as(DeclReferenceExprSyntax.self),
      let sym = try? session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset) else {
      return nil
    }
    return (sym.usr, varGenerations[sym.usr] ?? 0)
  }

  func textIndexOwner(_ expr: ExprSyntax) -> (varID: String, gen: Int)? {
    if let ref = expr.as(DeclReferenceExprSyntax.self),
      let sym = try? session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset) {
      return substringIndexOwners[sym.usr]
    }
    if let member = expr.as(MemberAccessExprSyntax.self),
      let base = member.base,
      ["startIndex", "endIndex"].contains(member.declName.baseName.text) {
      if isSubstringExpr(base) {
        return substringVarOwner(base) ?? ("#anon_sub:\(base.positionAfterSkippingLeadingTrivia.utf8Offset)", -1)
      }
      return nil
    }
    if let call = expr.as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base,
      member.declName.baseName.text == "index" {
      if isSubstringExpr(base) {
        return substringVarOwner(base) ?? ("#anon_sub:\(base.positionAfterSkippingLeadingTrivia.utf8Offset)", -1)
      }
      return nil
    }
    return nil
  }

  func validateTextIndexUse(receiver: ExprSyntax, indexExpr: ExprSyntax, operation: String) throws {
    let recIsSub = isSubstringExpr(receiver)
    let idxOwner = textIndexOwner(indexExpr)
    if recIsSub {
      guard let recOwner = substringVarOwner(receiver), let idxOwner, idxOwner.gen >= 0, idxOwner == recOwner else {
        throw TranslationError("\(operation) on Substring requires a String.Index derived from the same unmodified Substring variable")
      }
    } else if idxOwner != nil {
      throw TranslationError("\(operation) cannot apply a Substring's String.Index to a String")
    }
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
      if let concrete = bindings[gp],
        !supportsEquality(concrete, nominals: nominals, equatableGenerics: equatableGenerics) {
        throw TranslationError("Generic type argument for Equatable/Hashable parameter '\(gp)' does not support modeled structural equality")
      }
    }
  }
}

private func validateOldOperand(_ expr: VerificationExpression, allowed: Set<String>, bound: Set<String> = []) throws {
  switch expr {
  case .variable(let id, _):
    guard bound.contains(id) || allowed.contains(id) else {
      throw TranslationError("\\old(...) may only reference self and function parameters, not local or ghost variables")
    }
  case .integer, .typedInteger, .text, .boolean:
    break
  case .unary(_, let op, _), .count(let op), .project(let op, _, _),
    .tryPropagate(let op, _, _), .tryOptional(let op, _, _):
    try validateOldOperand(op, allowed: allowed, bound: bound)
  case .binary(_, let l, let r, _), .index(let l, let r, _):
    try validateOldOperand(l, allowed: allowed, bound: bound)
    try validateOldOperand(r, allowed: allowed, bound: bound)
  case .call(_, let args, _), .array(let args, _), .construct(_, let args, _, _), .builtin(_, let args, _):
    for arg in args { try validateOldOperand(arg, allowed: allowed, bound: bound) }
  case .conditional(let c, let y, let n, _):
    try validateOldOperand(c, allowed: allowed, bound: bound)
    try validateOldOperand(y, allowed: allowed, bound: bound)
    try validateOldOperand(n, allowed: allowed, bound: bound)
  case .letIn(let param, let value, let body):
    try validateOldOperand(value, allowed: allowed, bound: bound)
    try validateOldOperand(body, allowed: allowed, bound: bound.union([param.id]))
  case .optionalMatch(let m):
    try validateOldOperand(m.input, allowed: allowed, bound: bound)
    try validateOldOperand(m.present, allowed: allowed, bound: bound.union(m.binding.map { [$0.id] } ?? []))
    try validateOldOperand(m.absent, allowed: allowed, bound: bound)
  case .matched(let m, _):
    try validateOldOperand(m.input, allowed: allowed, bound: bound)
    for arm in m.cases {
      let armBound = bound.union(arm.bindings.compactMap { $0?.id })
      try validateOldOperand(arm.body, allowed: allowed, bound: armBound)
    }
  case .quantified(_, let params, let body):
    try validateOldOperand(body, allowed: allowed, bound: bound.union(params.map(\.id)))
  case .slice(let seq, let lo, let hi, _):
    try validateOldOperand(seq, allowed: allowed, bound: bound)
    if let lo { try validateOldOperand(lo, allowed: allowed, bound: bound) }
    if let hi { try validateOldOperand(hi, allowed: allowed, bound: bound) }
  case .collectionClosure(_, let seq, let param, let body, _):
    try validateOldOperand(seq, allowed: allowed, bound: bound)
    try validateOldOperand(body, allowed: allowed, bound: bound.union([param.id]))
  case .dictionaryMerge(let lhs, let rhs, let p1, let p2, let body, _),
    .zipMap(let lhs, let rhs, let p1, let p2, let body, _):
    try validateOldOperand(lhs, allowed: allowed, bound: bound)
    try validateOldOperand(rhs, allowed: allowed, bound: bound)
    try validateOldOperand(body, allowed: allowed, bound: bound.union([p1.id, p2.id]))
  }
}
