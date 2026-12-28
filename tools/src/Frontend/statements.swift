import SwiftSyntax

extension ExpressionTranslator {
  private mutating func lowerAnnotations(_ annotations: [SourceAnnotation]) throws -> [VerificationStatement] {
    guard let proofs else { return [] }
    var output: [VerificationStatement] = []
    for annotation in annotations {
      if annotation.kind == "ghost" {
        output.append(try proofs.ghost(annotation, translator: &self))
      } else {
        let value = try proofs.value(annotation, translator: self)
        output.append(annotation.kind == "assert" ? .asserted(value) : .assumed(value))
      }
    }
    return output
  }

  mutating func statementAnnotations(_ item: CodeBlockItemSyntax) throws -> [VerificationStatement] {
    guard let proofs else { return [] }
    return try lowerAnnotations(proofs.source.annotations.statement(item))
  }

  mutating func statements(_ items: some Collection<CodeBlockItemSyntax>, resultType: VerificationType,
    implicitReturn: Bool = false, trailingBlock: CodeBlockSyntax? = nil) throws -> [VerificationStatement] {
    var output: [VerificationStatement] = []
    for (index, item) in items.enumerated() {
      output += try statementAnnotations(item)
      if let guarded = item.item.as(GuardStmtSyntax.self) {
        let rest = try locating(guarded, file: displayPath) { () throws -> [VerificationStatement] in
          var branch = self
          let failure = try branch.blockStatements(guarded.body, resultType: resultType)
          // Put the continuation in the successful branch so optional bindings
          // keep their scope. Swift has already checked that the else arm exits.
          return try conditions(Array(guarded.conditions), failure: failure) { context in
            var continuation = context
            return try continuation.statements(items.dropFirst(index + 1), resultType: resultType,
              implicitReturn: implicitReturn, trailingBlock: trailingBlock)
          }
        }
        output += rest
        return output
      }
      try locating(item, file: displayPath) {
        if let declaration = item.item.as(VariableDeclSyntax.self) {
          output += try variableDeclarationStatements(declaration)
        } else if let localFn = item.item.as(FunctionDeclSyntax.self) {
          try registerLocalFunction(localFn)
        } else if let loop = item.item.as(WhileStmtSyntax.self) {
          output.append(try whileStatement(loop, resultType: resultType))
        } else if let forLoop = item.item.as(ForStmtSyntax.self) {
          output += try forStatement(forLoop, resultType: resultType)
        } else if let statement = item.item.as(BreakStmtSyntax.self), statement.label == nil {
          guard !breakTargetsSwitch else { throw TranslationError("break from a switch is unsupported") }
          output.append(.broken)
        } else if let statement = item.item.as(ContinueStmtSyntax.self), statement.label == nil {
          output.append(.continued)
        } else if let returned = item.item.as(ReturnStmtSyntax.self) {
          output += try returnStatements(returned, resultType: resultType)
        } else if let thrown = item.item.as(ThrowStmtSyntax.self) {
          guard let errorType = currentErrorType else {
            throw TranslationError("'throw' requires an enclosing throwing function or do/catch block")
          }
          output.append(.thrown(try expression(thrown.expression, expected: errorType)))
        } else if let doStmt = item.item.as(DoStmtSyntax.self) {
          output.append(try doCatchStatement(doStmt, resultType: resultType))
        } else if let syntax = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression {
          output += try expressionStatement(syntax, resultType: resultType, implicitReturn: implicitReturn && items.count == 1)
        } else {
          throw TranslationError("Unsupported statement: \(item.trimmedDescription)")
        }
      }
    }
    if let trailingBlock {
      output += try trailingAnnotations(trailingBlock)
    }
    return output
  }

  private mutating func lowerDirectEffectfulBinding(
    _ expr: ExprSyntax,
    targetType: VerificationType,
    localID: String?,
    reduceID: String?,
    tryMutID: String?,
    mutID: String?,
    omitVoidResult: Bool = false
  ) throws -> (stmts: [VerificationStatement], resultID: String)? {
    if let localID, let localCall = try localFunctionCallStatements(expr, targetID: localID, targetType: targetType) {
      return ([.declare(localID, targetType)] + localCall, localID)
    }
    if let reduceID, let reduceStmts = try reduceCallStatements(expr, targetID: reduceID, targetType: targetType) {
      return (reduceStmts, reduceID)
    }
    if let tryMutID {
      let bindParam = (omitVoidResult && targetType == .void) ? nil : VerificationParameter(id: tryMutID, type: targetType)
      if let tryMut = try tryMutatingMethodCall(expr, bindResult: bindParam) {
        return (tryMut, tryMutID)
      }
    }
    if let mutID, let call = expr.as(FunctionCallExprSyntax.self),
      let mutStmts = try mutatingMethodStatements(call, bindResult: VerificationParameter(id: mutID, type: targetType)) {
      return (mutStmts, mutID)
    }
    return nil
  }

  private mutating func variableDeclarationStatements(_ declaration: VariableDeclSyntax) throws -> [VerificationStatement] {
    guard declaration.attributes.isEmpty, declaration.modifiers.isEmpty, declaration.bindings.count == 1,
      let binding = declaration.bindings.first, binding.accessorBlock == nil else {
      throw TranslationError("Only initialized single local bindings are supported")
    }
    var output: [VerificationStatement] = []
    func appendBinding(_ id: String, type: VerificationType, value: VerificationExpression) {
      if let refinement = refinements[id] { output.append(.refinedBind(id, refinement, value)) }
      else { output.append(.bind(id, type, value)) }
    }
    if let tuplePattern = binding.pattern.as(TuplePatternSyntax.self) {
      guard let initializer = binding.initializer else {
        throw TranslationError("Tuple destructuring bindings require an initializer")
      }
      let tupleID = "#tuple:\(binding.positionAfterSkippingLeadingTrivia.utf8Offset)"
      let rhsType: VerificationType
      if let call = initializer.value.as(FunctionCallExprSyntax.self),
        let callType = try? compilerType(initializer.value),
        let mutatingStmts = try mutatingMethodStatements(call, bindResult: VerificationParameter(id: tupleID, type: callType)) {
        rhsType = callType
        variables[tupleID] = rhsType
        output += mutatingStmts
      } else if let (prelude, result) = try unwrapCollectionMutation(initializer.value) {
        rhsType = result.type
        variables[tupleID] = rhsType
        output += prelude
        output.append(.bind(tupleID, rhsType, result))
      } else {
        let rhs = try expression(initializer.value)
        rhsType = rhs.type
        variables[tupleID] = rhsType
        output.append(.bind(tupleID, rhsType, rhs))
      }
      guard case .tuple(let elementTypes) = rhsType, elementTypes.count == tuplePattern.elements.count else {
        throw TranslationError("Tuple destructuring pattern does not match initializer tuple arity")
      }
      for (slot, elem) in tuplePattern.elements.enumerated() {
        let unwrapped = elem.pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? elem.pattern
        if unwrapped.is(WildcardPatternSyntax.self) { continue }
        guard let ident = unwrapped.as(IdentifierPatternSyntax.self) else {
          throw TranslationError("Tuple destructuring supports only identifier and wildcard elements")
        }
        let symbol = try session.symbol(at: ident.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
        let elemType = try verificationType(symbol.type, generics: generics, nominals: nominals)
        guard elemType == elementTypes[slot] else {
          throw TranslationError("Tuple destructuring binding type mismatch")
        }
        variables[symbol.usr] = elemType
        appendBinding(symbol.usr, type: elemType,
          value: .project(.variable(tupleID, rhsType), "tuple#\(slot)", elemType))
      }
    } else if let pattern = binding.pattern.as(IdentifierPatternSyntax.self) {
      let symbol = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
      let type = try verificationType(symbol.type, generics: generics, nominals: nominals)
      let isIUO = binding.typeAnnotation?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true
      if let initializer = binding.initializer,
        let iifeCall = initializer.value.as(FunctionCallExprSyntax.self),
        iifeCall.arguments.isEmpty, iifeCall.trailingClosure == nil, iifeCall.additionalTrailingClosures.isEmpty,
        let closure = iifeCall.calledExpression.as(ClosureExprSyntax.self),
        closure.signature == nil {
        let label = "iife_\(binding.positionAfterSkippingLeadingTrivia.utf8Offset)"
        variables[symbol.usr] = type
        output.append(.declare(symbol.usr, type))
        var inner = self
        inner.iifeTarget = (symbol.usr, label)
        output.append(.labeledBlock(label: label,
          body: try inner.statements(closure.statements, resultType: type, implicitReturn: true)))
      } else if let initializer = binding.initializer,
        let (effectStmts, _) = try lowerDirectEffectfulBinding(initializer.value, targetType: type,
          localID: symbol.usr, reduceID: symbol.usr, tryMutID: symbol.usr, mutID: symbol.usr) {
        variables[symbol.usr] = type
        output += effectStmts
      } else if let initializer = binding.initializer,
        let (prelude, rawResult) = try unwrapCollectionMutation(initializer.value) {
        let value = try wrapInOptionalIfNeeded(rawResult, to: type)
        variables[symbol.usr] = type
        output += prelude
        appendBinding(symbol.usr, type: type, value: value)
      } else if let initializer = binding.initializer {
        let value = try expression(initializer.value, expected: type)
        variables[symbol.usr] = type
        if isIUO { implicitUnwraps.insert(symbol.usr) }
        appendBinding(symbol.usr, type: type, value: value)
      } else if declaration.bindingSpecifier.tokenKind == .keyword(.var), case .optional = type {
        variables[symbol.usr] = type
        if isIUO { implicitUnwraps.insert(symbol.usr) }
        appendBinding(symbol.usr, type: type, value: .builtin(.optionalNone, [], type))
      } else {
        guard refinements[symbol.usr] == nil else {
          throw TranslationError("Refined locals require an initializer")
        }
        variables[symbol.usr] = type
        if isIUO { implicitUnwraps.insert(symbol.usr) }
        output.append(.declare(symbol.usr, type))
      }
    } else if binding.pattern.is(WildcardPatternSyntax.self) {
      guard let initializer = binding.initializer else {
        throw TranslationError("Wildcard binding requires an initializer")
      }
      if let call = initializer.value.as(FunctionCallExprSyntax.self),
        let mutatingStmts = try mutatingMethodStatements(call, bindResult: nil) {
        output += mutatingStmts
      } else if let (prelude, _) = try unwrapCollectionMutation(initializer.value, discardResult: true) {
        output += prelude
      } else {
        output.append(.discard(try expression(initializer.value)))
      }
    } else {
      throw TranslationError("Only initialized single local bindings and tuple destructuring are supported")
    }
    return output
  }

  private mutating func returnStatements(_ returned: ReturnStmtSyntax,
    resultType: VerificationType) throws -> [VerificationStatement] {
    if let iife = iifeTarget {
      if let varID = iife.varID {
        guard let value = returned.expression else {
          throw TranslationError("Immediately-invoked closure return requires a value")
        }
        return [.assign(varID, try expression(value, expected: resultType)), .breakLabel(iife.label)]
      }
      guard returned.expression == nil else {
        throw TranslationError("Void closure return cannot carry a value")
      }
      return [.breakLabel(iife.label)]
    }
    guard let value = returned.expression else {
      if let ctx = structInitContext {
        return [.returned(initReturnExpression(value: ctx.constructedSelf(), selfType: ctx.selfType, isFailable: ctx.isFailable))]
      }
      if let selfParam, resultType == selfParam.type {
        return [.returned(.variable(selfParam.id, selfParam.type))]
      }
      if let selfParam, resultType == .optional(selfParam.type) {
        return [.returned(.builtin(.optionalSome, [.variable(selfParam.id, selfParam.type)], resultType))]
      }
      guard resultType == .void else { throw TranslationError("Non-Void function return requires a value") }
      return [.returned(nil)]
    }
    let off = returned.positionAfterSkippingLeadingTrivia.utf8Offset
    if value.is(NilLiteralExprSyntax.self), case .optional = resultType {
      return [.returned(.builtin(.optionalNone, [], resultType))]
    }
    if let (stmts, resultID) = try lowerDirectEffectfulBinding(value, targetType: resultType,
      localID: "#ret_local:\(off)", reduceID: "#ret_reduce:\(off)",
      tryMutID: "#ret_try_mut:\(off)", mutID: nil, omitVoidResult: true) {
      return stmts + [.returned(resultType == .void ? nil : .variable(resultID, resultType))]
    }
    if let (prelude, rawResult) = try unwrapCollectionMutation(value) {
      return prelude + [.returned(try wrapInOptionalIfNeeded(rawResult, to: resultType))]
    }
    return [.returned(try expression(value, expected: resultType))]
  }

  private mutating func delegatingVerifiedInit(
    _ call: FunctionCallExprSyntax,
    binding: CompilerSymbol,
    offset: Int,
    selfType: VerificationType,
    isFailable: Bool,
    prefix: String,
    allowImplicitUnwrap: Bool,
    assignSelf: (VerificationExpression) -> [VerificationStatement]
  ) throws -> [VerificationStatement]? {
    guard let sig = signaturesByID[binding.usr], sig.isInitializer else { return nil }
    let fnType = try compilerFunctionType(call.calledExpression)
    let args = try matchCallArguments(call, sig: sig, fnType: fnType)
    if sig.isFailableInit {
      let absentBody: [VerificationStatement]
      if isFailable {
        absentBody = [.returned(.builtin(.optionalNone, [], .optional(selfType)))]
      } else if allowImplicitUnwrap && implicitUnwraps.contains(sig.id) {
        absentBody = [.runtimeAssert(.boolean(false))]
      } else {
        throw TranslationError("Non-failable init cannot delegate to failable init?")
      }
      let optID = "#\(prefix)_init_delegate:\(offset)"
      let valID = "#\(prefix)_init_val:\(offset)"
      return [
        .bind(optID, .optional(selfType), .call(sig.id, args, .optional(selfType))),
        .optionalMatch(VerificationOptionalMatch(
          input: .variable(optID, .optional(selfType)),
          binding: VerificationParameter(id: valID, type: selfType),
          present: assignSelf(.variable(valID, selfType)),
          absent: absentBody)),
      ]
    }
    return assignSelf(.call(sig.id, args, selfType))
  }

  private mutating func dataSelfInitStatements(_ call: FunctionCallExprSyntax,
    dataInit: (receiverID: String, isFailable: Bool)) throws -> [VerificationStatement]? {
    guard let (_, initToken) = isSelfInitCall(ExprSyntax(call)) else { return nil }
    let offset = initToken.positionAfterSkippingLeadingTrivia.utf8Offset
    let binding = try session.symbol(at: offset)
    if let delegated = try delegatingVerifiedInit(call, binding: binding, offset: offset,
      selfType: .data, isFailable: dataInit.isFailable, prefix: "data", allowImplicitUnwrap: false,
      assignSelf: { [.assign(dataInit.receiverID, $0)] }) {
      return delegated
    }
    guard binding.moduleName == "Foundation" || binding.moduleName == "Swift" else {
      throw TranslationError("self.init is not a modeled Foundation.Data initializer")
    }
    if let initExpr = try stdlibDataInitExpression(call) {
      return [.assign(dataInit.receiverID, initExpr)]
    }
    throw TranslationError("Unsupported self.init form in Foundation.Data initializer")
  }

  private mutating func structSelfInitStatements(_ call: FunctionCallExprSyntax,
    ctx: StructInitContext) throws -> [VerificationStatement]? {
    guard let (_, initToken) = isSelfInitCall(ExprSyntax(call)) else { return nil }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Delegating self.init does not support trailing closures")
    }
    let offset = initToken.positionAfterSkippingLeadingTrivia.utf8Offset
    let binding = try session.symbol(at: offset)
    if let delegated = try delegatingVerifiedInit(call, binding: binding, offset: offset,
      selfType: ctx.selfType, isFailable: ctx.isFailable, prefix: "struct", allowImplicitUnwrap: true,
      assignSelf: { ctx.unpack($0, offset: offset) }) {
      return delegated
    }
    let typeArgs: [VerificationType] = if case .nominal(_, let args) = ctx.selfType { args } else { [] }
    let constructed = try memberwiseStructConstruction(call: call, offset: offset,
      typeID: ctx.ownerTypeID, typeArguments: typeArgs)
    return ctx.unpack(constructed, offset: offset)
  }

