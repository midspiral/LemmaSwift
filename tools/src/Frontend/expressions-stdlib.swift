import SwiftSyntax

extension ExpressionTranslator {
  func integerSwiftName(_ type: VerificationType) -> String? {
    switch type {
    case .int: "Int"
    case .uint8: "UInt8"
    case .fixedInt(let kind): kind.swiftName
    default: nil
    }
  }

  func staticCalleeToken(_ callee: ExprSyntax, named expectedName: String? = nil) -> TokenSyntax? {
    let token: TokenSyntax
    if let ref = callee.as(DeclReferenceExprSyntax.self) {
      token = ref.baseName
    } else if let member = callee.as(MemberAccessExprSyntax.self),
      let base = member.base, isStaticTypeQualifier(base) {
      token = member.declName.baseName
    } else {
      return nil
    }
    if let expectedName, token.text != expectedName { return nil }
    return token
  }

  func isStdlibSymbol(at token: TokenSyntax, modules: Set<String> = ["Swift"]) throws -> Bool {
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    return binding.moduleName.map { modules.contains($0) } ?? false
  }

  func requireStdlibSymbol(at token: TokenSyntax, modules: Set<String> = ["Swift"],
    description: String) throws {
    guard try isStdlibSymbol(at: token, modules: modules) else {
      throw TranslationError("\(description) is not a modeled \(modules.sorted().joined(separator: "/")) standard-library operation")
    }
  }

  func isStdlibConstructor(at token: TokenSyntax, modules: Set<String> = ["Swift"],
    allowedSugarTypeAlias: Bool = false) -> Bool {
    let offset = token.positionAfterSkippingLeadingTrivia.utf8Offset
    guard let sym = try? session.symbol(at: offset) else { return false }
    let allSyms = [sym] + sym.secondarySymbols
    let ctors = allSyms.filter { $0.kind.hasSuffix(".function.constructor") }
    if !ctors.isEmpty {
      return ctors.allSatisfy { $0.moduleName.map { modules.contains($0) } ?? false }
    }
    if sym.moduleName.map({ modules.contains($0) }) ?? false {
      return true
    }
    if allowedSugarTypeAlias && sym.kind.hasSuffix(".typealias") {
      let usrs = session.constructorRefUSRs(at: offset)
      return !usrs.isEmpty && usrs.allSatisfy(Self.isStdlibCollectionConstructorUSR)
    }
    return false
  }

  static func isStdlibCollectionConstructorUSR(_ usr: String) -> Bool {
    usr == "s:S2ayxGycfc"
      || usr == "s:S2Dyxq_Gycfc"
      || usr == "s:S2hyxGycfc"
      || usr == "s:Sa9repeating5countSayxGx_Sitcfc"
      || usr.hasPrefix("s:Say")
      || usr.hasPrefix("s:Sas")
      || usr.hasPrefix("s:SDs")
      || usr.hasPrefix("s:Shy")
      || usr.hasPrefix("s:Shs")
      || usr.hasPrefix("s:Sls")
      || usr.hasPrefix("s:Sms")
      || usr.hasPrefix("s:STs")
  }

  func isStdlibSugarConstructorCall(_ call: FunctionCallExprSyntax,
    allowedArgLabelModules: Set<String> = ["Swift"]) -> Bool {
    let offset = call.calledExpression.positionAfterSkippingLeadingTrivia.utf8Offset
    let usrs = session.constructorRefUSRs(at: offset)
    guard !usrs.isEmpty, usrs.allSatisfy(Self.isStdlibCollectionConstructorUSR) else { return false }
    if let firstLabel = call.arguments.first?.label,
      let sym = try? session.symbol(at: firstLabel.positionAfterSkippingLeadingTrivia.utf8Offset),
      sym.kind.hasSuffix(".function.constructor") {
      return sym.moduleName.map { allowedArgLabelModules.contains($0) } ?? false
    }
    return true
  }

  func isSwiftStdlibCallee(_ callee: ExprSyntax, named expectedName: String) throws -> Bool {
    guard let token = staticCalleeToken(callee, named: expectedName) else { return false }
    return try isStdlibSymbol(at: token, modules: ["Swift"])
  }
}

struct OrderedOperand {
  let tag: String
  let expression: VerificationExpression
  let alwaysBind: Bool

  init(_ tag: String, _ expression: VerificationExpression, alwaysBind: Bool = false) {
    self.tag = tag
    self.expression = expression
    self.alwaysBind = alwaysBind
  }
}

/// Encapsulates a recognized `base.op(args...)` member call so stdlib recognizers
/// cannot inspect raw receiver/argument syntax and accidentally drop or reorder an
/// operand. Every lowering method accounts for both the receiver and every argument.
struct MatchedMemberCall {
  let op: String
  let token: TokenSyntax
  let argCount: Int
  let argLabels: [String?]
  let offset: Int
  private let base: ExprSyntax
  private let args: [LabeledExprSyntax]

  fileprivate init?(call: FunctionCallExprSyntax, allowClosures: Bool) {
    guard (allowClosures || (call.trailingClosure == nil && call.additionalTrailingClosures.isEmpty)),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base else { return nil }
    let argList = Array(call.arguments)
    self.op = member.declName.baseName.text
    self.token = member.declName.baseName
    self.argCount = argList.count
    self.argLabels = argList.map { $0.label?.text }
    self.offset = call.positionAfterSkippingLeadingTrivia.utf8Offset
    self.base = base
    self.args = argList
  }

  func hasStaticTypeReceiver(in translator: ExpressionTranslator) -> Bool {
    translator.isStaticTypeQualifier(base)
  }

  func resolveReceiver(in translator: ExpressionTranslator) throws -> VerificationExpression {
    try translator.memberReceiver(base)
  }

  func resolveDictionaryKeysReceiver(in translator: ExpressionTranslator) throws -> (dict: VerificationExpression, keysToken: TokenSyntax)? {
    guard let keysMember = base.as(MemberAccessExprSyntax.self),
      keysMember.declName.baseName.text == "keys",
      let dictBase = keysMember.base else { return nil }
    let dict = try translator.memberReceiver(dictBase)
    return (dict, keysMember.declName.baseName)
  }

  func lowerStaticOneArg(
    in translator: ExpressionTranslator,
    expected: VerificationType? = nil,
    body: (VerificationExpression) throws -> VerificationExpression?
  ) throws -> VerificationExpression? {
    guard args.count == 1 else { return nil }
    let arg = try expected.map { try translator.expression(args[0].expression, expected: $0) }
      ?? translator.expression(args[0].expression)
    return try body(arg)
  }

  func lowerBuiltin(
    _ builtin: BuiltinOp,
    in translator: ExpressionTranslator,
    receiver: VerificationExpression,
    argTypes: [VerificationType?],
    resultType: VerificationType
  ) throws -> VerificationExpression {
    guard args.count == argTypes.count else {
      throw TranslationError("Internal error: argument count mismatch lowering '\(op)'")
    }
    let loweredArgs = try zip(args, argTypes).map { arg, expected in
      try expected.map { try translator.expression(arg.expression, expected: $0) }
        ?? translator.expression(arg.expression)
    }
    return try translator.emitBuiltin(builtin, [receiver] + loweredArgs, resultType)
  }

  func lowerOrdered(
    in translator: ExpressionTranslator,
    receiver: VerificationExpression,
    argTypes: [VerificationType?],
    alwaysBind: Bool = false,
    body: (VerificationExpression, [VerificationExpression]) throws -> VerificationExpression
  ) throws -> VerificationExpression {
    guard args.count == argTypes.count else {
      throw TranslationError("Internal error: argument count mismatch lowering '\(op)'")
    }
    let loweredArgs = try zip(args, argTypes).map { arg, expected in
      try expected.map { try translator.expression(arg.expression, expected: $0) }
        ?? translator.expression(arg.expression)
    }
    let operands = [OrderedOperand("recv", receiver, alwaysBind: alwaysBind)]
      + loweredArgs.enumerated().map { OrderedOperand("arg\($0.offset)", $0.element, alwaysBind: alwaysBind) }
    return try translator.evalInOrder(operands, offset: offset) { handles in
      try body(handles[0], Array(handles.dropFirst()))
    }
  }

