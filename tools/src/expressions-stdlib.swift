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

  func integerConversionCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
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
        return .builtin(.textParseIntRadix, [inner, radixExpr], type)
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
      return .builtin(.fixedBitPattern, [inner], type)
    }
    // Total two's-complement `T(truncatingIfNeeded: x)` between modeled integer types.
    if argument.label?.text == "truncatingIfNeeded", let targetName = integerSwiftName(type) {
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
        throw TranslationError("\(targetName)(truncatingIfNeeded:) requires a modeled integer argument")
      }
      if inner.type == type { return inner }
      return .builtin(.fixedTruncatingIfNeeded, [inner], type)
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
      return .builtin(.fixedExactly, [inner], type)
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
      return .builtin(.textParseInt, [inner], type)
    }
    // `UInt8(ascii: "x")` for constant single-scalar ASCII literals.
    if type == .uint8, let ascii = try uint8AsciiConstant(call) {
      return ascii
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
    if let lit = argument.expression.as(IntegerLiteralExprSyntax.self),
      let digits = parseIntegerLiteralDigits(lit.literal.text) {
      return type == .int ? .integer(digits) : .typedInteger(digits, type)
    }
    let inner = try expression(argument.expression)
    guard inner.type.isIntegerLike else {
      throw TranslationError("\(targetName)(_:) conversion requires a modeled integer argument")
    }
    if inner.type == type { return inner }
    if type == .uint8 { return .builtin(.uint8Convert, [inner], .uint8) }
    if type == .int { return .builtin(.intConvert, [inner], .int) }
    return .builtin(.fixedConvert, [inner], type)
  }

  func uint8AsciiConstant(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let argument = call.arguments.first,
      argument.label?.text == "ascii" else { return nil }
    let token: TokenSyntax
    if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), ref.baseName.text == "UInt8" {
      token = ref.baseName
    } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "UInt8",
      let base = member.base, isStaticTypeQualifier(base) {
      token = member.declName.baseName
    } else {
      return nil
    }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift",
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
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let argument = call.arguments.first, argument.label?.text == "in",
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "random",
      let base = member.base, isStaticTypeQualifier(base) else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    let rangeExpr = try expression(argument.expression)
    if case .range(let elem) = rangeExpr.type, elem == type {
      return .builtin(.intRandomInRange, [rangeExpr], type)
    }
    if case .closedRange(let elem) = rangeExpr.type, elem == type {
      return .builtin(.intRandomInClosedRange, [rangeExpr], type)
    }
    return nil
  }

  func integerMethodCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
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
      return .builtin(.intIsMultiple, [receiver, other], .bool)
    }
    if opName == "advanced" {
      guard argument.label?.text == "by", type == receiver.type else { return nil }
      let delta = try expression(argument.expression, expected: .int)
      return .builtin(.fixedAdvanced, [receiver, delta], type)
    }
    guard argument.label == nil, type == .tuple([receiver.type, .bool]) else { return nil }
    let rhs = try expression(argument.expression, expected: receiver.type)
    let builtinOp: BuiltinOp = opName == "addingReportingOverflow" ? .fixedAddOverflow : .fixedSubOverflow
    return .builtin(builtinOp, [receiver, rhs], type)
  }

  func rangeMethodCall(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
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
      return .builtin(.rangeContains, [receiver, val], .bool)
    }
    if case .closedRange(let elem) = receiver.type, elem.isIntegerLike {
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let val = try expression(argument.expression, expected: elem)
      return .builtin(.closedRangeContains, [receiver, val], .bool)
    }
    return nil
  }

  func dataCallExpression(_ call: FunctionCallExprSyntax, type: VerificationType) throws -> VerificationExpression? {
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
          let args = try matchCallArguments(call, sig: sig, fnType: fnType)
          return .call(sig.id, args, .data)
        }
        if call.arguments.isEmpty { return .builtin(.dataEmpty, [], .data) }
        if call.arguments.count == 1, let arg = call.arguments.first {
          if arg.label?.text == "count" {
            return .builtin(.dataZeroFilled, [try expression(arg.expression, expected: .int)], .data)
          }
          if arg.label?.text == "capacity" {
            let cap = try expression(arg.expression, expected: .int)
            let capID = "#data-cap:\(call.positionAfterSkippingLeadingTrivia.utf8Offset)"
            return .letIn(VerificationParameter(id: capID, type: .int), cap, .builtin(.dataEmpty, [], .data))
          }
          if arg.label == nil {
            let inner = try expression(arg.expression)
            if inner.type == .sequence(.uint8) { return .builtin(.dataFromBytes, [inner], .data) }
            if inner.type == .arraySlice(.uint8) {
              return .builtin(.dataFromBytes, [.builtin(.arrayFromSlice, [inner], .sequence(.uint8))], .data)
            }
            if inner.type == .data { return .builtin(.dataFromBytes, [.builtin(.dataBytes, [inner], .sequence(.uint8))], .data) }
          }
        }
      }
    }
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base else { return nil }
    let op = member.declName.baseName.text
    if op == "starts", type == .bool, call.arguments.count == 1,
      let arg = call.arguments.first, arg.label?.text == "with" {
      let receiver = try memberReceiver(base)
      guard receiver.type == .data else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" || binding.moduleName == "Foundation" else { return nil }
      let other = try expression(arg.expression)
      guard other.type == .data else { return nil }
      return .builtin(.dataStartsWith, [receiver, other], .bool)
    }
    let dataOp: BuiltinOp
    switch op {
    case "prefix": dataOp = .dataPrefix
    case "dropFirst": dataOp = .dataDropFirst
    default: return nil
    }
    guard type == .data else { return nil }
    let receiver = try memberReceiver(base)
    guard receiver.type == .data else { return nil }
    let countExpr: VerificationExpression
    if op == "dropFirst", call.arguments.isEmpty {
      countExpr = .integer("1")
    } else if call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
      countExpr = try expression(arg.expression, expected: .int)
    } else { return nil }
    return .builtin(dataOp, [receiver, countExpr], .data)
  }

  func sequenceContains(_ call: FunctionCallExprSyntax,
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
      let offset = call.positionAfterSkippingLeadingTrivia.utf8Offset
      let seqID = "#firstIndex-seq:\(offset)"
      let targetID = "#firstIndex-target:\(offset)"
      let paramID = "#firstIndex-elem:\(offset)"
      let eqBody: VerificationExpression = element == .text
        ? .builtin(.textEqual, [.variable(paramID, element), .variable(targetID, element)], .bool)
        : .binary("==", .variable(paramID, element), .variable(targetID, element), .bool)
      if element == .text { try TextProfile(validating: textProfile).require("text.equal") }
      let lookup = VerificationExpression.collectionClosure(.firstIndexWhere,
        sequence: .variable(seqID, sequence.type),
        parameter: VerificationParameter(id: paramID, type: element), body: eqBody, type: .optional(.int))
      return .letIn(VerificationParameter(id: seqID, type: sequence.type), sequence,
        .letIn(VerificationParameter(id: targetID, type: element), target, lookup))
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
      return .builtin(.textSequenceContains, [sequence, value], .bool)
    }
    return .builtin(.arrayContains, [sequence, value], .bool)
  }

  func arraySliceExpression(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    // ArraySlice.dropFirst / prefix / suffix returning ArraySlice<T>
    if case .arraySlice(let element) = type,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base {
      let op = member.declName.baseName.text
      let arraySliceOp: BuiltinOp? = switch op {
      case "dropFirst": .arrayDropFirst
      case "prefix": .arrayPrefix
      case "suffix": .arraySuffix
      default: nil
      }
      if let arraySliceOp {
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        guard binding.moduleName == "Swift" else { return nil }
        let seq = try memberReceiver(base)
        let matchesElem: Bool
        switch seq.type {
        case .sequence(let e), .arraySlice(let e): matchesElem = (e == element)
        default: matchesElem = false
        }
        guard matchesElem else { return nil }
        let countExpr: VerificationExpression
        if op == "dropFirst", call.arguments.isEmpty {
          countExpr = .integer("1")
        } else if call.arguments.count == 1, let nArg = call.arguments.first, nArg.label == nil {
          countExpr = try expression(nArg.expression, expected: .int)
        } else { return nil }
        return .builtin(arraySliceOp, [seq, countExpr], type)
      }
    }
    // [T]() / Array<T>() / Array(repeating:count:) / Array(slice)
    if case .sequence = type, call.arguments.isEmpty,
      call.calledExpression.is(ArrayExprSyntax.self)
      || call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Array"
      || call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Array" {
      return .array([], type)
    }
    guard case .sequence(let element) = type,
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let isArrayType = call.calledExpression.is(ArrayExprSyntax.self)
      || call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Array"
      || call.calledExpression.as(GenericSpecializationExprSyntax.self)?.expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Array"
    guard isArrayType else { return nil }
    if call.arguments.count == 2 {
      let args = Array(call.arguments)
      if args[0].label?.text == "repeating", args[1].label?.text == "count" {
        let repeated = try expression(args[0].expression, expected: element)
        let count = try expression(args[1].expression, expected: .int)
        return .builtin(.arrayRepeating, [repeated, count], type)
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
      let arraySliceOp: BuiltinOp? = switch op {
      case "dropFirst": .arrayDropFirst
      case "prefix": .arrayPrefix
      case "suffix": .arraySuffix
      default: nil
      }
      if let arraySliceOp {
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
        return .builtin(arraySliceOp, [seq, countExpr], type)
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
      if rangeOp == "..." {
        let rID = "#arr-init-crange:\(rangeArg.expression.positionAfterSkippingLeadingTrivia.utf8Offset)"
        let rParam = VerificationParameter(id: rID, type: .closedRange(.int))
        let rVar = VerificationExpression.variable(rID, .closedRange(.int))
        let cr = VerificationExpression.builtin(.closedRangeMake, [lo, hiRaw], .closedRange(.int))
        let loBound = VerificationExpression.builtin(.rangeLowerBound, [rVar], .int)
        let hiBound = VerificationExpression.binary("+", .builtin(.rangeUpperBound, [rVar], .int), .integer("1"), .int)
        return .letIn(rParam, cr, .slice(seq, loBound, hiBound, type))
      }
      return .slice(seq, lo, hiRaw, type)
    }
    let innerType = try compilerType(inner)
    if element == .character && innerType == .text {
      try TextProfile(validating: textProfile).require("text.chars")
      let strVal = try expression(inner, expected: .text)
      return .builtin(.textChars, [strVal], type)
    }
    if element == .uint8 && innerType == .data {
      let dataVal = try expression(inner, expected: .data)
      return .builtin(.dataBytes, [dataVal], type)
    }
    if innerType == .arraySlice(element) || innerType == .sequence(element) {
      let sliceVal = try expression(inner)
      return .builtin(.arrayFromSlice, [sliceVal], type)
    }
    return nil
  }

  func stringMethodCall(_ call: FunctionCallExprSyntax,
    type: VerificationType) throws -> VerificationExpression? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    // String(substring) / String(string) / Substring(string) / String(character)
    if type == .text, call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil,
      let callee = call.calledExpression.as(DeclReferenceExprSyntax.self),
      (callee.baseName.text == "String" || callee.baseName.text == "Substring") {
      let inner = try expression(arg.expression)
      if inner.type == .text { return inner }
      if callee.baseName.text == "String", inner.type == .character {
        try TextProfile(validating: textProfile).require("text.fromChar")
        return .builtin(.textFromChar, [inner], .text)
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
      return .builtin(.textUppercased, [receiver], .text)
    }
    if op == "lowercased", type == .text, call.arguments.isEmpty {
      let receiver = try memberReceiver(base)
      guard receiver.type == .text else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" || binding.moduleName == "Foundation" else { return nil }
      try TextProfile(validating: textProfile).require("text.lowercased")
      return .builtin(.textLowercased, [receiver], .text)
    }
    if op == "distance", type == .int, call.arguments.count == 2 {
      let args = Array(call.arguments)
      if args[0].label?.text == "from", args[1].label?.text == "to" {
        let receiver = try memberReceiver(base)
        if case .sequence = receiver.type {
          let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
          guard binding.moduleName == "Swift" else { return nil }
          let fromIdx = try expression(args[0].expression, expected: .int)
          let toIdx = try expression(args[1].expression, expected: .int)
          return .binary("-", toIdx, fromIdx, .int)
        }
      }
    }
    if op == "index", type == .int, call.arguments.count == 2 {
      let args = Array(call.arguments)
      if args[0].label == nil, args[1].label?.text == "offsetBy" {
        let receiver = try memberReceiver(base)
        if case .sequence = receiver.type {
          let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
          guard binding.moduleName == "Swift" else { return nil }
          let startIdx = try expression(args[0].expression, expected: .int)
          let offsetExpr = try expression(args[1].expression, expected: .int)
          return .binary("+", startIdx, offsetExpr, .int)
        }
      }
    }
    if op == "index", type == .int, call.arguments.count == 1,
      let arg = call.arguments.first, arg.label?.text == "after" {
      let receiver = try memberReceiver(base)
      if case .sequence = receiver.type {
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        guard binding.moduleName == "Swift" else { return nil }
        let startIdx = try expression(arg.expression, expected: .int)
        return .binary("+", startIdx, .integer("1"), .int)
      }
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
        return .builtin(.textIndexOffset, [receiver, startIdx, offsetExpr], .textIndex)
      }
    }
    if (op == "dropFirst" || op == "dropLast"), type == .text {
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
      let builtinOp: BuiltinOp = op == "dropFirst" ? .textDropFirst : .textDropLast
      try TextProfile(validating: textProfile).require(builtinOp)
      return .builtin(builtinOp, [receiver, countExpr], .text)
    }
    if op == "prefix", type == .text, call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
      let receiver = try memberReceiver(base)
      guard receiver.type == .text else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let countExpr = try expression(arg.expression, expected: .int)
      try TextProfile(validating: textProfile).require("text.prefix")
      return .builtin(.textPrefix, [receiver, countExpr], .text)
    }
    if type == .bool, op == "starts",
      call.arguments.count == 1, let arg = call.arguments.first, arg.label?.text == "with" {
      let receiver = try memberReceiver(base)
      guard receiver.type == .text else { return nil }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.moduleName == "Swift" else { return nil }
      let other = try expression(arg.expression, expected: .text)
      try TextProfile(validating: textProfile).require("text.hasPrefix")
      return .builtin(.textHasPrefix, [receiver, other], .bool)
    }
    let textPredOp: BuiltinOp
    switch op {
    case "hasPrefix": textPredOp = .textHasPrefix
    case "hasSuffix": textPredOp = .textHasSuffix
    default: return nil
    }
    guard type == .bool,
      call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else { return nil }
    let receiver = try memberReceiver(base)
    guard receiver.type == .text else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" || binding.moduleName == "Foundation" else { return nil }
    let other = try expression(arg.expression, expected: .text)
    try TextProfile(validating: textProfile).require(textPredOp)
    return .builtin(textPredOp, [receiver, other], .bool)
  }

  func verifiedMemberCall(_ call: FunctionCallExprSyntax,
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
      args = try externCallArguments(call, sig: sig, specs: externSpecs)
    } else {
      guard let signature else { throw TranslationError("Missing compiler-specialized call parameter types") }
      args = try matchCallArguments(call, sig: sig, fnType: signature)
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
    try checkGenericEquatableBounds(sig: sig, allArgs: allArgs)
    if let calleeErr = sig.errorType {
      return try wrapThrowingCall(calleeID: sig.id, sourceName: sig.sourceName,
        arguments: allArgs, successType: type, declaredError: calleeErr, functionType: signature)
    }
    return .call(sig.id, allArgs, type)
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

  func externErrorInitCall(_ call: FunctionCallExprSyntax) throws -> VerificationExpression? {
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
    let args = try externCallArguments(call, sig: sig, specs: externSpecs)
    return .call(sig.id, args, .anyError)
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

  func setOrDictionaryCall(_ call: FunctionCallExprSyntax,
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
      if let token = calleeToken,
        let sym = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset) {
        let allSyms = [sym] + sym.secondarySymbols
        let ctors = allSyms.filter { $0.kind.hasSuffix(".function.constructor") }
        if !ctors.isEmpty {
          isSetCtor = ctors.allSatisfy { $0.moduleName == "Swift" }
        } else {
          isSetCtor = (sym.kind.hasSuffix(".struct") && sym.moduleName == "Swift" && sym.usr == "s:Sh")
            || sym.kind.hasSuffix(".typealias")
        }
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
            member.declName.baseName.text == "keys", let base = member.base {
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
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base else { return nil }
    let op = member.declName.baseName.text
    // dict.keys.contains(k)
    if op == "contains", type == .bool, call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil,
      let keysMember = base.as(MemberAccessExprSyntax.self),
      keysMember.declName.baseName.text == "keys", let dictBase = keysMember.base {
      let dict = try memberReceiver(dictBase)
      if case .dictionary(let keyType, _) = dict.type {
        let key = try expression(arg.expression, expected: keyType)
        return .builtin(.dictionaryContains, [dict, key], .bool)
      }
    }
    let setRelationOps: [String: (label: String, builtin: BuiltinOp)] = [
      "isSubset": ("of", .setIsSubset),
      "isSuperset": ("of", .setIsSuperset),
      "isStrictSubset": ("of", .setIsStrictSubset),
      "isStrictSuperset": ("of", .setIsStrictSuperset),
      "isDisjoint": ("with", .setIsDisjoint),
    ]
    if let rel = setRelationOps[op], type == .bool,
      call.arguments.count == 1, let arg = call.arguments.first, arg.label?.text == rel.label {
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
          rhsSet = .builtin(.setLiteral, elems, receiver.type)
        } else {
          rhsSet = .builtin(.setFromSeq, [rhsRaw], receiver.type)
        }
      } else {
        throw TranslationError("Set.\(op) requires a Set or Array of matching element type")
      }
      return .builtin(rel.builtin, [receiver, rhsSet], .bool)
    }
    let setCombineOp: BuiltinOp? = switch op {
    case "union": .setUnion
    case "intersection": .setIntersection
    case "subtracting": .setSubtracting
    default: nil
    }
    guard op == "contains" || setCombineOp != nil,
      call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil else { return nil }
    let receiver = try memberReceiver(base)
    guard case .set(let element) = receiver.type else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else {
      throw TranslationError("\(op) is not the Swift.Set standard-library operation")
    }
    if op == "contains" {
      return .builtin(.setContains, [receiver, try expression(arg.expression, expected: element)], .bool)
    }
    let rhsRaw = try expression(arg.expression)
    let rhsSet: VerificationExpression
    if rhsRaw.type == receiver.type {
      rhsSet = rhsRaw
    } else if rhsRaw.type == .sequence(element) {
      if case .array(let elems, _) = rhsRaw {
        rhsSet = .builtin(.setLiteral, elems, receiver.type)
      } else {
        rhsSet = .builtin(.setFromSeq, [rhsRaw], receiver.type)
      }
    } else {
      throw TranslationError("Set.\(op) requires a Set or Array of matching element type")
    }
    return .builtin(setCombineOp!, [receiver, rhsSet], receiver.type)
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
    let zipArgs = Array(zipCall.arguments)
    guard zipArgs[0].label == nil && zipArgs[1].label == nil else { return nil }
    let rawLhs = try expression(zipArgs[0].expression)
    let rawRhs = try expression(zipArgs[1].expression)
    let lhsSeq: VerificationExpression
    let lhsElem: VerificationType
    if rawLhs.type == .data {
      lhsSeq = .builtin(.dataBytes, [rawLhs], .sequence(.uint8))
      lhsElem = .uint8
    } else if case .sequence(let e) = rawLhs.type {
      lhsSeq = rawLhs; lhsElem = e
    } else { return nil }
    let rhsSeq: VerificationExpression
    let rhsElem: VerificationType
    if rawRhs.type == .data {
      rhsSeq = .builtin(.dataBytes, [rawRhs], .sequence(.uint8))
      rhsElem = .uint8
    } else if case .sequence(let e) = rawRhs.type {
      rhsSeq = rawRhs; rhsElem = e
    } else { return nil }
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
      try TextProfile(validating: textProfile).require("text.chars")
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
      guard op != .optionalValue else {
        throw TranslationError("Force unwrap is not supported inside collection closures")
      }
      if op == .textParseIntRadix, args.count == 2 {
        guard case .integer(let digits) = args[1], let r = Int(digits), (2...36).contains(r) else {
          throw TranslationError("Integer radix parsing inside collection closures requires a constant radix in 2...36")
        }
      }
      if (op == .rangeMake || op == .closedRangeMake), args.count == 2,
        constantRangeOrdered(args[0], args[1]) {
        // Constant ordered range `lo <= hi` cannot trap.
      } else {
        let trappingIndexOps: Set<BuiltinOp> = [
          .textIndexOffset, .textSlicePrefix, .textSliceSuffix, .textSliceRange, .textCharAtIndex,
          .rangeMake, .closedRangeMake,
          .dataIndex, .dataSlice, .dataSliceFrom, .dataSliceTo, .dataZeroFilled,
          .arrayRepeating,
        ]
        guard !trappingIndexOps.contains(op) else {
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
  override func visit(_ node: InOutExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "inout arguments"; return .skipChildren
  }
  override func visit(_ node: AsExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "type casts"; return .skipChildren
  }
  override func visit(_ node: DictionaryExprSyntax) -> SyntaxVisitorContinueKind {
    violation = violation ?? "dictionary literals (potentially trapping on duplicate keys)"; return .skipChildren
  }
  override func visit(_ node: PrefixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    if node.operator.text != "!" {
      violation = violation ?? "prefix operator '\(node.operator.text)'"
      return .skipChildren
    }
    return .visitChildren
  }
  override func visit(_ node: InfixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    if let op = node.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
       ["/", "%", "+", "-", "*", "<<", ">>", "..<", "...", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(op) {
      violation = violation ?? "potentially trapping or mutating operator '\(op)'"
      return .skipChildren
    }
    return .visitChildren
  }
}