  private mutating func enumSelfInitStatements(_ call: FunctionCallExprSyntax,
    enumInit: (ownerTypeID: String, receiverID: String, selfType: VerificationType, isFailable: Bool)) throws -> [VerificationStatement]? {
    guard let (_, initToken) = isSelfInitCall(ExprSyntax(call)) else { return nil }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Delegating self.init does not support trailing closures")
    }
    let offset = initToken.positionAfterSkippingLeadingTrivia.utf8Offset
    let binding = try session.symbol(at: offset)
    if let delegated = try delegatingVerifiedInit(call, binding: binding, offset: offset,
      selfType: enumInit.selfType, isFailable: enumInit.isFailable, prefix: "enum", allowImplicitUnwrap: true,
      assignSelf: { [.assign(enumInit.receiverID, $0)] }) {
      return delegated
    }
    if let (rawType, pairs) = try enumRawValues(for: enumInit.ownerTypeID),
      call.arguments.count == 1, let arg = call.arguments.first, arg.label?.text == "rawValue" {
      guard enumInit.isFailable else {
        throw TranslationError("Non-failable init cannot delegate to failable init(rawValue:)")
      }
      let rawVal = try expression(arg.expression, expected: rawType)
      let optType = VerificationType.optional(enumInit.selfType)
      let optExpr = try rawValueInitExpression(rawArg: rawVal, rawType: rawType, pairs: pairs,
        enumType: enumInit.selfType, offset: offset, useLetIn: true)
      let optID = "#enum_raw_delegate:\(offset)"
      let valID = "#enum_raw_val:\(offset)"
      return [
        .bind(optID, optType, optExpr),
        .optionalMatch(VerificationOptionalMatch(
          input: .variable(optID, optType),
          binding: VerificationParameter(id: valID, type: enumInit.selfType),
          present: [.assign(enumInit.receiverID, .variable(valID, enumInit.selfType))],
          absent: [.returned(.builtin(.optionalNone, [], optType))])),
      ]
    }
    throw TranslationError("Delegating enum self.init target must be a verified initializer or synthesized init(rawValue:)")
  }

  private mutating func expressionStatement(_ syntax: ExprSyntax, resultType: VerificationType,
    implicitReturn: Bool) throws -> [VerificationStatement] {
    if let ctx = structInitContext, let call = syntax.as(FunctionCallExprSyntax.self),
      let stmts = try structSelfInitStatements(call, ctx: ctx) {
      return stmts
    }
    if let enumInit = enumInitTarget, let call = syntax.as(FunctionCallExprSyntax.self),
      let stmts = try enumSelfInitStatements(call, enumInit: enumInit) {
      return stmts
    }
    if let dataInit = dataInitTarget, let call = syntax.as(FunctionCallExprSyntax.self),
      let dataStmts = try dataSelfInitStatements(call, dataInit: dataInit) {
      return dataStmts
    }
    if let branch = syntax.as(IfExprSyntax.self) {
      return try conditional(branch, resultType: resultType, implicitReturn: implicitReturn)
    }
    if let match = syntax.as(SwitchExprSyntax.self) {
      return try switchStatement(match, resultType: resultType, implicitReturn: implicitReturn)
    }
    if let assignment = syntax.as(InfixOperatorExprSyntax.self), assignment.operator.is(AssignmentExprSyntax.self) {
      return try assignmentStatement(assignment)
    }
    if let compound = syntax.as(InfixOperatorExprSyntax.self),
      let opToken = compound.operator.as(BinaryOperatorExprSyntax.self)?.operator,
      ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(opToken.text) {
      return try compoundAssignmentStatement(compound, op: String(opToken.text.dropLast()), opToken: opToken)
    }
    if implicitReturn {
      func finishImplicitReturn(_ prelude: [VerificationStatement], _ value: VerificationExpression) -> [VerificationStatement] {
        if let iife = iifeTarget {
          if let varID = iife.varID {
            return prelude + [.assign(varID, value), .breakLabel(iife.label)]
          }
          return prelude + [.discard(value), .breakLabel(iife.label)]
        }
        return prelude + [.returned(value)]
      }
      let retOff = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
      if let (stmts, resultID) = try lowerDirectEffectfulBinding(syntax, targetType: resultType,
        localID: nil, reduceID: "#impret_red:\(retOff)",
        tryMutID: "#impret:\(retOff)", mutID: "#impret:\(retOff)") {
        return finishImplicitReturn(stmts, .variable(resultID, resultType))
      }
      return finishImplicitReturn([], try expression(syntax, expected: resultType))
    }
    if let tryExpr = syntax.as(TryExprSyntax.self) {
      if let tryMut = try tryMutatingMethodCall(ExprSyntax(tryExpr), bindResult: nil) {
        return tryMut
      }
      let lowered = try expression(ExprSyntax(tryExpr))
      guard lowered.type == .void else {
        throw TranslationError("Discarding the result of a non-Void throwing call is unsupported; bind it or use 'let _ ='")
      }
      return [.discard(lowered)]
    }
    if let call = syntax.as(FunctionCallExprSyntax.self) {
      if let assertStmts = try runtimeAssertStatements(call) { return assertStmts }
      if let externStmt = try externVoidOrNeverStatement(call) { return [externStmt] }
      if let mutatingStmts = try mutatingMethodStatements(call, bindResult: nil) { return mutatingStmts }
      if let (prelude, _) = try collectionMutationCall(call, discardResult: true) { return prelude }
      if let forEachStmts = try forEachCallStatements(call, resultType: resultType) { return forEachStmts }
      if let lowered = try? expression(ExprSyntax(call)), lowered.type == .void { return [.discard(lowered)] }
    }
    throw TranslationError("Unsupported expression statement: \(syntax.trimmedDescription)")
  }

  mutating func trailingAnnotations(_ block: CodeBlockSyntax) throws -> [VerificationStatement] {
    guard let proofs else { return [] }
    return try lowerAnnotations(proofs.source.annotations.trailing(block))
  }

  mutating func blockStatements(_ block: CodeBlockSyntax, resultType: VerificationType,
    implicitReturn: Bool = false) throws -> [VerificationStatement] {
    return try statements(block.statements, resultType: resultType, implicitReturn: implicitReturn, trailingBlock: block)
  }

  private func whileStatement(_ syntax: WhileStmtSyntax, resultType: VerificationType) throws -> VerificationStatement {
    let invariants = try proofs?.loop(syntax, kind: "invariant", translator: self) ?? []
    let decreases = try proofs?.loop(syntax, kind: "decreases", translator: self) ?? []
    var context = self
    context.breakTargetsSwitch = false
    if syntax.conditions.count == 1, let condition = syntax.conditions.first?.condition.as(ExprSyntax.self) {
      return .loop(try expression(condition, expected: .bool), invariants: invariants, decreases: decreases,
        body: try context.blockStatements(syntax.body, resultType: resultType))
    }
    // The condition executes at the top of every iteration, including after
    // continue. Binding failure exits this loop; bindings stay inside its body.
    let body = try context.conditions(Array(syntax.conditions), failure: [.broken]) { branch in
      var branch = branch
      return try branch.blockStatements(syntax.body, resultType: resultType)
    }
    return .loop(.boolean(true), invariants: invariants, decreases: decreases, body: body)
  }

  private func wrapForWhere(_ body: [VerificationStatement], syntax: ForStmtSyntax,
    in ctx: ExpressionTranslator) throws -> [VerificationStatement] {
    guard let whereClause = syntax.whereClause else { return body }
    let cond = try ctx.expression(whereClause.condition, expected: .bool)
    return [.branch(cond, body, [])]
  }

  private func forStatement(_ syntax: ForStmtSyntax, resultType: VerificationType) throws -> [VerificationStatement] {
    guard syntax.tryKeyword == nil, syntax.awaitKeyword == nil else {
      throw TranslationError("for loops do not support try or await")
    }
    if let zipStmts = try forZipStatement(syntax, resultType: resultType) {
      return zipStmts
    }
    let iterID: String
    if let ident = syntax.pattern.as(IdentifierPatternSyntax.self) {
      iterID = try session.symbol(at: ident.identifier.positionAfterSkippingLeadingTrivia.utf8Offset).usr
    } else if syntax.pattern.is(WildcardPatternSyntax.self) {
      iterID = "#for-wild:\(syntax.pattern.positionAfterSkippingLeadingTrivia.utf8Offset)"
    } else {
      throw TranslationError("for loops support only simple identifier or wildcard patterns")
    }
    var context = self
    context.breakTargetsSwitch = false
    if let rangeStmts = try forRangeLiteralStatement(syntax, iterID: iterID, context: &context, resultType: resultType) {
      return rangeStmts
    }
    if let reversed = try forReversedSequence(syntax, iterID: iterID, context: &context, resultType: resultType) {
      switch reversed {
      case .statements(let stmts): return stmts
      case .sequence(let seq):
        return try forSequenceOrRangeStatement(syntax, iterID: iterID, seq: seq, context: &context, resultType: resultType)
      }
    }
    let seq = try expression(syntax.sequence)
    return try forSequenceOrRangeStatement(syntax, iterID: iterID, seq: seq, context: &context, resultType: resultType)
  }

  private func forZipStatement(_ syntax: ForStmtSyntax, resultType: VerificationType) throws -> [VerificationStatement]? {
    guard let tuplePat = syntax.pattern.as(TuplePatternSyntax.self), tuplePat.elements.count == 2,
      let zipCall = syntax.sequence.as(FunctionCallExprSyntax.self),
      let callee = zipCall.calledExpression.as(DeclReferenceExprSyntax.self), callee.baseName.text == "zip",
      zipCall.arguments.count == 2, zipCall.trailingClosure == nil, zipCall.additionalTrailingClosures.isEmpty else {
      return nil
    }
    let zipSym = try session.symbol(at: callee.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard zipSym.moduleName == "Swift" else {
      throw TranslationError("for-in zip loop requires Swift.zip")
    }
    let zipArgs = Array(zipCall.arguments)
    func asSequence(_ exprSyntax: ExprSyntax) throws -> (seq: VerificationExpression, elem: VerificationType) {
      let e = try expression(exprSyntax)
      if e.type == .data { return (.builtin(.dataBytes, [e], .sequence(.uint8)), .uint8) }
      if e.type == .text {
        try TextProfile(validating: textProfile).require(.textChars)
        return (.builtin(.textChars, [e], .sequence(.character)), .character)
      }
      if case .sequence(let elem) = e.type { return (e, elem) }
      if case .arraySlice(let elem) = e.type { return (.builtin(.arrayFromSlice, [e], .sequence(elem)), elem) }
      throw TranslationError("for-in zip supports only arrays, ArraySlice, Data, and asciiNoCR String")
    }
    let lhs = try asSequence(zipArgs[0].expression)
    let rhs = try asSequence(zipArgs[1].expression)
    let off = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let lhsSnapID = "#zip_lhs:\(off)"
    let rhsSnapID = "#zip_rhs:\(off)"
    let idxID = "#zip_idx:\(off)"
    let lhsVar = VerificationExpression.variable(lhsSnapID, lhs.seq.type)
    let rhsVar = VerificationExpression.variable(rhsSnapID, rhs.seq.type)
    let idxVar = VerificationExpression.variable(idxID, .int)
    let patElems = Array(tuplePat.elements)
    func extractPat(_ pat: PatternSyntax) throws -> String? {
      let inner = pat.as(ValueBindingPatternSyntax.self)?.pattern ?? pat
      if inner.is(WildcardPatternSyntax.self) { return nil }
      guard let ident = inner.as(IdentifierPatternSyntax.self) else {
        throw TranslationError("for-in zip supports only identifier or wildcard tuple patterns")
      }
      return try session.symbol(at: ident.identifier.positionAfterSkippingLeadingTrivia.utf8Offset).usr
    }
    let leftID = try extractPat(patElems[0].pattern)
    let rightID = try extractPat(patElems[1].pattern)
    var context = self
    context.breakTargetsSwitch = false
    context.activeForIndexID = idxID
    var bindStmts: [VerificationStatement] = []
    if let leftID {
      context.variables[leftID] = lhs.elem
      bindStmts.append(.bind(leftID, lhs.elem, .index(lhsVar, idxVar, lhs.elem)))
    }
    if let rightID {
      context.variables[rightID] = rhs.elem
      bindStmts.append(.bind(rightID, rhs.elem, .index(rhsVar, idxVar, rhs.elem)))
    }
    let invariants = try proofs?.loop(syntax, kind: "invariant", translator: context) ?? []
    let innerBody = try wrapForWhere(try context.blockStatements(syntax.body, resultType: resultType), syntax: syntax, in: context)
    let lenExpr = VerificationExpression.conditional(
      .binary("<=", .count(lhsVar), .count(rhsVar), .bool),
      .count(lhsVar), .count(rhsVar), .int)
    return [
      .bind(lhsSnapID, lhs.seq.type, lhs.seq),
      .bind(rhsSnapID, rhs.seq.type, rhs.seq),
      .forRange(idxID, indexID: idxID, lower: .integer("0"), upper: lenExpr, inclusive: false,
        invariants: invariants, body: bindStmts + innerBody),
    ]
  }

  private func lowerForBody(
    _ syntax: ForStmtSyntax,
    iterID: String,
    elemType: VerificationType,
    indexID: String,
    context: inout ExpressionTranslator,
    resultType: VerificationType
  ) throws -> (invariants: [VerificationExpression], body: [VerificationStatement]) {
    context.variables[iterID] = elemType
    context.activeForIndexID = indexID
    let invariants = try proofs?.loop(syntax, kind: "invariant", translator: context) ?? []
    let body = try wrapForWhere(try context.blockStatements(syntax.body, resultType: resultType), syntax: syntax, in: context)
    return (invariants, body)
  }

  private func forRangeLiteralStatement(_ syntax: ForStmtSyntax, iterID: String,
    context: inout ExpressionTranslator, resultType: VerificationType) throws -> [VerificationStatement]? {
    guard let range = syntax.sequence.as(InfixOperatorExprSyntax.self),
      let op = range.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
      op == "..<" || op == "..." else {
      return nil
    }
    let lo = try expression(range.leftOperand, expected: .int)
    let hi = try expression(range.rightOperand, expected: .int)
    let indexID = "#for_index:\(syntax.positionAfterSkippingLeadingTrivia.utf8Offset)"
    let (invariants, body) = try lowerForBody(syntax, iterID: iterID, elemType: .int, indexID: indexID,
      context: &context, resultType: resultType)
    return [.forRange(iterID, indexID: indexID, lower: lo, upper: hi, inclusive: op == "...",
      invariants: invariants, body: body)]
  }

  private func iterableSequence(_ expr: VerificationExpression,
    allowText: Bool = true) throws -> (seq: VerificationExpression, elem: VerificationType)? {
    if case .sequence(let elem) = expr.type { return (expr, elem) }
    if expr.type == .data { return (.builtin(.dataBytes, [expr], .sequence(.uint8)), .uint8) }
    if allowText && expr.type == .text {
      try TextProfile(validating: textProfile).require(.textChars)
      return (.builtin(.textChars, [expr], .sequence(.character)), .character)
    }
    return nil
  }

  private enum ReversedForResult {
    case statements([VerificationStatement])
    case sequence(VerificationExpression)
  }

  private func forReversedSequence(_ syntax: ForStmtSyntax, iterID: String,
    context: inout ExpressionTranslator, resultType: VerificationType) throws -> ReversedForResult? {
    guard let call = syntax.sequence.as(FunctionCallExprSyntax.self),
      call.arguments.isEmpty, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      return nil
    }
    let revBase: VerificationExpression?
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "reversed",
      let base = member.base,
      let sym = try? session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
      sym.moduleName == "Swift" {
      revBase = try expression(base)
    } else if let ident = call.calledExpression.as(DeclReferenceExprSyntax.self),
      ident.baseName.text == "reversed",
      let selfParam,
      let sym = try? session.symbol(at: ident.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
      sym.moduleName == "Swift" {
      revBase = .variable(selfParam.id, selfParam.type)
    } else {
      return nil
    }
    guard let revBase else { return nil }
    if revBase.type == .range(.int) || revBase.type == .closedRange(.int) {
      let inclusive = revBase.type == .closedRange(.int)
      let off = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
      let rangeID = "#for_rev_range:\(off)"
      let idxID = "#for_index:\(off)"
      let rangeVar = VerificationExpression.variable(rangeID, revBase.type)
      let lo = VerificationExpression.builtin(.rangeLowerBound, [rangeVar], .int)
      let hi = VerificationExpression.builtin(.rangeUpperBound, [rangeVar], .int)
      let countExpr: VerificationExpression = inclusive
        ? .binary("+", .binary("-", hi, lo, .int), .integer("1"), .int)
        : .binary("-", hi, lo, .int)
      let topExpr: VerificationExpression = inclusive ? hi : .binary("-", hi, .integer("1"), .int)
      let iterValue = VerificationExpression.binary("-", topExpr, .variable(idxID, .int), .int)
      let (invariants, body) = try lowerForBody(syntax, iterID: iterID, elemType: .int, indexID: idxID,
        context: &context, resultType: resultType)
      return .statements([
        .bind(rangeID, revBase.type, revBase),
        .forRange(idxID, indexID: idxID, lower: .integer("0"), upper: countExpr, inclusive: false,
          invariants: invariants, body: [.bind(iterID, .int, iterValue)] + body),
      ])
    }
    guard let (seq, elem) = try iterableSequence(revBase) else {
      throw TranslationError("for loops support reversed() only on arrays, Data, and asciiNoCR String")
    }
    return .sequence(.builtin(.seqReversed, [seq], .sequence(elem)))
  }

  private func forSequenceOrRangeStatement(_ syntax: ForStmtSyntax, iterID: String,
    seq: VerificationExpression, context: inout ExpressionTranslator,
    resultType: VerificationType) throws -> [VerificationStatement] {
    let off = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let indexID = "#for_index:\(off)"
    if seq.type == .range(.int) || seq.type == .closedRange(.int) {
      let rangeID = "#for_range:\(off)"
      let rangeVar = VerificationExpression.variable(rangeID, seq.type)
      let (invariants, body) = try lowerForBody(syntax, iterID: iterID, elemType: .int, indexID: indexID,
        context: &context, resultType: resultType)
      return [
        .bind(rangeID, seq.type, seq),
        .forRange(iterID, indexID: indexID,
          lower: .builtin(.rangeLowerBound, [rangeVar], .int),
          upper: .builtin(.rangeUpperBound, [rangeVar], .int),
          inclusive: seq.type == .closedRange(.int), invariants: invariants, body: body),
      ]
    }
    guard let (loweredSeq, elemType) = try iterableSequence(seq) else {
      throw TranslationError("for loops support only integer ranges (..< / ...), arrays, Data, and asciiNoCR String")
    }
    let (invariants, body) = try lowerForBody(syntax, iterID: iterID, elemType: elemType, indexID: indexID,
      context: &context, resultType: resultType)
    return [.forSequence(iterID, indexID: indexID, type: elemType, sequence: loweredSeq,
      invariants: invariants, body: body)]
  }

  private func doCatchStatement(_ syntax: DoStmtSyntax, resultType: VerificationType) throws -> VerificationStatement {
    guard !syntax.catchClauses.isEmpty else {
      throw TranslationError("do statements without catch clauses are unsupported")
    }
    let caughtErrorType = try inferDoCatchErrorType(syntax)
    var doContext = self
    doContext.currentErrorType = caughtErrorType
    let doBody = try doContext.blockStatements(syntax.body, resultType: resultType)
    let errorParamID = "#catch-err:\(syntax.positionAfterSkippingLeadingTrivia.utf8Offset)"
    let errorParam = VerificationParameter(id: errorParamID, type: caughtErrorType)
    let clauses = Array(syntax.catchClauses)
    if clauses.count == 1, let single = clauses.first, isCatchAllClause(single) {
      let catchBody = try translateCatchAllBody(single, errorParam: errorParam, resultType: resultType)
      return .doCatch(body: doBody, errorParam: errorParam, catchBody: catchBody)
    }
    // Pattern-matching catch clauses over a modeled enum error type.
    guard case .nominal(let typeID, let typeArgs) = caughtErrorType,
      nominals.catalog.types[typeID]?.kind == .enumeration else {
      throw TranslationError("Pattern catch clauses require a modeled enum error type")
    }
    let constructors = try nominals.substitutedConstructors(for: typeID, arguments: typeArgs)
    var covered = Set<String>()
    var matchCases: [VerificationMatchCase<[VerificationStatement]>] = []
    var sawCatchAll = false
    for clause in clauses {
      guard !sawCatchAll else {
        throw TranslationError("Catch clauses after a catch-all clause are unsupported")
      }
      if isCatchAllClause(clause) {
        sawCatchAll = true
        let body = try translateCatchAllBody(clause, errorParam: errorParam, resultType: resultType)
        for constructor in constructors where !covered.contains(constructor.id) {
          matchCases.append(VerificationMatchCase(constructorID: constructor.id,
            bindings: constructor.fields.map { _ in nil }, body: body))
          covered.insert(constructor.id)
        }
        continue
      }
      guard clause.catchItems.count == 1, let item = clause.catchItems.first,
        item.whereClause == nil, let rawPattern = item.pattern else {
        throw TranslationError("Catch clauses support single case patterns without where clauses, or a catch-all")
      }
      let pattern = rawPattern.as(ValueBindingPatternSyntax.self)?.pattern ?? rawPattern
      guard let expr = pattern.as(ExpressionPatternSyntax.self)?.expression else {
        throw TranslationError("Catch pattern must be an enum case or catch-all binding")
      }
      let call = expr.as(FunctionCallExprSyntax.self)
      guard let member = (call?.calledExpression ?? expr).as(MemberAccessExprSyntax.self),
        let constructor = try nominals.enumCase(at: member, typeID: typeID, arguments: typeArgs, session: session) else {
        throw TranslationError("Catch pattern is not a compiler-bound case of the caught error enum")
      }
      guard covered.insert(constructor.id).inserted else {
        throw TranslationError("Repeated catch case patterns are unsupported")
      }
      let payloads: [ExprSyntax]
      if let call {
        guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
          call.arguments.count == constructor.fields.count else {
          throw TranslationError("Catch enum pattern arguments do not match associated values")
        }
        payloads = call.arguments.map(\.expression)
      } else {
        payloads = []
      }
      var branch = self
      let bindings = try branch.switchBindings(payloads, fields: constructor.fields)
      let body = try branch.blockStatements(clause.body, resultType: resultType)
      matchCases.append(VerificationMatchCase(constructorID: constructor.id, bindings: bindings, body: body))
    }
    let uncovered = constructors.filter { !covered.contains($0.id) }
    if !uncovered.isEmpty {
      guard currentErrorType == caughtErrorType || currentErrorType == .anyError else {
        throw TranslationError("Non-exhaustive catch clauses require an enclosing throwing function with compatible error type")
      }
      let rethrowVal: VerificationExpression = currentErrorType == .anyError && caughtErrorType != .anyError
        ? .builtin(.errorErase, [.variable(errorParam.id, caughtErrorType)], .anyError)
        : .variable(errorParam.id, caughtErrorType)
      for constructor in uncovered {
        matchCases.append(VerificationMatchCase(constructorID: constructor.id,
          bindings: constructor.fields.map { _ in nil },
          body: [.thrown(rethrowVal)]))
      }
    }
    let matchStmt = VerificationStatement.matched(VerificationMatch(
      input: .variable(errorParam.id, caughtErrorType), cases: matchCases))
    return .doCatch(body: doBody, errorParam: errorParam, catchBody: [matchStmt])
  }

  private func isCatchAllClause(_ clause: CatchClauseSyntax) -> Bool {
    if clause.catchItems.isEmpty { return true }
    guard clause.catchItems.count == 1, let item = clause.catchItems.first, item.whereClause == nil else {
      return false
    }
    guard let pattern = item.pattern else { return true }
    let unwrapped = pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? pattern
    return unwrapped.is(IdentifierPatternSyntax.self) || unwrapped.is(WildcardPatternSyntax.self)
  }

  private func translateCatchAllBody(_ clause: CatchClauseSyntax, errorParam: VerificationParameter,
    resultType: VerificationType) throws -> [VerificationStatement] {
    var branch = self
    if let item = clause.catchItems.first, let pattern = item.pattern {
      let unwrapped = pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? pattern
      if let ident = unwrapped.as(IdentifierPatternSyntax.self) {
        let sym = try session.symbol(at: ident.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
        branch.variables[sym.usr] = errorParam.type
        branch.aliases[sym.usr] = errorParam.id
      }
    } else {
      // Implicit `error` binding in bare `catch { ... }`.
      branch.implicitCatchError = (errorParam.id, errorParam.type)
    }
    return try branch.blockStatements(clause.body, resultType: resultType)
  }

  private func inferDoCatchErrorType(_ syntax: DoStmtSyntax) throws -> VerificationType {
    if let throwsType = syntax.throwsClause?.type {
      if let id = try? typeIdentity(throwsType, session: session) {
        return try nominals.reference(id)
      }
      return try verificationType(throwsType.trimmedDescription, generics: generics, nominals: nominals)
    }
    for clause in syntax.catchClauses {
      for item in clause.catchItems {
        guard let rawPattern = item.pattern else { continue }
        let pattern = rawPattern.as(ValueBindingPatternSyntax.self)?.pattern ?? rawPattern
        if let ident = pattern.as(IdentifierPatternSyntax.self),
          let sym = try? session.symbol(at: ident.identifier.positionAfterSkippingLeadingTrivia.utf8Offset),
          let mapped = try? verificationType(sym.type, generics: generics, nominals: nominals) {
          return mapped
        }
        if let expr = pattern.as(ExpressionPatternSyntax.self)?.expression {
          let call = expr.as(FunctionCallExprSyntax.self)
          if let member = (call?.calledExpression ?? expr).as(MemberAccessExprSyntax.self),
            let sym = try? session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
            let ownerID = nominals.catalog.owners[sym.usr] {
            return try nominals.reference(ownerID)
          }
        }
      }
      if clause.catchItems.isEmpty {
        let finder = ImplicitErrorFinder()
        finder.walk(clause.body)
        for token in finder.tokens {
          if let sym = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
            sym.kind.hasSuffix(".var.local"),
            let mapped = try? verificationType(sym.type, generics: generics, nominals: nominals) {
            return mapped
          }
        }
      }
    }
    // Inspect calls/throws in the do body for compiler-known error types.
    let bodyFinder = DoBodyErrorFinder()
    bodyFinder.walk(syntax.body)
    var bodyErrorTypes: [VerificationType] = []
    for token in bodyFinder.callTokens {
      if let sym = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
        let sig = signaturesByID[sym.usr], let errType = sig.errorType {
        bodyErrorTypes.append(errType)
      }
    }
    for base in bodyFinder.resultGetBases {
      if let t = try? compilerType(base), case .result(_, let failure) = t {
        bodyErrorTypes.append(failure)
      }
    }
    for expr in bodyFinder.thrownExprs {
      if let call = expr.as(FunctionCallExprSyntax.self), isExternErrorInitCall(call) {
        bodyErrorTypes.append(.anyError)
      } else if let t = try? compilerType(expr) {
        bodyErrorTypes.append(t)
      }
    }
    if !bodyErrorTypes.isEmpty {
      if bodyErrorTypes.contains(.anyError) { return .anyError }
      let first = bodyErrorTypes[0]
      if bodyErrorTypes.allSatisfy({ $0 == first }) { return first }
      return .anyError
    }
    if let currentErrorType { return currentErrorType }
    throw TranslationError("Cannot determine error type for do/catch; write 'do throws(MyError)' or bind the caught error")
  }

  private func conditional(_ syntax: IfExprSyntax, resultType: VerificationType,
    implicitReturn: Bool) throws -> [VerificationStatement] {
    var elseContext = self
    let elseBody: [VerificationStatement]
    if let branch = syntax.elseBody?.as(IfExprSyntax.self) {
      elseBody = try elseContext.conditional(branch, resultType: resultType, implicitReturn: implicitReturn)
    } else if let body = syntax.elseBody?.as(CodeBlockSyntax.self) {
      elseBody = try elseContext.blockStatements(body, resultType: resultType, implicitReturn: implicitReturn)
    } else { elseBody = [] }
    return try conditions(Array(syntax.conditions), failure: elseBody) { context in
      var branch = context
      return try branch.blockStatements(syntax.body, resultType: resultType, implicitReturn: implicitReturn)
    }
  }

  private func conditions(_ remaining: [ConditionElementSyntax], failure: [VerificationStatement],
    success: (ExpressionTranslator) throws -> [VerificationStatement]) throws -> [VerificationStatement] {
    guard let first = remaining.first else { return try success(self) }
    let rest = Array(remaining.dropFirst())
    if let syntax = first.condition.as(ExprSyntax.self) {
      if let (prelude, test) = try unwrapCollectionMutation(syntax) {
        guard test.type == .bool else { throw TranslationError("Condition is not Bool") }
        return prelude + [.branch(test, try conditions(rest, failure: failure, success: success), failure)]
      }
      let test = try expression(syntax, expected: .bool)
      guard test.type == .bool else { throw TranslationError("Condition is not Bool") }
      return [.branch(test, try conditions(rest, failure: failure, success: success), failure)]
    }
    if let patternCond = first.condition.as(MatchingPatternConditionSyntax.self) {
      return try matchingPatternCondition(patternCond, failure: failure) { branch in
        try branch.conditions(rest, failure: failure, success: success)
      }
    }
    guard let optional = first.condition.as(OptionalBindingConditionSyntax.self) else {
      throw TranslationError("Conditions support Boolean expressions, pattern matching, and single optional bindings")
    }
    return try optionalCondition(optional, failure: failure) { branch in
      try branch.conditions(rest, failure: failure, success: success)
    }
  }

  private func matchingPatternCondition(_ condition: MatchingPatternConditionSyntax,
    failure: [VerificationStatement],
    success: (ExpressionTranslator) throws -> [VerificationStatement]) throws -> [VerificationStatement] {
    let input = try expression(condition.initializer.value)
    let constructors = try switchConstructors(for: input.type)
    let inner = condition.pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? condition.pattern
    guard let patExpr = inner.as(ExpressionPatternSyntax.self)?.expression else {
      throw TranslationError("Pattern-matching conditions support only enum/Optional/Result case patterns")
    }
    let (matchedCtor, payloads) = try switchPatternExpr(patExpr, type: input.type, constructors: constructors)
    var branch = self
    let bindings = try branch.switchBindings(payloads, fields: matchedCtor.fields)
    let yesBody = try success(branch)
    if case .optional = input.type {
      if matchedCtor.id == "optional.some" {
        return [.optionalMatch(VerificationOptionalMatch(input: input, binding: bindings.first ?? nil,
          present: yesBody, absent: failure))]
      } else {
        return [.optionalMatch(VerificationOptionalMatch(input: input, binding: nil,
          present: failure, absent: yesBody))]
      }
    }
    let cases = constructors.map { ctor -> VerificationMatchCase<[VerificationStatement]> in
      if ctor.id == matchedCtor.id {
        return VerificationMatchCase(constructorID: ctor.id, bindings: bindings, body: yesBody)
      }
      return VerificationMatchCase(constructorID: ctor.id, bindings: ctor.fields.map { _ in nil }, body: failure)
    }
    return [.matched(VerificationMatch(input: input, cases: cases))]
  }

  private func optionalCondition(_ syntax: OptionalBindingConditionSyntax, failure: [VerificationStatement],
    success: (ExpressionTranslator) throws -> [VerificationStatement]) throws -> [VerificationStatement] {
    guard let pattern = syntax.pattern.as(IdentifierPatternSyntax.self) else {
      throw TranslationError("Conditions support Boolean expressions and single optional bindings")
    }
    let binding = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
    let type = try verificationType(binding.type, generics: generics, nominals: nominals)
    let prelude: [VerificationStatement]
    let value: VerificationExpression
    if let initializer = syntax.initializer,
      let tryMut = try tryMutatingMethodCall(initializer.value,
        bindResult: VerificationParameter(id: "#opt_try_mut:\(syntax.positionAfterSkippingLeadingTrivia.utf8Offset)", type: .optional(type))) {
      let optID = "#opt_try_mut:\(syntax.positionAfterSkippingLeadingTrivia.utf8Offset)"
      prelude = tryMut
      value = .variable(optID, .optional(type))
    } else if let initializer = syntax.initializer,
      let mutated = try unwrapCollectionMutation(initializer.value) {
      prelude = mutated.prelude
      value = mutated.result
    } else {
      prelude = []
      value = try optionalInput(syntax, binding: binding)
    }
    guard value.type == .optional(type) else { throw TranslationError("Optional binding differs from its compiler payload type") }

    // Only the successful branch can see the unwrapped binding.
    var branch = self
    branch.variables[binding.usr] = type
    let payload = VerificationParameter(id: binding.usr, type: refinements[binding.usr] ?? type)
    return prelude + [.optionalMatch(VerificationOptionalMatch(input: value, binding: payload,
      present: try success(branch), absent: failure))]
  }

  func optionalInput(_ syntax: OptionalBindingConditionSyntax,
    binding: CompilerSymbol) throws -> VerificationExpression {
    if let initializer = syntax.initializer { return try expression(initializer.value) }
    // Shorthand `if let x` has two identities at the same token. SourceKit's
    // secondary symbol identifies the original optional, not a name search.
    let originals = binding.secondarySymbols.filter { variables[$0.usr] != nil }
    if originals.count == 1, let original = originals.first, let type = variables[original.usr] {
      return .variable(aliases[original.usr] ?? original.usr, type)
    }
    if let selfParam {
      let selfExpr = structInitContext?.constructedSelf() ?? VerificationExpression.variable(selfParam.id, selfParam.type)
      if case .nominal(let ownerID, let ownerArgs) = selfParam.type,
        nominals.catalog.types[ownerID]?.kind == .structure,
        let constructors = try? nominals.substitutedConstructors(for: ownerID, arguments: ownerArgs) {
        let matchedFields = binding.secondarySymbols.compactMap { sym in
          constructors[0].fields.first(where: { $0.id == sym.usr })
        }
        if matchedFields.count == 1, let field = matchedFields.first {
          if let localID = structInitContext?.fieldLocals[field.id] {
            return .variable(localID, field.type)
          }
          return .project(selfExpr, field.id, field.type)
        }
      }
      let matchedProps = binding.secondarySymbols.compactMap { sym -> FunctionSignature? in
        guard let sig = signaturesByID[sym.usr], sig.isComputedProperty, sig.ownerTypeID == selfParam.ownerTypeID else { return nil }
        return sig
      }
      if matchedProps.count == 1, let sig = matchedProps.first {
        guard !inSpecification || pureFunctions.contains(sig.id) else {
          throw TranslationError("Only verified pure properties are callable in specifications")
        }
        return .call(sig.id, sig.isStatic ? [] : [selfExpr], sig.resultType)
      }
    }
    throw TranslationError("Missing compiler binding for shorthand optional input")
  }

  private func local(_ syntax: ExprSyntax) throws -> (String, VerificationType) {
    if let reference = syntax.as(DeclReferenceExprSyntax.self) {
      if reference.baseName.text == "self", let selfParam {
        return (selfParam.id, selfParam.type)
      }
      let symbol = try session.symbol(at: reference.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard let type = variables[symbol.usr] else { throw TranslationError("Mutation target lacks a local compiler binding") }
      return (symbol.usr, type)
    }
    throw TranslationError("Mutation requires a local variable")
  }

  private func mutablePath(_ syntax: ExprSyntax) throws -> (rootID: String, rootType: VerificationType, steps: [VerificationPathStep], targetType: VerificationType) {
    if let reference = syntax.as(DeclReferenceExprSyntax.self) {
      if reference.baseName.text == "self", let selfParam {
        return (selfParam.id, selfParam.type, [], selfParam.type)
      }
      let symbol = try session.symbol(at: reference.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let type = variables[symbol.usr] {
        return (symbol.usr, type, [], type)
      }
      if let selfParam, case .nominal(let ownerID, let ownerArgs) = selfParam.type,
        nominals.catalog.types[ownerID]?.kind == .structure,
        let constructors = try? nominals.substitutedConstructors(for: ownerID, arguments: ownerArgs),
        let field = constructors[0].fields.first(where: { $0.id == symbol.usr }) {
        if let localID = structInitContext?.fieldLocals[field.id] {
          return (localID, field.type, [], field.type)
        }
        return (selfParam.id, selfParam.type, [.field(field.id, field.type)], field.type)
      }
      throw TranslationError("Mutation target lacks a local compiler binding")
    }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base {
      if let ctx = structInitContext,
        let baseRef = base.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" {
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        if let field = ctx.constructor.fields.first(where: { $0.id == binding.usr }),
          let localID = ctx.fieldLocals[field.id] {
          return (localID, field.type, [], field.type)
        }
      }
      let (rootID, rootType, steps, baseType) = try mutablePath(base)
      guard case .nominal(let typeID, let typeArgs) = baseType, nominals.catalog.types[typeID]?.kind == .structure else {
        throw TranslationError("Field mutation requires a modeled struct")
      }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      let constructors = try nominals.substitutedConstructors(for: typeID, arguments: typeArgs)
      guard let field = constructors[0].fields.first(where: { $0.id == binding.usr }) else {
        throw TranslationError("Field mutation requires a stored struct field")
      }
      return (rootID, rootType, steps + [.field(field.id, field.type)], field.type)
    }
    if let sub = syntax.as(SubscriptCallExprSyntax.self),
      sub.arguments.count == 1, let arg = sub.arguments.first, arg.label == nil {
      let (rootID, rootType, steps, baseType) = try mutablePath(sub.calledExpression)
      guard case .sequence(let element) = baseType else {
        throw TranslationError("Subscript path mutation requires an array")
      }
      try requireStdlibSymbol(at: sub.leftSquare, modules: ["Swift"], description: "Array subscript")
      let index = try expression(arg.expression, expected: .int)
      return (rootID, rootType, steps + [.index(index, element)], element)
    }
    throw TranslationError("Unsupported mutation target: \(syntax.trimmedDescription)")
  }

  /// Evaluates each path index once into a temporary binding so reads and writes
  /// on nested paths share the same index values and preserve left-to-right traps.
  private func materializePath(
    rootID: String,
    rootType: VerificationType,
    steps: [VerificationPathStep],
    targetType: VerificationType,
    offset: Int,
    alwaysBindIndices: Bool = false,
    bindIndexedTarget: Bool = false
  ) -> (prelude: [VerificationStatement], steps: [VerificationPathStep], readExpr: VerificationExpression) {
    var prelude: [VerificationStatement] = []
    var resolved: [VerificationPathStep] = []
    var current = VerificationExpression.variable(rootID, rootType)
    var hasIndexStep = false
    for (idx, step) in steps.enumerated() {
      switch step {
      case .field(let fieldID, let fieldType):
        resolved.append(step)
        current = .project(current, fieldID, fieldType)
      case .index(let idxExpr, let elemType):
        hasIndexStep = true
        let isSimple: Bool
        if !alwaysBindIndices {
          switch idxExpr {
          case .variable, .integer, .typedInteger: isSimple = true
          default: isSimple = false
          }
        } else {
          isSimple = false
        }
        if isSimple {
          resolved.append(step)
          current = .index(current, idxExpr, elemType)
        } else {
          let idxID = "#path_idx:\(offset)_\(idx)"
          let idxRef = VerificationExpression.variable(idxID, .int)
          prelude.append(.bind(idxID, .int, idxExpr))
          resolved.append(.index(idxRef, elemType))
          current = .index(current, idxRef, elemType)
        }
      }
    }
    if bindIndexedTarget && hasIndexStep {
      let recvID = "#path_recv:\(offset)"
      prelude.append(.bind(recvID, targetType, current))
      current = .variable(recvID, targetType)
    }
    return (prelude, resolved, current)
  }

  private func mutatingAssignmentRHS(_ rhs: ExprSyntax, expected: VerificationType,
    offset: Int) throws -> (prelude: [VerificationStatement], value: VerificationExpression)? {
    let tmpID = "#assign_rhs:\(offset)"
    let tmpParam = VerificationParameter(id: tmpID, type: expected)
    if let tryMut = try tryMutatingMethodCall(rhs, bindResult: tmpParam) {
      return (tryMut, .variable(tmpID, expected))
    }
    if let call = rhs.as(FunctionCallExprSyntax.self),
      let rawType = try? compilerType(rhs), rawType != .void,
      let mutatingStmts = try mutatingMethodStatements(call, bindResult: VerificationParameter(id: tmpID, type: rawType)) {
      let value = try wrapInOptionalIfNeeded(.variable(tmpID, rawType), to: expected)
      return (mutatingStmts, value)
    }
    if let (prelude, rawResult) = try unwrapCollectionMutation(rhs) {
      let value = try wrapInOptionalIfNeeded(rawResult, to: expected)
      return (prelude, value)
    }
    return nil
  }

  private mutating func assignmentStatement(_ assignment: InfixOperatorExprSyntax) throws -> [VerificationStatement] {
    let off = assignment.positionAfterSkippingLeadingTrivia.utf8Offset
    if let subscriptCall = assignment.leftOperand.as(SubscriptCallExprSyntax.self),
      subscriptCall.arguments.count == 1, let argument = subscriptCall.arguments.first, argument.label == nil {
      if subscriptCall.calledExpression.is(DeclReferenceExprSyntax.self),
        let (id, type) = try? local(subscriptCall.calledExpression),
        case .sequence(let element) = type {
        try requireStdlibSymbol(at: subscriptCall.leftSquare, modules: ["Swift"], description: "Array subscript")
        let index = try expression(argument.expression, expected: .int)
        if let (prelude, value) = try mutatingAssignmentRHS(assignment.rightOperand, expected: element, offset: off) {
          let idxID = "#assign_idx:\(off)"
          return [.bind(idxID, .int, index)] + prelude + [.update(id, .variable(idxID, .int), value)]
        }
        return [.update(id, index, try expression(assignment.rightOperand, expected: element))]
      }
      if let (rootID, rootType, steps, baseType) = try? mutablePath(subscriptCall.calledExpression),
        case .dictionary(let keyType, let valType) = baseType {
        try requireStdlibSymbol(at: subscriptCall.leftSquare, modules: ["Swift"], description: "Dictionary subscript")
        let (pathPrelude, resolvedSteps, curDict) = materializePath(
          rootID: rootID, rootType: rootType, steps: steps, targetType: baseType,
          offset: off, bindIndexedTarget: true)
        let key = try expression(argument.expression, expected: keyType)
        if assignment.rightOperand.is(NilLiteralExprSyntax.self) {
          let updated = VerificationExpression.builtin(.dictionaryRemoveKey, [curDict, key], baseType)
          return pathPrelude + [resolvedSteps.isEmpty ? .dictionaryRemove(rootID, key) : .pathUpdate(rootID, resolvedSteps, updated)]
        }
        let rhsRaw = try expression(assignment.rightOperand)
        if rhsRaw.type == .optional(valType) {
          let keyParam = VerificationParameter(id: "dict_key#\(off)", type: keyType)
          let valParam = VerificationParameter(id: "dict_val#\(off)", type: valType)
          let updated = VerificationExpression.letIn(keyParam, key,
            .optionalMatch(VerificationOptionalMatch(
              input: rhsRaw,
              binding: valParam,
              present: .builtin(.dictionaryUpdateKey, [curDict, .variable(keyParam.id, keyType), .variable(valParam.id, valType)], baseType),
              absent: .builtin(.dictionaryRemoveKey, [curDict, .variable(keyParam.id, keyType)], baseType))))
          return pathPrelude + [resolvedSteps.isEmpty ? .assign(rootID, updated) : .pathUpdate(rootID, resolvedSteps, updated)]
        }
        let value = try expression(assignment.rightOperand, expected: valType)
        let updated = VerificationExpression.builtin(.dictionaryUpdateKey, [curDict, key, value], baseType)
        return pathPrelude + [resolvedSteps.isEmpty ? .dictionaryUpdate(rootID, key, value) : .pathUpdate(rootID, resolvedSteps, updated)]
      }
    }
    let (rootID, rootType, steps, targetType) = try mutablePath(assignment.leftOperand)
    func store(_ value: VerificationExpression, using resolvedSteps: [VerificationPathStep]) -> [VerificationStatement] {
      if let ctx = structInitContext, resolvedSteps.isEmpty, rootID == selfParam?.id {
        return ctx.unpack(value, offset: off)
      }
      if resolvedSteps.isEmpty { return [.assign(rootID, value)] }
      return [.pathUpdate(rootID, resolvedSteps, value)]
    }
    if let (prelude, value) = try mutatingAssignmentRHS(assignment.rightOperand, expected: targetType, offset: off) {
      let (indexBinds, resolvedSteps, _) = materializePath(
        rootID: rootID, rootType: rootType, steps: steps, targetType: targetType,
        offset: off, alwaysBindIndices: true)
      return indexBinds + prelude + store(value, using: resolvedSteps)
    }
    let value = try expression(assignment.rightOperand, expected: targetType)
    return store(value, using: steps)
  }

  private func compoundAssignmentStatement(_ assignment: InfixOperatorExprSyntax, op: String,
    opToken: TokenSyntax) throws -> [VerificationStatement] {
    try requireSwiftOperator(opToken)
    let (rootID, rootType, steps, targetType) = try mutablePath(assignment.leftOperand)
    guard targetType.isIntegerLike else {
      throw TranslationError("Compound assignment '\(op)=' is supported only on integer types")
    }
    let off = assignment.positionAfterSkippingLeadingTrivia.utf8Offset
    let (indexBinds, resolvedSteps, current) = materializePath(
      rootID: rootID, rootType: rootType, steps: steps, targetType: targetType, offset: off)
    let delta: VerificationExpression
    if op == "<<" || op == ">>" {
      delta = try expression(assignment.rightOperand)
      guard delta.type.isIntegerLike else {
        throw TranslationError("Shift count must be a modeled integer")
      }
    } else {
      delta = try expression(assignment.rightOperand, expected: targetType)
    }
    let combined = VerificationExpression.binary(op, current, delta, targetType)
    if resolvedSteps.isEmpty { return [.assign(rootID, combined)] }
    return indexBinds + [.pathUpdate(rootID, resolvedSteps, combined)]
  }

  private func externVoidOrNeverStatement(_ call: FunctionCallExprSyntax) throws -> VerificationStatement? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      let token = staticCalleeToken(call.calledExpression) else { return nil }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let sig = signaturesByID[binding.usr],
      let specs = sig.externParamSpecs,
      sig.resultType == .void || sig.isNever else { return nil }
    let args = try externCallArguments(call, sig: sig, specs: specs)
    return .discard(.call(sig.id, args, .void))
  }

  private func isPlainStringLiteral(_ syntax: ExprSyntax) -> Bool {
    var current = syntax
    while let tuple = current.as(TupleExprSyntax.self),
      tuple.elements.count == 1, let only = tuple.elements.first, only.label == nil {
      current = only.expression
    }
    guard let literal = current.as(StringLiteralExprSyntax.self) else { return false }
    return literal.segments.allSatisfy { $0.is(StringSegmentSyntax.self) }
  }

  private func runtimeAssertStatements(_ call: FunctionCallExprSyntax) throws -> [VerificationStatement]? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let token: TokenSyntax
    if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self) {
      token = ref.baseName
    } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base?.as(DeclReferenceExprSyntax.self), base.baseName.text == "Swift" {
      token = member.declName.baseName
    } else { return nil }
    let name = token.text
    guard ["assert", "precondition", "fatalError", "preconditionFailure", "assertionFailure"].contains(name) else {
      return nil
    }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    let hasCondition = (name == "assert" || name == "precondition")
    let args = Array(call.arguments)
    if hasCondition {
      guard let first = args.first, first.label == nil else {
        throw TranslationError("Swift.\(name) requires a Boolean condition argument")
      }
    }
    var prelude: [VerificationStatement] = []
    var sawMessage = false
    var sawFile = false
    var sawLine = false
    let trailingArgs = hasCondition ? Array(args.dropFirst()) : args
    for (offset, arg) in trailingArgs.enumerated() {
      if arg.label == nil {
        guard offset == 0, !sawMessage, !sawFile, !sawLine else {
          throw TranslationError("Unsupported positional argument in Swift.\(name)")
        }
        // Swift's message parameter is an @autoclosure () -> String evaluated only
        // when the assertion fails (which Dafny proves unreachable).
        sawMessage = true
      } else if arg.label?.text == "file" {
        guard !sawFile, !sawLine else {
          throw TranslationError("Unsupported 'file:' argument ordering in Swift.\(name)")
        }
        guard isPlainStringLiteral(arg.expression) else {
          throw TranslationError("Unsupported eager 'file:' argument in Swift.\(name); only a plain string literal is supported")
        }
        sawFile = true
      } else if arg.label?.text == "line" {
        guard !sawLine else {
          throw TranslationError("Duplicate 'line:' argument in Swift.\(name)")
        }
        let lineExpr = try expression(arg.expression, expected: .fixedInt(.uint))
        prelude.append(.discard(lineExpr))
        sawLine = true
      } else {
        throw TranslationError("Unsupported argument '\(arg.label?.text ?? ""):' in Swift.\(name)")
      }
    }
    if hasCondition {
      let cond = try expression(args[0].expression, expected: .bool)
      // Swift's `condition` parameter is `@autoclosure () -> Bool`, so eager `line:`
      // arguments in `prelude` are evaluated before `condition` is invoked.
      return prelude + [.runtimeAssert(cond)]
    }
    return prelude + [.runtimeAssert(.boolean(false))]
  }

  private func resolveMutatingCall(_ call: FunctionCallExprSyntax, requireThrowing: Bool)
    throws -> (sig: FunctionSignature, targetPath: (rootID: String, rootType: VerificationType, steps: [VerificationPathStep], targetType: VerificationType))? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let token: TokenSyntax
    let base: ExprSyntax?
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self), let memberBase = member.base {
      token = member.declName.baseName; base = memberBase
    } else if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), selfParam != nil {
      token = ref.baseName; base = nil
    } else { return nil }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let sig = signaturesByID[binding.usr], sig.isMutating,
      (!requireThrowing || sig.errorType != nil) else { return nil }
    let targetPath: (rootID: String, rootType: VerificationType, steps: [VerificationPathStep], targetType: VerificationType)
    if let base {
      targetPath = try mutablePath(base)
    } else if let selfParam, sig.ownerTypeID == selfParam.ownerTypeID {
      targetPath = (selfParam.id, selfParam.type, [], selfParam.type)
    } else { return nil }
    return (sig, targetPath)
  }

  private func emitMutatingCall(
    sig: FunctionSignature,
    targetPath: (rootID: String, rootType: VerificationType, steps: [VerificationPathStep], targetType: VerificationType),
    arguments: [VerificationExpression],
    bindResult: VerificationParameter?,
    offset: Int
  ) -> [VerificationStatement] {
    if let ctx = structInitContext, targetPath.steps.isEmpty, targetPath.rootID == selfParam?.id {
      let tmpSelfID = "#init_mut_self:\(offset)"
      return [
        .bind(tmpSelfID, ctx.selfType, ctx.constructedSelf()),
        .mutatingCall(targetID: tmpSelfID, path: [], calleeID: sig.id, arguments: arguments, bindResult: bindResult),
      ] + ctx.unpack(.variable(tmpSelfID, ctx.selfType), offset: offset)
    }
    return [.mutatingCall(targetID: targetPath.rootID, path: targetPath.steps, calleeID: sig.id,
      arguments: arguments, bindResult: bindResult)]
  }

  private func tryMutatingMethodCall(_ syntax: ExprSyntax,
    bindResult: VerificationParameter?) throws -> [VerificationStatement]? {
    guard let tryExpr = syntax.as(TryExprSyntax.self),
      tryExpr.questionOrExclamationMark?.tokenKind != .exclamationMark,
      let call = tryExpr.expression.as(FunctionCallExprSyntax.self),
      let (sig, targetPath) = try resolveMutatingCall(call, requireThrowing: true),
      let errType = sig.errorType else { return nil }
    let isOptional = tryExpr.questionOrExclamationMark?.tokenKind == .postfixQuestionMark
    let targetError: VerificationType
    if isOptional || currentErrorType == errType { targetError = errType }
    else if currentErrorType == .anyError { targetError = .anyError }
    else {
      throw TranslationError("Thrown error type from '\(sig.sourceName)' does not match enclosing throws/do-catch error type")
    }
    let args = try matchCallArguments(call, sig: sig, fnType: try compilerFunctionType(call.calledExpression))
    let off = tryExpr.positionAfterSkippingLeadingTrivia.utf8Offset
    let rawResID = "#try_mut_res:\(off)"
    let rawResType = VerificationType.result(success: sig.resultType, failure: errType)
    let callStmts = emitMutatingCall(sig: sig, targetPath: targetPath, arguments: args,
      bindResult: VerificationParameter(id: rawResID, type: rawResType), offset: off)
    let rawRef = VerificationExpression.variable(rawResID, rawResType)
    if isOptional {
      guard let bindResult else { return callStmts }
      let sigIsOpt: Bool = if case .optional = sig.resultType { true } else { false }
      let optExpr = VerificationExpression.tryOptional(rawRef,
        resultType: sigIsOpt ? sig.resultType : .optional(sig.resultType), flatten: sigIsOpt)
      return callStmts + [.bind(bindResult.id, bindResult.type, try wrapInOptionalIfNeeded(optExpr, to: bindResult.type))]
    }
    let propExpr = VerificationExpression.tryPropagate(rawRef, successType: sig.resultType, errorType: targetError)
    if let bindResult {
      return callStmts + [.bind(bindResult.id, bindResult.type, try wrapInOptionalIfNeeded(propExpr, to: bindResult.type))]
    }
    return callStmts + [.discard(propExpr)]
  }

  private func mutatingMethodStatements(_ call: FunctionCallExprSyntax,
    bindResult: VerificationParameter?) throws -> [VerificationStatement]? {
    guard let (sig, targetPath) = try resolveMutatingCall(call, requireThrowing: false) else { return nil }
    guard sig.errorType == nil else {
      throw TranslationError("Call to throwing mutating method '\(sig.sourceName)' requires 'try'")
    }
    let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
    let effectiveBind: VerificationParameter?
    if sig.resultType == .void {
      guard bindResult == nil else { throw TranslationError("Cannot bind result of a Void mutating method") }
      effectiveBind = nil
    } else {
      effectiveBind = bindResult ?? VerificationParameter(id: "#discard:\(off)", type: sig.resultType)
    }
    let args = try matchCallArguments(call, sig: sig, fnType: try compilerFunctionType(call.calledExpression))
    return emitMutatingCall(sig: sig, targetPath: targetPath, arguments: args, bindResult: effectiveBind, offset: off)
  }

  private func unwrapCollectionMutation(_ syntax: ExprSyntax, discardResult: Bool = false) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    if let call = syntax.as(FunctionCallExprSyntax.self) {
      if let res = try collectionMutationCall(call, discardResult: discardResult) { return res }
      let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
      if let resType = try? compilerType(syntax), resType != .void {
        let tmpID = "#mut_cond:\(off)"
        if let stmts = try mutatingMethodStatements(call, bindResult: VerificationParameter(id: tmpID, type: resType)) {
          return (stmts, .variable(tmpID, resType))
        }
      }
      return nil
    }
    if let infix = syntax.as(InfixOperatorExprSyntax.self),
      let op = infix.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
      op == "==" || op == "!=" {
      if infix.rightOperand.is(NilLiteralExprSyntax.self),
        let (prelude, inner) = try unwrapCollectionMutation(infix.leftOperand),
        case .optional = inner.type {
        let present = VerificationExpression.builtin(.optionalIsSome, [inner], .bool)
        return (prelude, op == "!=" ? present : .unary("!", present, .bool))
      }
      if infix.leftOperand.is(NilLiteralExprSyntax.self),
        let (prelude, inner) = try unwrapCollectionMutation(infix.rightOperand),
        case .optional = inner.type {
        let present = VerificationExpression.builtin(.optionalIsSome, [inner], .bool)
        return (prelude, op == "!=" ? present : .unary("!", present, .bool))
      }
    }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base,
      let (prelude, inner) = try unwrapCollectionMutation(base),
      case .tuple(let elementTypes) = inner.type,
      let idx = try tupleSlotIndex(of: member.declName.baseName.text, on: base, count: elementTypes.count) {
      return (prelude, .project(inner, "tuple#\(idx)", elementTypes[idx]))
    }
    if let prefix = syntax.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "!",
      let (prelude, inner) = try unwrapCollectionMutation(prefix.expression),
      inner.type == .bool {
      return (prelude, .unary("!", inner, .bool))
    }
    if let tuple = syntax.as(TupleExprSyntax.self), tuple.elements.count == 1,
      let only = tuple.elements.first, only.label == nil {
      return try unwrapCollectionMutation(only.expression, discardResult: discardResult)
    }
    return nil
  }

  private struct CollectionMutationTarget {
    let rootID: String
    let resolvedSteps: [VerificationPathStep]
    let curExpr: VerificationExpression
    let pathPrelude: [VerificationStatement]
    let type: VerificationType
    let offset: Int

    func update(_ newExpr: VerificationExpression) -> VerificationStatement {
      resolvedSteps.isEmpty ? .assign(rootID, newExpr) : .pathUpdate(rootID, resolvedSteps, newExpr)
    }

    func directOrPath(_ direct: VerificationStatement,
      pathExpr: @autoclosure () -> VerificationExpression) -> VerificationStatement {
      resolvedSteps.isEmpty ? direct : .pathUpdate(rootID, resolvedSteps, pathExpr())
    }

    func voidUpdate(_ newExpr: VerificationExpression) -> (prelude: [VerificationStatement], result: VerificationExpression) {
      (pathPrelude + [update(newExpr)], .builtin(.voidUnit, [], .void))
    }
  }

  private func collectionMutationCall(_ call: FunctionCallExprSyntax, discardResult: Bool = false) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    let mutationNames = ["append", "insert", "remove", "removeFirst", "removeLast", "swapAt", "removeValue", "updateValue", "removeAll", "formUnion", "reserveCapacity"]
    let name: String
    let tokenOffset: Int
    let rootID: String
    let rootType: VerificationType
    let steps: [VerificationPathStep]
    let type: VerificationType
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base,
      let memberName = member.declName.baseName.identifier?.name,
      mutationNames.contains(memberName) {
      guard let path = try? mutablePath(base) else { return nil }
      name = memberName
      tokenOffset = member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset
      (rootID, rootType, steps, type) = path
    } else if let ident = call.calledExpression.as(DeclReferenceExprSyntax.self),
      let identName = ident.baseName.identifier?.name,
      mutationNames.contains(identName),
      let selfParam {
      name = identName
      tokenOffset = ident.baseName.positionAfterSkippingLeadingTrivia.utf8Offset
      (rootID, rootType, steps, type) = (selfParam.id, selfParam.type, [], selfParam.type)
    } else {
      return nil
    }
    let binding = try session.symbol(at: tokenOffset)
    let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
    if case .sequence = type, name == "reserveCapacity" {
      guard binding.moduleName == "Swift",
        call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil else { return nil }
      let (pathPrelude, _, readExpr) = materializePath(
        rootID: rootID, rootType: rootType, steps: steps, targetType: type, offset: off)
      var prelude = pathPrelude
      if !steps.isEmpty { prelude.append(.discard(readExpr)) }
      prelude.append(.discard(try expression(argument.expression, expected: .int)))
      return (prelude, .builtin(.voidUnit, [], .void))
    }
    let (pathPrelude, resolvedSteps, curExpr) = materializePath(
      rootID: rootID, rootType: rootType, steps: steps, targetType: type,
      offset: off, bindIndexedTarget: true)
    let target = CollectionMutationTarget(
      rootID: rootID, resolvedSteps: resolvedSteps, curExpr: curExpr,
      pathPrelude: pathPrelude, type: type, offset: off)
    switch type {
    case .text: return try textMutationCall(call, name: name, binding: binding, target: target)
    case .data: return try dataMutationCall(call, name: name, binding: binding, target: target)
    case .sequence(let element): return try arrayMutationCall(call, name: name, binding: binding, element: element, target: target)
    case .set(let element): return try setMutationCall(call, name: name, binding: binding, element: element, target: target, discardResult: discardResult)
    case .dictionary(let keyType, let valType):
      return try dictionaryMutationCall(call, name: name, binding: binding, keyType: keyType, valType: valType, target: target)
    default: return nil
    }
  }

  private func textMutationCall(_ call: FunctionCallExprSyntax, name: String, binding: CompilerSymbol,
    target: CollectionMutationTarget) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    guard binding.moduleName == "Swift", name == "append",
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil else { return nil }
    let arg = try expression(argument.expression)
    if arg.type == .character {
      try TextProfile(validating: textProfile).require(.textAppendChar)
      return target.voidUpdate(.builtin(.textAppendChar, [target.curExpr, arg], .text))
    }
    if arg.type == .text {
      try TextProfile(validating: textProfile).require(.textConcat)
      return target.voidUpdate(.builtin(.textConcat, [target.curExpr, arg], .text))
    }
    return nil
  }

  private func dataMutationCall(_ call: FunctionCallExprSyntax, name: String, binding: CompilerSymbol,
    target: CollectionMutationTarget) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    guard (binding.moduleName == "Foundation" || binding.moduleName == "Swift"),
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    if name == "append", call.arguments.count == 1, let argument = call.arguments.first {
      if argument.label == nil {
        let arg = try expression(argument.expression)
        if arg.type == .uint8 { return target.voidUpdate(.builtin(.dataAppendByte, [target.curExpr, arg], .data)) }
        if arg.type == .data { return target.voidUpdate(.builtin(.dataAppendData, [target.curExpr, arg], .data)) }
      } else if argument.label?.text == "contentsOf" {
        let arg = try expression(argument.expression)
        if arg.type == .data { return target.voidUpdate(.builtin(.dataAppendData, [target.curExpr, arg], .data)) }
        if arg.type == .sequence(.uint8) { return target.voidUpdate(.builtin(.dataConcatSeq, [target.curExpr, arg], .data)) }
      }
    }
    if name == "insert", call.arguments.count == 2 {
      let args = Array(call.arguments)
      if args[0].label == nil, args[1].label?.identifier?.name == "at" {
        let byte = try expression(args[0].expression, expected: .uint8)
        let idx = try expression(args[1].expression, expected: .int)
        return target.voidUpdate(.builtin(.dataInsertByte, [target.curExpr, byte, idx], .data))
      }
    }
    if name == "removeFirst", call.arguments.isEmpty {
      let resID = "#mut_res:\(target.offset)"
      let firstExpr = VerificationExpression.builtin(.dataFirstByte, [target.curExpr], .uint8)
      let remStmt = target.update(.builtin(.dataRemoveFirst, [target.curExpr], .data))
      return (target.pathPrelude + [.bind(resID, .uint8, firstExpr), remStmt], .variable(resID, .uint8))
    }
    if name == "removeFirst", call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
      let n = try expression(arg.expression, expected: .int)
      return target.voidUpdate(.builtin(.dataRemoveFirstN, [target.curExpr, n], .data))
    }
    return nil
  }

  private func arrayMutationCall(_ call: FunctionCallExprSyntax, name: String, binding: CompilerSymbol,
    element: VerificationType, target: CollectionMutationTarget) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    guard binding.usr.hasPrefix("s:Sa") || binding.moduleName == "Swift" else { return nil }
    let noClosures = call.trailingClosure == nil && call.additionalTrailingClosures.isEmpty
    func removeAt(_ idxExpr: VerificationExpression) -> (prelude: [VerificationStatement], result: VerificationExpression) {
      let idxID = "#mut_idx:\(target.offset)", resID = "#mut_res:\(target.offset)"
      let idxRef = VerificationExpression.variable(idxID, .int)
      let resExpr = VerificationExpression.index(target.curExpr, idxRef, element)
      let removeStmt = target.directOrPath(.remove(target.rootID, idxRef),
        pathExpr: .builtin(.arrayRemoveAt, [target.curExpr, idxRef], target.type))
      return (target.pathPrelude + [.bind(idxID, .int, idxExpr), .bind(resID, element, resExpr), removeStmt],
        .variable(resID, element))
    }
    if name == "append", noClosures, call.arguments.count == 1, let argument = call.arguments.first {
      if argument.label == nil {
        let elem = try expression(argument.expression, expected: element)
        let stmt = target.directOrPath(.append(target.rootID, elem),
          pathExpr: .builtin(.arrayConcat, [target.curExpr, .array([elem], target.type)], target.type))
        return (target.pathPrelude + [stmt], .builtin(.voidUnit, [], .void))
      }
      if argument.label?.identifier?.name == "contentsOf" {
        let other = try expression(argument.expression)
        if other.type == target.type {
          return target.voidUpdate(.builtin(.arrayConcat, [target.curExpr, other], target.type))
        }
        if case .arraySlice(let sliceElem) = other.type, sliceElem == element {
          return target.voidUpdate(.builtin(.arrayConcat, [target.curExpr, .builtin(.arrayFromSlice, [other], target.type)], target.type))
        }
      }
    }
    if name == "removeFirst", noClosures, call.arguments.count == 1,
      let argument = call.arguments.first, argument.label == nil {
      return target.voidUpdate(.slice(target.curExpr, try expression(argument.expression, expected: .int), nil, target.type))
    }
    if name == "removeLast", noClosures, call.arguments.isEmpty {
      return removeAt(.binary("-", .count(target.curExpr), .integer("1"), .int))
    }
    if name == "removeLast", noClosures, call.arguments.count == 1,
      let argument = call.arguments.first, argument.label == nil {
      let n = try expression(argument.expression, expected: .int)
      return target.voidUpdate(.slice(target.curExpr, nil, .binary("-", .count(target.curExpr), n, .int), target.type))
    }
    if name == "swapAt", noClosures, call.arguments.count == 2 {
      let args = Array(call.arguments)
      guard args[0].label == nil, args[1].label == nil else {
        throw TranslationError("Unsupported Swift.Array.swapAt signature")
      }
      let iExpr = try expression(args[0].expression, expected: .int)
      let jExpr = try expression(args[1].expression, expected: .int)
      let iID = "#swap_i:\(target.offset)", jID = "#swap_j:\(target.offset)"
      let viID = "#swap_vi:\(target.offset)", vjID = "#swap_vj:\(target.offset)"
      let iRef = VerificationExpression.variable(iID, .int), jRef = VerificationExpression.variable(jID, .int)
      let viRef = VerificationExpression.variable(viID, element), vjRef = VerificationExpression.variable(vjID, element)
      let updateStmts: [VerificationStatement] = target.resolvedSteps.isEmpty
        ? [.update(target.rootID, iRef, vjRef), .update(target.rootID, jRef, viRef)]
        : [.pathUpdate(target.rootID, target.resolvedSteps + [.index(iRef, element)], vjRef),
           .pathUpdate(target.rootID, target.resolvedSteps + [.index(jRef, element)], viRef)]
      return (target.pathPrelude + [
        .bind(iID, .int, iExpr), .bind(jID, .int, jExpr),
        .bind(viID, element, .index(target.curExpr, iRef, element)),
        .bind(vjID, element, .index(target.curExpr, jRef, element)),
      ] + updateStmts, .builtin(.voidUnit, [], .void))
    }
    if name == "insert", noClosures, call.arguments.count == 2 {
      let args = Array(call.arguments)
      guard args[0].label == nil, args[1].label?.identifier?.name == "at" else {
        throw TranslationError("Unsupported Swift.Array.insert signature")
      }
      let elem = try expression(args[0].expression, expected: element)
      let idx = try expression(args[1].expression, expected: .int)
      let stmt = target.directOrPath(.insert(target.rootID, elem, idx),
        pathExpr: .builtin(.arrayInsertAt, [target.curExpr, elem, idx], target.type))
      return (target.pathPrelude + [stmt], .builtin(.voidUnit, [], .void))
    }
    if name == "remove", noClosures, call.arguments.count == 1,
      let argument = call.arguments.first, argument.label?.identifier?.name == "at" {
      return removeAt(try expression(argument.expression, expected: .int))
    }
    if name == "removeAll", noClosures, call.arguments.isEmpty {
      return target.voidUpdate(.array([], target.type))
    }
    if name == "removeAll" {
      guard let filtered = try removeAllWhereExpression(call, sequence: target.curExpr, elementType: element, resultType: target.type) else {
        throw TranslationError("Unsupported Swift.Array.removeAll signature")
      }
      return target.voidUpdate(filtered)
    }
    return nil
  }

  private func setMutationCall(_ call: FunctionCallExprSyntax, name: String, binding: CompilerSymbol,
    element: VerificationType, target: CollectionMutationTarget, discardResult: Bool) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    guard binding.moduleName == "Swift", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    if name == "removeAll", call.arguments.isEmpty {
      return target.voidUpdate(.builtin(.setLiteral, [], target.type))
    }
    if name == "formUnion", call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil {
      let other = try expression(argument.expression)
      let otherSet: VerificationExpression
      if other.type == target.type { otherSet = other }
      else if case .sequence(let otherElem) = other.type, otherElem == element {
        otherSet = .builtin(.setFromSeq, [other], target.type)
      } else {
        throw TranslationError("Swift.Set.formUnion requires a matching Set or Array argument")
      }
      return target.voidUpdate(.builtin(.setUnion, [target.curExpr, otherSet], target.type))
    }
    guard call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil else {
      throw TranslationError("Unsupported Swift.Set mutation")
    }
    let elem = try expression(argument.expression, expected: element)
    let argID = "#mut_arg:\(target.offset)", resID = "#mut_res:\(target.offset)"
    let argRef = VerificationExpression.variable(argID, element)
    if name == "insert" {
      let update = target.directOrPath(.setInsert(target.rootID, argRef),
        pathExpr: .builtin(.setUnion, [target.curExpr, .builtin(.setLiteral, [argRef], target.type)], target.type))
      if discardResult && element == .data {
        return (target.pathPrelude + [.bind(argID, element, elem), update], .builtin(.voidUnit, [], .void))
      }
      let tupleType = VerificationType.tuple([.bool, element])
      let wasInserted = VerificationExpression.unary("!", .builtin(.setContains, [target.curExpr, argRef], .bool), .bool)
      let memberExpr: VerificationExpression = element == .data
        ? .conditional(wasInserted, argRef, .builtin(.dataUnknownStartIndex, [argRef], .data), .data)
        : argRef
      let resExpr = VerificationExpression.builtin(.tupleMake, [wasInserted, memberExpr], tupleType)
      return (target.pathPrelude + [.bind(argID, element, elem), .bind(resID, tupleType, resExpr), update], .variable(resID, tupleType))
    }
    if name == "remove" {
      let update = target.directOrPath(.setRemove(target.rootID, argRef),
        pathExpr: .builtin(.setSubtracting, [target.curExpr, .builtin(.setLiteral, [argRef], target.type)], target.type))
      if discardResult && element == .data {
        return (target.pathPrelude + [.bind(argID, element, elem), update], .builtin(.voidUnit, [], .void))
      }
      let optType = VerificationType.optional(element)
      let present = VerificationExpression.builtin(.setContains, [target.curExpr, argRef], .bool)
      let removedExpr: VerificationExpression = element == .data
        ? .builtin(.dataUnknownStartIndex, [argRef], .data)
        : argRef
      let resExpr = VerificationExpression.conditional(present,
        .builtin(.optionalSome, [removedExpr], optType), .builtin(.optionalNone, [], optType), optType)
      return (target.pathPrelude + [.bind(argID, element, elem), .bind(resID, optType, resExpr), update], .variable(resID, optType))
    }
    return nil
  }

  private func dictionaryMutationCall(_ call: FunctionCallExprSyntax, name: String, binding: CompilerSymbol,
    keyType: VerificationType, valType: VerificationType,
    target: CollectionMutationTarget) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    guard binding.moduleName == "Swift", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    if name == "removeAll", call.arguments.isEmpty {
      return target.voidUpdate(.builtin(.dictionaryLiteral, [], target.type))
    }
    let optType = VerificationType.optional(valType)
    let keyID = "#mut_key:\(target.offset)", resID = "#mut_res:\(target.offset)"
    let keyRef = VerificationExpression.variable(keyID, keyType)
    let prevExpr = VerificationExpression.builtin(.dictionaryLookup, [target.curExpr, keyRef], optType)
    if name == "removeValue", call.arguments.count == 1,
      let argument = call.arguments.first, argument.label?.identifier?.name == "forKey" {
      let key = try expression(argument.expression, expected: keyType)
      let update = target.directOrPath(.dictionaryRemove(target.rootID, keyRef),
        pathExpr: .builtin(.dictionaryRemoveKey, [target.curExpr, keyRef], target.type))
      return (target.pathPrelude + [.bind(keyID, keyType, key), .bind(resID, optType, prevExpr), update], .variable(resID, optType))
    }
    if name == "updateValue", call.arguments.count == 2 {
      let args = Array(call.arguments)
      guard args[0].label == nil, args[1].label?.identifier?.name == "forKey" else {
        throw TranslationError("Unsupported Swift.Dictionary.updateValue signature")
      }
      let val = try expression(args[0].expression, expected: valType)
      let key = try expression(args[1].expression, expected: keyType)
      let valID = "#mut_val:\(target.offset)"
      let valRef = VerificationExpression.variable(valID, valType)
      let update = target.directOrPath(.dictionaryUpdate(target.rootID, keyRef, valRef),
        pathExpr: .builtin(.dictionaryUpdateKey, [target.curExpr, keyRef, valRef], target.type))
      return (target.pathPrelude + [.bind(valID, valType, val), .bind(keyID, keyType, key), .bind(resID, optType, prevExpr), update], .variable(resID, optType))
    }
    return nil
  }

  private mutating func registerLocalFunction(_ function: FunctionDeclSyntax) throws {
    guard function.body != nil else {
      throw TranslationError("Local function requires a body")
    }
    guard function.genericParameterClause == nil, function.genericWhereClause == nil else {
      throw TranslationError("Generic local functions are unsupported")
    }
    if let effects = function.signature.effectSpecifiers {
      guard effects.asyncSpecifier == nil, effects.throwsClause == nil else {
        throw TranslationError("async and throwing local functions are unsupported")
      }
    }
    for parameter in function.signature.parameterClause.parameters {
      guard parameter.attributes.isEmpty, parameter.modifiers.isEmpty,
        parameter.ellipsis == nil, parameter.defaultValue == nil,
        !parameter.type.is(AttributedTypeSyntax.self) else {
        throw TranslationError("Local function parameter attributes, inout, variadics, and defaults are unsupported")
      }
    }
    let fnSym = try session.symbol(at: function.name.positionAfterSkippingLeadingTrivia.utf8Offset)
    let params = try function.signature.parameterClause.parameters.map { parameter -> (id: String, type: VerificationType) in
      let name = parameter.secondName ?? parameter.firstName
      guard name.identifier != nil else {
        throw TranslationError("Local function parameters must be named")
      }
      let pSym = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
      let pType = try verificationType(pSym.type, generics: generics, nominals: nominals)
      return (pSym.usr, pType)
    }
    localFunctions[fnSym.usr] = LocalFunctionDef(id: fnSym.usr, syntax: function, params: params)
  }

  private mutating func localFunctionCallStatements(_ expr: ExprSyntax, targetID: String,
    targetType: VerificationType) throws -> [VerificationStatement]? {
    guard let call = expr.as(FunctionCallExprSyntax.self),
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      let callee = call.calledExpression.as(DeclReferenceExprSyntax.self) else { return nil }
    let binding = try session.symbol(at: callee.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let def = localFunctions[binding.usr] else { return nil }
    guard !activeLocalFunctions.contains(def.id) else {
      throw TranslationError("Recursive local functions are unsupported")
    }
    guard call.arguments.count == def.params.count else {
      throw TranslationError("Local function call argument count mismatch")
    }
    let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
    var stmts: [VerificationStatement] = []
    // Non-capturing: local function body may only access its own parameters, globals, and static constants.
    var inner = subtranslator()
    inner.localFunctions = localFunctions
    inner.activeLocalFunctions = activeLocalFunctions.union([def.id])
    inner.refinements = refinements
    inner.ghostNames = ghostNames
    for (idx, (argument, param)) in zip(call.arguments, def.params).enumerated() {
      let argVal = try expression(argument.expression, expected: param.type)
      let argID = "#local_arg:\(off):\(idx)"
      stmts.append(.bind(argID, param.type, argVal))
      inner.variables[param.id] = param.type
      inner.aliases[param.id] = argID
    }
    let label = "localfn_\(off)"
    inner.iifeTarget = (targetID, label)
    let bodyStmts = try inner.blockStatements(def.syntax.body!, resultType: targetType, implicitReturn: true)
    stmts.append(.labeledBlock(label: label, body: bodyStmts))
    return stmts
  }

  private mutating func reduceCallStatements(_ expr: ExprSyntax, targetID: String,
    targetType: VerificationType) throws -> [VerificationStatement]? {
    guard let call = expr.as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "reduce",
      let base = member.base else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    let initialSyntax: ExprSyntax
    let closure: ClosureExprSyntax
    if let (leading, extracted) = extractInlineClosure(call, leadingArgs: 1) {
      initialSyntax = leading[0]
      closure = extracted
    } else if call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 2 {
      throw TranslationError("Collection.reduce requires an initial value and an inline closure")
    } else {
      return nil
    }
    let receiver = try memberReceiver(base)
    let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
    func lowerReduceStep(elemType: VerificationType, elemID: String, stepLabel: String)
      throws -> (elemID: String, block: VerificationStatement) {
      var (inner, paramIDs) = try bindClosureParameters(
        closure, types: [targetType, elemType],
        shorthandIDs: [targetID, elemID], operation: "Collection.reduce")
      if paramIDs[0] != targetID { inner.aliases[paramIDs[0]] = targetID }
      inner.iifeTarget = (targetID, stepLabel)
      let body = try inner.statements(closure.statements, resultType: targetType, implicitReturn: true)
      return (paramIDs[1], .labeledBlock(label: stepLabel, body: body))
    }
    if receiver.type == .range(.int) || receiver.type == .closedRange(.int) {
      let inclusive = receiver.type == .closedRange(.int)
      let initVal = try expression(initialSyntax, expected: targetType)
      if !inclusive, case .builtin(.rangeMake, let bounds, _) = receiver, bounds.count == 2,
        case .integer(let loStr) = bounds[0], case .integer(let hiStr) = bounds[1],
        let lo = Int(loStr), let hi = Int(hiStr), lo <= hi, hi - lo <= 16 {
        var stmts: [VerificationStatement] = [.bind(targetID, targetType, initVal)]
        for k in lo..<hi {
          let (elemID, block) = try lowerReduceStep(elemType: .int, elemID: "#reduce_elem:\(off):\(k)", stepLabel: "reduce_step_\(off)_\(k)")
          stmts += [.bind(elemID, .int, .integer(String(k))), block]
        }
        return stmts
      }
      let rangeID = "#reduce_range:\(off)"
      let rangeVar = VerificationExpression.variable(rangeID, receiver.type)
      let (elemID, block) = try lowerReduceStep(elemType: .int, elemID: "#reduce_elem:\(off)", stepLabel: "reduce_step_\(off)")
      return [
        .bind(rangeID, receiver.type, receiver),
        .bind(targetID, targetType, initVal),
        .forRange(elemID, lower: .builtin(.rangeLowerBound, [rangeVar], .int),
          upper: .builtin(.rangeUpperBound, [rangeVar], .int), inclusive: inclusive, invariants: [], body: [block]),
      ]
    }
    guard let (seqExpr, elemType) = try iterableSequence(receiver) else { return nil }
    let initVal = try expression(initialSyntax, expected: targetType)
    let (loopElemID, block) = try lowerReduceStep(elemType: elemType, elemID: "#reduce_elem:\(off)", stepLabel: "reduce_step_\(off)")
    if case .variable = seqExpr {
      return [.bind(targetID, targetType, initVal),
        .forSequence(loopElemID, type: elemType, sequence: seqExpr, invariants: [], body: [block])]
    }
    let seqID = "#reduce_seq:\(off)"
    return [.bind(seqID, seqExpr.type, seqExpr), .bind(targetID, targetType, initVal),
      .forSequence(loopElemID, type: elemType, sequence: .variable(seqID, seqExpr.type), invariants: [], body: [block])]
  }

  private mutating func forEachCallStatements(_ call: FunctionCallExprSyntax,
    resultType: VerificationType) throws -> [VerificationStatement]? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.identifier?.name == "forEach",
      let base = member.base else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.moduleName == "Swift" else { return nil }
    guard let (_, closure) = extractInlineClosure(call, leadingArgs: 0) else { return nil }
    let receiver = try memberReceiver(base)
    guard let (seqExpr, elemType) = try iterableSequence(receiver, allowText: false) else { return nil }
    let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
    var (inner, paramIDs) = try bindClosureParameters(
      closure, types: [elemType],
      shorthandIDs: ["#foreach_elem:\(off)"],
      operation: "Collection.forEach")
    let stepLabel = "foreach_step_\(off)"
    inner.breakTargetsSwitch = false
    inner.iifeTarget = (nil, stepLabel)
    let bodyStmts = try inner.statements(closure.statements, resultType: .void, implicitReturn: false)
    return [.forSequence(paramIDs[0], type: elemType, sequence: seqExpr, invariants: [],
      body: [.labeledBlock(label: stepLabel, body: bodyStmts)])]
  }
}