  func lowerOptionalCount(
    in translator: ExpressionTranslator,
    receiver: VerificationExpression,
    allowEmpty: Bool,
    builtin: BuiltinOp,
    resultType: VerificationType
  ) throws -> VerificationExpression? {
    let countExpr: VerificationExpression
    if allowEmpty && args.isEmpty {
      countExpr = .integer("1")
    } else if args.count == 1, args[0].label == nil {
      countExpr = try translator.expression(args[0].expression, expected: .int)
    } else {
      return nil
    }
    return try translator.emitBuiltin(builtin, [receiver, countExpr], resultType)
  }

  func lowerOneArgCustom(
    in translator: ExpressionTranslator,
    receiver: VerificationExpression,
    translateArg: (ExprSyntax) throws -> VerificationExpression?,
    body: (VerificationExpression, VerificationExpression) throws -> VerificationExpression?
  ) throws -> VerificationExpression? {
    guard args.count == 1, let argVal = try translateArg(args[0].expression) else { return nil }
    return try body(receiver, argVal)
  }
}

extension ExpressionTranslator {
  /// Constructs a `.builtin` IR node while enforcing its `BuiltinDescriptor` arity and text-profile contract.
  func emitBuiltin(
    _ op: BuiltinOp,
    _ operands: [VerificationExpression],
    _ type: VerificationType
  ) throws -> VerificationExpression {
    let desc = op.descriptor
    if let expectedArity = desc.arity, operands.count != expectedArity {
      throw TranslationError("Modeled operation '\(op.rawValue)' expected \(expectedArity) argument(s), got \(operands.count)")
    }
    if desc.textProfile != .none {
      try TextProfile(validating: textProfile).require(op)
    }
    return .builtin(op, operands, type)
  }

  /// Evaluates every operand strictly left-to-right before running `body`, binding
  /// any non-atomic (or `alwaysBind`) operand via `.letIn` so `body` can safely
  /// discard, reorder, or reuse operand handles without dropping traps/throws.
  func evalInOrder(
    _ operands: [OrderedOperand],
    offset: Int,
    body: ([VerificationExpression]) throws -> VerificationExpression
  ) throws -> VerificationExpression {
    var bindings: [(VerificationParameter, VerificationExpression)] = []
    var handles: [VerificationExpression] = []
    handles.reserveCapacity(operands.count)
    for (idx, item) in operands.enumerated() {
      if item.alwaysBind || !item.expression.isPureAtomic {
        let id = "#eval:\(item.tag):\(offset)_\(idx)"
        let param = VerificationParameter(id: id, type: item.expression.type)
        bindings.append((param, item.expression))
        handles.append(.variable(id, item.expression.type))
      } else {
        handles.append(item.expression)
      }
    }
    var result = try body(handles)
    for (param, value) in bindings.reversed() {
      result = .letIn(param, value, result)
    }
    return result
  }

  /// Evaluates `base` before `range` (when `base` is non-atomic) and exposes the
  /// closed-range `[lowerBound, upperBound + 1)` bounds without evaluating `range` twice.
  func withOrderedClosedRange(
    base: VerificationExpression,
    range: VerificationExpression,
    baseOffset: Int,
    rangeID: String,
    body: (VerificationExpression, VerificationExpression, VerificationExpression) -> VerificationExpression
  ) -> VerificationExpression {
    let rParam = VerificationParameter(id: rangeID, type: .closedRange(.int))
    let rVar = VerificationExpression.variable(rangeID, .closedRange(.int))
    let lo = VerificationExpression.builtin(.rangeLowerBound, [rVar], .int)
    let hi = VerificationExpression.binary("+", .builtin(.rangeUpperBound, [rVar], .int), .integer("1"), .int)
    func inner(_ b: VerificationExpression) -> VerificationExpression {
      .letIn(rParam, range, body(b, lo, hi))
    }
    if base.isPureAtomic { return inner(base) }
    let baseID = "#eval:base:\(baseOffset)"
    return .letIn(VerificationParameter(id: baseID, type: base.type), base, inner(.variable(baseID, base.type)))
  }

  func matchMemberCall(_ call: FunctionCallExprSyntax, allowClosures: Bool = false) -> MatchedMemberCall? {
    MatchedMemberCall(call: call, allowClosures: allowClosures)
  }

