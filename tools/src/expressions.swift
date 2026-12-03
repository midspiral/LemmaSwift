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
      return .builtin("optional.value", [value], wrapped)
    }
    if syntax.is(NilLiteralExprSyntax.self), case .optional = type {
      return .builtin("optional.none", [], type)
    }
    if let value = syntax.as(StringLiteralExprSyntax.self) {
      if type == .character {
        try TextProfile(validating: textProfile).require("text.chars")
        let decoded = try decodeTextLiteral(value, profile: textProfile)
        guard decoded.unicodeScalars.count == 1 else {
          throw TranslationError("Character literal must be a single ASCII character")
        }
        return .builtin("char.literal", [.text(decoded)], .character)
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
          if name.baseName.text == "count", type == .int { return .builtin("data.count", [selfExpr], .int) }
          if name.baseName.text == "isEmpty", type == .bool { return .builtin("data.isEmpty", [selfExpr], .bool) }
          if name.baseName.text == "startIndex", type == .int { return .builtin("data.startIndex", [selfExpr], .int) }
          if name.baseName.text == "endIndex", type == .int { return .builtin("data.endIndex", [selfExpr], .int) }
        }
        if case .nominal(let ownerID, _) = selfParam.type, name.baseName.text == "rawValue",
          let rawExpr = try enumRawValueAccess(receiver: selfExpr, typeID: ownerID, expectedType: type) {
          return rawExpr
        }
        if let sig = signaturesByID[binding.usr], sig.isComputedProperty, sig.ownerTypeID == selfParam.ownerTypeID {
          guard !inSpecification || pureFunctions.contains(sig.id) else {
            throw TranslationError("Only verified pure properties are callable in specifications")
          }
          return .call(sig.id, sig.isStatic ? [] : [selfExpr], type)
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
    if let tuple = syntax.as(TupleExprSyntax.self) {
      if tuple.elements.isEmpty, type == .void {
        return .builtin("void.unit", [], .void)
      }
      if tuple.elements.count == 1, let element = tuple.elements.first, element.label == nil {
        return try expression(element.expression)
      }
      if case .tuple(let elementTypes) = type, tuple.elements.count == elementTypes.count {
        let elements = try zip(tuple.elements, elementTypes).map { try expression($0.expression, expected: $1) }
        return .builtin("tuple.make", elements, type)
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
        return .builtin("seq.perm", [lhs, rhs], .bool)
      }
      if binding.usr == oldHelperUSR, inSpecification {
        guard allowOld else {
          throw TranslationError("\\old(...) is only supported in ensures clauses and body specifications of mutating methods")
        }
        guard call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else {
          throw TranslationError("\\old(...) requires one unlabeled argument")
        }
        let inner = try expression(arg.expression)
        return .builtin("spec.old", [inner], inner.type)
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
            : .call(ltSig.id, [xVar, yVar], .bool)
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
      if let sig = signaturesByID[binding.usr], let calleeErr = sig.errorType {
        return try wrapThrowingCall(calleeID: binding.usr, sourceName: sig.sourceName,
          arguments: allArgs, successType: type, declaredError: calleeErr, functionType: signature)
      }
      return .call(binding.usr, allArgs, type)
    }
    if let member = syntax.as(MemberAccessExprSyntax.self) {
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
      if let base = member.base {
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
          if propName == "lowerBound", type == elem { return .builtin("range.lowerBound", [value], elem) }
          if propName == "upperBound", type == elem { return .builtin("range.upperBound", [value], elem) }
          if propName == "isEmpty", type == .bool { return .builtin("range.isEmpty", [value], .bool) }
        }
        if case .closedRange(let elem) = value.type {
          let propName = member.declName.baseName.text
          if propName == "lowerBound", type == elem { return .builtin("range.lowerBound", [value], elem) }
          if propName == "upperBound", type == elem { return .builtin("range.upperBound", [value], elem) }
          if propName == "isEmpty", type == .bool { return .boolean(false) }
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
            return .builtin("collection.isEmpty", [value], .bool)
          }
          if propName == "first" {
            guard binding.moduleName == "Swift" else { throw TranslationError("first is not Swift.Array.first") }
            return .builtin("array.first", [value], type)
          }
          if propName == "last" {
            guard binding.moduleName == "Swift" else { throw TranslationError("last is not Swift.Array.last") }
            return .builtin("array.last", [value], type)
          }
        }
        if case .arraySlice = value.type {
          let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
          guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.ArraySlice property") }
          if propName == "count" { return .count(value) }
          if propName == "isEmpty" { return .builtin("collection.isEmpty", [value], .bool) }
        }
        if case .set = value.type {
          let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
          if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
            return .builtin("collection.count", [value], .int)
          }
          guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.Set property") }
          if propName == "count" { return .builtin("collection.count", [value], .int) }
          if propName == "isEmpty" { return .builtin("collection.isEmpty", [value], .bool) }
        }
        if case .dictionary = value.type {
          let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
          if propName == "length", inSpecification, specLengthUSRs.contains(binding.usr) {
            return .builtin("collection.count", [value], .int)
          }
          guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.Dictionary property") }
          if propName == "count" { return .builtin("collection.count", [value], .int) }
          if propName == "isEmpty" { return .builtin("collection.isEmpty", [value], .bool) }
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
          if propName == "count" { return .builtin("data.count", [value], .int) }
          if propName == "isEmpty" { return .builtin("data.isEmpty", [value], .bool) }
          if propName == "startIndex" { return .builtin("data.startIndex", [value], .int) }
          if propName == "endIndex" { return .builtin("data.endIndex", [value], .int) }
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
            try TextProfile(validating: textProfile).require("text.count")
            return .builtin("text.count", [value], .int)
          }
          guard binding.moduleName == "Swift" else { throw TranslationError("\(propName) is not a Swift.String property") }
          if propName == "count" {
            try TextProfile(validating: textProfile).require("text.count")
            return .builtin("text.count", [value], .int)
          }
          if propName == "isEmpty" {
            try TextProfile(validating: textProfile).require("text.isEmpty")
            return .builtin("text.isEmpty", [value], .bool)
          }
          if propName == "first", type == .optional(.character) {
            try TextProfile(validating: textProfile).require("text.first")
            return .builtin("text.first", [value], .optional(.character))
          }
          if propName == "startIndex", type == .textIndex {
            try TextProfile(validating: textProfile).require("text.startIndex")
            return .builtin("text.startIndex", [value], .textIndex)
          }
          if propName == "endIndex", type == .textIndex {
            try TextProfile(validating: textProfile).require("text.endIndex")
            return .builtin("text.endIndex", [value], .textIndex)
          }
        }
      }
    }
    if let subscriptCall = syntax.as(SubscriptCallExprSyntax.self), subscriptCall.arguments.count == 1,
      let argument = subscriptCall.arguments.first, argument.label == nil,
      subscriptCall.trailingClosure == nil, subscriptCall.additionalTrailingClosures.isEmpty {
      let base = try memberReceiver(subscriptCall.calledExpression)
      if case .dictionary(let keyType, let valType) = base.type {
        guard supportsHashability(keyType, nominals: nominals, equatableGenerics: equatableGenerics) else {
          throw TranslationError("Dictionary lookup requires a Hashable key type")
        }
        let key = try expression(argument.expression, expected: keyType)
        return .builtin("dictionary.lookup", [base, key], .optional(valType))
      }
      if base.type == .text {
        if type == .text {
          if argument.expression.trimmedDescription == "..." {
            try TextProfile(validating: textProfile).require("text.count")
            return base
          }
          if let rangeExpr = argument.expression.as(InfixOperatorExprSyntax.self),
            let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
            rangeOp == "..<" {
            try TextProfile(validating: textProfile).require("text.sliceRange")
            let lo = try expression(rangeExpr.leftOperand, expected: .textIndex)
            let hi = try expression(rangeExpr.rightOperand, expected: .textIndex)
            return .builtin("text.sliceRange", [base, lo, hi], .text)
          }
          if let prefix = argument.expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "..<" {
            try TextProfile(validating: textProfile).require("text.slicePrefix")
            let hi = try expression(prefix.expression, expected: .textIndex)
            return .builtin("text.slicePrefix", [base, hi], .text)
          }
          if let postfix = argument.expression.as(PostfixOperatorExprSyntax.self), postfix.operator.text == "..." {
            try TextProfile(validating: textProfile).require("text.sliceSuffix")
            let lo = try expression(postfix.expression, expected: .textIndex)
            return .builtin("text.sliceSuffix", [base, lo], .text)
          }
        }
        if type == .character {
          try TextProfile(validating: textProfile).require("text.charAtIndex")
          let idx = try expression(argument.expression, expected: .textIndex)
          return .builtin("text.charAtIndex", [base, idx], .character)
        }
      }
      if base.type == .data {
        if type == .data {
          if let rangeExpr = argument.expression.as(InfixOperatorExprSyntax.self),
            let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
            rangeOp == "..<" || rangeOp == "..." {
            let lo = try expression(rangeExpr.leftOperand, expected: .int)
            let hiRaw = try expression(rangeExpr.rightOperand, expected: .int)
            let hi: VerificationExpression = rangeOp == "..." ? .binary("+", hiRaw, .integer("1"), .int) : hiRaw
            return .builtin("data.slice", [base, lo, hi], .data)
          }
          if let postfix = argument.expression.as(PostfixOperatorExprSyntax.self), postfix.operator.text == "..." {
            let lo = try expression(postfix.expression, expected: .int)
            return .builtin("data.sliceFrom", [base, lo], .data)
          }
          if let prefix = argument.expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "..<" {
            let hi = try expression(prefix.expression, expected: .int)
            return .builtin("data.sliceTo", [base, hi], .data)
          }
          let rangeVal = try expression(argument.expression)
          let rID = "#data-range:\(argument.expression.positionAfterSkippingLeadingTrivia.utf8Offset)"
          if case .range(.int) = rangeVal.type {
            let rParam = VerificationParameter(id: rID, type: .range(.int))
            let rVar = VerificationExpression.variable(rID, .range(.int))
            return .letIn(rParam, rangeVal,
              .builtin("data.slice", [base, .builtin("range.lowerBound", [rVar], .int), .builtin("range.upperBound", [rVar], .int)], .data))
          }
          if case .closedRange(.int) = rangeVal.type {
            let rParam = VerificationParameter(id: rID, type: .closedRange(.int))
            let rVar = VerificationExpression.variable(rID, .closedRange(.int))
            let lo = VerificationExpression.builtin("range.lowerBound", [rVar], .int)
            let hi = VerificationExpression.binary("+", .builtin("range.upperBound", [rVar], .int), .integer("1"), .int)
            return .letIn(rParam, rangeVal, .builtin("data.slice", [base, lo, hi], .data))
          }
        }
        let index = try expression(argument.expression, expected: .int)
        guard type == .uint8 else { throw TranslationError("Data integer subscript must return UInt8") }
        return .builtin("data.index", [base, index], .uint8)
      }
      if case .sequence(let element) = base.type, case .arraySlice(let sliceElem) = type, sliceElem == element {
        if let rangeExpr = argument.expression.as(InfixOperatorExprSyntax.self),
          let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
          rangeOp == "..<" || rangeOp == "..." {
          let lo = try expression(rangeExpr.leftOperand, expected: .int)
          let hiRaw = try expression(rangeExpr.rightOperand, expected: .int)
          let hi: VerificationExpression = rangeOp == "..." ? .binary("+", hiRaw, .integer("1"), .int) : hiRaw
          return .slice(base, lo, hi, type)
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
    if let array = syntax.as(ArrayExprSyntax.self) {
      if case .sequence(let element) = type {
        let values = try array.elements.map { try expression($0.expression, expected: element) }
        guard values.allSatisfy({ $0.type == element }) else { throw TranslationError("Array element type mismatch") }
        return .array(values, type)
      }
      if case .set(let element) = type {
        guard supportsHashability(element, nominals: nominals, equatableGenerics: equatableGenerics) else {
          throw TranslationError("Set requires a Hashable element type")
        }
        let values = try array.elements.map { try expression($0.expression, expected: element) }
        return .builtin("set.literal", values, type)
      }
    }
    if let dict = syntax.as(DictionaryExprSyntax.self), case .dictionary(let keyType, let valType) = type {
      guard supportsHashability(keyType, nominals: nominals, equatableGenerics: equatableGenerics) else {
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
          case .integer(let n): keyTag = "i:\(n)"
          case .typedInteger(let n, _): keyTag = "t:\(n)"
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
      let op = (allDistinctLiteralKeys && pairs.count >= 4) ? "dictionary.distinctLiteral" : "dictionary.literal"
      return .builtin(op, pairs, type)
    }
    throw TranslationError("Unsupported expression: \(syntax.trimmedDescription)")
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
      return .builtin("optional.value", [value], wrapped)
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
      let input: VerificationExpression
      if let initializer = binding.initializer {
        input = try expression(initializer.value, expected: .optional(wrapped))
      } else {
        guard let sourceName = pattern.identifier.identifier?.name,
          let existing = variables.first(where: { (aliases[$0.key] ?? $0.key) == sourceName || $0.key == symbol.usr }) else {
          // Shorthand `if let x`: resolve the outer variable referenced at the pattern token.
          let outer = try expression(ExprSyntax(DeclReferenceExprSyntax(baseName: pattern.identifier)))
          guard case .optional(let inner) = outer.type, inner == wrapped else {
            throw TranslationError("Shorthand if-let expression requires an Optional variable")
          }
          var scope = self
          scope.variables[symbol.usr] = wrapped
          let present = try scope.ifExpressionConditions(rest, thenSyntax: thenSyntax, elseExpr: elseExpr, resultType: resultType)
          return .optionalMatch(VerificationOptionalMatch(
            input: outer,
            binding: VerificationParameter(id: symbol.usr, type: wrapped),
            present: present,
            absent: elseExpr
          ))
        }
        guard case .optional(let inner) = existing.value, inner == wrapped else {
          throw TranslationError("Shorthand if-let expression requires an Optional variable")
        }
        input = .variable(aliases[existing.key] ?? existing.key, existing.value)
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

  private func parseIntegerLiteralDigits(_ raw: String) -> String? {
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

  private func integerSwiftName(_ type: VerificationType) -> String? {
    switch type {
    case .int: "Int"
    case .uint8: "UInt8"
    case .fixedInt(let kind): kind.swiftName
    default: nil
    }
  }

  private func integerConversionCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      return nil
    }
    // Failable `T(str, radix: r)` radix parsing returning `T?` (asciiNoCR)
    if call.arguments.count == 2, case .optional(let target) = type,
      let targetName = integerSwiftName(target) {
      let args = Array(call.arguments)
      if args[0].label == nil, args[1].label?.text == "radix" {
        let token: TokenSyntax
        if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), ref.baseName.text == targetName {
          token = ref.baseName
        } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
          member.declName.baseName.text == targetName,
          let base = member.base, isStaticTypeQualifier(base) {
          token = member.declName.baseName
        } else { return nil }
        let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
        guard binding.moduleName == "Swift" else { return nil }
        let inner = try expression(args[0].expression)
        guard inner.type == .text else { return nil }
        let radixExpr = try expression(args[1].expression, expected: .int)
        try TextProfile(validating: textProfile).require("text.parseIntRadix")
        return .builtin("text.parseIntRadix", [inner, radixExpr], type)
      }
    }
    guard call.arguments.count == 1, let argument = call.arguments.first else {
      return nil
    }
    // Total two's-complement `T(bitPattern: x)` between same-width signed/unsigned integers
    if argument.label?.text == "bitPattern", let targetName = integerSwiftName(type) {
      let token: TokenSyntax
      if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), ref.baseName.text == targetName {
        token = ref.baseName
      } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
        member.declName.baseName.text == targetName,
        let base = member.base, isStaticTypeQualifier(base) {
        token = member.declName.baseName
      } else { return nil }
      let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let inner = try expression(argument.expression)
      let validPair: Bool
      switch (type, inner.type) {
      case (.fixedInt(.uint64), .fixedInt(.int64)), (.fixedInt(.int64), .fixedInt(.uint64)),
           (.fixedInt(.uint32), .fixedInt(.int32)), (.fixedInt(.int32), .fixedInt(.uint32)),
           (.fixedInt(.uint), .int), (.int, .fixedInt(.uint)):
        validPair = true
      default:
        validPair = false
      }
      guard validPair else {
        throw TranslationError("\(targetName)(bitPattern:) requires a matching-width opposite-signedness integer argument")
      }
      return .builtin("fixed.bitPattern", [inner], type)
    }
    // Failable `T(exactly: x)` returning `T?`
    if argument.label?.text == "exactly", case .optional(let target) = type,
      let targetName = integerSwiftName(target) {
      let token: TokenSyntax
      if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), ref.baseName.text == targetName {
        token = ref.baseName
      } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
        member.declName.baseName.text == targetName,
        let base = member.base, isStaticTypeQualifier(base) {
        token = member.declName.baseName
      } else { return nil }
      let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let inner = try expression(argument.expression)
      guard inner.type.isIntegerLike else {
        throw TranslationError("\(targetName)(exactly:) conversion requires a modeled integer argument")
      }
      return .builtin("fixed.exactly", [inner], type)
    }
    // Failable `T(str)` decimal parsing returning `T?` (asciiNoCR)
    if argument.label == nil, case .optional(let target) = type,
      let targetName = integerSwiftName(target) {
      let token: TokenSyntax
      if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), ref.baseName.text == targetName {
        token = ref.baseName
      } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
        member.declName.baseName.text == targetName,
        let base = member.base, isStaticTypeQualifier(base) {
        token = member.declName.baseName
      } else { return nil }
      let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let inner = try expression(argument.expression)
      guard inner.type == .text else { return nil }
      try TextProfile(validating: textProfile).require("text.parseInt")
      return .builtin("text.parseInt", [inner], type)
    }
    guard argument.label == nil, let targetName = integerSwiftName(type) else { return nil }
    let token: TokenSyntax
    if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), ref.baseName.text == targetName {
      token = ref.baseName
    } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == targetName,
      let base = member.base, isStaticTypeQualifier(base) {
      token = member.declName.baseName
    } else {
      return nil
    }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    let inner = try expression(argument.expression)
    guard inner.type.isIntegerLike else {
      throw TranslationError("\(targetName)(_:) conversion requires a modeled integer argument")
    }
    if inner.type == type { return inner }
    if type == .uint8 { return .builtin("uint8.convert", [inner], .uint8) }
    if type == .int { return .builtin("int.convert", [inner], .int) }
    return .builtin("fixed.convert", [inner], type)
  }

  func externCallArguments(_ call: FunctionCallExprSyntax,
    specs: [(label: String?, isModeled: Bool, type: VerificationType?)]) throws -> [VerificationExpression] {
    let callArgs = Array(call.arguments)
    var argIdx = 0
    var modeled: [VerificationExpression] = []
    for spec in specs {
      if argIdx < callArgs.count {
        let supplied = callArgs[argIdx]
        let suppliedLabel = supplied.label?.text
        if suppliedLabel == spec.label {
          if spec.isModeled, let expected = spec.type {
            modeled.append(try expression(supplied.expression, expected: expected))
          } else {
            let validator = IgnoredExternArgValidator()
            validator.walk(supplied.expression)
            if let reason = validator.violation {
              throw TranslationError("Ignored extern diagnostic argument cannot contain \(reason)")
            }
          }
          argIdx += 1
          continue
        }
      }
      if spec.isModeled {
        throw TranslationError("Extern call is missing required modeled argument '\(spec.label ?? "_")'")
      }
    }
    return modeled
  }

  private func integerRandomCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard type.isIntegerLike, !inSpecification,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let argument = call.arguments.first, argument.label?.text == "in",
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "random",
      let base = member.base, isStaticTypeQualifier(base) else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    let rangeExpr = try expression(argument.expression)
    if case .range(let elem) = rangeExpr.type, elem == type {
      return .builtin("int.randomInRange", [rangeExpr], type)
    }
    if case .closedRange(let elem) = rangeExpr.type, elem == type {
      return .builtin("int.randomInClosedRange", [rangeExpr], type)
    }
    return nil
  }

  private func integerMethodCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let argument = call.arguments.first,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base,
      let opName = member.declName.baseName.identifier?.name,
      ["addingReportingOverflow", "subtractingReportingOverflow", "advanced", "isMultiple"].contains(opName) else { return nil }
    let receiver = try memberReceiver(base)
    guard receiver.type.isIntegerLike else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    if opName == "isMultiple" {
      guard argument.label?.text == "of", type == .bool else { return nil }
      let other = try expression(argument.expression, expected: receiver.type)
      return .builtin("int.isMultiple", [receiver, other], .bool)
    }
    if opName == "advanced" {
      guard argument.label?.text == "by", type == receiver.type else { return nil }
      let delta = try expression(argument.expression, expected: .int)
      return .builtin("fixed.advanced", [receiver, delta], type)
    }
    guard argument.label == nil, type == .tuple([receiver.type, .bool]) else { return nil }
    let rhs = try expression(argument.expression, expected: receiver.type)
    let builtinOp = opName == "addingReportingOverflow" ? "fixed.addOverflow" : "fixed.subOverflow"
    return .builtin(builtinOp, [receiver, rhs], type)
  }

  private func rangeMethodCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard type == .bool, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "contains",
      let base = member.base else { return nil }
    let receiver = try memberReceiver(base)
    if case .range(let elem) = receiver.type, elem.isIntegerLike {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let val = try expression(argument.expression, expected: elem)
      return .builtin("range.contains", [receiver, val], .bool)
    }
    if case .closedRange(let elem) = receiver.type, elem.isIntegerLike {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let val = try expression(argument.expression, expected: elem)
      return .builtin("closedRange.contains", [receiver, val], .bool)
    }
    return nil
  }

  private func dataCallExpression(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    if type == .data {
      let calleeName = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text
        ?? (call.calledExpression.as(MemberAccessExprSyntax.self).flatMap { m -> String? in
          guard let b = m.base, isStaticTypeQualifier(b), b.trimmedDescription == "Foundation" else { return nil }
          return m.declName.baseName.text
        })
      if calleeName == "Data" {
        if let token = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName
            ?? call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName,
          let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
          let ctorSym = ([binding] + binding.secondarySymbols).first(where: { signaturesByID[$0.usr]?.isInitializer == true }),
          let sig = signaturesByID[ctorSym.usr], !sig.isFailableInit, sig.ownerTypeID == "#ext:Foundation.Data" {
          guard !inSpecification || pureFunctions.contains(sig.id) else {
            throw TranslationError("Only verified pure initializers are callable in specifications")
          }
          let fnType = try compilerFunctionType(call.calledExpression)
          guard fnType.parameters.count == call.arguments.count else {
            throw TranslationError("Initializer call argument count differs from compiler signature")
          }
          let args = try zip(call.arguments, fnType.parameters).map { argument, parameter in
            try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
              generics: generics, nominals: nominals))
          }
          return .call(sig.id, args, .data)
        }
        if call.arguments.isEmpty { return .builtin("data.empty", [], .data) }
        if call.arguments.count == 1, let arg = call.arguments.first {
          if arg.label?.text == "count" {
            return .builtin("data.zeroFilled", [try expression(arg.expression, expected: .int)], .data)
          }
          if arg.label == nil {
            let inner = try expression(arg.expression)
            if inner.type == .sequence(.uint8) { return .builtin("data.fromBytes", [inner], .data) }
            if inner.type == .data { return .builtin("data.fromBytes", [.builtin("data.bytes", [inner], .sequence(.uint8))], .data) }
          }
        }
      }
    }
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base else { return nil }
    let op = member.declName.baseName.text
    guard ["prefix", "dropFirst"].contains(op), type == .data else { return nil }
    let receiver = try memberReceiver(base)
    guard receiver.type == .data else { return nil }
    let countExpr: VerificationExpression
    if op == "dropFirst", call.arguments.isEmpty {
      countExpr = .integer("1")
    } else if call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
      countExpr = try expression(arg.expression, expected: .int)
    } else { return nil }
    return .builtin("data.\(op)", [receiver, countExpr], .data)
  }

  private func sequenceContains(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let opName = member.declName.baseName.identifier?.name,
      let base = member.base,
      call.arguments.count == 1, let argument = call.arguments.first,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    if opName == "firstIndex", type == .optional(.int), argument.label?.text == "of" {
      let sequence = try memberReceiver(base)
      guard case .sequence(let element) = sequence.type else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else {
        throw TranslationError("firstIndex(of:) is not the Swift standard-library Array operation")
      }
      guard supportsEquality(element, nominals: nominals, equatableGenerics: equatableGenerics) else {
        throw TranslationError("Array.firstIndex(of:) requires an element type with supported equality")
      }
      let target = try expression(argument.expression, expected: element)
      let paramID = "#firstIndex-elem:\(call.positionAfterSkippingLeadingTrivia.utf8Offset)"
      let eqBody: VerificationExpression = element == .text
        ? .builtin("text.equal", [.variable(paramID, element), target], .bool)
        : .binary("==", .variable(paramID, element), target, .bool)
      if element == .text { try TextProfile(validating: textProfile).require("text.equal") }
      return .collectionClosure(.firstIndexWhere, sequence: sequence,
        parameter: VerificationParameter(id: paramID, type: element), body: eqBody, type: .optional(.int))
    }
    guard type == .bool, opName == "contains", argument.label == nil else { return nil }
    let sequence = try memberReceiver(base)
    guard case .sequence(let element) = sequence.type else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else {
      throw TranslationError("contains is not the Swift standard-library Array operation")
    }
    guard supportsEquality(element, nominals: nominals, equatableGenerics: equatableGenerics) else {
      throw TranslationError("Array.contains requires an element type with supported equality")
    }
    let value = try expression(argument.expression, expected: element)
    if element == .text {
      try TextProfile(validating: textProfile).require("text.equal")
      return .builtin("text.sequenceContains", [sequence, value], .bool)
    }
    return .builtin("array.contains", [sequence, value], .bool)
  }

  private func arraySliceExpression(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    // [T]() / Array<T>() / Array(repeating:count:) / Array(slice)
    if case .sequence = type, call.arguments.isEmpty,
      call.calledExpression.is(ArrayExprSyntax.self)
      || call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Array"
      || call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Array" {
      return .array([], type)
    }
    guard case .sequence(let element) = type,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let calleeName = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text
      ?? call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression.as(DeclReferenceExprSyntax.self)?.baseName.text
    guard calleeName == "Array" else { return nil }
    if call.arguments.count == 2 {
      let args = Array(call.arguments)
      if args[0].label?.text == "repeating", args[1].label?.text == "count" {
        let repeated = try expression(args[0].expression, expected: element)
        let count = try expression(args[1].expression, expected: .int)
        return .builtin("array.repeating", [repeated, count], type)
      }
      return nil
    }
    guard call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else { return nil }
    let inner = arg.expression
    if let sliceCall = inner.as(FunctionCallExprSyntax.self),
      let member = sliceCall.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base,
      sliceCall.trailingClosure == nil, sliceCall.additionalTrailingClosures.isEmpty {
      let op = member.declName.baseName.text
      if ["dropFirst", "prefix", "suffix"].contains(op) {
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        guard binding.moduleName == "Swift" else { return nil }
        let seq = try memberReceiver(base)
        guard case .sequence(let seqElem) = seq.type, seqElem == element else { return nil }
        let countExpr: VerificationExpression
        if op == "dropFirst", sliceCall.arguments.isEmpty {
          countExpr = .integer("1")
        } else if sliceCall.arguments.count == 1, let nArg = sliceCall.arguments.first, nArg.label == nil {
          countExpr = try expression(nArg.expression, expected: .int)
        } else { return nil }
        return .builtin("array.\(op)", [seq, countExpr], type)
      }
    }
    if let sub = inner.as(SubscriptCallExprSyntax.self),
      sub.arguments.count == 1, let rangeArg = sub.arguments.first, rangeArg.label == nil,
      let rangeExpr = rangeArg.expression.as(InfixOperatorExprSyntax.self),
      let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
      rangeOp == "..<" || rangeOp == "..." {
      let seq = try memberReceiver(sub.calledExpression)
      guard case .sequence(let seqElem) = seq.type, seqElem == element else { return nil }
      let lo = try expression(rangeExpr.leftOperand, expected: .int)
      let hiRaw = try expression(rangeExpr.rightOperand, expected: .int)
      let hi: VerificationExpression = rangeOp == "..." ? .binary("+", hiRaw, .integer("1"), .int) : hiRaw
      return .slice(seq, lo, hi, type)
    }
    let innerType = try compilerType(inner)
    if element == .character && innerType == .text {
      try TextProfile(validating: textProfile).require("text.chars")
      let strVal = try expression(inner, expected: .text)
      return .builtin("text.chars", [strVal], type)
    }
    if innerType == .arraySlice(element) || innerType == .sequence(element) {
      let sliceVal = try expression(inner)
      return .builtin("array.fromSlice", [sliceVal], type)
    }
    return nil
  }

  private func stringMethodCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    // String(substring) / String(string) / String(character)
    if type == .text, call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil,
      let callee = call.calledExpression.as(DeclReferenceExprSyntax.self), callee.baseName.text == "String" {
      let inner = try expression(arg.expression)
      if inner.type == .text { return inner }
      if inner.type == .character {
        try TextProfile(validating: textProfile).require("text.fromChar")
        return .builtin("text.fromChar", [inner], .text)
      }
      return nil
    }
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base,
      let op = member.declName.baseName.identifier?.name else { return nil }
    if op == "uppercased", type == .text, call.arguments.isEmpty {
      let receiver = try memberReceiver(base)
      guard receiver.type == .text else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" || binding.moduleName == "Foundation" else { return nil }
      try TextProfile(validating: textProfile).require("text.uppercased")
      return .builtin("text.uppercased", [receiver], .text)
    }
    if op == "index", type == .textIndex, call.arguments.count == 2 {
      let args = Array(call.arguments)
      if args[0].label == nil, args[1].label?.text == "offsetBy" {
        let receiver = try memberReceiver(base)
        guard receiver.type == .text else { return nil }
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        guard binding.moduleName == "Swift" else { return nil }
        try TextProfile(validating: textProfile).require("text.indexOffset")
        let startIdx = try expression(args[0].expression, expected: .textIndex)
        let offsetExpr = try expression(args[1].expression, expected: .int)
        return .builtin("text.indexOffset", [receiver, startIdx, offsetExpr], .textIndex)
      }
    }
    if op == "dropFirst", type == .text {
      let receiver = try memberReceiver(base)
      guard receiver.type == .text else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let countExpr: VerificationExpression
      if call.arguments.isEmpty {
        countExpr = .integer("1")
      } else if call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
        countExpr = try expression(arg.expression, expected: .int)
      } else { return nil }
      try TextProfile(validating: textProfile).require("text.dropFirst")
      return .builtin("text.dropFirst", [receiver, countExpr], .text)
    }
    if op == "prefix", type == .text, call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
      let receiver = try memberReceiver(base)
      guard receiver.type == .text else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let countExpr = try expression(arg.expression, expected: .int)
      try TextProfile(validating: textProfile).require("text.prefix")
      return .builtin("text.prefix", [receiver, countExpr], .text)
    }
    if type == .bool, op == "starts",
      call.arguments.count == 1, let arg = call.arguments.first, arg.label?.text == "with" {
      let receiver = try memberReceiver(base)
      guard receiver.type == .text else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let other = try expression(arg.expression, expected: .text)
      try TextProfile(validating: textProfile).require("text.hasPrefix")
      return .builtin("text.hasPrefix", [receiver, other], .bool)
    }
    guard type == .bool,
      op == "hasPrefix" || op == "hasSuffix",
      call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else { return nil }
    let receiver = try memberReceiver(base)
    guard receiver.type == .text else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" || binding.moduleName == "Foundation" else { return nil }
    let other = try expression(arg.expression, expected: .text)
    try TextProfile(validating: textProfile).require("text.\(op)")
    return .builtin("text.\(op)", [receiver, other], .bool)
  }

  private func verifiedMemberCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self) else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let sig = signaturesByID[binding.usr] else { return nil }
    guard !sig.isMutating else {
      throw TranslationError("Mutating method calls must appear as statements or direct bindings")
    }
    guard !inSpecification || pureFunctions.contains(sig.id) else {
      throw TranslationError("Only verified pure methods are callable in specifications")
    }
    let args: [VerificationExpression]
    let signature = try? compilerFunctionType(member)
    if let externSpecs = sig.externParamSpecs {
      args = try externCallArguments(call, specs: externSpecs)
    } else {
      guard let signature else { throw TranslationError("Missing compiler-specialized call parameter types") }
      guard signature.parameters.count == call.arguments.count else {
        throw TranslationError("Call argument count differs from compiler signature")
      }
      args = try zip(call.arguments, signature.parameters).map { argument, parameter in
        try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
          generics: generics, nominals: nominals))
      }
    }
    let allArgs: [VerificationExpression]
    if sig.isStatic {
      if let base = member.base {
        guard isStaticTypeQualifier(base) else {
          throw TranslationError("Static method call requires a static type qualifier")
        }
      }
      allArgs = args
    } else {
      guard let base = member.base else {
        throw TranslationError("Instance method call requires a receiver")
      }
      let receiver = try memberReceiver(base)
      allArgs = [receiver] + args
    }
    if let calleeErr = sig.errorType {
      return try wrapThrowingCall(calleeID: sig.id, sourceName: sig.sourceName,
        arguments: allArgs, successType: type, declaredError: calleeErr, functionType: signature)
    }
    return .call(sig.id, allArgs, type)
  }

  private func translateTryExpression(_ tryExpr: TryExprSyntax) throws -> VerificationExpression {
    if tryExpr.questionOrExclamationMark?.tokenKind == .exclamationMark {
      throw TranslationError("'try!' is unsupported; use typed 'try', 'try?', or 'do/catch'")
    }
    if tryExpr.questionOrExclamationMark?.tokenKind == .postfixQuestionMark {
      let optType = try compilerType(ExprSyntax(tryExpr))
      guard case .optional = optType else {
        throw TranslationError("'try?' expression did not resolve to an Optional type")
      }
      var scope = self
      scope.inTryContext = true
      scope.inTryOptional = true
      let inner = try scope.expression(tryExpr.expression)
      guard case .tryPropagate(let resultExpr, let successType, _) = inner else {
        throw TranslationError("'try?' currently supports a direct throwing call or Result.get()")
      }
      if optType == successType {
        return .tryOptional(resultExpr, resultType: optType, flatten: true)
      }
      guard optType == .optional(successType) else {
        throw TranslationError("'try?' result type does not match throwing call success type")
      }
      return .tryOptional(resultExpr, resultType: optType, flatten: false)
    }
    guard currentErrorType != nil else {
      throw TranslationError("'try' requires an enclosing throwing function or do/catch block")
    }
    var scope = self
    scope.inTryContext = true
    scope.inTryOptional = false
    return try scope.expression(tryExpr.expression)
  }

  func isExternErrorInitCall(_ call: FunctionCallExprSyntax) -> Bool {
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    guard let token = callee.as(DeclReferenceExprSyntax.self)?.baseName
      ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName,
      let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset) else {
      return false
    }
    return ([binding] + binding.secondarySymbols).contains {
      guard let sig = signaturesByID[$0.usr] else { return false }
      return sig.isInitializer && sig.isExtern && sig.resultType == .anyError
    }
  }

  private func externErrorInitCall(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    guard let token = callee.as(DeclReferenceExprSyntax.self)?.baseName
      ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName else { return nil }
    guard let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset) else {
      return nil
    }
    guard let ctorSym = ([binding] + binding.secondarySymbols).first(where: {
      guard let sig = signaturesByID[$0.usr] else { return false }
      return sig.isInitializer && sig.isExtern && sig.resultType == .anyError
    }), let sig = signaturesByID[ctorSym.usr], let externSpecs = sig.externParamSpecs else {
      return nil
    }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Extern error initializer does not accept trailing closures")
    }
    guard !inSpecification || pureFunctions.contains(sig.id) else {
      throw TranslationError("Only verified pure extern error initializers are callable in specifications")
    }
    let args = try externCallArguments(call, specs: externSpecs)
    return .call(sig.id, args, .anyError)
  }

  private func resultGetCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.isEmpty,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "get",
      let base = member.base else { return nil }
    let receiver = try memberReceiver(base)
    guard case .result(let successType, let failureType) = receiver.type else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else {
      throw TranslationError("get() is not Swift.Result.get()")
    }
    guard !inSpecification else {
      throw TranslationError("Result.get() cannot be called in specifications; use switch on Result")
    }
    guard inTryContext else {
      throw TranslationError("Result.get() requires 'try'")
    }
    let targetError: VerificationType
    if inTryOptional {
      targetError = failureType
    } else if currentErrorType == failureType {
      targetError = failureType
    } else if currentErrorType == .anyError {
      targetError = .anyError
    } else {
      throw TranslationError("Result.get() error type does not match enclosing throws/do-catch error type")
    }
    guard successType == type else {
      throw TranslationError("Result.get() success type mismatch")
    }
    return .tryPropagate(receiver, successType: successType, errorType: targetError)
  }

  private func wrapThrowingCall(calleeID: String, sourceName: String,
    arguments: [VerificationExpression], successType: VerificationType,
    declaredError: VerificationType, functionType: FunctionTypeSyntax?) throws -> VerificationExpression {
    guard !inSpecification else {
      throw TranslationError("Throwing function '\(sourceName)' cannot be called in specifications")
    }
    guard inTryContext else {
      throw TranslationError("Call to throwing function '\(sourceName)' requires 'try'")
    }
    let resolvedError: VerificationType
    if let specErrorSyntax = functionType?.effectSpecifiers?.throwsClause?.type,
      let mapped = try? verificationType(specErrorSyntax.trimmedDescription, generics: generics, nominals: nominals) {
      resolvedError = mapped
    } else {
      resolvedError = declaredError
    }
    let targetError: VerificationType
    if inTryOptional {
      targetError = resolvedError
    } else if currentErrorType == resolvedError {
      targetError = resolvedError
    } else if currentErrorType == .anyError {
      targetError = .anyError
    } else {
      throw TranslationError("Thrown error type from '\(sourceName)' does not match enclosing throws/do-catch error type")
    }
    let rawCall = VerificationExpression.call(calleeID, arguments, .result(success: successType, failure: resolvedError))
    return .tryPropagate(rawCall, successType: successType, errorType: targetError)
  }

  private func setOrDictionaryCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    // [K: V]() / Dictionary<K, V>() / MyDictAlias()
    if case .dictionary = type, call.arguments.isEmpty {
      let isEmptyDictCtor: Bool
      if call.calledExpression.is(DictionaryExprSyntax.self)
        || call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Dictionary"
        || call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Dictionary" {
        isEmptyDictCtor = true
      } else if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self),
        let sym = try? session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
        sym.kind.contains("typealias") || sym.moduleName == "Swift" {
        isEmptyDictCtor = true
      } else {
        isEmptyDictCtor = false
      }
      if isEmptyDictCtor {
        return .builtin("dictionary.literal", [], type)
      }
    }
    // Set() / Set(seq) / Set(dict.keys)
    if case .set(let element) = type {
      let calleeName = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text
        ?? call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression.as(DeclReferenceExprSyntax.self)?.baseName.text
      if calleeName == "Set" {
        guard supportsHashability(element, nominals: nominals, equatableGenerics: equatableGenerics) else {
          throw TranslationError("Set requires a Hashable element type")
        }
        if call.arguments.isEmpty { return .builtin("set.literal", [], type) }
        if call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
          if let member = arg.expression.as(MemberAccessExprSyntax.self),
            member.declName.baseName.text == "keys", let base = member.base {
            let dict = try memberReceiver(base)
            if case .dictionary(let k, _) = dict.type, k == element {
              return .builtin("dictionary.keys", [dict], type)
            }
          }
          let seq = try expression(arg.expression, expected: .sequence(element))
          if case .array(let elems, _) = seq {
            return .builtin("set.literal", elems, type)
          }
          return .builtin("set.fromSeq", [seq], type)
        }
      }
    }
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base else { return nil }
    let op = member.declName.baseName.text
    // dict.keys.contains(k)
    if op == "contains", type == .bool, call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil,
      let keysMember = base.as(MemberAccessExprSyntax.self),
      keysMember.declName.baseName.text == "keys", let dictBase = keysMember.base {
      let dict = try memberReceiver(dictBase)
      if case .dictionary(let keyType, _) = dict.type {
        let key = try expression(arg.expression, expected: keyType)
        return .builtin("dictionary.contains", [dict, key], .bool)
      }
    }
    let setRelationLabels: [String: String] = [
      "isSubset": "of",
      "isSuperset": "of",
      "isStrictSubset": "of",
      "isStrictSuperset": "of",
      "isDisjoint": "with",
    ]
    if let expectedLabel = setRelationLabels[op], type == .bool,
      call.arguments.count == 1, let arg = call.arguments.first, arg.label?.text == expectedLabel {
      let receiver = try memberReceiver(base)
      guard case .set(let element) = receiver.type else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else {
        throw TranslationError("\(op) is not the Swift.Set standard-library operation")
      }
      let rhsRaw = try expression(arg.expression)
      let rhsSet: VerificationExpression
      if rhsRaw.type == receiver.type {
        rhsSet = rhsRaw
      } else if rhsRaw.type == .sequence(element) {
        if case .array(let elems, _) = rhsRaw {
          rhsSet = .builtin("set.literal", elems, receiver.type)
        } else {
          rhsSet = .builtin("set.fromSeq", [rhsRaw], receiver.type)
        }
      } else {
        throw TranslationError("Set.\(op) requires a Set or Array of matching element type")
      }
      return .builtin("set.\(op)", [receiver, rhsSet], .bool)
    }
    guard ["contains", "union", "intersection", "subtracting"].contains(op),
      call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else { return nil }
    let receiver = try memberReceiver(base)
    guard case .set(let element) = receiver.type else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else {
      throw TranslationError("\(op) is not the Swift.Set standard-library operation")
    }
    if op == "contains" {
      return .builtin("set.contains", [receiver, try expression(arg.expression, expected: element)], .bool)
    }
    let rhsRaw = try expression(arg.expression)
    let rhsSet: VerificationExpression
    if rhsRaw.type == receiver.type {
      rhsSet = rhsRaw
    } else if rhsRaw.type == .sequence(element) {
      if case .array(let elems, _) = rhsRaw {
        rhsSet = .builtin("set.literal", elems, receiver.type)
      } else {
        rhsSet = .builtin("set.fromSeq", [rhsRaw], receiver.type)
      }
    } else {
      throw TranslationError("Set.\(op) requires a Set or Array of matching element type")
    }
    return .builtin("set.\(op)", [receiver, rhsSet], receiver.type)
  }

  // Deterministic Swift.Dictionary.merging(_:uniquingKeysWith:) with a pure total combiner.
  private func dictionaryMergeExpression(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "merging",
      let base = member.base else { return nil }
    let lhs = try memberReceiver(base)
    guard case .dictionary(_, let valueType) = lhs.type else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else {
      throw TranslationError("merging is not the Swift.Dictionary standard-library operation")
    }
    let rhsExpr: ExprSyntax
    let closure: ClosureExprSyntax
    let args = Array(call.arguments)
    if let trailing = call.trailingClosure, call.additionalTrailingClosures.isEmpty,
      args.count == 1, args[0].label == nil {
      rhsExpr = args[0].expression
      closure = trailing
    } else if call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      args.count == 2, args[0].label == nil, args[1].label?.text == "uniquingKeysWith",
      let inline = args[1].expression.as(ClosureExprSyntax.self) {
      rhsExpr = args[0].expression
      closure = inline
    } else {
      throw TranslationError("Dictionary.merging requires one dictionary and one inline combiner closure")
    }
    guard closure.statements.count == 1, let item = closure.statements.first,
      let bodySyntax = item.item.as(ReturnStmtSyntax.self)?.expression
        ?? item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
      throw TranslationError("Dictionary.merging requires a single-expression combiner closure")
    }
    let rhs = try expression(rhsExpr, expected: lhs.type)
    let leftID: String
    let rightID: String
    var scope = self
    if let signature = closure.signature {
      guard signature.capture == nil, signature.attributes.isEmpty, signature.effectSpecifiers == nil else {
        throw TranslationError("Dictionary.merging closure does not support capture lists or effects")
      }
      if let shorthand = signature.parameterClause?.as(ClosureShorthandParameterListSyntax.self),
        shorthand.count == 2 {
        let params = Array(shorthand)
        guard params[0].name.identifier != nil, params[1].name.identifier != nil else {
          throw TranslationError("Dictionary.merging requires two named parameters")
        }
        leftID = try session.symbol(at: params[0].name.positionAfterSkippingLeadingTrivia.utf8Offset).usr
        rightID = try session.symbol(at: params[1].name.positionAfterSkippingLeadingTrivia.utf8Offset).usr
        scope.variables[leftID] = valueType
        scope.variables[rightID] = valueType
      } else if let clause = signature.parameterClause?.as(ClosureParameterClauseSyntax.self),
        clause.parameters.count == 2 {
        let params = Array(clause.parameters)
        let t0 = params[0].secondName ?? params[0].firstName
        let t1 = params[1].secondName ?? params[1].firstName
        guard t0.identifier != nil, t1.identifier != nil else {
          throw TranslationError("Dictionary.merging requires two named parameters")
        }
        leftID = try session.symbol(at: t0.positionAfterSkippingLeadingTrivia.utf8Offset).usr
        rightID = try session.symbol(at: t1.positionAfterSkippingLeadingTrivia.utf8Offset).usr
        scope.variables[leftID] = valueType
        scope.variables[rightID] = valueType
      } else {
        throw TranslationError("Dictionary.merging requires two parameters or $0/$1")
      }
    } else {
      let off = closure.positionAfterSkippingLeadingTrivia.utf8Offset
      leftID = "#merge-lhs:\(off)"
      rightID = "#merge-rhs:\(off)"
      scope.shorthandClosureParam = (leftID, valueType)
      scope.shorthandClosureParam2 = (rightID, valueType)
    }
    scope.inSpecification = true
    let bodyExpr = try scope.expression(bodySyntax, expected: valueType)
    try requireTotalClosureBody(bodyExpr)
    return .dictionaryMerge(
      lhs: lhs, rhs: rhs,
      leftParam: VerificationParameter(id: leftID, type: valueType),
      rightParam: VerificationParameter(id: rightID, type: valueType),
      body: bodyExpr, type: lhs.type
    )
  }

  // General compositional lowering for total single-expression collection closures:
  // map, filter, allSatisfy, contains(where:), first(where:), firstIndex(where:).
  private func zipMapExpression(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "map",
      let zipCall = member.base?.as(FunctionCallExprSyntax.self),
      let zipRef = zipCall.calledExpression.as(DeclReferenceExprSyntax.self),
      zipRef.baseName.text == "zip",
      zipCall.arguments.count == 2,
      zipCall.trailingClosure == nil, zipCall.additionalTrailingClosures.isEmpty,
      call.trailingClosure != nil || call.arguments.first?.expression.is(ClosureExprSyntax.self) == true
    else { return nil }
    let zipBinding = try session.symbol(at: zipRef.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard zipBinding.moduleName == "Swift" else { return nil }
    let zipArgs = Array(zipCall.arguments)
    guard zipArgs[0].label == nil && zipArgs[1].label == nil else { return nil }
    let rawLhs = try expression(zipArgs[0].expression)
    let rawRhs = try expression(zipArgs[1].expression)
    let lhsSeq: VerificationExpression
    let lhsElem: VerificationType
    if rawLhs.type == .data {
      lhsSeq = .builtin("data.bytes", [rawLhs], .sequence(.uint8))
      lhsElem = .uint8
    } else if case .sequence(let e) = rawLhs.type {
      lhsSeq = rawLhs; lhsElem = e
    } else { return nil }
    let rhsSeq: VerificationExpression
    let rhsElem: VerificationType
    if rawRhs.type == .data {
      rhsSeq = .builtin("data.bytes", [rawRhs], .sequence(.uint8))
      rhsElem = .uint8
    } else if case .sequence(let e) = rawRhs.type {
      rhsSeq = rawRhs; rhsElem = e
    } else { return nil }
    let closure: ClosureExprSyntax
    if let trailing = call.trailingClosure, call.arguments.isEmpty { closure = trailing }
    else if call.trailingClosure == nil, call.arguments.count == 1,
      let argument = call.arguments.first, argument.label == nil,
      let inline = argument.expression.as(ClosureExprSyntax.self) { closure = inline }
    else { throw TranslationError("zip(...).map requires one inline closure") }
    guard call.additionalTrailingClosures.isEmpty,
      closure.statements.count == 1, let item = closure.statements.first,
      let bodySyntax = item.item.as(ReturnStmtSyntax.self)?.expression
        ?? item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
      throw TranslationError("zip(...).map requires a single-expression closure body")
    }
    let leftID: String
    let rightID: String
    var scope = self
    if let signature = closure.signature {
      guard signature.capture == nil, signature.attributes.isEmpty, signature.effectSpecifiers == nil else {
        throw TranslationError("zip(...).map closure does not support capture lists or effects")
      }
      if let shorthand = signature.parameterClause?.as(ClosureShorthandParameterListSyntax.self),
        shorthand.count == 2 {
        let params = Array(shorthand)
        guard params[0].name.identifier != nil, params[1].name.identifier != nil else {
          throw TranslationError("zip(...).map closure requires two named parameters")
        }
        let s0 = try session.symbol(at: params[0].name.positionAfterSkippingLeadingTrivia.utf8Offset)
        let s1 = try session.symbol(at: params[1].name.positionAfterSkippingLeadingTrivia.utf8Offset)
        leftID = s0.usr; rightID = s1.usr
        scope.variables[leftID] = lhsElem; scope.variables[rightID] = rhsElem
      } else if let clause = signature.parameterClause?.as(ClosureParameterClauseSyntax.self),
        clause.parameters.count == 2 {
        let params = Array(clause.parameters)
        let t0 = params[0].secondName ?? params[0].firstName
        let t1 = params[1].secondName ?? params[1].firstName
        guard t0.identifier != nil, t1.identifier != nil else {
          throw TranslationError("zip(...).map closure requires two named parameters")
        }
        let s0 = try session.symbol(at: t0.positionAfterSkippingLeadingTrivia.utf8Offset)
        let s1 = try session.symbol(at: t1.positionAfterSkippingLeadingTrivia.utf8Offset)
        leftID = s0.usr; rightID = s1.usr
        scope.variables[leftID] = lhsElem; scope.variables[rightID] = rhsElem
      } else {
        throw TranslationError("zip(...).map requires two parameters or $0/$1")
      }
    } else {
      let off = closure.positionAfterSkippingLeadingTrivia.utf8Offset
      leftID = "#zip-lhs:\(off)"
      rightID = "#zip-rhs:\(off)"
      scope.shorthandClosureParam = (leftID, lhsElem)
      scope.shorthandClosureParam2 = (rightID, rhsElem)
    }
    scope.inSpecification = true
    let resultType = try compilerType(ExprSyntax(call))
    guard case .sequence(let mappedElem) = resultType else {
      throw TranslationError("zip(...).map result must be an Array")
    }
    let body = try scope.expression(bodySyntax, expected: mappedElem)
    try requireTotalClosureBody(body)
    return .zipMap(
      lhs: lhsSeq, rhs: rhsSeq,
      leftParam: VerificationParameter(id: leftID, type: lhsElem),
      rightParam: VerificationParameter(id: rightID, type: rhsElem),
      body: body, type: resultType)
  }

  private func collectionClosureExpression(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let opName = member.declName.baseName.identifier?.name,
      let base = member.base,
      call.trailingClosure != nil || call.arguments.first?.expression.is(ClosureExprSyntax.self) == true
    else { return nil }
    let op: CollectionClosureOp
    let expectedLabel: String?
    switch opName {
    case "map": op = .map; expectedLabel = nil
    case "compactMap": op = .compactMap; expectedLabel = nil
    case "filter": op = .filter; expectedLabel = nil
    case "allSatisfy": op = .allSatisfy; expectedLabel = nil
    case "contains": op = .containsWhere; expectedLabel = "where"
    case "first": op = .firstWhere; expectedLabel = "where"
    case "firstIndex": op = .firstIndexWhere; expectedLabel = "where"
    case "lastIndex": op = .lastIndexWhere; expectedLabel = "where"
    default: return nil
    }
    let receiver = try memberReceiver(base)
    let isDataReceiver = receiver.type == .data
    let sequence: VerificationExpression
    let elementType: VerificationType
    if case .sequence(let elem) = receiver.type {
      sequence = receiver
      elementType = elem
    } else if receiver.type == .text, [.map, .compactMap, .filter, .allSatisfy, .containsWhere].contains(op) {
      try TextProfile(validating: textProfile).require("text.chars")
      sequence = .builtin("text.chars", [receiver], .sequence(.character))
      elementType = .character
    } else if isDataReceiver, op == .lastIndexWhere || op == .firstIndexWhere || op == .allSatisfy || op == .containsWhere {
      sequence = .builtin("data.bytes", [receiver], .sequence(.uint8))
      elementType = .uint8
    } else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" || binding.moduleName == "Foundation" else {
      throw TranslationError(isDataReceiver
        ? "\(opName) is not a modeled Foundation.Data operation"
        : "\(opName) is not the Swift standard-library Array operation")
    }
    let closure: ClosureExprSyntax
    if let trailing = call.trailingClosure, call.arguments.isEmpty { closure = trailing }
    else if call.trailingClosure == nil, call.arguments.count == 1,
      let argument = call.arguments.first, argument.label?.text == expectedLabel,
      let inline = argument.expression.as(ClosureExprSyntax.self) { closure = inline }
    else { throw TranslationError("Array.\(opName) requires one inline closure") }
    guard call.additionalTrailingClosures.isEmpty,
      closure.statements.count == 1, let item = closure.statements.first,
      let bodySyntax = item.item.as(ReturnStmtSyntax.self)?.expression
        ?? item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
      throw TranslationError("Array.\(opName) requires a single-expression closure body")
    }
    let paramID: String
    var scope = self
    if let signature = closure.signature {
      guard signature.capture == nil, signature.attributes.isEmpty, signature.effectSpecifiers == nil else {
        throw TranslationError("Array.\(opName) closure does not support capture lists or effects")
      }
      if let shorthand = signature.parameterClause?.as(ClosureShorthandParameterListSyntax.self),
        shorthand.count == 1, let token = shorthand.first?.name, token.identifier != nil {
        let sym = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
        paramID = sym.usr
        scope.variables[paramID] = elementType
      } else if let clause = signature.parameterClause?.as(ClosureParameterClauseSyntax.self),
        clause.parameters.count == 1, let first = clause.parameters.first {
        let token = first.secondName ?? first.firstName
        guard token.identifier != nil else { throw TranslationError("Array.\(opName) requires one named parameter") }
        let sym = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
        paramID = sym.usr
        scope.variables[paramID] = elementType
      } else {
        throw TranslationError("Array.\(opName) requires one parameter or $0")
      }
    } else {
      paramID = "#closure-elem:\(closure.positionAfterSkippingLeadingTrivia.utf8Offset)"
      scope.shorthandClosureParam = (paramID, elementType)
    }
    scope.inSpecification = true
    let resultType = try compilerType(ExprSyntax(call))
    let expectedBodyType: VerificationType
    switch op {
    case .allSatisfy, .containsWhere, .filter, .firstWhere, .firstIndexWhere, .lastIndexWhere:
      expectedBodyType = .bool
    case .map:
      guard case .sequence(let mappedElem) = resultType else {
        throw TranslationError("Array.map result must be an Array")
      }
      expectedBodyType = mappedElem
    case .compactMap:
      guard case .sequence(let mappedElem) = resultType else {
        throw TranslationError("compactMap result must be an Array")
      }
      expectedBodyType = .optional(mappedElem)
    }
    let bodyExpr = try scope.expression(bodySyntax, expected: expectedBodyType)
    try requireTotalClosureBody(bodyExpr)
    let param = VerificationParameter(id: paramID, type: elementType)
    let lowered = VerificationExpression.collectionClosure(op, sequence: sequence, parameter: param, body: bodyExpr, type: resultType)
    if isDataReceiver && (op == .firstIndexWhere || op == .lastIndexWhere) {
      return .builtin("data.shiftOptionalIndex", [receiver, lowered], resultType)
    }
    return lowered
  }

  func removeAllWhereExpression(_ call: FunctionCallExprSyntax, sequence: VerificationExpression,
    elementType: VerificationType, resultType: VerificationType) throws -> VerificationExpression? {
    let closure: ClosureExprSyntax
    if let trailing = call.trailingClosure, call.arguments.isEmpty { closure = trailing }
    else if call.trailingClosure == nil, call.arguments.count == 1,
      let argument = call.arguments.first, argument.label?.text == "where",
      let inline = argument.expression.as(ClosureExprSyntax.self) { closure = inline }
    else { return nil }
    guard call.additionalTrailingClosures.isEmpty,
      closure.statements.count == 1, let item = closure.statements.first,
      let bodySyntax = item.item.as(ReturnStmtSyntax.self)?.expression
        ?? item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
      throw TranslationError("Array.removeAll(where:) requires a single-expression closure body")
    }
    let paramID: String
    var scope = self
    if let signature = closure.signature {
      guard signature.capture == nil, signature.attributes.isEmpty, signature.effectSpecifiers == nil else {
        throw TranslationError("Array.removeAll(where:) closure does not support capture lists or effects")
      }
      if let shorthand = signature.parameterClause?.as(ClosureShorthandParameterListSyntax.self),
        shorthand.count == 1, let token = shorthand.first?.name, token.identifier != nil {
        let sym = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
        paramID = sym.usr
        scope.variables[paramID] = elementType
      } else if let clause = signature.parameterClause?.as(ClosureParameterClauseSyntax.self),
        clause.parameters.count == 1, let first = clause.parameters.first {
        let token = first.secondName ?? first.firstName
        guard token.identifier != nil else { throw TranslationError("Array.removeAll(where:) requires one named parameter") }
        let sym = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
        paramID = sym.usr
        scope.variables[paramID] = elementType
      } else {
        throw TranslationError("Array.removeAll(where:) requires one parameter or $0")
      }
    } else {
      paramID = "#closure-elem:\(closure.positionAfterSkippingLeadingTrivia.utf8Offset)"
      scope.shorthandClosureParam = (paramID, elementType)
    }
    scope.inSpecification = true
    let predExpr = try scope.expression(bodySyntax, expected: .bool)
    try requireTotalClosureBody(predExpr)
    let param = VerificationParameter(id: paramID, type: elementType)
    return .collectionClosure(.filter, sequence: sequence, parameter: param,
      body: .unary("!", predExpr, .bool), type: resultType)
  }

  private func requireTotalClosureBody(_ expr: VerificationExpression) throws {
    switch expr {
    case .variable, .integer, .typedInteger, .text, .boolean: return
    case .unary(_, let operand, _): try requireTotalClosureBody(operand)
    case .binary(let op, let lhs, let rhs, _):
      guard op != "/" && op != "%" else {
        throw TranslationError("Potentially trapping division/remainder is not supported inside collection closures")
      }
      try requireTotalClosureBody(lhs)
      try requireTotalClosureBody(rhs)
    case .conditional(let c, let y, let n, _):
      try requireTotalClosureBody(c); try requireTotalClosureBody(y); try requireTotalClosureBody(n)
    case .letIn(_, let v, let b):
      try requireTotalClosureBody(v); try requireTotalClosureBody(b)
    case .optionalMatch(let m):
      try requireTotalClosureBody(m.input); try requireTotalClosureBody(m.present); try requireTotalClosureBody(m.absent)
    case .matched(let m, _):
      try requireTotalClosureBody(m.input)
      for c in m.cases { try requireTotalClosureBody(c.body) }
    case .project(let base, _, _), .count(let base):
      try requireTotalClosureBody(base)
    case .construct(_, let args, _, _), .array(let args, _):
      for a in args { try requireTotalClosureBody(a) }
    case .call(let id, let args, _):
      guard pureFunctions.contains(id) else {
        throw TranslationError("Collection closures may call only //@ pure verified functions")
      }
      for a in args { try requireTotalClosureBody(a) }
    case .builtin(let op, let args, _):
      guard op != "optional.value" else {
        throw TranslationError("Force unwrap is not supported inside collection closures")
      }
      if op == "text.parseIntRadix", args.count == 2 {
        guard case .integer(let digits) = args[1], let r = Int(digits), (2...36).contains(r) else {
          throw TranslationError("Integer radix parsing inside collection closures requires a constant radix in 2...36")
        }
      }
      guard !["text.indexOffset", "text.slicePrefix", "text.sliceSuffix", "text.sliceRange", "text.charAtIndex"].contains(op) else {
        throw TranslationError("Potentially trapping String.Index operations are not supported inside collection closures")
      }
      for a in args { try requireTotalClosureBody(a) }
    case .collectionClosure(_, let seq, _, let body, _):
      try requireTotalClosureBody(seq); try requireTotalClosureBody(body)
    case .dictionaryMerge(let lhs, let rhs, _, _, let body, _),
      .zipMap(let lhs, let rhs, _, _, let body, _):
      try requireTotalClosureBody(lhs); try requireTotalClosureBody(rhs); try requireTotalClosureBody(body)
    case .quantified(_, _, let body):
      try requireTotalClosureBody(body)
    case .index, .slice:
      throw TranslationError("Potentially trapping indexing/slicing is not supported inside collection closures")
    case .tryPropagate, .tryOptional:
      throw TranslationError("Throwing expressions are not supported inside collection closures")
    }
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
      return .builtin("error.erase", [value], .anyError)
    }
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

  func resultCase(_ binding: CompilerSymbol) -> String? {
    guard binding.moduleName == "Swift", binding.kind.hasSuffix(".enumelement") else { return nil }
    if binding.usr.hasPrefix("s:s6ResultO7success") { return "result.success" }
    if binding.usr.hasPrefix("s:s6ResultO7failure") { return "result.failure" }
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
      if operation == "optional.none", call == nil { return .builtin(operation, [], type) }
      guard operation == "optional.some", let call, call.arguments.count == 1,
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
      let expected = operation == "result.success" ? successType : failureType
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
    if typeArguments.isEmpty, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let arg = call.arguments.first, arg.label?.text == "rawValue",
      let (rawType, pairs) = try enumRawValues(for: typeID) {
      let enumType = VerificationType.nominal(typeID, [])
      let optEnumType = VerificationType.optional(enumType)
      let rawArg = try expression(arg.expression, expected: rawType)
      if rawType == .text { try TextProfile(validating: textProfile).require("text.equal") }
      let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
      let tmpID = "#raw_init:\(off)"
      let tmpRef = VerificationExpression.variable(tmpID, rawType)
      var chain = VerificationExpression.builtin("optional.none", [], optEnumType)
      for (caseID, rawExpr) in pairs.reversed() {
        let eq = rawType == .text
          ? VerificationExpression.builtin("text.equal", [tmpRef, rawExpr], .bool)
          : VerificationExpression.binary("==", tmpRef, rawExpr, .bool)
        let someCase = VerificationExpression.builtin("optional.some", [.construct(caseID, [], enumType)], optEnumType)
        chain = .conditional(eq, someCase, chain, optEnumType)
      }
      return .optionalMatch(VerificationOptionalMatch(
        input: .builtin("optional.some", [rawArg], .optional(rawType)),
        binding: VerificationParameter(id: tmpID, type: rawType),
        present: chain,
        absent: .builtin("optional.none", [], optEnumType)))
    }
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    let token = callee.as(DeclReferenceExprSyntax.self)?.baseName
      ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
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
      let equal = VerificationExpression.builtin("data.equal", [lhs, rhs], .bool)
      return spelling == "==" ? equal : .unary("!", equal, .bool)
    }
    if lhs.type == .text, rhs.type == .text, type == .bool {
      try requireSwiftOperator(op)
      try TextProfile(validating: textProfile).require("text.equal")
      let equal = VerificationExpression.builtin("text.equal", [lhs, rhs], .bool)
      return spelling == "==" ? equal : .unary("!", equal, .bool)
    }
    guard lhs.type == rhs.type,
      supportsEquality(lhs.type, nominals: nominals, equatableGenerics: equatableGenerics),
      type == .bool else {
      throw TranslationError("No verification model for operator '\(spelling)'")
    }
    let opBinding = try session.symbol(at: op.positionAfterSkippingLeadingTrivia.utf8Offset)
    if case .nominal = lhs.type {
      guard opBinding.moduleName == "Swift" || opBinding.isSynthesized || nominals.catalog.members[opBinding.usr] == nil else {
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
    let matches = signaturesByID.values.filter {
      $0.ownerTypeID == typeID && $0.isStatic && $0.sourceName == "op_lt"
        && $0.parameters.count == 2 && $0.resultType == .bool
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
        return .builtin("array.concat", [lhs, rhs], type)
      }
    }
    if spelling == "+", type == .data {
      let lhs = try expression(syntax.leftOperand)
      let rhs = try expression(syntax.rightOperand)
      if lhs.type == .data && rhs.type == .data {
        return .builtin("data.concat", [lhs, rhs], .data)
      }
      if lhs.type == .data && rhs.type == .sequence(.uint8) {
        return .builtin("data.concatSeq", [lhs, rhs], .data)
      }
      if lhs.type == .sequence(.uint8) && rhs.type == .data {
        return .builtin("data.concat", [.builtin("data.fromBytes", [lhs], .data), rhs], .data)
      }
      throw TranslationError("Unsupported Data concatenation operand types")
    }
    if spelling == "+", type == .text {
      let lhs = try expression(syntax.leftOperand, expected: .text)
      let rhs = try expression(syntax.rightOperand, expected: .text)
      try requireSwiftOperator(op)
      try TextProfile(validating: textProfile).require("text.concat")
      return .builtin("text.concat", [lhs, rhs], .text)
    }
    if spelling == "..<", case .range(let elem) = type, elem.isIntegerLike {
      let lhs = try expression(syntax.leftOperand, expected: elem)
      let rhs = try expression(syntax.rightOperand, expected: elem)
      try requireSwiftOperator(op)
      return .builtin("range.make", [lhs, rhs], type)
    }
    if spelling == "...", case .closedRange(let elem) = type, elem.isIntegerLike {
      let lhs = try expression(syntax.leftOperand, expected: elem)
      let rhs = try expression(syntax.rightOperand, expected: elem)
      try requireSwiftOperator(op)
      return .builtin("closedRange.make", [lhs, rhs], type)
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
        try TextProfile(validating: textProfile).require("text.compare")
        let builtinOp: String
        switch spelling {
        case "<": builtinOp = "text.less"
        case "<=": builtinOp = "text.lessOrEqual"
        case ">": builtinOp = "text.greater"
        default: builtinOp = "text.greaterOrEqual"
        }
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
}

private final class IgnoredExternArgValidator: SyntaxVisitor {
  var violation: String?
  init() { super.init(viewMode: .sourceAccurate) }

  override func visit(_ node: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "subscripting (potentially trapping)"; return .skipChildren
  }
  override func visit(_ node: ForceUnwrapExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "force-unwrap (potentially trapping)"; return .skipChildren
  }
  override func visit(_ node: TryExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "'try' expressions"; return .skipChildren
  }
  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "function calls (potentially trapping or mutating)"; return .skipChildren
  }
  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "closures"; return .skipChildren
  }
  override func visit(_ node: AssignmentExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "assignments"; return .skipChildren
  }
  override func visit(_ node: InfixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    if let op = node.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
       ["/", "%", "+", "-", "*", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(op) {
      violation = violation ?? "potentially trapping or mutating operator '\(op)'"
      return .skipChildren
    }
    return .visitChildren
  }
}