private final class ImplicitErrorFinder: SyntaxVisitor {
  var tokens: [TokenSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    if node.baseName.text == "error" { tokens.append(node.baseName) }
    return .visitChildren
  }
  override func visit(_ node: DoStmtSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
}

private final class DoBodyErrorFinder: SyntaxVisitor {
  var callTokens: [TokenSyntax] = []
  var thrownExprs: [ExprSyntax] = []
  var resultGetBases: [ExprSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: TryExprSyntax) -> SyntaxVisitorContinueKind {
    if node.questionOrExclamationMark?.tokenKind == .postfixQuestionMark {
      return .skipChildren
    }
    return .visitChildren
  }
  override func visit(_ node: ThrowStmtSyntax) -> SyntaxVisitorContinueKind {
    thrownExprs.append(node.expression)
    return .visitChildren
  }
  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if let ref = node.calledExpression.as(DeclReferenceExprSyntax.self) {
      callTokens.append(ref.baseName)
    } else if let member = node.calledExpression.as(MemberAccessExprSyntax.self) {
      if member.declName.baseName.text == "get", node.arguments.isEmpty, let base = member.base {
        resultGetBases.append(base)
      }
      callTokens.append(member.declName.baseName)
    }
    return .visitChildren
  }
  override func visit(_ node: DoStmtSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
}