  func integerConversionCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let (targetType, isOptional): (VerificationType, Bool)
    if case .optional(let inner) = type { (targetType, isOptional) = (inner, true) }
    else { (targetType, isOptional) = (type, false) }
    guard let targetName = integerSwiftName(targetType),
      try isSwiftStdlibCallee(call.calledExpression, named: targetName) else { return nil }
    let args = Array(call.arguments)
    if isOptional {
      if args.count == 2, args[0].label == nil, args[1].label?.text == "radix" {
        let inner = try expression(args[0].expression)
        guard inner.type == .text else { return nil }
        let radixExpr = try expression(args[1].expression, expected: .int)
        try TextProfile(validating: textProfile).require(.textParseIntRadix)
        return .builtin(.textParseIntRadix, [inner, radixExpr], type)
      }
      guard args.count == 1 else { return nil }
      if args[0].label?.text == "exactly" {
        let inner = try expression(args[0].expression)
        guard inner.type.isIntegerLike else {
          throw TranslationError("\(targetName)(exactly:) conversion requires a modeled integer argument")
        }
        return .builtin(.fixedExactly, [inner], type)
      }
      if args[0].label == nil {
        let inner = try expression(args[0].expression)
        guard inner.type == .text else { return nil }
        try TextProfile(validating: textProfile).require(.textParseInt)
        return .builtin(.textParseInt, [inner], type)
      }
      return nil
    }
    guard args.count == 1 else { return nil }
    let argument = args[0]
    if argument.label?.text == "bitPattern" {
      let inner = try expression(argument.expression)
      let validPair: Bool = switch (type, inner.type) {
      case (.fixedInt(.uint64), .fixedInt(.int64)), (.fixedInt(.int64), .fixedInt(.uint64)),
           (.fixedInt(.uint32), .fixedInt(.int32)), (.fixedInt(.int32), .fixedInt(.uint32)),
           (.fixedInt(.uint), .int), (.int, .fixedInt(.uint)): true
      default: false
      }
      guard validPair else {
        throw TranslationError("\(targetName)(bitPattern:) requires a matching-width opposite-signedness integer argument")
      }
      return .builtin(.fixedBitPattern, [inner], type)
    }
    if argument.label?.text == "truncatingIfNeeded" {
      let inner = try expression(argument.expression)
      guard inner.type.isIntegerLike else {
        throw TranslationError("\(targetName)(truncatingIfNeeded:) requires a modeled integer argument")
      }
      return inner.type == type ? inner : .builtin(.fixedTruncatingIfNeeded, [inner], type)
    }
    if type == .uint8, let ascii = try uint8AsciiConstant(call) { return ascii }
    guard argument.label == nil else { return nil }
    if let lit = argument.expression.as(IntegerLiteralExprSyntax.self),
      let digits = parseIntegerLiteralDigits(lit.literal.text) {
      return type == .int ? .integer(digits) : .typedInteger(digits, type)
    }
    let inner = try expression(argument.expression)
    guard inner.type.isIntegerLike else {
      throw TranslationError("\(targetName)(_:) conversion requires a modeled integer argument")
    }
    if inner.type == type { return inner }
    let op: BuiltinOp = type == .uint8 ? .uint8Convert : (type == .int ? .intConvert : .fixedConvert)
    return .builtin(op, [inner], type)
  }

  func uint8AsciiConstant(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let argument = call.arguments.first,
      argument.label?.text == "ascii",
      try isSwiftStdlibCallee(call.calledExpression, named: "UInt8"),
      let lit = argument.expression.as(StringLiteralExprSyntax.self),
      lit.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) }),
      let value = lit.representedLiteralValue,
      value.unicodeScalars.count == 1,
      let scalar = value.unicodeScalars.first, scalar.isASCII else {
      return nil
    }
    return .typedInteger(String(scalar.value), .uint8)
  }

  func externCallArguments(_ call: FunctionCallExprSyntax,
    sig: FunctionSignature, specs: [ExternParamSpec]) throws -> [VerificationExpression] {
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
            try validateIgnoredExternArgument(supplied.expression, spec: spec, sig: sig)
          }
          argIdx += 1
          continue
        }
      }
      if spec.isModeled, let expected = spec.type {
        guard let defaultExpr = spec.defaultExpr, let declSession = sig.declSession else {
          throw TranslationError("Extern call is missing required modeled argument '\(spec.label ?? "_")'")
        }
        var defTranslator = subtranslator(session: declSession, generics: Set(sig.generics))
        defTranslator.inSpecification = inSpecification
        modeled.append(try defTranslator.expression(defaultExpr, expected: expected))
      } else {
        guard spec.defaultExpr != nil else {
          throw TranslationError("Extern call is missing required argument '\(spec.label ?? "_")'")
        }
        guard spec.hasSafeOmittedDefault else {
          throw TranslationError(
            "Omitted default argument for //@ extern parameter '\(spec.label ?? "_")' must be a compile-time literal or source-location macro (#fileID, #line, etc.)")
        }
      }
    }
    guard argIdx == callArgs.count else {
      throw TranslationError("Extern call has unmatched arguments")
    }
    return modeled
  }

  func integerRandomCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard type.isIntegerLike, !inSpecification,
      let matched = matchMemberCall(call),
      matched.op == "random", matched.argLabels == ["in"],
      matched.hasStaticTypeReceiver(in: self), try isStdlibSymbol(at: matched.token) else { return nil }
    return try matched.lowerStaticOneArg(in: self) { rangeExpr in
      switch rangeExpr.type {
      case .range(let elem) where elem == type: return try emitBuiltin(.intRandomInRange, [rangeExpr], type)
      case .closedRange(let elem) where elem == type: return try emitBuiltin(.intRandomInClosedRange, [rangeExpr], type)
      default: return nil
      }
    }
  }

  func integerMethodCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard let matched = matchMemberCall(call), matched.argCount == 1,
      ["addingReportingOverflow", "subtractingReportingOverflow", "advanced", "isMultiple"].contains(matched.op) else { return nil }
    let receiver = try matched.resolveReceiver(in: self)
    guard receiver.type.isIntegerLike, try isStdlibSymbol(at: matched.token) else { return nil }
    switch matched.op {
    case "isMultiple" where matched.argLabels == ["of"] && type == .bool:
      return try matched.lowerBuiltin(.intIsMultiple, in: self, receiver: receiver, argTypes: [receiver.type], resultType: .bool)
    case "advanced" where matched.argLabels == ["by"] && type == receiver.type:
      return try matched.lowerBuiltin(.fixedAdvanced, in: self, receiver: receiver, argTypes: [.int], resultType: type)
    case "addingReportingOverflow", "subtractingReportingOverflow":
      guard matched.argLabels == [nil], type == .tuple([receiver.type, .bool]) else { return nil }
      let builtin: BuiltinOp = matched.op == "addingReportingOverflow" ? .fixedAddOverflow : .fixedSubOverflow
      return try matched.lowerBuiltin(builtin, in: self, receiver: receiver, argTypes: [receiver.type], resultType: type)
    default: return nil
    }
  }

  func rangeMethodCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard type == .bool, let matched = matchMemberCall(call),
      matched.op == "contains", matched.argLabels == [nil] else { return nil }
    let receiver = try matched.resolveReceiver(in: self)
    let rangeOp: (elem: VerificationType, builtin: BuiltinOp)? = switch receiver.type {
    case .range(let elem) where elem.isIntegerLike: (elem, .rangeContains)
    case .closedRange(let elem) where elem.isIntegerLike: (elem, .closedRangeContains)
    default: nil
    }
    guard let rangeOp, try isStdlibSymbol(at: matched.token) else { return nil }
    return try matched.lowerBuiltin(rangeOp.builtin, in: self, receiver: receiver, argTypes: [rangeOp.elem], resultType: .bool)
  }

  func dataCallExpression(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    if type == .data, let token = staticCalleeToken(call.calledExpression, named: "Data") {
      if let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
        let ctorSym = ([binding] + binding.secondarySymbols).first(where: { signaturesByID[$0.usr]?.isInitializer == true }),
        let sig = signaturesByID[ctorSym.usr],
        (!sig.isFailableInit || implicitUnwraps.contains(sig.id)),
        sig.ownerTypeID == "#ext:Foundation.Data" {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure initializers are callable in specifications")
        }
        let fnType = try compilerFunctionType(call.calledExpression)
        let args = try matchCallArguments(call, sig: sig, fnType: fnType)
        return sig.isFailableInit
          ? .builtin(.optionalValue, [.call(sig.id, args, .optional(.data))], .data)
          : .call(sig.id, args, .data)
      }
      guard isStdlibConstructor(at: token, modules: ["Foundation", "Swift"]) else {
        throw TranslationError("Data initializer is not a modeled Foundation.Data constructor")
      }
      if let initExpr = try stdlibDataInitExpression(call) { return initExpr }
    }
    guard let matched = matchMemberCall(call) else { return nil }
    if matched.op == "starts", type == .bool, matched.argLabels == ["with"] {
      let receiver = try matched.resolveReceiver(in: self)
      guard receiver.type == .data, try isStdlibSymbol(at: matched.token, modules: ["Swift", "Foundation"]) else { return nil }
      return try matched.lowerOneArgCustom(in: self, receiver: receiver, translateArg: { try expression($0) }) { recv, other in
        guard other.type == .data else { return nil }
        return try emitBuiltin(.dataStartsWith, [recv, other], .bool)
      }
    }
    guard type == .data, (matched.op == "prefix" || matched.op == "dropFirst") else { return nil }
    let receiver = try matched.resolveReceiver(in: self)
    guard receiver.type == .data else { return nil }
    try requireStdlibSymbol(at: matched.token, modules: ["Swift", "Foundation"], description: "Data.\(matched.op)")
    return try matched.lowerOptionalCount(in: self, receiver: receiver, allowEmpty: matched.op == "dropFirst",
      builtin: matched.op == "prefix" ? .dataPrefix : .dataDropFirst, resultType: .data)
  }

  func sequenceContains(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard let matched = matchMemberCall(call), matched.argCount == 1 else { return nil }
    let isFirstIndex = matched.op == "firstIndex" && type == .optional(.int) && matched.argLabels == ["of"]
    let isContains = matched.op == "contains" && type == .bool && matched.argLabels == [nil]
    guard isFirstIndex || isContains else { return nil }
    let sequence = try matched.resolveReceiver(in: self)
    guard case .sequence(let element) = sequence.type else { return nil }
    let opDesc = isFirstIndex ? "firstIndex(of:)" : "contains"
    guard try isStdlibSymbol(at: matched.token) else {
      throw TranslationError("\(opDesc) is not the Swift standard-library Array operation")
    }
    guard supportsEquality(element, nominals: nominals, equatableGenerics: equatableGenerics) else {
      throw TranslationError("Array.\(opDesc) requires an element type with supported equality")
    }
    if element == .text { try TextProfile(validating: textProfile).require(.textEqual) }
    if isFirstIndex {
      let paramID = "#firstIndex-elem:\(matched.offset)"
      return try matched.lowerOrdered(in: self, receiver: sequence, argTypes: [element], alwaysBind: true) { seqRef, a in
        let eqBody: VerificationExpression = element == .text
          ? .builtin(.textEqual, [.variable(paramID, element), a[0]], .bool)
          : .binary("==", .variable(paramID, element), a[0], .bool)
        return .collectionClosure(.firstIndexWhere, sequence: seqRef,
          parameter: VerificationParameter(id: paramID, type: element), body: eqBody, type: .optional(.int))
      }
    }
    return try matched.lowerBuiltin(element == .text ? .textSequenceContains : .arrayContains,
      in: self, receiver: sequence, argTypes: [element], resultType: .bool)
  }

  private func isStdlibArrayConstructorCall(_ call: FunctionCallExprSyntax) -> Bool {
    if call.calledExpression.is(ArrayExprSyntax.self) {
      return isStdlibSugarConstructorCall(call)
    }
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    guard let token = staticCalleeToken(callee, named: "Array") else { return false }
    return isStdlibConstructor(at: token, modules: ["Swift"])
  }

  private func arraySliceMethodCall(
    _ call: FunctionCallExprSyntax,
    element: VerificationType,
    allowSliceReceiver: Bool,
    resultType: VerificationType
  ) throws -> VerificationExpression? {
    guard let matched = matchMemberCall(call) else { return nil }
    let arraySliceOp: BuiltinOp
    switch matched.op {
    case "dropFirst": arraySliceOp = .arrayDropFirst
    case "prefix": arraySliceOp = .arrayPrefix
    case "suffix": arraySliceOp = .arraySuffix
    default: return nil
    }
    guard try isStdlibSymbol(at: matched.token) else { return nil }
    let seq = try matched.resolveReceiver(in: self)
    let matchesElem = switch seq.type {
    case .sequence(let e): e == element
    case .arraySlice(let e): allowSliceReceiver && e == element
    default: false
    }
    guard matchesElem else { return nil }
    return try matched.lowerOptionalCount(in: self, receiver: seq, allowEmpty: matched.op == "dropFirst",
      builtin: arraySliceOp, resultType: resultType)
  }

  func arraySliceExpression(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    // ArraySlice.dropFirst / prefix / suffix returning ArraySlice<T>
    if case .arraySlice(let element) = type,
      let sliceExpr = try arraySliceMethodCall(call, element: element, allowSliceReceiver: true, resultType: type) {
      return sliceExpr
    }
    // [T]() / Array<T>() / Array(repeating:count:) / Array(slice)
    guard case .sequence(let element) = type, isStdlibArrayConstructorCall(call) else { return nil }
    if call.arguments.isEmpty {
      return .array([], type)
    }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    if call.arguments.count == 2 {
      let args = Array(call.arguments)
      if args[0].label?.text == "repeating", args[1].label?.text == "count" {
        let repeated = try expression(args[0].expression, expected: element)
        let count = try expression(args[1].expression, expected: .int)
        return try emitBuiltin(.arrayRepeating, [repeated, count], type)
      }
      return nil
    }
    guard call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else { return nil }
    let inner = arg.expression
    if let sliceCall = inner.as(FunctionCallExprSyntax.self),
      let sliceExpr = try arraySliceMethodCall(sliceCall, element: element, allowSliceReceiver: false, resultType: type) {
      return sliceExpr
    }
    if let sub = inner.as(SubscriptCallExprSyntax.self),
      sub.arguments.count == 1, let rangeArg = sub.arguments.first, rangeArg.label == nil,
      let rangeExpr = rangeArg.expression.as(InfixOperatorExprSyntax.self),
      let rangeOp = rangeExpr.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
      rangeOp == "..<" || rangeOp == "..." {
      let seq = try memberReceiver(sub.calledExpression)
      guard case .sequence(let seqElem) = seq.type, seqElem == element else { return nil }
      try requireStdlibSymbol(at: sub.leftSquare, modules: ["Swift"], description: "Array range subscript")
      let lo = try expression(rangeExpr.leftOperand, expected: .int)
      let hiRaw = try expression(rangeExpr.rightOperand, expected: .int)
      if rangeOp == "..." {
        let rID = "#arr-init-crange:\(rangeArg.expression.positionAfterSkippingLeadingTrivia.utf8Offset)"
        return withOrderedClosedRange(
          base: seq,
          range: .builtin(.closedRangeMake, [lo, hiRaw], .closedRange(.int)),
          baseOffset: sub.positionAfterSkippingLeadingTrivia.utf8Offset,
          rangeID: rID
        ) { seqRef, loBound, hiBound in
          .slice(seqRef, loBound, hiBound, type)
        }
      }
      return .slice(seq, lo, hiRaw, type)
    }
    let innerType = try compilerType(inner)
    if element == .character && innerType == .text {
      let strVal = try expression(inner, expected: .text)
      return try emitBuiltin(.textChars, [strVal], type)
    }
    if element == .uint8 && innerType == .data {
      let dataVal = try expression(inner, expected: .data)
      return try emitBuiltin(.dataBytes, [dataVal], type)
    }
    if innerType == .arraySlice(element) || innerType == .sequence(element) {
      let sliceVal = try expression(inner)
      return try emitBuiltin(.arrayFromSlice, [sliceVal], type)
    }
    return nil
  }

  func stringMethodCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    // String(substring) / String(string) / Substring(string) / String(character)
    if type == .text, call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil,
      let token = staticCalleeToken(call.calledExpression),
      (token.text == "String" || token.text == "Substring"),
      isStdlibConstructor(at: token, modules: ["Swift"]) {
      let inner = try expression(arg.expression)
      if inner.type == .text {
        // Materialize a distinct expression identity so `sub[String(sub).startIndex]`
        // cannot alias `sub`'s index provenance (SI-09).
        let copyID = "#text-copy:\(call.positionAfterSkippingLeadingTrivia.utf8Offset)"
        return .letIn(VerificationParameter(id: copyID, type: .text), inner, .variable(copyID, .text))
      }
      if token.text == "String", inner.type == .character {
        return try emitBuiltin(.textFromChar, [inner], .text)
      }
      return nil
    }
    guard let matched = matchMemberCall(call) else { return nil }
    switch matched.op {
    case "uppercased", "lowercased":
      guard type == .text, matched.argCount == 0 else { return nil }
      let receiver = try matched.resolveReceiver(in: self)
      guard receiver.type == .text, try isStdlibSymbol(at: matched.token, modules: ["Swift", "Foundation"]) else { return nil }
      return try matched.lowerBuiltin(matched.op == "uppercased" ? .textUppercased : .textLowercased,
        in: self, receiver: receiver, argTypes: [], resultType: .text)
    case "distance":
      guard type == .int, matched.argLabels == ["from", "to"] else { return nil }
      let receiver = try matched.resolveReceiver(in: self)
      guard case .sequence = receiver.type, try isStdlibSymbol(at: matched.token) else { return nil }
      return try matched.lowerOrdered(in: self, receiver: receiver, argTypes: [.int, .int]) { _, a in
        .binary("-", a[1], a[0], .int)
      }
    case "index":
      if type == .int, matched.argLabels == [nil, "offsetBy"] {
        let receiver = try matched.resolveReceiver(in: self)
        guard case .sequence = receiver.type, try isStdlibSymbol(at: matched.token) else { return nil }
        return try matched.lowerOrdered(in: self, receiver: receiver, argTypes: [.int, .int]) { _, a in
          .binary("+", a[0], a[1], .int)
        }
      }
      if type == .int, matched.argLabels == ["after"] {
        let receiver = try matched.resolveReceiver(in: self)
        guard case .sequence = receiver.type, try isStdlibSymbol(at: matched.token) else { return nil }
        return try matched.lowerOrdered(in: self, receiver: receiver, argTypes: [.int]) { _, a in
          .binary("+", a[0], .integer("1"), .int)
        }
      }
      if type == .textIndex, matched.argLabels == [nil, "offsetBy"] {
        let receiver = try matched.resolveReceiver(in: self)
        guard receiver.type == .text, try isStdlibSymbol(at: matched.token) else { return nil }
        return try matched.lowerBuiltin(.textIndexOffset, in: self, receiver: receiver,
          argTypes: [.textIndex, .int], resultType: .textIndex)
      }
      return nil
    case "dropFirst", "dropLast", "prefix":
      guard type == .text else { return nil }
      let receiver = try matched.resolveReceiver(in: self)
      guard receiver.type == .text, try isStdlibSymbol(at: matched.token) else { return nil }
      let builtinOp: BuiltinOp = matched.op == "dropFirst" ? .textDropFirst : (matched.op == "dropLast" ? .textDropLast : .textPrefix)
      return try matched.lowerOptionalCount(in: self, receiver: receiver, allowEmpty: matched.op != "prefix",
        builtin: builtinOp, resultType: .text)
    case "starts", "hasPrefix", "hasSuffix":
      let expectedLabel: String? = matched.op == "starts" ? "with" : nil
      guard type == .bool, matched.argLabels == [expectedLabel] else { return nil }
      let receiver = try matched.resolveReceiver(in: self)
      guard receiver.type == .text else { return nil }
      let modules: Set<String> = matched.op == "starts" ? ["Swift"] : ["Swift", "Foundation"]
      guard try isStdlibSymbol(at: matched.token, modules: modules) else { return nil }
      let builtinOp: BuiltinOp = matched.op == "hasSuffix" ? .textHasSuffix : .textHasPrefix
      return try matched.lowerBuiltin(builtinOp, in: self, receiver: receiver, argTypes: [.text], resultType: .bool)
    default:
      return nil
    }
  }

  func verifiedMemberCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self) else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let sig = signaturesByID[binding.usr] else { return nil }
    let receiver: VerificationExpression?
    if sig.isStatic {
      if let base = member.base {
        guard isStaticTypeQualifier(base) else {
          throw TranslationError("Static method call requires a static type qualifier")
        }
      }
      receiver = nil
    } else {
      guard let base = member.base else {
        throw TranslationError("Instance method call requires a receiver")
      }
      receiver = try memberReceiver(base)
    }
    return try invokeVerifiedSignature(sig, call: call, calleeSyntax: member, receiver: receiver, resultType: type)
  }

  func translateTryExpression(_ tryExpr: TryExprSyntax) throws -> VerificationExpression {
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
      if containsTryPropagate(resultExpr) {
        throw TranslationError("Nested throwing subexpressions inside 'try?' are unsupported")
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

  private func externErrorInitSignature(_ call: FunctionCallExprSyntax) -> FunctionSignature? {
    let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
    guard let token = callee.as(DeclReferenceExprSyntax.self)?.baseName
      ?? callee.as(MemberAccessExprSyntax.self)?.declName.baseName,
      let binding = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
      let ctorSym = ([binding] + binding.secondarySymbols).first(where: {
        guard let sig = signaturesByID[$0.usr] else { return false }
        return sig.isInitializer && sig.isExtern && sig.resultType == .anyError
      }) else {
      return nil
    }
    return signaturesByID[ctorSym.usr]
  }

  func isExternErrorInitCall(_ call: FunctionCallExprSyntax) -> Bool {
    externErrorInitSignature(call) != nil
  }

  func externErrorInitCall(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard let sig = externErrorInitSignature(call), let externSpecs = sig.externParamSpecs else {
      return nil
    }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Extern error initializer does not accept trailing closures")
    }
    guard !inSpecification || pureFunctions.contains(sig.id) else {
      throw TranslationError("Only verified pure extern error initializers are callable in specifications")
    }
    let args = try externCallArguments(call, sig: sig, specs: externSpecs)
    return .call(sig.id, args, .anyError)
  }

  private func resolvePropagatedErrorType(failureType: VerificationType, mismatchMessage: String) throws -> VerificationType {
    if inTryOptional { return failureType }
    if currentErrorType == failureType { return failureType }
    if currentErrorType == .anyError { return .anyError }
    throw TranslationError(mismatchMessage)
  }

  func resultGetCall(_ call: FunctionCallExprSyntax,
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
    let targetError = try resolvePropagatedErrorType(
      failureType: failureType,
      mismatchMessage: "Result.get() error type does not match enclosing throws/do-catch error type"
    )
    guard successType == type else {
      throw TranslationError("Result.get() success type mismatch")
    }
    return .tryPropagate(receiver, successType: successType, errorType: targetError)
  }

  func wrapThrowingCall(calleeID: String, sourceName: String,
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
    let targetError = try resolvePropagatedErrorType(
      failureType: resolvedError,
      mismatchMessage: "Thrown error type from '\(sourceName)' does not match enclosing throws/do-catch error type"
    )
    let rawCall = VerificationExpression.call(calleeID, arguments, .result(success: successType, failure: resolvedError))
    return .tryPropagate(rawCall, successType: successType, errorType: targetError)
  }

  func setOrDictionaryCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    // [K: V]() / Dictionary<K, V>() / MyDictAlias()
    if case .dictionary = type, call.arguments.isEmpty {
      let isEmptyDictCtor: Bool
      if call.calledExpression.is(DictionaryExprSyntax.self) {
        isEmptyDictCtor = isStdlibSugarConstructorCall(call)
      } else {
        let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
        if let token = staticCalleeToken(callee) {
          isEmptyDictCtor = isStdlibConstructor(at: token, modules: ["Swift"], allowedSugarTypeAlias: true)
        } else {
          isEmptyDictCtor = false
        }
      }
      if isEmptyDictCtor {
        return .builtin(.dictionaryLiteral, [], type)
      }
    }
    // Set() / Set(seq) / Set(dict.keys) / SetAlias(...)
    if case .set(let element) = type {
      let callee = call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression ?? call.calledExpression
      let calleeToken = callee.as(DeclReferenceExprSyntax.self)?.baseName
        ?? (callee.as(MemberAccessExprSyntax.self).flatMap { m -> TokenSyntax? in
          guard let b = m.base, isStaticTypeQualifier(b), b.trimmedDescription == "Swift" else { return nil }
          return m.declName.baseName
        })
      let isSetCtor: Bool
      if let token = calleeToken {
        isSetCtor = isStdlibConstructor(at: token, modules: ["Swift"], allowedSugarTypeAlias: true)
      } else {
        isSetCtor = false
      }
      if isSetCtor {
        guard element == .data || supportsHashability(element, nominals: nominals, hashableGenerics: hashableGenerics) else {
          throw TranslationError("Set requires a Hashable element type")
        }
        if call.arguments.isEmpty { return .builtin(.setLiteral, [], type) }
        if call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
          if let member = arg.expression.as(MemberAccessExprSyntax.self),
            member.declName.baseName.text == "keys", let base = member.base,
            try isStdlibSymbol(at: member.declName.baseName, modules: ["Swift"]) {
            let dict = try memberReceiver(base)
            if case .dictionary(let k, _) = dict.type, k == element {
              return .builtin(.dictionaryKeys, [dict], type)
            }
          }
          let seq = try expression(arg.expression, expected: .sequence(element))
          if case .array(let elems, _) = seq {
            return .builtin(.setLiteral, elems, type)
          }
          return .builtin(.setFromSeq, [seq], type)
        }
      }
    }
    guard let matched = matchMemberCall(call), matched.argCount == 1 else { return nil }
    // dict.keys.contains(k)
    if matched.op == "contains", type == .bool, matched.argLabels == [nil],
      let (dict, keysToken) = try matched.resolveDictionaryKeysReceiver(in: self) {
      if case .dictionary(let keyType, _) = dict.type {
        try requireStdlibSymbol(at: keysToken, modules: ["Swift"], description: "Dictionary.keys")
        try requireStdlibSymbol(at: matched.token, modules: ["Swift"], description: "Dictionary.Keys.contains")
        return try matched.lowerBuiltin(.dictionaryContains, in: self, receiver: dict,
          argTypes: [keyType], resultType: .bool)
      }
    }
    let setOps: [String: (label: String?, builtin: BuiltinOp, returnsBool: Bool)] = [
      "contains": (nil, .setContains, true),
      "isSubset": ("of", .setIsSubset, true),
      "isSuperset": ("of", .setIsSuperset, true),
      "isStrictSubset": ("of", .setIsStrictSubset, true),
      "isStrictSuperset": ("of", .setIsStrictSuperset, true),
      "isDisjoint": ("with", .setIsDisjoint, true),
      "union": (nil, .setUnion, false),
      "intersection": (nil, .setIntersection, false),
      "subtracting": (nil, .setSubtracting, false),
    ]
    guard let spec = setOps[matched.op], matched.argLabels == [spec.label], (!spec.returnsBool || type == .bool) else { return nil }
    let receiver = try matched.resolveReceiver(in: self)
    guard case .set(let element) = receiver.type else { return nil }
    guard try isStdlibSymbol(at: matched.token) else {
      throw TranslationError("\(matched.op) is not the Swift.Set standard-library operation")
    }
    if matched.op == "contains" {
      return try matched.lowerBuiltin(.setContains, in: self, receiver: receiver, argTypes: [element], resultType: .bool)
    }
    return try matched.lowerOneArgCustom(
      in: self,
      receiver: receiver,
      translateArg: { try setOperandExpression($0, setType: receiver.type, elementType: element, operation: matched.op) },
      body: { recv, rhsSet in try emitBuiltin(spec.builtin, [recv, rhsSet], spec.returnsBool ? .bool : receiver.type) }
    )
  }

  private func setOperandExpression(
    _ expr: ExprSyntax,
    setType: VerificationType,
    elementType: VerificationType,
    operation: String
  ) throws -> VerificationExpression {
    let rhsRaw = try expression(expr)
    if rhsRaw.type == setType {
      return rhsRaw
    }
    if rhsRaw.type == .sequence(elementType) {
      if case .array(let elems, _) = rhsRaw {
        return .builtin(.setLiteral, elems, setType)
      }
      return .builtin(.setFromSeq, [rhsRaw], setType)
    }
    throw TranslationError("Set.\(operation) requires a Set or Array of matching element type")
  }

  /// Extracts a trailing or inline closure argument from `call`, optionally
  /// preceded by `leadingArgs` unlabeled value arguments.
  func extractInlineClosure(
    _ call: FunctionCallExprSyntax,
    leadingArgs: Int = 0,
    label: String? = nil
  ) -> (leading: [ExprSyntax], closure: ClosureExprSyntax)? {
    guard call.additionalTrailingClosures.isEmpty else { return nil }
    let args = Array(call.arguments)
    if let trailing = call.trailingClosure {
      guard args.count == leadingArgs, args.allSatisfy({ $0.label == nil }) else { return nil }
      return (args.map(\.expression), trailing)
    }
    guard args.count == leadingArgs + 1,
      args.prefix(leadingArgs).allSatisfy({ $0.label == nil }),
      args[leadingArgs].label?.text == label,
      let inline = args[leadingArgs].expression.as(ClosureExprSyntax.self) else {
      return nil
    }
    return (args.prefix(leadingArgs).map(\.expression), inline)
  }

  func bindClosureParameters(
    _ closure: ClosureExprSyntax,
    types: [VerificationType],
    shorthandIDs: [String],
    operation: String
  ) throws -> (scope: ExpressionTranslator, paramIDs: [String]) {
    precondition(types.count == shorthandIDs.count && (1...2).contains(types.count))
    var scope = self
    if let signature = closure.signature {
      guard signature.capture == nil, signature.attributes.isEmpty, signature.effectSpecifiers == nil else {
        throw TranslationError("\(operation) closure does not support capture lists or effects")
      }
      let tokens: [TokenSyntax]
      if let shorthand = signature.parameterClause?.as(ClosureShorthandParameterListSyntax.self),
        shorthand.count == types.count {
        tokens = shorthand.map(\.name)
      } else if let clause = signature.parameterClause?.as(ClosureParameterClauseSyntax.self),
        clause.parameters.count == types.count {
        tokens = clause.parameters.map { $0.secondName ?? $0.firstName }
      } else {
        let expected = types.count == 1 ? "one parameter or $0" : "two parameters or $0/$1"
        throw TranslationError("\(operation) requires \(expected)")
      }
      guard tokens.allSatisfy({ $0.identifier != nil }) else {
        let expected = types.count == 1 ? "one named parameter" : "two named parameters"
        throw TranslationError("\(operation) requires \(expected)")
      }
      scope.shorthandClosureParam = nil
      scope.shorthandClosureParam2 = nil
      var ids: [String] = []
      for (token, type) in zip(tokens, types) {
        let usr = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset).usr
        scope.variables[usr] = type
        ids.append(usr)
      }
      return (scope, ids)
    }
    scope.shorthandClosureParam = (shorthandIDs[0], types[0])
    scope.shorthandClosureParam2 = types.count == 2 ? (shorthandIDs[1], types[1]) : nil
    return (scope, shorthandIDs)
  }

  private func translateTotalClosure(
    _ closure: ClosureExprSyntax,
    paramTypes: [VerificationType],
    shorthandPrefixes: [String],
    expectedBodyType: VerificationType,
    operation: String
  ) throws -> (params: [VerificationParameter], body: VerificationExpression) {
    guard closure.statements.count == 1, let item = closure.statements.first,
      let bodySyntax = item.item.as(ReturnStmtSyntax.self)?.expression
        ?? item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
      throw TranslationError("\(operation) requires a single-expression closure body")
    }
    let off = closure.positionAfterSkippingLeadingTrivia.utf8Offset
    let shorthandIDs = shorthandPrefixes.map { "\($0):\(off)" }
    var (scope, ids) = try bindClosureParameters(
      closure, types: paramTypes, shorthandIDs: shorthandIDs, operation: operation)
    scope.inSpecification = true
    let bodyExpr: VerificationExpression
    if item.item.as(ReturnStmtSyntax.self) == nil, let switchExpr = bodySyntax.as(SwitchExprSyntax.self) {
      bodyExpr = try scope.specificationSwitchExpression(switchExpr, resultType: expectedBodyType, allowReturnArms: true)
    } else {
      bodyExpr = try scope.expression(bodySyntax, expected: expectedBodyType)
    }
    try requireTotalClosureBody(bodyExpr)
    let params = zip(ids, paramTypes).map { VerificationParameter(id: $0, type: $1) }
    return (params, bodyExpr)
  }

  // Deterministic Swift.Dictionary.merging(_:uniquingKeysWith:) with a pure total combiner.
  func dictionaryMergeExpression(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "merging",
      let base = member.base else { return nil }
    let lhs = try memberReceiver(base)
    guard case .dictionary(_, let valueType) = lhs.type else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else {
      throw TranslationError("merging is not the Swift.Dictionary standard-library operation")
    }
    guard let (leading, closure) = extractInlineClosure(call, leadingArgs: 1, label: "uniquingKeysWith") else {
      throw TranslationError("Dictionary.merging requires one dictionary and one inline combiner closure")
    }
    let rhs = try expression(leading[0], expected: lhs.type)
    let (params, bodyExpr) = try translateTotalClosure(
      closure, paramTypes: [valueType, valueType],
      shorthandPrefixes: ["#merge-lhs", "#merge-rhs"],
      expectedBodyType: valueType, operation: "Dictionary.merging")
    return .dictionaryMerge(
      lhs: lhs, rhs: rhs, leftParam: params[0], rightParam: params[1],
      body: bodyExpr, type: lhs.type)
  }

  // General compositional lowering for total single-expression collection closures:
  // map, filter, allSatisfy, contains(where:), first(where:), firstIndex(where:).
  func zipMapExpression(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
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
    try requireStdlibSymbol(at: member.declName.baseName, modules: ["Swift"], description: "Zip2Sequence.map")
    let zipArgs = Array(zipCall.arguments)
    guard zipArgs[0].label == nil && zipArgs[1].label == nil else { return nil }
    func extractZipSeq(_ exprSyntax: ExprSyntax) throws -> (seq: VerificationExpression, elem: VerificationType)? {
      let raw = try expression(exprSyntax)
      if raw.type == .data { return (.builtin(.dataBytes, [raw], .sequence(.uint8)), .uint8) }
      if case .sequence(let e) = raw.type { return (raw, e) }
      return nil
    }
    guard let (lhsSeq, lhsElem) = try extractZipSeq(zipArgs[0].expression),
      let (rhsSeq, rhsElem) = try extractZipSeq(zipArgs[1].expression) else { return nil }
    guard let (_, closure) = extractInlineClosure(call) else {
      throw TranslationError("zip(...).map requires one inline closure")
    }
    let resultType = try compilerType(ExprSyntax(call))
    guard case .sequence(let mappedElem) = resultType else {
      throw TranslationError("zip(...).map result must be an Array")
    }
    let (params, body) = try translateTotalClosure(
      closure, paramTypes: [lhsElem, rhsElem],
      shorthandPrefixes: ["#zip-lhs", "#zip-rhs"],
      expectedBodyType: mappedElem, operation: "zip(...).map")
    return .zipMap(
      lhs: lhsSeq, rhs: rhsSeq, leftParam: params[0], rightParam: params[1],
      body: body, type: resultType)
  }

  func collectionClosureExpression(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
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
    } else if case .arraySlice(let elem) = receiver.type,
      [.map, .compactMap, .filter, .allSatisfy, .containsWhere, .firstWhere].contains(op) {
      sequence = .builtin(.arrayFromSlice, [receiver], .sequence(elem))
      elementType = elem
    } else if receiver.type == .text, [.map, .compactMap, .filter, .allSatisfy, .containsWhere].contains(op) {
      try TextProfile(validating: textProfile).require(.textChars)
      sequence = .builtin(.textChars, [receiver], .sequence(.character))
      elementType = .character
    } else if isDataReceiver, op == .lastIndexWhere || op == .firstIndexWhere || op == .allSatisfy || op == .containsWhere {
      sequence = .builtin(.dataBytes, [receiver], .sequence(.uint8))
      elementType = .uint8
    } else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" || binding.moduleName == "Foundation" else {
      throw TranslationError(isDataReceiver
        ? "\(opName) is not a modeled Foundation.Data operation"
        : "\(opName) is not the Swift standard-library Array operation")
    }
    guard let (_, closure) = extractInlineClosure(call, label: expectedLabel) else {
      throw TranslationError("Array.\(opName) requires one inline closure")
    }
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
    let (params, bodyExpr) = try translateTotalClosure(
      closure, paramTypes: [elementType],
      shorthandPrefixes: ["#closure-elem"],
      expectedBodyType: expectedBodyType, operation: "Array.\(opName)")
    let param = params[0]
    if isDataReceiver && (op == .firstIndexWhere || op == .lastIndexWhere) {
      let dID = "#data-recv:\(call.positionAfterSkippingLeadingTrivia.utf8Offset)"
      let dParam = VerificationParameter(id: dID, type: .data)
      let dVar = VerificationExpression.variable(dID, .data)
      let shifted = VerificationExpression.collectionClosure(
        op,
        sequence: .builtin(.dataBytes, [dVar], .sequence(.uint8)),
        parameter: param,
        body: bodyExpr,
        type: resultType
      )
      return .letIn(dParam, receiver, .builtin(.dataShiftOptionalIndex, [dVar, shifted], resultType))
    }
    return VerificationExpression.collectionClosure(op, sequence: sequence, parameter: param, body: bodyExpr, type: resultType)
  }

  func removeAllWhereExpression(_ call: FunctionCallExprSyntax, sequence: VerificationExpression,
    elementType: VerificationType, resultType: VerificationType) throws -> VerificationExpression? {
    guard let (_, closure) = extractInlineClosure(call, label: "where") else { return nil }
    let (params, predExpr) = try translateTotalClosure(
      closure, paramTypes: [elementType],
      shorthandPrefixes: ["#closure-elem"],
      expectedBodyType: .bool, operation: "Array.removeAll(where:)")
    return .collectionClosure(.filter, sequence: sequence, parameter: params[0],
      body: .unary("!", predExpr, .bool), type: resultType)
  }

  private func constantRangeOrdered(_ loExpr: VerificationExpression, _ hiExpr: VerificationExpression) -> Bool {
    enum ConstInt {
      case neg(UInt64)
      case nonNeg(UInt64)
      static func le(_ a: ConstInt, _ b: ConstInt) -> Bool {
        switch (a, b) {
        case (.neg(let ma), .neg(let mb)): return ma >= mb
        case (.neg, .nonNeg): return true
        case (.nonNeg, .neg): return false
        case (.nonNeg(let va), .nonNeg(let vb)): return va <= vb
        }
      }
    }
    func parse(_ e: VerificationExpression) -> ConstInt? {
      switch e {
      case .integer(let d), .typedInteger(let d, _):
        guard let v = UInt64(d) else { return nil }
        return .nonNeg(v)
      case .unary("-", let inner, _):
        switch inner {
        case .integer(let d), .typedInteger(let d, _):
          guard let v = UInt64(d) else { return nil }
          return v == 0 ? .nonNeg(0) : .neg(v)
        default: return nil
        }
      default: return nil
      }
    }
    guard let lo = parse(loExpr), let hi = parse(hiExpr) else { return false }
    return ConstInt.le(lo, hi)
  }

  private func requireTotalClosureBody(_ expr: VerificationExpression) throws {
    switch expr {
    case .binary(let op, _, _, _):
      guard op != "/" && op != "%" else {
        throw TranslationError("Potentially trapping division/remainder is not supported inside collection closures")
      }
    case .call(let id, _, _):
      guard pureFunctions.contains(id) else {
        throw TranslationError("Collection closures may call only //@ pure verified functions")
      }
    case .builtin(let op, let args, _):
      switch op.descriptor.closureSafety {
      case .total:
        break
      case .forbidden(let reason):
        throw TranslationError(reason)
      case .requiresConstantRadix:
        guard args.count == 2, case .integer(let digits) = args[1],
          let r = Int(digits), (2...36).contains(r) else {
          throw TranslationError("Integer radix parsing inside collection closures requires a constant radix in 2...36")
        }
      case .requiresOrderedConstantRange:
        guard args.count == 2, constantRangeOrdered(args[0], args[1]) else {
          throw TranslationError("Potentially trapping operation '\(op.rawValue)' is not supported inside collection closures")
        }
      }
    case .index, .slice:
      throw TranslationError("Potentially trapping indexing/slicing is not supported inside collection closures")
    case .tryPropagate, .tryOptional:
      throw TranslationError("Throwing expressions are not supported inside collection closures")
    default:
      break
    }
    try expr.forEachChild { child, _ in try requireTotalClosureBody(child) }
  }

  // MARK: - Strict Compiler-Checked Allowlist for Ignored Extern Arguments (SI-19)

  private func compilerExpressionTypeSpelling(_ expr: ExprSyntax) -> String? {
    let start = expr.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = expr.endPositionBeforeTrailingTrivia.utf8Offset - start
    return session.type(at: start, length: length)
  }

  private func isOptionalTypeSpelling(_ spelling: String) -> Bool {
    let trimmed = spelling.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasSuffix("?") || trimmed.hasSuffix("!") { return true }
    return trimmed.hasPrefix("Optional<") || trimmed.hasPrefix("Swift.Optional<")
  }

  private func isUnreachableExtern(_ sig: FunctionSignature) -> Bool {
    sig.contracts.contains { $0.kind == "requires" && $0.text.trimmingCharacters(in: .whitespaces) == "false" }
  }

  private func isPrimitiveInterpolatedType(_ type: VerificationType) -> Bool {
    switch type {
    case .int, .natural, .uint8, .fixedInt, .bool, .text, .character, .data, .uuid:
      return true
    case .optional(let inner), .sequence(let inner), .arraySlice(let inner),
         .range(let inner), .closedRange(let inner):
      return isPrimitiveInterpolatedType(inner)
    case .tuple(let elems):
      return elems.allSatisfy(isPrimitiveInterpolatedType)
    default:
      return false
    }
  }

  private func isSafeIgnoredProperty(_ binding: CompilerSymbol, name: String,
    baseTypeSpelling: String? = nil) -> Bool {
    if binding.kind.hasSuffix(".enumelement") { return true }
    if let ownerID = nominals.catalog.owners[binding.usr],
      let ownerDecl = nominals.catalog.types[ownerID] {
      if ownerDecl.kind == .structure,
        let shape = try? nominals.catalog.shape(for: ownerID),
        shape.fields.contains(where: { $0.id == binding.usr }) {
        return true
      }
    }
    if name == "rawValue", nominals.catalog.members[binding.usr] == nil {
      let resolvedOwnerID: String? = nominals.catalog.owners[binding.usr]
        ?? baseTypeSpelling.flatMap { try? nominals.catalog.identity(forCompilerSpelling: $0) }
      if let ownerID = resolvedOwnerID,
        nominals.catalog.types[ownerID]?.kind == .enumeration,
        (try? enumRawValues(for: ownerID)) != nil {
        return true
      }
    }
    if let sig = signaturesByID[binding.usr], sig.isComputedProperty,
      sig.errorType == nil,
      !sig.contracts.contains(where: { $0.kind == "requires" }) {
      return true
    }
    if let mod = binding.moduleName, (mod == "Swift" || mod == "Foundation") {
      let safeStdlibProps: Set<String> = [
        "count", "isEmpty", "startIndex", "endIndex",
        "lowerBound", "upperBound", "first", "last", "bitWidth",
      ]
      if safeStdlibProps.contains(name) { return true }
    }
    return false
  }

  private func isSafeInterpolatedExpression(
    _ expr: ExprSyntax,
    leftParen: TokenSyntax,
    sig: FunctionSignature,
    spec: ExternParamSpec
  ) throws -> Bool {
    if isUnreachableExtern(sig) { return true }
    let appendSym = try? session.symbol(at: leftParen.positionAfterSkippingLeadingTrivia.utf8Offset)
    if let appendSym, appendSym.moduleName != "Swift" {
      throw TranslationError("Ignored extern diagnostic argument cannot use custom string interpolation '\(appendSym.name)'")
    }
    let spelling = compilerExpressionTypeSpelling(expr)
    let mapped = spelling.flatMap { try? verificationType($0, generics: generics, nominals: nominals) }
    if let mapped, isPrimitiveInterpolatedType(mapped) { return true }
    if let mapped, case .nominal(let typeID, _) = mapped {
      // TextOutputStreamable takes dispatch priority over CustomStringConvertible and
      // executes unverified write(to:); always reject it fail-closed.
      if appendSym?.type.contains("TextOutputStreamable") == true { return false }
      guard let shape = try? nominals.catalog.shape(for: typeID) else { return false }
      if shape.inheritedIdentities.contains("s:s20TextOutputStreamableP")
        || shape.protocolWitnessReason != nil {
        return false
      }
      func hasVerifiedTotalProp(_ propName: String) -> Bool {
        signaturesByID.values.contains { s in
          s.ownerTypeID == typeID && s.isComputedProperty && !s.isStatic
            && s.sourceName == propName && s.errorType == nil
            && !s.contracts.contains(where: { $0.kind == "requires" })
        }
      }
      let conformsCustomString = shape.inheritedIdentities.contains("s:s23CustomStringConvertibleP")
        || shape.inheritedIdentities.contains("s:s25LosslessStringConvertibleP")
        || (appendSym?.type.contains("CustomStringConvertible") == true)
      let conformsDebugString = shape.inheritedIdentities.contains("s:s28CustomDebugStringConvertibleP")
        || (appendSym?.type.contains("CustomDebugStringConvertible") == true)
      if conformsCustomString || conformsDebugString {
        if conformsCustomString && !hasVerifiedTotalProp("description") { return false }
        if conformsDebugString && !hasVerifiedTotalProp("debugDescription") { return false }
        return true
      }
      let fieldTypes = shape.fields.compactMap { try? verificationType($0.compilerType, generics: generics, nominals: nominals) }
      let payloadTypes = shape.cases.flatMap(\.payloads).compactMap {
        try? verificationType($0.compilerType, generics: generics, nominals: nominals)
      }
      return fieldTypes.count == shape.fields.count
        && payloadTypes.count == shape.cases.flatMap(\.payloads).count
        && (fieldTypes + payloadTypes).allSatisfy(isPrimitiveInterpolatedType)
    }
    if let mapped, case .parameter = mapped,
      spec.isAutoclosure, sig.contracts.contains(where: { $0.kind == "requires" }) {
      return true
    }
    return false
  }

  func validateIgnoredExternArgument(_ expr: ExprSyntax, spec: ExternParamSpec, sig: FunctionSignature) throws {
    if !spec.acceptsOptional,
      let spelling = compilerExpressionTypeSpelling(expr),
      isOptionalTypeSpelling(spelling) {
      throw TranslationError("Ignored extern diagnostic argument cannot implicitly unwrap an optional (IUO)")
    }
    try validateIgnoredExternExpr(expr, spec: spec, sig: sig)
  }

  private func validateIgnoredExternExpr(_ expr: ExprSyntax, spec: ExternParamSpec, sig: FunctionSignature) throws {
    switch expr.as(ExprSyntaxEnum.self) {
    case .booleanLiteralExpr, .integerLiteralExpr, .floatLiteralExpr, .nilLiteralExpr:
      return
    case .macroExpansionExpr(let macro):
      let allowed: Set<String> = ["file", "fileID", "filePath", "function", "line", "column"]
      guard macro.genericArgumentClause == nil, macro.arguments.isEmpty,
        macro.trailingClosure == nil, macro.additionalTrailingClosures.isEmpty,
        allowed.contains(macro.macroName.text) else {
        throw TranslationError("Ignored extern diagnostic argument cannot contain macro '#\(macro.macroName.text)'")
      }
    case .declReferenceExpr(let ref):
      if let binding = try? session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
        (binding.kind.hasSuffix(".var.instance") || binding.kind.hasSuffix(".var.static") || binding.kind.hasSuffix(".var.global")) {
        guard isSafeIgnoredProperty(binding, name: ref.baseName.text) else {
          throw TranslationError("Ignored extern diagnostic argument cannot access unverified property '\(ref.baseName.text)'")
        }
      }
    case .tupleExpr(let tuple):
      for elem in tuple.elements { try validateIgnoredExternExpr(elem.expression, spec: spec, sig: sig) }
    case .arrayExpr(let arr):
      for elem in arr.elements { try validateIgnoredExternExpr(elem.expression, spec: spec, sig: sig) }
    case .ternaryExpr(let ternary):
      try validateIgnoredExternExpr(ternary.condition, spec: spec, sig: sig)
      try validateIgnoredExternExpr(ternary.thenExpression, spec: spec, sig: sig)
      try validateIgnoredExternExpr(ternary.elseExpression, spec: spec, sig: sig)
    case .prefixOperatorExpr(let prefix):
      guard prefix.operator.text == "!", try isStdlibSymbol(at: prefix.operator) else {
        throw TranslationError("Ignored extern diagnostic argument cannot contain prefix operator '\(prefix.operator.text)'")
      }
      try validateIgnoredExternExpr(prefix.expression, spec: spec, sig: sig)
    case .infixOperatorExpr(let infix):
      if infix.operator.is(AssignmentExprSyntax.self) {
        throw TranslationError("Ignored extern diagnostic argument cannot contain assignments")
      }
      guard let binOp = infix.operator.as(BinaryOperatorExprSyntax.self) else {
        throw TranslationError("Ignored extern diagnostic argument cannot contain operator '\(infix.operator.trimmedDescription)'")
      }
      let opText = binOp.operator.text
      let safeOps: Set<String> = ["==", "!=", "<", "<=", ">", ">=", "&&", "||", "??"]
      guard safeOps.contains(opText), try isStdlibSymbol(at: binOp.operator, modules: ["Swift", "Foundation"]) else {
        throw TranslationError("Ignored extern diagnostic argument cannot contain potentially trapping or mutating operator '\(opText)'")
      }
      try validateIgnoredExternExpr(infix.leftOperand, spec: spec, sig: sig)
      try validateIgnoredExternExpr(infix.rightOperand, spec: spec, sig: sig)
    case .memberAccessExpr(let member):
      var baseSpelling: String? = nil
      if let base = member.base, !isStaticTypeQualifier(base) {
        try validateIgnoredExternExpr(base, spec: spec, sig: sig)
        baseSpelling = compilerExpressionTypeSpelling(base)
        if let baseSpelling, isOptionalTypeSpelling(baseSpelling) {
          throw TranslationError("Ignored extern diagnostic argument cannot implicitly unwrap an optional (IUO)")
        }
      }
      let name = member.declName.baseName.text
      let offset = member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset
      guard let binding = try? session.symbol(at: offset),
        isSafeIgnoredProperty(binding, name: name, baseTypeSpelling: baseSpelling) else {
        throw TranslationError("Ignored extern diagnostic argument cannot access unverified property '\(name)'")
      }
    case .stringLiteralExpr(let str):
      for segment in str.segments where !segment.is(StringSegmentSyntax.self) {
        guard let interp = segment.as(ExpressionSegmentSyntax.self),
          interp.expressions.count == 1, let item = interp.expressions.first, item.label == nil else {
          throw TranslationError("Ignored extern diagnostic argument cannot contain complex string interpolation")
        }
        try validateIgnoredExternExpr(item.expression, spec: spec, sig: sig)
        guard try isSafeInterpolatedExpression(item.expression, leftParen: interp.leftParen, sig: sig, spec: spec) else {
          let desc = compilerExpressionTypeSpelling(item.expression) ?? item.expression.trimmedDescription
          throw TranslationError("Ignored extern diagnostic argument cannot interpolate unverified type '\(desc)'")
        }
      }
    case .postfixOperatorExpr(let postfix):
      throw TranslationError("Ignored extern diagnostic argument cannot contain postfix operator '\(postfix.operator.text)'")
    case .subscriptCallExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain subscripting (potentially trapping)")
    case .forceUnwrapExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain force-unwrap (potentially trapping)")
    case .tryExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain 'try' expressions")
    case .functionCallExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain function calls (potentially trapping or mutating)")
    case .closureExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain closures")
    case .inOutExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain inout arguments")
    case .asExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain type casts")
    case .dictionaryExpr:
      throw TranslationError("Ignored extern diagnostic argument cannot contain dictionary literals (potentially trapping on duplicate keys)")
    default:
      throw TranslationError("Ignored extern diagnostic argument cannot contain unsupported expression '\(expr.trimmedDescription)'")
    }
  }
}
