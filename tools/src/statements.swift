import SwiftSyntax

extension ExpressionTranslator {
  mutating func statementAnnotations(_ item: CodeBlockItemSyntax) throws -> [VerificationStatement] {
    guard let proofs else { return [] }
    var output: [VerificationStatement] = []
    for annotation in proofs.source.annotations.statement(item) {
      if annotation.kind == "ghost" {
        output.append(try proofs.ghost(annotation, translator: &self))
      } else {
        let value = try proofs.value(annotation, translator: self)
        output.append(annotation.kind == "assert" ? .asserted(value) : .assumed(value))
      }
    }
    return output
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
          guard declaration.attributes.isEmpty, declaration.modifiers.isEmpty, declaration.bindings.count == 1,
            let binding = declaration.bindings.first, binding.accessorBlock == nil else {
            throw TranslationError("Only initialized single local bindings are supported")
          }
          if let tuplePattern = binding.pattern.as(TuplePatternSyntax.self) {
            guard let initializer = binding.initializer else {
              throw TranslationError("Tuple destructuring bindings require an initializer")
            }
            let tupleID = "#tuple:\(binding.positionAfterSkippingLeadingTrivia.utf8Offset)"
            let rhsType: VerificationType
            if let call = initializer.value.as(FunctionCallExprSyntax.self),
              let callType = try? compilerType(initializer.value),
              let mutatingStmt = try mutatingMethodStatement(call, bindResult: VerificationParameter(id: tupleID, type: callType)) {
              rhsType = callType
              variables[tupleID] = rhsType
              output.append(mutatingStmt)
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
              let projected = VerificationExpression.project(.variable(tupleID, rhsType), "tuple#\(slot)", elemType)
              if let refinement = refinements[symbol.usr] { output.append(.refinedBind(symbol.usr, refinement, projected)) }
              else { output.append(.bind(symbol.usr, elemType, projected)) }
            }
          } else if let pattern = binding.pattern.as(IdentifierPatternSyntax.self) {
            let symbol = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
            let type = try verificationType(symbol.type, generics: generics, nominals: nominals)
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
              let bodyStmts = try inner.statements(closure.statements, resultType: type, implicitReturn: true)
              output.append(.labeledBlock(label: label, body: bodyStmts))
            } else if let initializer = binding.initializer,
              let localCall = try localFunctionCallStatements(initializer.value, targetID: symbol.usr, targetType: type) {
              variables[symbol.usr] = type
              output.append(.declare(symbol.usr, type))
              output += localCall
            } else if let initializer = binding.initializer,
              let reduceStmts = try reduceCallStatements(initializer.value, targetID: symbol.usr, targetType: type) {
              variables[symbol.usr] = type
              output += reduceStmts
            } else if let initializer = binding.initializer,
              let tryMut = try tryMutatingMethodCall(initializer.value, bindResult: VerificationParameter(id: symbol.usr, type: type)) {
              variables[symbol.usr] = type
              output += tryMut
            } else if let initializer = binding.initializer,
              let call = initializer.value.as(FunctionCallExprSyntax.self),
              let mutatingStmt = try mutatingMethodStatement(call, bindResult: VerificationParameter(id: symbol.usr, type: type)) {
              variables[symbol.usr] = type
              output.append(mutatingStmt)
            } else if let initializer = binding.initializer,
              let (prelude, rawResult) = try unwrapCollectionMutation(initializer.value) {
              let value = try wrapInOptionalIfNeeded(rawResult, to: type)
              variables[symbol.usr] = type
              output += prelude
              if let refinement = refinements[symbol.usr] { output.append(.refinedBind(symbol.usr, refinement, value)) }
              else { output.append(.bind(symbol.usr, type, value)) }
            } else if let initializer = binding.initializer {
              let value = try expression(initializer.value, expected: type)
              variables[symbol.usr] = type
              if binding.typeAnnotation?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true {
                implicitUnwraps.insert(symbol.usr)
              }
              if let refinement = refinements[symbol.usr] { output.append(.refinedBind(symbol.usr, refinement, value)) }
              else { output.append(.bind(symbol.usr, type, value)) }
            } else if declaration.bindingSpecifier.tokenKind == .keyword(.var), case .optional = type {
              let value = VerificationExpression.builtin(.optionalNone, [], type)
              variables[symbol.usr] = type
              if binding.typeAnnotation?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true {
                implicitUnwraps.insert(symbol.usr)
              }
              if let refinement = refinements[symbol.usr] { output.append(.refinedBind(symbol.usr, refinement, value)) }
              else { output.append(.bind(symbol.usr, type, value)) }
            } else {
              guard refinements[symbol.usr] == nil else {
                throw TranslationError("Refined locals require an initializer")
              }
              variables[symbol.usr] = type
              if binding.typeAnnotation?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true {
                implicitUnwraps.insert(symbol.usr)
              }
              output.append(.declare(symbol.usr, type))
            }
          } else if binding.pattern.is(WildcardPatternSyntax.self) {
            guard let initializer = binding.initializer else {
              throw TranslationError("Wildcard binding requires an initializer")
            }
            if let call = initializer.value.as(FunctionCallExprSyntax.self),
              let mutatingStmt = try mutatingMethodStatement(call, bindResult: nil) {
              output.append(mutatingStmt)
            } else if let (prelude, _) = try unwrapCollectionMutation(initializer.value) {
              output += prelude
            } else {
              let value = try expression(initializer.value)
              output.append(.discard(value))
            }
          } else {
            throw TranslationError("Only initialized single local bindings and tuple destructuring are supported")
          }
        } else if let localFn = item.item.as(FunctionDeclSyntax.self) {
          try registerLocalFunction(localFn)
        } else if let loop = item.item.as(WhileStmtSyntax.self) {
          output.append(try whileStatement(loop, resultType: resultType))
        } else if let forLoop = item.item.as(ForStmtSyntax.self) {
          output.append(try forStatement(forLoop, resultType: resultType))
        } else if let statement = item.item.as(BreakStmtSyntax.self), statement.label == nil {
          guard !breakTargetsSwitch else { throw TranslationError("break from a switch is unsupported") }
          output.append(.broken)
        } else if let statement = item.item.as(ContinueStmtSyntax.self), statement.label == nil {
          output.append(.continued)
        } else if let returned = item.item.as(ReturnStmtSyntax.self) {
          if let iife = iifeTarget {
            guard let value = returned.expression else {
              throw TranslationError("Immediately-invoked closure return requires a value")
            }
            let expr = try expression(value, expected: resultType)
            output.append(.assign(iife.varID, expr))
            output.append(.breakLabel(iife.label))
          } else if let value = returned.expression {
            if value.is(NilLiteralExprSyntax.self), case .optional = resultType {
              output.append(.returned(.builtin(.optionalNone, [], resultType)))
            } else if let localCall = try localFunctionCallStatements(value,
              targetID: "#ret_local:\(returned.positionAfterSkippingLeadingTrivia.utf8Offset)", targetType: resultType) {
              let retID = "#ret_local:\(returned.positionAfterSkippingLeadingTrivia.utf8Offset)"
              output.append(.declare(retID, resultType))
              output += localCall
              output.append(.returned(.variable(retID, resultType)))
            } else if let reduceStmts = try reduceCallStatements(value,
              targetID: "#ret_reduce:\(returned.positionAfterSkippingLeadingTrivia.utf8Offset)", targetType: resultType) {
              let retID = "#ret_reduce:\(returned.positionAfterSkippingLeadingTrivia.utf8Offset)"
              output += reduceStmts
              output.append(.returned(.variable(retID, resultType)))
            } else if let tryMut = try tryMutatingMethodCall(value,
              bindResult: resultType == .void ? nil : VerificationParameter(id: "#ret_try_mut:\(returned.positionAfterSkippingLeadingTrivia.utf8Offset)", type: resultType)) {
              output += tryMut
              if resultType == .void {
                output.append(.returned(nil))
              } else {
                output.append(.returned(.variable("#ret_try_mut:\(returned.positionAfterSkippingLeadingTrivia.utf8Offset)", resultType)))
              }
            } else if let (prelude, rawResult) = try unwrapCollectionMutation(value) {
              output += prelude
              output.append(.returned(try wrapInOptionalIfNeeded(rawResult, to: resultType)))
            } else {
              let expression = try expression(value, expected: resultType)
              output.append(.returned(expression))
            }
          } else {
            if let selfParam, resultType == selfParam.type {
              output.append(.returned(.variable(selfParam.id, selfParam.type)))
            } else if let selfParam, resultType == .optional(selfParam.type) {
              output.append(.returned(.builtin(.optionalSome, [.variable(selfParam.id, selfParam.type)], resultType)))
            } else {
              guard resultType == .void else { throw TranslationError("Non-Void function return requires a value") }
              output.append(.returned(nil))
            }
          }
        } else if let thrown = item.item.as(ThrowStmtSyntax.self) {
          guard let errorType = currentErrorType else {
            throw TranslationError("'throw' requires an enclosing throwing function or do/catch block")
          }
          let value = try expression(thrown.expression, expected: errorType)
          output.append(.thrown(value))
        } else if let doStmt = item.item.as(DoStmtSyntax.self) {
          output.append(try doCatchStatement(doStmt, resultType: resultType))
        } else if let syntax = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression {
          if let dataInit = dataInitTarget,
            let call = syntax.as(FunctionCallExprSyntax.self),
            let member = call.calledExpression.as(MemberAccessExprSyntax.self),
            member.declName.baseName.text == "init",
            let baseRef = member.base?.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" {
            let initToken = member.declName.baseName
            let offset = initToken.positionAfterSkippingLeadingTrivia.utf8Offset
            let binding = try session.symbol(at: offset)
            if let sig = signaturesByID[binding.usr], sig.isInitializer {
              let fnType = try compilerFunctionType(call.calledExpression)
              guard fnType.parameters.count == call.arguments.count else {
                throw TranslationError("Delegating self.init argument count differs from compiler signature")
              }
              let args = try zip(call.arguments, fnType.parameters).map { argument, parameter in
                try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
                  generics: generics, nominals: nominals))
              }
              if sig.isFailableInit {
                guard dataInit.isFailable else { throw TranslationError("Non-failable init cannot delegate to failable init?") }
                let optID = "#data_init_delegate:\(offset)"
                let optExpr = VerificationExpression.call(sig.id, args, .optional(.data))
                output.append(.bind(optID, .optional(.data), optExpr))
                output.append(.optionalMatch(VerificationOptionalMatch(
                  input: .variable(optID, .optional(.data)),
                  binding: VerificationParameter(id: "#data_init_val:\(offset)", type: .data),
                  present: [.assign(dataInit.receiverID, .variable("#data_init_val:\(offset)", .data))],
                  absent: [.returned(.builtin(.optionalNone, [], .optional(.data)))])))
              } else {
                output.append(.assign(dataInit.receiverID, .call(sig.id, args, .data)))
              }
            } else if call.arguments.isEmpty {
              output.append(.assign(dataInit.receiverID, .builtin(.dataEmpty, [], .data)))
            } else if call.arguments.count == 1, let arg = call.arguments.first {
              if arg.label?.text == "count" {
                let n = try expression(arg.expression, expected: .int)
                output.append(.assign(dataInit.receiverID, .builtin(.dataZeroFilled, [n], .data)))
              } else if arg.label == nil {
                let val = try expression(arg.expression)
                if val.type == .sequence(.uint8) {
                  output.append(.assign(dataInit.receiverID, .builtin(.dataFromBytes, [val], .data)))
                } else if val.type == .data {
                  output.append(.assign(dataInit.receiverID, .builtin(.dataFromBytes, [.builtin(.dataBytes, [val], .sequence(.uint8))], .data)))
                } else {
                  throw TranslationError("Unsupported self.init argument for Foundation.Data initializer")
                }
              } else {
                throw TranslationError("Unsupported self.init argument for Foundation.Data initializer")
              }
            } else {
              throw TranslationError("Unsupported self.init form in Foundation.Data initializer")
            }
          } else if let branch = syntax.as(IfExprSyntax.self) {
            output += try conditional(branch, resultType: resultType, implicitReturn: implicitReturn && items.count == 1)
          } else if let match = syntax.as(SwitchExprSyntax.self) {
            output += try switchStatement(match, resultType: resultType, implicitReturn: implicitReturn && items.count == 1)
          } else if let assignment = syntax.as(InfixOperatorExprSyntax.self), assignment.operator.is(AssignmentExprSyntax.self) {
            output += try assignmentStatement(assignment)
          } else if let compound = syntax.as(InfixOperatorExprSyntax.self),
            let op = compound.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
            ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(op) {
            output += try compoundAssignmentStatement(compound, op: String(op.dropLast()))
          } else if implicitReturn && items.count == 1 {
            let value = try expression(syntax, expected: resultType)
            if let iife = iifeTarget {
              output.append(.assign(iife.varID, value))
              output.append(.breakLabel(iife.label))
            } else {
              output.append(.returned(value))
            }
          } else if let tryExpr = syntax.as(TryExprSyntax.self) {
            if let tryMut = try tryMutatingMethodCall(ExprSyntax(tryExpr), bindResult: nil) {
              output += tryMut
            } else {
              let lowered = try expression(ExprSyntax(tryExpr))
              guard lowered.type == .void else {
                throw TranslationError("Discarding the result of a non-Void throwing call is unsupported; bind it or use 'let _ ='")
              }
              output.append(.discard(lowered))
            }
          } else if let call = syntax.as(FunctionCallExprSyntax.self) {
            if let assertStmt = try runtimeAssertStatement(call) {
              output.append(assertStmt)
            } else if let externStmt = try externVoidOrNeverStatement(call) {
              output.append(externStmt)
            } else if let mutatingStmt = try mutatingMethodStatement(call, bindResult: nil) {
              output.append(mutatingStmt)
            } else if let (prelude, _) = try collectionMutationCall(call) {
              output += prelude
            } else if let lowered = try? expression(ExprSyntax(call)), lowered.type == .void {
              output.append(.discard(lowered))
            } else {
              throw TranslationError("Unsupported expression statement: \(syntax.trimmedDescription)")
            }
          } else {
            throw TranslationError("Unsupported expression statement: \(syntax.trimmedDescription)")
          }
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

  mutating func trailingAnnotations(_ block: CodeBlockSyntax) throws -> [VerificationStatement] {
    guard let proofs else { return [] }
    var output: [VerificationStatement] = []
    for annotation in proofs.source.annotations.trailing(block) {
      if annotation.kind == "ghost" {
        output.append(try proofs.ghost(annotation, translator: &self))
      } else {
        let value = try proofs.value(annotation, translator: self)
        output.append(annotation.kind == "assert" ? .asserted(value) : .assumed(value))
      }
    }
    return output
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

  private func forStatement(_ syntax: ForStmtSyntax, resultType: VerificationType) throws -> VerificationStatement {
    guard syntax.tryKeyword == nil, syntax.awaitKeyword == nil, syntax.whereClause == nil else {
      throw TranslationError("for loops do not support try, await, or where clauses")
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
    if let range = syntax.sequence.as(InfixOperatorExprSyntax.self),
      let op = range.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
      op == "..<" || op == "..." {
      let lo = try expression(range.leftOperand, expected: .int)
      let hi = try expression(range.rightOperand, expected: .int)
      context.variables[iterID] = .int
      let invariants = try proofs?.loop(syntax, kind: "invariant", translator: context) ?? []
      return .forRange(iterID, lower: lo, upper: hi, inclusive: op == "...",
        invariants: invariants, body: try context.blockStatements(syntax.body, resultType: resultType))
    }
    let seq: VerificationExpression
    if let call = syntax.sequence.as(FunctionCallExprSyntax.self),
       call.arguments.isEmpty, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty {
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
        revBase = nil
      }
      if let revBase {
        if revBase.type == .text {
          try TextProfile(validating: textProfile).require("text.chars")
          seq = .builtin(.seqReversed, [.builtin(.textChars, [revBase], .sequence(.character))], .sequence(.character))
        } else if revBase.type == .data {
          seq = .builtin(.seqReversed, [.builtin(.dataBytes, [revBase], .sequence(.uint8))], .sequence(.uint8))
        } else if case .sequence(let elemType) = revBase.type {
          seq = .builtin(.seqReversed, [revBase], .sequence(elemType))
        } else {
          throw TranslationError("for loops support reversed() only on arrays, Data, and asciiNoCR String")
        }
      } else {
        seq = try expression(syntax.sequence)
      }
    } else {
      seq = try expression(syntax.sequence)
    }
    let indexID = "#for_index:\(syntax.positionAfterSkippingLeadingTrivia.utf8Offset)"
    context.activeForIndexID = indexID
    if seq.type == .data {
      context.variables[iterID] = .uint8
      let invariants = try proofs?.loop(syntax, kind: "invariant", translator: context) ?? []
      return .forSequence(iterID, indexID: indexID, type: .uint8, sequence: .builtin(.dataBytes, [seq], .sequence(.uint8)),
        invariants: invariants, body: try context.blockStatements(syntax.body, resultType: resultType))
    }
    if seq.type == .text {
      try TextProfile(validating: textProfile).require("text.chars")
      context.variables[iterID] = .character
      let invariants = try proofs?.loop(syntax, kind: "invariant", translator: context) ?? []
      return .forSequence(iterID, indexID: indexID, type: .character, sequence: .builtin(.textChars, [seq], .sequence(.character)),
        invariants: invariants, body: try context.blockStatements(syntax.body, resultType: resultType))
    }
    guard case .sequence(let elemType) = seq.type else {
      throw TranslationError("for loops support only integer ranges (..< / ...), arrays, Data, and asciiNoCR String")
    }
    context.variables[iterID] = elemType
    let invariants = try proofs?.loop(syntax, kind: "invariant", translator: context) ?? []
    return .forSequence(iterID, indexID: indexID, type: elemType, sequence: seq,
      invariants: invariants, body: try context.blockStatements(syntax.body, resultType: resultType))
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
    guard originals.count == 1, let original = originals.first, let type = variables[original.usr] else {
      throw TranslationError("Missing compiler binding for shorthand optional input")
    }
    return .variable(aliases[original.usr] ?? original.usr, type)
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
        if let localID = initFieldLocals[field.id] {
          return (localID, field.type, [], field.type)
        }
        return (selfParam.id, selfParam.type, [.field(field.id, field.type)], field.type)
      }
      throw TranslationError("Mutation target lacks a local compiler binding")
    }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base {
      if let baseRef = base.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self",
        !initFieldLocals.isEmpty, let selfParam,
        case .nominal(let typeID, let typeArgs) = selfParam.type,
        let constructors = try? nominals.substitutedConstructors(for: typeID, arguments: typeArgs) {
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        if let field = constructors[0].fields.first(where: { $0.id == binding.usr }),
          let localID = initFieldLocals[field.id] {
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
      let mutatingStmt = try mutatingMethodStatement(call, bindResult: VerificationParameter(id: tmpID, type: rawType)) {
      let value = try wrapInOptionalIfNeeded(.variable(tmpID, rawType), to: expected)
      return ([mutatingStmt], value)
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
        let (id, type) = try? local(subscriptCall.calledExpression) {
        if case .sequence(let element) = type {
          let index = try expression(argument.expression, expected: .int)
          if let (prelude, value) = try mutatingAssignmentRHS(assignment.rightOperand, expected: element, offset: off) {
            let idxID = "#assign_idx:\(off)"
            return [.bind(idxID, .int, index)] + prelude + [.update(id, .variable(idxID, .int), value)]
          }
          let value = try expression(assignment.rightOperand, expected: element)
          return [.update(id, index, value)]
        }
        if case .dictionary(let keyType, let valType) = type {
          let key = try expression(argument.expression, expected: keyType)
          if assignment.rightOperand.is(NilLiteralExprSyntax.self) {
            return [.dictionaryRemove(id, key)]
          }
          let rhsRaw = try expression(assignment.rightOperand)
          if rhsRaw.type == .optional(valType) {
            let keyParam = VerificationParameter(id: "dict_key#\(off)", type: keyType)
            let valParam = VerificationParameter(id: "dict_val#\(off)", type: valType)
            let curDict = VerificationExpression.variable(id, type)
            let updated = VerificationExpression.letIn(keyParam, key,
              .optionalMatch(VerificationOptionalMatch(
                input: rhsRaw,
                binding: valParam,
                present: .builtin(.dictionaryUpdateKey, [curDict, .variable(keyParam.id, keyType), .variable(valParam.id, valType)], type),
                absent: .builtin(.dictionaryRemoveKey, [curDict, .variable(keyParam.id, keyType)], type))))
            return [.assign(id, updated)]
          }
          let value = try expression(assignment.rightOperand, expected: valType)
          return [.dictionaryUpdate(id, key, value)]
        }
      }
      if let (rootID, rootType, steps, baseType) = try? mutablePath(subscriptCall.calledExpression),
        case .dictionary(let keyType, let valType) = baseType {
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
    func store(_ value: VerificationExpression, using resolvedSteps: [VerificationPathStep]) -> VerificationStatement {
      resolvedSteps.isEmpty ? .assign(rootID, value) : .pathUpdate(rootID, resolvedSteps, value)
    }
    if let (prelude, value) = try mutatingAssignmentRHS(assignment.rightOperand, expected: targetType, offset: off) {
      let (indexBinds, resolvedSteps, _) = materializePath(
        rootID: rootID, rootType: rootType, steps: steps, targetType: targetType,
        offset: off, alwaysBindIndices: true)
      return indexBinds + prelude + [store(value, using: resolvedSteps)]
    }
    let value = try expression(assignment.rightOperand, expected: targetType)
    return [store(value, using: steps)]
  }

  private func compoundAssignmentStatement(_ assignment: InfixOperatorExprSyntax, op: String) throws -> [VerificationStatement] {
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
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let token: TokenSyntax
    if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self) {
      token = ref.baseName
    } else if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base, isStaticTypeQualifier(base) {
      token = member.declName.baseName
    } else { return nil }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let sig = signaturesByID[binding.usr],
      let specs = sig.externParamSpecs,
      sig.resultType == .void || sig.isNever else { return nil }
    let args = try externCallArguments(call, specs: specs)
    return .discard(.call(sig.id, args, .void))
  }

  private func runtimeAssertStatement(_ call: FunctionCallExprSyntax) throws -> VerificationStatement? {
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
    if name == "assert" || name == "precondition" {
      guard let first = call.arguments.first, first.label == nil else {
        throw TranslationError("Swift.\(name) requires a Boolean condition argument")
      }
      let cond = try expression(first.expression, expected: .bool)
      return .runtimeAssert(cond)
    }
    return .runtimeAssert(.boolean(false))
  }

  private func tryMutatingMethodCall(_ syntax: ExprSyntax,
    bindResult: VerificationParameter?) throws -> [VerificationStatement]? {
    guard let tryExpr = syntax.as(TryExprSyntax.self),
      tryExpr.questionOrExclamationMark?.tokenKind != .exclamationMark,
      let call = tryExpr.expression.as(FunctionCallExprSyntax.self),
      call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let isOptional = tryExpr.questionOrExclamationMark?.tokenKind == .postfixQuestionMark
    let token: TokenSyntax
    let targetPath: (rootID: String, rootType: VerificationType, steps: [VerificationPathStep], targetType: VerificationType)
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base {
      token = member.declName.baseName
      let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard let sig = signaturesByID[binding.usr], sig.isMutating, sig.errorType != nil else { return nil }
      targetPath = try mutablePath(base)
    } else if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), let selfParam {
      token = ref.baseName
      let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard let sig = signaturesByID[binding.usr], sig.isMutating, sig.errorType != nil,
        sig.ownerTypeID == selfParam.ownerTypeID else { return nil }
      targetPath = (selfParam.id, selfParam.type, [], selfParam.type)
    } else { return nil }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let sig = signaturesByID[binding.usr], let errType = sig.errorType else { return nil }
    let targetError: VerificationType
    if isOptional {
      targetError = errType
    } else if currentErrorType == errType {
      targetError = errType
    } else if currentErrorType == .anyError {
      targetError = .anyError
    } else {
      throw TranslationError("Thrown error type from '\(sig.sourceName)' does not match enclosing throws/do-catch error type")
    }
    let fnType = try compilerFunctionType(call.calledExpression)
    guard fnType.parameters.count == call.arguments.count else {
      throw TranslationError("Call argument count differs from compiler signature")
    }
    let args = try zip(call.arguments, fnType.parameters).map { argument, parameter in
      try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
        generics: generics, nominals: nominals))
    }
    let off = tryExpr.positionAfterSkippingLeadingTrivia.utf8Offset
    let rawResID = "#try_mut_res:\(off)"
    let rawResType = VerificationType.result(success: sig.resultType, failure: errType)
    let callStmt = VerificationStatement.mutatingCall(targetID: targetPath.rootID, path: targetPath.steps,
      calleeID: sig.id, arguments: args, bindResult: VerificationParameter(id: rawResID, type: rawResType))
    let rawRef = VerificationExpression.variable(rawResID, rawResType)
    if isOptional {
      guard let bindResult else { return [callStmt] }
      let sigIsOpt: Bool
      if case .optional = sig.resultType { sigIsOpt = true } else { sigIsOpt = false }
      let tryOptType: VerificationType = sigIsOpt ? sig.resultType : .optional(sig.resultType)
      let optExpr = VerificationExpression.tryOptional(rawRef, resultType: tryOptType, flatten: sigIsOpt)
      return [callStmt, .bind(bindResult.id, bindResult.type, try wrapInOptionalIfNeeded(optExpr, to: bindResult.type))]
    }
    let propExpr = VerificationExpression.tryPropagate(rawRef, successType: sig.resultType, errorType: targetError)
    if let bindResult {
      return [callStmt, .bind(bindResult.id, bindResult.type, try wrapInOptionalIfNeeded(propExpr, to: bindResult.type))]
    }
    return [callStmt, .discard(propExpr)]
  }

  private func mutatingMethodStatement(_ call: FunctionCallExprSyntax,
    bindResult: VerificationParameter?) throws -> VerificationStatement? {
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
    let token: TokenSyntax
    let targetPath: (rootID: String, rootType: VerificationType, steps: [VerificationPathStep], targetType: VerificationType)
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base {
      token = member.declName.baseName
      let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard let sig = signaturesByID[binding.usr], sig.isMutating else { return nil }
      targetPath = try mutablePath(base)
    } else if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), let selfParam {
      token = ref.baseName
      let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard let sig = signaturesByID[binding.usr], sig.isMutating, sig.ownerTypeID == selfParam.ownerTypeID else { return nil }
      targetPath = (selfParam.id, selfParam.type, [], selfParam.type)
    } else { return nil }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let sig = signaturesByID[binding.usr], sig.isMutating else { return nil }
    guard sig.errorType == nil else {
      throw TranslationError("Call to throwing mutating method '\(sig.sourceName)' requires 'try'")
    }
    let effectiveBind: VerificationParameter?
    if sig.resultType == .void {
      guard bindResult == nil else { throw TranslationError("Cannot bind result of a Void mutating method") }
      effectiveBind = nil
    } else if let bindResult {
      effectiveBind = bindResult
    } else {
      let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
      effectiveBind = VerificationParameter(id: "#discard:\(off)", type: sig.resultType)
    }
    let fnType = try compilerFunctionType(call.calledExpression)
    guard fnType.parameters.count == call.arguments.count else {
      throw TranslationError("Call argument count differs from compiler signature")
    }
    let args = try zip(call.arguments, fnType.parameters).map { argument, parameter in
      try expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
        generics: generics, nominals: nominals))
    }
    return .mutatingCall(targetID: targetPath.rootID, path: targetPath.steps, calleeID: sig.id,
      arguments: args, bindResult: effectiveBind)
  }

  private func unwrapCollectionMutation(_ syntax: ExprSyntax) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    if let call = syntax.as(FunctionCallExprSyntax.self) {
      if let res = try collectionMutationCall(call) { return res }
      let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
      if let resType = try? compilerType(syntax), resType != .void {
        let tmpID = "#mut_cond:\(off)"
        if let stmt = try mutatingMethodStatement(call, bindResult: VerificationParameter(id: tmpID, type: resType)) {
          return ([stmt], .variable(tmpID, resType))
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
      return try unwrapCollectionMutation(only.expression)
    }
    return nil
  }

  private func collectionMutationCall(_ call: FunctionCallExprSyntax) throws -> (prelude: [VerificationStatement], result: VerificationExpression)? {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base,
      let name = member.declName.baseName.identifier?.name,
      ["append", "insert", "remove", "removeFirst", "removeValue", "updateValue", "removeAll", "formUnion", "reserveCapacity"].contains(name) else {
      return nil
    }
    guard let (rootID, rootType, steps, type) = try? mutablePath(base) else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
    if case .sequence = type, name == "reserveCapacity" {
      guard binding.moduleName == "Swift",
        call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil else { return nil }
      let (pathPrelude, _, readExpr) = materializePath(
        rootID: rootID, rootType: rootType, steps: steps, targetType: type, offset: off)
      var prelude = pathPrelude
      if !steps.isEmpty {
        prelude.append(.discard(readExpr))
      }
      let cap = try expression(argument.expression, expected: .int)
      prelude.append(.discard(cap))
      return (prelude, .builtin(.voidUnit, [], .void))
    }
    let (pathPrelude, resolvedSteps, curExpr) = materializePath(
      rootID: rootID, rootType: rootType, steps: steps, targetType: type,
      offset: off, bindIndexedTarget: true)

    func updatePath(_ newExpr: VerificationExpression) -> VerificationStatement {
      resolvedSteps.isEmpty ? .assign(rootID, newExpr) : .pathUpdate(rootID, resolvedSteps, newExpr)
    }

    if type == .text {
      guard binding.moduleName == "Swift", name == "append",
        call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil else { return nil }
      let arg = try expression(argument.expression)
      if arg.type == .character {
        try TextProfile(validating: textProfile).require("text.appendChar")
        return (pathPrelude + [updatePath(.builtin(.textAppendChar, [curExpr, arg], .text))], .builtin(.voidUnit, [], .void))
      }
      if arg.type == .text {
        try TextProfile(validating: textProfile).require("text.concat")
        return (pathPrelude + [updatePath(.builtin(.textConcat, [curExpr, arg], .text))], .builtin(.voidUnit, [], .void))
      }
      return nil
    }

    if type == .data {
      guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
      if name == "append", call.arguments.count == 1, let argument = call.arguments.first {
        if argument.label == nil {
          let arg = try expression(argument.expression)
          if arg.type == .uint8 {
            return (pathPrelude + [updatePath(.builtin(.dataAppendByte, [curExpr, arg], .data))], .builtin(.voidUnit, [], .void))
          }
          if arg.type == .data {
            return (pathPrelude + [updatePath(.builtin(.dataAppendData, [curExpr, arg], .data))], .builtin(.voidUnit, [], .void))
          }
        } else if argument.label?.text == "contentsOf" {
          let arg = try expression(argument.expression)
          if arg.type == .data {
            return (pathPrelude + [updatePath(.builtin(.dataAppendData, [curExpr, arg], .data))], .builtin(.voidUnit, [], .void))
          }
          if arg.type == .sequence(.uint8) {
            return (pathPrelude + [updatePath(.builtin(.dataConcatSeq, [curExpr, arg], .data))], .builtin(.voidUnit, [], .void))
          }
        }
      }
      if name == "removeFirst", call.arguments.isEmpty {
        let resID = "#mut_res:\(off)"
        let firstExpr = VerificationExpression.builtin(.dataFirstByte, [curExpr], .uint8)
        let remStmt = updatePath(.builtin(.dataRemoveFirst, [curExpr], .data))
        return (pathPrelude + [.bind(resID, .uint8, firstExpr), remStmt], .variable(resID, .uint8))
      }
      if name == "removeFirst", call.arguments.count == 1, let arg = call.arguments.first, arg.label == nil {
        let n = try expression(arg.expression, expected: .int)
        return (pathPrelude + [updatePath(.builtin(.dataRemoveFirstN, [curExpr, n], .data))], .builtin(.voidUnit, [], .void))
      }
      return nil
    }

    if case .sequence(let element) = type {
      guard binding.usr.hasPrefix("s:Sa") || binding.moduleName == "Swift" else { return nil }
      if name == "append", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil {
        let elem = try expression(argument.expression, expected: element)
        let stmt: VerificationStatement = resolvedSteps.isEmpty
          ? .append(rootID, elem)
          : .pathUpdate(rootID, resolvedSteps, .builtin(.arrayConcat, [curExpr, .array([elem], type)], type))
        return (pathPrelude + [stmt], .builtin(.voidUnit, [], .void))
      }
      if name == "insert", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == 2 {
        let args = Array(call.arguments)
        guard args[0].label == nil, args[1].label?.identifier?.name == "at" else {
          throw TranslationError("Unsupported Swift.Array.insert signature")
        }
        let elem = try expression(args[0].expression, expected: element)
        let idx = try expression(args[1].expression, expected: .int)
        let stmt: VerificationStatement = resolvedSteps.isEmpty
          ? .insert(rootID, elem, idx)
          : .pathUpdate(rootID, resolvedSteps, .builtin(.arrayInsertAt, [curExpr, elem, idx], type))
        return (pathPrelude + [stmt], .builtin(.voidUnit, [], .void))
      }
      if name == "remove", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == 1, let argument = call.arguments.first,
        argument.label?.identifier?.name == "at" {
        let idx = try expression(argument.expression, expected: .int)
        let idxID = "#mut_idx:\(off)"
        let resID = "#mut_res:\(off)"
        let idxRef = VerificationExpression.variable(idxID, .int)
        let resExpr = VerificationExpression.index(curExpr, idxRef, element)
        let removeStmt: VerificationStatement = resolvedSteps.isEmpty
          ? .remove(rootID, idxRef)
          : .pathUpdate(rootID, resolvedSteps, .builtin(.arrayRemoveAt, [curExpr, idxRef], type))
        return (pathPrelude + [.bind(idxID, .int, idx), .bind(resID, element, resExpr), removeStmt], .variable(resID, element))
      }
      if name == "removeAll", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.isEmpty {
        return (pathPrelude + [updatePath(.array([], type))], .builtin(.voidUnit, [], .void))
      }
      if name == "removeAll" {
        // Array.removeAll(where: { ... }) lowers to filtering by the negated predicate.
        guard let filtered = try removeAllWhereExpression(call, sequence: curExpr, elementType: element, resultType: type) else {
          throw TranslationError("Unsupported Swift.Array.removeAll signature")
        }
        return (pathPrelude + [updatePath(filtered)], .builtin(.voidUnit, [], .void))
      }
      return nil
    }

    if case .set(let element) = type {
      guard binding.moduleName == "Swift", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
      if name == "removeAll", call.arguments.isEmpty {
        return (pathPrelude + [updatePath(.builtin(.setLiteral, [], type))], .builtin(.voidUnit, [], .void))
      }
      if name == "formUnion", call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil {
        let other = try expression(argument.expression)
        let otherSet: VerificationExpression
        if other.type == type {
          otherSet = other
        } else if case .sequence(let otherElem) = other.type, otherElem == element {
          otherSet = .builtin(.setFromSeq, [other], type)
        } else {
          throw TranslationError("Swift.Set.formUnion requires a matching Set or Array argument")
        }
        return (pathPrelude + [updatePath(.builtin(.setUnion, [curExpr, otherSet], type))], .builtin(.voidUnit, [], .void))
      }
      guard call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil else {
        throw TranslationError("Unsupported Swift.Set mutation")
      }
      let elem = try expression(argument.expression, expected: element)
      let argID = "#mut_arg:\(off)"
      let resID = "#mut_res:\(off)"
      let argRef = VerificationExpression.variable(argID, element)
      if name == "insert" {
        let tupleType = VerificationType.tuple([.bool, element])
        let wasInserted = VerificationExpression.unary("!", .builtin(.setContains, [curExpr, argRef], .bool), .bool)
        let resExpr = VerificationExpression.builtin(.tupleMake, [wasInserted, argRef], tupleType)
        let update: VerificationStatement = resolvedSteps.isEmpty
          ? .setInsert(rootID, argRef)
          : .pathUpdate(rootID, resolvedSteps, .builtin(.setUnion, [curExpr, .builtin(.setLiteral, [argRef], type)], type))
        return (pathPrelude + [.bind(argID, element, elem), .bind(resID, tupleType, resExpr), update], .variable(resID, tupleType))
      }
      if name == "remove" {
        let optType = VerificationType.optional(element)
        let present = VerificationExpression.builtin(.setContains, [curExpr, argRef], .bool)
        let resExpr = VerificationExpression.conditional(present,
          .builtin(.optionalSome, [argRef], optType),
          .builtin(.optionalNone, [], optType), optType)
        let update: VerificationStatement = resolvedSteps.isEmpty
          ? .setRemove(rootID, argRef)
          : .pathUpdate(rootID, resolvedSteps, .builtin(.setSubtracting, [curExpr, .builtin(.setLiteral, [argRef], type)], type))
        return (pathPrelude + [.bind(argID, element, elem), .bind(resID, optType, resExpr), update], .variable(resID, optType))
      }
      return nil
    }

    if case .dictionary(let keyType, let valType) = type {
      guard binding.moduleName == "Swift", call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else { return nil }
      if name == "removeAll", call.arguments.isEmpty {
        return (pathPrelude + [updatePath(.builtin(.dictionaryLiteral, [], type))], .builtin(.voidUnit, [], .void))
      }
      if name == "removeValue", call.arguments.count == 1,
        let argument = call.arguments.first, argument.label?.identifier?.name == "forKey" {
        let key = try expression(argument.expression, expected: keyType)
        let keyID = "#mut_key:\(off)"
        let resID = "#mut_res:\(off)"
        let keyRef = VerificationExpression.variable(keyID, keyType)
        let optType = VerificationType.optional(valType)
        let resExpr = VerificationExpression.builtin(.dictionaryLookup, [curExpr, keyRef], optType)
        let update: VerificationStatement = resolvedSteps.isEmpty
          ? .dictionaryRemove(rootID, keyRef)
          : .pathUpdate(rootID, resolvedSteps, .builtin(.dictionaryRemoveKey, [curExpr, keyRef], type))
        return (pathPrelude + [.bind(keyID, keyType, key), .bind(resID, optType, resExpr), update], .variable(resID, optType))
      }
      if name == "updateValue", call.arguments.count == 2 {
        let args = Array(call.arguments)
        guard args[0].label == nil, args[1].label?.identifier?.name == "forKey" else {
          throw TranslationError("Unsupported Swift.Dictionary.updateValue signature")
        }
        let val = try expression(args[0].expression, expected: valType)
        let key = try expression(args[1].expression, expected: keyType)
        let valID = "#mut_val:\(off)"
        let keyID = "#mut_key:\(off)"
        let resID = "#mut_res:\(off)"
        let valRef = VerificationExpression.variable(valID, valType)
        let keyRef = VerificationExpression.variable(keyID, keyType)
        let optType = VerificationType.optional(valType)
        let resExpr = VerificationExpression.builtin(.dictionaryLookup, [curExpr, keyRef], optType)
        let update: VerificationStatement = resolvedSteps.isEmpty
          ? .dictionaryUpdate(rootID, keyRef, valRef)
          : .pathUpdate(rootID, resolvedSteps, .builtin(.dictionaryUpdateKey, [curExpr, keyRef, valRef], type))
        return (pathPrelude + [.bind(valID, valType, val), .bind(keyID, keyType, key), .bind(resID, optType, resExpr), update], .variable(resID, optType))
      }
      return nil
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
    var inner = self
    // Non-capturing: local function body may only access its own parameters, globals, and static constants.
    inner.variables = [:]
    inner.aliases = [:]
    inner.selfParam = nil
    inner.implicitUnwraps = []
    inner.shorthandClosureParam = nil
    inner.shorthandClosureParam2 = nil
    inner.implicitCatchError = nil
    inner.currentErrorType = nil
    inner.activeForIndexID = nil
    inner.dataInitTarget = nil
    inner.initFieldLocals = [:]
    inner.breakTargetsSwitch = false
    inner.activeLocalFunctions.insert(def.id)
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
    if let trailing = call.trailingClosure, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 1, let first = call.arguments.first, first.label == nil {
      initialSyntax = first.expression
      closure = trailing
    } else if call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
      call.arguments.count == 2 {
      let args = Array(call.arguments)
      guard args[0].label == nil, args[1].label == nil,
        let inline = args[1].expression.as(ClosureExprSyntax.self) else {
        throw TranslationError("Collection.reduce requires an initial value and an inline closure")
      }
      initialSyntax = args[0].expression
      closure = inline
    } else {
      return nil
    }
    let receiver = try memberReceiver(base)
    let seqExpr: VerificationExpression
    let elemType: VerificationType
    if case .sequence(let elem) = receiver.type {
      seqExpr = receiver
      elemType = elem
    } else if receiver.type == .text {
      try TextProfile(validating: textProfile).require("text.chars")
      seqExpr = .builtin(.textChars, [receiver], .sequence(.character))
      elemType = .character
    } else if receiver.type == .data {
      seqExpr = .builtin(.dataBytes, [receiver], .sequence(.uint8))
      elemType = .uint8
    } else {
      return nil
    }
    let off = call.positionAfterSkippingLeadingTrivia.utf8Offset
    let initVal = try expression(initialSyntax, expected: targetType)
    var inner = self
    let loopElemID: String
    if let signature = closure.signature {
      guard signature.capture == nil, signature.attributes.isEmpty, signature.effectSpecifiers == nil else {
        throw TranslationError("Collection.reduce closure does not support capture lists or effects")
      }
      if let shorthand = signature.parameterClause?.as(ClosureShorthandParameterListSyntax.self),
        shorthand.count == 2 {
        let params = Array(shorthand)
        guard params[0].name.identifier != nil, params[1].name.identifier != nil else {
          throw TranslationError("Collection.reduce requires two named parameters")
        }
        let accSym = try session.symbol(at: params[0].name.positionAfterSkippingLeadingTrivia.utf8Offset)
        let elemSym = try session.symbol(at: params[1].name.positionAfterSkippingLeadingTrivia.utf8Offset)
        inner.variables[accSym.usr] = targetType
        inner.aliases[accSym.usr] = targetID
        loopElemID = elemSym.usr
        inner.variables[loopElemID] = elemType
      } else if let clause = signature.parameterClause?.as(ClosureParameterClauseSyntax.self),
        clause.parameters.count == 2 {
        let params = Array(clause.parameters)
        let t0 = params[0].secondName ?? params[0].firstName
        let t1 = params[1].secondName ?? params[1].firstName
        guard t0.identifier != nil, t1.identifier != nil else {
          throw TranslationError("Collection.reduce requires two named parameters")
        }
        let accSym = try session.symbol(at: t0.positionAfterSkippingLeadingTrivia.utf8Offset)
        let elemSym = try session.symbol(at: t1.positionAfterSkippingLeadingTrivia.utf8Offset)
        inner.variables[accSym.usr] = targetType
        inner.aliases[accSym.usr] = targetID
        loopElemID = elemSym.usr
        inner.variables[loopElemID] = elemType
      } else {
        throw TranslationError("Collection.reduce requires two parameters or $0/$1")
      }
    } else {
      loopElemID = "#reduce_elem:\(off)"
      inner.shorthandClosureParam = (targetID, targetType)
      inner.shorthandClosureParam2 = (loopElemID, elemType)
    }
    let stepLabel = "reduce_step_\(off)"
    inner.iifeTarget = (targetID, stepLabel)
    let stepBody = try inner.statements(closure.statements, resultType: targetType, implicitReturn: true)
    if case .variable = seqExpr {
      return [
        .bind(targetID, targetType, initVal),
        .forSequence(loopElemID, type: elemType, sequence: seqExpr, invariants: [],
          body: [.labeledBlock(label: stepLabel, body: stepBody)]),
      ]
    }
    let seqID = "#reduce_seq:\(off)"
    return [
      .bind(seqID, seqExpr.type, seqExpr),
      .bind(targetID, targetType, initVal),
      .forSequence(loopElemID, type: elemType, sequence: .variable(seqID, seqExpr.type), invariants: [],
        body: [.labeledBlock(label: stepLabel, body: stepBody)]),
    ]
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
