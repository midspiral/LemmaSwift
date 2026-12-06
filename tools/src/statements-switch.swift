import SwiftSyntax

extension ExpressionTranslator {
  func switchStatement(_ syntax: SwitchExprSyntax, resultType: VerificationType,
    implicitReturn: Bool) throws -> [VerificationStatement] {
    let rawArms = syntax.cases.compactMap { $0.as(SwitchCaseSyntax.self) }
    func lowerArm(_ branch: inout ExpressionTranslator, index: Int) throws -> [VerificationStatement] {
      let arm = rawArms[index]
      let items = Array(arm.statements)
      if let last = items.last, last.item.is(FallThroughStmtSyntax.self) {
        guard index + 1 < rawArms.count else {
          throw TranslationError("'fallthrough' cannot transfer control out of a switch statement")
        }
        let nextArm = rawArms[index + 1]
        if let nextLabel = nextArm.label.as(SwitchCaseLabelSyntax.self) {
          let bindingVisitor = SwitchCaseBindingDetector()
          bindingVisitor.walk(nextLabel)
          guard !bindingVisitor.hasBinding else {
            throw TranslationError("'fallthrough' into a case with associated-value bindings is unsupported")
          }
        }
        let prefix = try branch.statements(items.dropLast(), resultType: resultType, implicitReturn: false)
        let trailing = try branch.statementAnnotations(last)
        let next = try lowerArm(&branch, index: index + 1)
        return prefix + trailing + next
      }
      if let last = items.last, let brk = last.item.as(BreakStmtSyntax.self), brk.label == nil {
        let prefix = try branch.statements(items.dropLast(), resultType: resultType, implicitReturn: false)
        let trailing = try branch.statementAnnotations(last)
        return prefix + trailing
      }
      return try branch.statements(arm.statements, resultType: resultType, implicitReturn: implicitReturn)
    }
    if let tupleResult = try tupleSwitchStatement(syntax, rawArms: rawArms, lowerArm: lowerArm) {
      return tupleResult
    }
    if let scalarResult = try scalarSwitchStatement(syntax, rawArms: rawArms, lowerArm: lowerArm) {
      return scalarResult
    }
    var armIdx = 0
    let match = try switchMatch(syntax) { branch, arm in
      while armIdx < rawArms.count && rawArms[armIdx].id != arm.id { armIdx += 1 }
      return try lowerArm(&branch, index: armIdx)
    }
    if case .optional = match.input.type,
      let present = match.cases.first(where: { $0.constructorID == "optional.some" }),
      let absent = match.cases.first(where: { $0.constructorID == "optional.none" }) {
      return [.optionalMatch(VerificationOptionalMatch(input: match.input, binding: present.bindings[0],
        present: present.body, absent: absent.body))]
    }
    return [.matched(match)]
  }

  func specificationSwitchExpression(_ syntax: SwitchExprSyntax,
    resultType: VerificationType) throws -> VerificationExpression {
    if let tupleExpr = try tupleSwitchExpression(syntax, resultType: resultType) {
      return tupleExpr
    }
    if let scalarExpr = try scalarSwitchExpression(syntax, resultType: resultType) {
      return scalarExpr
    }
    let match = try switchMatch(syntax) { branch, arm in
      guard arm.statements.count == 1, let item = arm.statements.first,
        let value = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
        throw TranslationError("A specification switch arm must contain exactly one expression")
      }
      return try branch.expression(value, expected: resultType)
    }
    if case .optional = match.input.type,
      let present = match.cases.first(where: { $0.constructorID == "optional.some" }),
      let absent = match.cases.first(where: { $0.constructorID == "optional.none" }) {
      return .optionalMatch(VerificationOptionalMatch(input: match.input, binding: present.bindings[0],
        present: present.body, absent: absent.body))
    }
    return .matched(match, resultType)
  }

  private enum TupleSlotPattern {
    case wildcard
    case matched(VerificationConstructor, [ExprSyntax])
  }

  private struct TupleArmSpec {
    let armIndex: Int
    let arm: SwitchCaseSyntax
    let isDefault: Bool
    let patterns: [[TupleSlotPattern]]
  }

  private func tupleConstructors(for type: VerificationType) throws -> [VerificationConstructor] {
    if type == .bool {
      return [
        VerificationConstructor(id: "bool.true", name: "true", fields: []),
        VerificationConstructor(id: "bool.false", name: "false", fields: []),
      ]
    }
    return try switchConstructors(for: type)
  }

  private func parseTupleSlotPattern(_ raw: ExprSyntax?, pattern: PatternSyntax?,
    type: VerificationType, constructors: [VerificationConstructor]) throws -> TupleSlotPattern {
    if let pattern {
      let unwrapped = pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? pattern
      if unwrapped.is(WildcardPatternSyntax.self) { return .wildcard }
      if let exprPat = unwrapped.as(ExpressionPatternSyntax.self) {
        return try parseTupleSlotPattern(exprPat.expression, pattern: nil, type: type, constructors: constructors)
      }
      throw TranslationError("Unsupported tuple switch element pattern: \(pattern.trimmedDescription)")
    }
    guard let raw else { return .wildcard }
    if raw.is(DiscardAssignmentExprSyntax.self) { return .wildcard }
    if let patExpr = raw.as(PatternExprSyntax.self) {
      return try parseTupleSlotPattern(nil, pattern: patExpr.pattern, type: type, constructors: constructors)
    }
    if type == .bool, let lit = raw.as(BooleanLiteralExprSyntax.self) {
      let id = lit.literal.tokenKind == .keyword(.true) ? "bool.true" : "bool.false"
      guard let ctor = constructors.first(where: { $0.id == id }) else {
        throw TranslationError("Internal error matching Bool literal in tuple switch")
      }
      return .matched(ctor, [])
    }
    let (ctor, payloads) = try switchPatternExpr(raw, type: type, constructors: constructors)
    return .matched(ctor, payloads)
  }

  private func parseTupleArmPatterns(_ syntax: SwitchExprSyntax, elementTypes: [VerificationType],
    slotConstructors: [[VerificationConstructor]]) throws -> [TupleArmSpec] {
    var specs: [TupleArmSpec] = []
    var sawDefault = false
    var armIdx = 0
    for item in syntax.cases {
      guard let arm = item.as(SwitchCaseSyntax.self), arm.attribute == nil, !sawDefault else {
        throw TranslationError("Conditional/attributed switch cases and cases after default are unsupported")
      }
      let currentIdx = armIdx
      armIdx += 1
      if arm.label.is(SwitchDefaultLabelSyntax.self) {
        sawDefault = true
        specs.append(TupleArmSpec(armIndex: currentIdx, arm: arm, isDefault: true, patterns: []))
        continue
      }
      guard let label = arm.label.as(SwitchCaseLabelSyntax.self) else {
        throw TranslationError("Unsupported switch case label")
      }
      let isMulti = label.caseItems.count > 1
      var armPatterns: [[TupleSlotPattern]] = []
      for caseItem in label.caseItems {
        guard caseItem.whereClause == nil else {
          throw TranslationError("Switch case where clauses are unsupported")
        }
        let inner = caseItem.pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? caseItem.pattern
        let slotPatterns: [TupleSlotPattern]
        if let tuplePat = inner.as(TuplePatternSyntax.self) {
          guard tuplePat.elements.count == elementTypes.count else {
            throw TranslationError("Tuple switch pattern arity mismatch")
          }
          slotPatterns = try zip(tuplePat.elements.enumerated(), elementTypes).map { pair, elemType in
            try parseTupleSlotPattern(nil, pattern: pair.element.pattern, type: elemType,
              constructors: slotConstructors[pair.offset])
          }
        } else if let exprPat = inner.as(ExpressionPatternSyntax.self),
                  let tupleExpr = exprPat.expression.as(TupleExprSyntax.self) {
          guard tupleExpr.elements.count == elementTypes.count else {
            throw TranslationError("Tuple switch pattern arity mismatch")
          }
          slotPatterns = try zip(tupleExpr.elements.enumerated(), elementTypes).map { pair, elemType in
            try parseTupleSlotPattern(pair.element.expression, pattern: nil, type: elemType,
              constructors: slotConstructors[pair.offset])
          }
        } else if inner.is(WildcardPatternSyntax.self) {
          slotPatterns = elementTypes.map { _ in .wildcard }
        } else {
          throw TranslationError("Tuple switch requires tuple or wildcard patterns")
        }
        if isMulti {
          for sp in slotPatterns {
            if case .matched(_, let payloads) = sp {
              let allWildcards = payloads.allSatisfy { expr in
                if expr.is(DiscardAssignmentExprSyntax.self) { return true }
                if let p = expr.as(PatternExprSyntax.self)?.pattern {
                  let u = p.as(ValueBindingPatternSyntax.self)?.pattern ?? p
                  return u.is(WildcardPatternSyntax.self)
                }
                return false
              }
              guard allWildcards else {
                throw TranslationError("Multi-case tuple switch arms cannot bind associated-value payloads")
              }
            }
          }
        }
        armPatterns.append(slotPatterns)
      }
      specs.append(TupleArmSpec(armIndex: currentIdx, arm: arm, isDefault: false, patterns: armPatterns))
    }
    return specs
  }

  private func matchingTupleArm(_ chosen: [VerificationConstructor],
    specs: [TupleArmSpec]) -> (TupleArmSpec, [TupleSlotPattern]?)? {
    for spec in specs {
      if spec.isDefault { return (spec, nil) }
      for pat in spec.patterns {
        let matches = zip(pat, chosen).allSatisfy { slotPat, ctor in
          switch slotPat {
          case .wildcard: return true
          case .matched(let c, _): return c.id == ctor.id
          }
        }
        if matches { return (spec, pat) }
      }
    }
    return nil
  }

  private func tupleSwitchStatement(_ syntax: SwitchExprSyntax, rawArms: [SwitchCaseSyntax],
    lowerArm: (inout ExpressionTranslator, Int) throws -> [VerificationStatement]) throws -> [VerificationStatement]? {
    let subjectExpr: VerificationExpression
    var prelude: [VerificationStatement] = []
    var elemExprs: [VerificationExpression] = []
    let off = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    if let tupleLit = syntax.subject.as(TupleExprSyntax.self), tupleLit.elements.count >= 2 {
      guard tupleLit.elements.count <= 4 else {
        throw TranslationError("Tuple switches support up to 4 elements")
      }
      for (idx, elem) in tupleLit.elements.enumerated() {
        let lowered = try expression(elem.expression)
        if case .variable = lowered {
          elemExprs.append(lowered)
        } else {
          let tmpID = "#tsw_\(off)_\(idx)"
          prelude.append(.bind(tmpID, lowered.type, lowered))
          elemExprs.append(.variable(tmpID, lowered.type))
        }
      }
    } else {
      subjectExpr = try expression(syntax.subject)
      guard case .tuple(let elementTypes) = subjectExpr.type else { return nil }
      guard elementTypes.count >= 2 && elementTypes.count <= 4 else {
        throw TranslationError("Tuple switches support 2 to 4 elements")
      }
      let baseRef: VerificationExpression
      if case .variable = subjectExpr {
        baseRef = subjectExpr
      } else {
        let tmpID = "#tsw_\(off)"
        prelude.append(.bind(tmpID, subjectExpr.type, subjectExpr))
        baseRef = .variable(tmpID, subjectExpr.type)
      }
      for (idx, elemType) in elementTypes.enumerated() {
        let projID = "#tsw_\(off)_\(idx)"
        prelude.append(.bind(projID, elemType, .project(baseRef, "tuple#\(idx)", elemType)))
        elemExprs.append(.variable(projID, elemType))
      }
    }
    let elementTypes = elemExprs.map(\.type)
    let slotConstructors = try elementTypes.map { try tupleConstructors(for: $0) }
    let specs = try parseTupleArmPatterns(syntax, elementTypes: elementTypes, slotConstructors: slotConstructors)

    func build(slot: Int, chosen: [VerificationConstructor],
      bindingsPerSlot: [[VerificationParameter?]],
      ctx: ExpressionTranslator) throws -> [VerificationStatement] {
      if slot == elementTypes.count {
        guard let (spec, matchedPat) = matchingTupleArm(chosen, specs: specs) else {
          throw TranslationError("Tuple switch must cover every case or provide a default")
        }
        var branch = ctx
        branch.breakTargetsSwitch = true
        if let matchedPat {
          for slotPat in matchedPat {
            if case .matched(let ctor, let payloads) = slotPat, !payloads.isEmpty {
              _ = try branch.switchBindings(payloads, fields: ctor.fields)
            }
          }
        }
        return try lowerArm(&branch, spec.armIndex)
      }
      let elemType = elementTypes[slot]
      let elemExpr = elemExprs[slot]
      let ctors = slotConstructors[slot]
      if elemType == .bool {
        let trueBody = try build(slot: slot + 1, chosen: chosen + [ctors[0]], bindingsPerSlot: bindingsPerSlot + [[]], ctx: ctx)
        let falseBody = try build(slot: slot + 1, chosen: chosen + [ctors[1]], bindingsPerSlot: bindingsPerSlot + [[]], ctx: ctx)
        return [.branch(elemExpr, trueBody, falseBody)]
      }
      var matchCases: [VerificationMatchCase<[VerificationStatement]>] = []
      for ctor in ctors {
        // Compute bindings for this slot when the leaf arm binds them:
        // collect candidate payload expressions only if all leaves under this slot agree or bind at leaf.
        var slotCtx = ctx
        var slotBindings: [VerificationParameter?] = ctor.fields.map { _ in nil }
        if slot == elementTypes.count - 1 {
          if let (_, matchedPat) = matchingTupleArm(chosen + [ctor], specs: specs),
             let pat = matchedPat?[slot],
             case .matched(_, let payloads) = pat, !payloads.isEmpty {
            slotBindings = try slotCtx.switchBindings(payloads, fields: ctor.fields)
          }
        } else {
          // If an outer slot binds payload variables, bind them into fresh locals or directly if unambiguous.
          var boundPayloads: [ExprSyntax]? = nil
          for spec in specs where !spec.isDefault {
            for pat in spec.patterns {
              if case .matched(let pc, let payloads) = pat[slot], pc.id == ctor.id, !payloads.isEmpty {
                let hasVar = payloads.contains { e in
                  if e.is(DiscardAssignmentExprSyntax.self) { return false }
                  if let p = e.as(PatternExprSyntax.self)?.pattern {
                    let u = p.as(ValueBindingPatternSyntax.self)?.pattern ?? p
                    return u.is(IdentifierPatternSyntax.self)
                  }
                  return false
                }
                if hasVar {
                  if boundPayloads != nil {
                    throw TranslationError("Binding the same outer tuple-switch slot across multiple arms is unsupported")
                  }
                  boundPayloads = payloads
                }
              }
            }
          }
          if let boundPayloads {
            slotBindings = try slotCtx.switchBindings(boundPayloads, fields: ctor.fields)
          }
        }
        let body = try build(slot: slot + 1, chosen: chosen + [ctor],
          bindingsPerSlot: bindingsPerSlot + [slotBindings], ctx: slotCtx)
        matchCases.append(VerificationMatchCase(constructorID: ctor.id, bindings: slotBindings, body: body))
      }
      if case .optional = elemType,
         let present = matchCases.first(where: { $0.constructorID == "optional.some" }),
         let absent = matchCases.first(where: { $0.constructorID == "optional.none" }) {
        return [.optionalMatch(VerificationOptionalMatch(input: elemExpr, binding: present.bindings[0],
          present: present.body, absent: absent.body))]
      }
      return [.matched(VerificationMatch(input: elemExpr, cases: matchCases))]
    }

    let root = try build(slot: 0, chosen: [], bindingsPerSlot: [], ctx: self)
    return prelude + root
  }

  private func tupleSwitchExpression(_ syntax: SwitchExprSyntax,
    resultType: VerificationType) throws -> VerificationExpression? {
    var elemExprs: [VerificationExpression] = []
    var letBindings: [(VerificationParameter, VerificationExpression)] = []
    if let tupleLit = syntax.subject.as(TupleExprSyntax.self), tupleLit.elements.count >= 2 {
      guard tupleLit.elements.count <= 4 else {
        throw TranslationError("Tuple switches support up to 4 elements")
      }
      for (idx, elem) in tupleLit.elements.enumerated() {
        let translated = try expression(elem.expression)
        if case .variable = translated {
          elemExprs.append(translated)
        } else {
          let param = VerificationParameter(
            id: "#tsw_elem:\(elem.expression.positionAfterSkippingLeadingTrivia.utf8Offset)_\(idx)",
            type: translated.type)
          letBindings.append((param, translated))
          elemExprs.append(.variable(param.id, param.type))
        }
      }
    } else {
      let subjectExpr = try expression(syntax.subject)
      guard case .tuple(let elementTypes) = subjectExpr.type else { return nil }
      guard elementTypes.count >= 2 && elementTypes.count <= 4 else {
        throw TranslationError("Tuple switches support 2 to 4 elements")
      }
      let baseExpr: VerificationExpression
      if case .variable = subjectExpr {
        baseExpr = subjectExpr
      } else {
        let param = VerificationParameter(
          id: "#tsw_expr:\(syntax.subject.positionAfterSkippingLeadingTrivia.utf8Offset)",
          type: subjectExpr.type)
        letBindings.append((param, subjectExpr))
        baseExpr = .variable(param.id, param.type)
      }
      for (idx, elemType) in elementTypes.enumerated() {
        elemExprs.append(.project(baseExpr, "tuple#\(idx)", elemType))
      }
    }
    let elementTypes = elemExprs.map(\.type)
    let slotConstructors = try elementTypes.map { try tupleConstructors(for: $0) }
    let specs = try parseTupleArmPatterns(syntax, elementTypes: elementTypes, slotConstructors: slotConstructors)

    func build(slot: Int, chosen: [VerificationConstructor],
      ctx: ExpressionTranslator) throws -> VerificationExpression {
      if slot == elementTypes.count {
        guard let (spec, _) = matchingTupleArm(chosen, specs: specs) else {
          throw TranslationError("Tuple switch must cover every case or provide a default")
        }
        guard spec.arm.statements.count == 1, let item = spec.arm.statements.first,
              let value = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
          throw TranslationError("A specification switch arm must contain exactly one expression")
        }
        return try ctx.expression(value, expected: resultType)
      }
      let elemType = elementTypes[slot]
      let elemExpr = elemExprs[slot]
      let ctors = slotConstructors[slot]
      if elemType == .bool {
        let trueExpr = try build(slot: slot + 1, chosen: chosen + [ctors[0]], ctx: ctx)
        let falseExpr = try build(slot: slot + 1, chosen: chosen + [ctors[1]], ctx: ctx)
        return .conditional(elemExpr, trueExpr, falseExpr, resultType)
      }
      var matchCases: [VerificationMatchCase<VerificationExpression>] = []
      for ctor in ctors {
        var slotCtx = ctx
        var slotBindings: [VerificationParameter?] = ctor.fields.map { _ in nil }
        if slot == elementTypes.count - 1 {
          if let (_, matchedPat) = matchingTupleArm(chosen + [ctor], specs: specs),
             let pat = matchedPat?[slot],
             case .matched(_, let payloads) = pat, !payloads.isEmpty {
            slotBindings = try slotCtx.switchBindings(payloads, fields: ctor.fields)
          }
        }
        let body = try build(slot: slot + 1, chosen: chosen + [ctor], ctx: slotCtx)
        matchCases.append(VerificationMatchCase(constructorID: ctor.id, bindings: slotBindings, body: body))
      }
      if case .optional = elemType,
         let present = matchCases.first(where: { $0.constructorID == "optional.some" }),
         let absent = matchCases.first(where: { $0.constructorID == "optional.none" }) {
        return .optionalMatch(VerificationOptionalMatch(input: elemExpr, binding: present.bindings[0],
          present: present.body, absent: absent.body))
      }
      return .matched(VerificationMatch(input: elemExpr, cases: matchCases), resultType)
    }

    var result = try build(slot: 0, chosen: [], ctx: self)
    for (param, value) in letBindings.reversed() {
      result = .letIn(param, value, result)
    }
    return result
  }

  private struct ScalarSwitchArmSpec {
    let armIndex: Int
    let arm: SwitchCaseSyntax
    let isCatchAll: Bool
    let literals: [VerificationExpression]
  }

  private func isScalarSwitchType(_ type: VerificationType) -> Bool {
    type.isIntegerLike || type == .character || type == .bool || type == .text
  }

  private func scalarSwitchLiteral(_ expr: ExprSyntax,
    type: VerificationType) throws -> VerificationExpression {
    if type.isIntegerLike {
      if let lit = expr.as(IntegerLiteralExprSyntax.self) {
        guard let digits = parseIntegerLiteralDigits(lit.literal.text) else {
          throw TranslationError("Only decimal, hex, or binary integer literals are supported")
        }
        return type == .int ? .integer(digits) : .typedInteger(digits, type)
      }
      if let prefix = expr.as(PrefixOperatorExprSyntax.self),
        prefix.operator.text == "-",
        (type == .int || type.fixedBounds?.isSigned == true),
        let lit = prefix.expression.as(IntegerLiteralExprSyntax.self) {
        guard let digits = parseIntegerLiteralDigits(lit.literal.text) else {
          throw TranslationError("Only decimal, hex, or binary signed integer literals are supported")
        }
        return .unary("-", type == .int ? .integer(digits) : .typedInteger(digits, type), type)
      }
      throw TranslationError("Scalar switch supports only literal case patterns without where clauses (and default)")
    }
    if type == .character {
      guard let lit = expr.as(StringLiteralExprSyntax.self),
        lit.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) }) else {
        throw TranslationError("Scalar switch supports only literal case patterns without where clauses (and default)")
      }
      try TextProfile(validating: textProfile).require("text.chars")
      let decoded = try decodeTextLiteral(lit, profile: textProfile)
      guard decoded.unicodeScalars.count == 1 else {
        throw TranslationError("Character literal must be a single ASCII character")
      }
      return .builtin(.charLiteral, [.text(decoded)], .character)
    }
    if type == .text {
      guard let lit = expr.as(StringLiteralExprSyntax.self),
        lit.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) }) else {
        throw TranslationError("Scalar switch supports only literal case patterns without where clauses (and default)")
      }
      return .text(try decodeTextLiteral(lit, profile: textProfile))
    }
    if type == .bool {
      guard let lit = expr.as(BooleanLiteralExprSyntax.self) else {
        throw TranslationError("Scalar switch supports only literal case patterns without where clauses (and default)")
      }
      return .boolean(lit.literal.text == "true")
    }
    throw TranslationError("Scalar switch supports only literal case patterns without where clauses (and default)")
  }

  private func scalarSwitchEqual(_ lhs: VerificationExpression,
    _ rhs: VerificationExpression) throws -> VerificationExpression {
    if lhs.type == .text {
      try TextProfile(validating: textProfile).require("text.equal")
      return .builtin(.textEqual, [lhs, rhs], .bool)
    }
    return .binary("==", lhs, rhs, .bool)
  }

  private func scalarSwitchCondition(subject: VerificationExpression,
    literals: [VerificationExpression]) throws -> VerificationExpression {
    guard let first = literals.first else {
      throw TranslationError("Scalar switch case requires at least one literal pattern")
    }
    var cond = try scalarSwitchEqual(subject, first)
    for lit in literals.dropFirst() {
      let next = try scalarSwitchEqual(subject, lit)
      cond = .binary("||", cond, next, .bool)
    }
    return cond
  }

  private func parseScalarSwitchArms(_ syntax: SwitchExprSyntax,
    subjectType: VerificationType) throws -> [ScalarSwitchArmSpec] {
    var specs: [ScalarSwitchArmSpec] = []
    var sawCatchAll = false
    var armIdx = 0
    for item in syntax.cases {
      guard let arm = item.as(SwitchCaseSyntax.self), arm.attribute == nil, !sawCatchAll else {
        throw TranslationError("Conditional/attributed switch cases and cases after default are unsupported")
      }
      let currentIdx = armIdx
      armIdx += 1
      if arm.label.is(SwitchDefaultLabelSyntax.self) {
        sawCatchAll = true
        specs.append(ScalarSwitchArmSpec(armIndex: currentIdx, arm: arm, isCatchAll: true, literals: []))
        continue
      }
      guard let label = arm.label.as(SwitchCaseLabelSyntax.self), !label.caseItems.isEmpty else {
        throw TranslationError("Unsupported switch case label")
      }
      var literals: [VerificationExpression] = []
      var armIsCatchAll = false
      for caseItem in label.caseItems {
        guard caseItem.whereClause == nil else {
          throw TranslationError("Switch case where clauses are unsupported")
        }
        let pattern = caseItem.pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? caseItem.pattern
        if pattern.is(WildcardPatternSyntax.self) {
          armIsCatchAll = true
          continue
        }
        guard let exprPat = pattern.as(ExpressionPatternSyntax.self) else {
          throw TranslationError("Scalar switch supports only literal case patterns without where clauses (and default)")
        }
        if exprPat.expression.is(DiscardAssignmentExprSyntax.self) {
          armIsCatchAll = true
          continue
        }
        literals.append(try scalarSwitchLiteral(exprPat.expression, type: subjectType))
      }
      if armIsCatchAll {
        sawCatchAll = true
        specs.append(ScalarSwitchArmSpec(armIndex: currentIdx, arm: arm, isCatchAll: true, literals: []))
      } else {
        specs.append(ScalarSwitchArmSpec(armIndex: currentIdx, arm: arm, isCatchAll: false, literals: literals))
      }
    }
    guard !specs.isEmpty else {
      throw TranslationError("Scalar switch must include a default case")
    }
    if !sawCatchAll {
      if subjectType == .bool {
        var sawTrue = false
        var sawFalse = false
        for spec in specs {
          for lit in spec.literals {
            if case .boolean(true) = lit { sawTrue = true }
            if case .boolean(false) = lit { sawFalse = true }
          }
        }
        guard sawTrue && sawFalse else {
          throw TranslationError("Scalar switch must include a default case")
        }
      } else {
        throw TranslationError("Scalar switch must include a default case")
      }
    }
    return specs
  }

  private func scalarSwitchStatement(_ syntax: SwitchExprSyntax, rawArms: [SwitchCaseSyntax],
    lowerArm: (inout ExpressionTranslator, Int) throws -> [VerificationStatement]) throws -> [VerificationStatement]? {
    let subjectExpr = try expression(syntax.subject)
    guard isScalarSwitchType(subjectExpr.type) else { return nil }
    let specs = try parseScalarSwitchArms(syntax, subjectType: subjectExpr.type)
    let off = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    var prelude: [VerificationStatement] = []
    let subjectRef: VerificationExpression
    if case .variable = subjectExpr {
      subjectRef = subjectExpr
    } else {
      let tmpID = "#ssw_\(off)"
      prelude.append(.bind(tmpID, subjectExpr.type, subjectExpr))
      subjectRef = .variable(tmpID, subjectExpr.type)
    }
    var loweredBodies: [[VerificationStatement]] = []
    for spec in specs {
      var branch = self
      branch.breakTargetsSwitch = true
      loweredBodies.append(try lowerArm(&branch, spec.armIndex))
    }
    var current = loweredBodies[specs.count - 1]
    if specs.count >= 2 {
      for idx in stride(from: specs.count - 2, through: 0, by: -1) {
        let cond = try scalarSwitchCondition(subject: subjectRef, literals: specs[idx].literals)
        current = [.branch(cond, loweredBodies[idx], current)]
      }
    }
    return prelude + current
  }

  private func scalarSwitchExpression(_ syntax: SwitchExprSyntax,
    resultType: VerificationType) throws -> VerificationExpression? {
    let subjectExpr = try expression(syntax.subject)
    guard isScalarSwitchType(subjectExpr.type) else { return nil }
    let specs = try parseScalarSwitchArms(syntax, subjectType: subjectExpr.type)
    let off = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let needsLet: Bool
    let subjectRef: VerificationExpression
    let letParam: VerificationParameter?
    if case .variable = subjectExpr {
      needsLet = false
      subjectRef = subjectExpr
      letParam = nil
    } else {
      needsLet = true
      let param = VerificationParameter(id: "#ssw_\(off)", type: subjectExpr.type)
      letParam = param
      subjectRef = .variable(param.id, subjectExpr.type)
    }
    var loweredExprs: [VerificationExpression] = []
    for spec in specs {
      guard spec.arm.statements.count == 1, let item = spec.arm.statements.first,
        let value = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
        throw TranslationError("A specification switch arm must contain exactly one expression")
      }
      loweredExprs.append(try expression(value, expected: resultType))
    }
    var current = loweredExprs[specs.count - 1]
    if specs.count >= 2 {
      for idx in stride(from: specs.count - 2, through: 0, by: -1) {
        let cond = try scalarSwitchCondition(subject: subjectRef, literals: specs[idx].literals)
        current = .conditional(cond, loweredExprs[idx], current, resultType)
      }
    }
    if needsLet, let letParam {
      return .letIn(letParam, subjectExpr, current)
    }
    return current
  }

  private func switchMatch<Body>(_ syntax: SwitchExprSyntax,
    translate: (inout ExpressionTranslator, SwitchCaseSyntax) throws -> Body) throws -> VerificationMatch<Body> {
    let subject = try expression(syntax.subject)
    let constructors = try switchConstructors(for: subject.type)
    var covered = Set<String>()
    var cases: [VerificationMatchCase<Body>] = []
    var sawDefault = false
    for item in syntax.cases {
      guard let arm = item.as(SwitchCaseSyntax.self), arm.attribute == nil, !sawDefault else {
        throw TranslationError("Conditional/attributed switch cases and cases after default are unsupported")
      }
      var branch = self
      branch.breakTargetsSwitch = true
      if arm.label.is(SwitchDefaultLabelSyntax.self) {
        sawDefault = true
        let body = try translate(&branch, arm)
        for constructor in constructors where !covered.contains(constructor.id) {
          cases.append(VerificationMatchCase(constructorID: constructor.id,
            bindings: constructor.fields.map { _ in nil }, body: body))
          covered.insert(constructor.id)
        }
        continue
      }
      if let label = arm.label.as(SwitchCaseLabelSyntax.self), label.caseItems.count > 1 {
        let armBody = try translate(&branch, arm)
        for item in label.caseItems {
          guard item.whereClause == nil else {
            throw TranslationError("Switch case where clauses are unsupported")
          }
          let pattern = try switchPatternItem(item, type: subject.type, constructors: constructors)
          let allWildcards = pattern.payloads.allSatisfy { expr in
            if expr.is(DiscardAssignmentExprSyntax.self) { return true }
            if let p = expr.as(PatternExprSyntax.self)?.pattern {
              let unwrapped = p.as(ValueBindingPatternSyntax.self)?.pattern ?? p
              return unwrapped.is(WildcardPatternSyntax.self)
            }
            return false
          }
          guard allWildcards else {
            throw TranslationError("Multi-case switch arms cannot bind associated-value payloads")
          }
          guard covered.insert(pattern.constructor.id).inserted else {
            throw TranslationError("Repeated enum cases are unsupported")
          }
          cases.append(VerificationMatchCase(constructorID: pattern.constructor.id,
            bindings: pattern.constructor.fields.map { _ in nil }, body: armBody))
        }
        continue
      }
      let pattern = try switchPattern(arm, type: subject.type, constructors: constructors)
      guard covered.insert(pattern.constructor.id).inserted else {
        throw TranslationError("Repeated enum cases are unsupported")
      }
      let bindings = try branch.switchBindings(pattern.payloads, fields: pattern.constructor.fields)
      cases.append(VerificationMatchCase(constructorID: pattern.constructor.id, bindings: bindings,
        body: try translate(&branch, arm)))
    }
    guard covered == Set(constructors.map(\.id)) else {
      throw TranslationError("Enum switch must cover every case or provide a default")
    }
    return VerificationMatch(input: subject, cases: cases)
  }

  func switchConstructors(for type: VerificationType) throws -> [VerificationConstructor] {
    if case .optional(let wrapped) = type {
      return [VerificationConstructor(id: "optional.none", name: "None", fields: []),
        VerificationConstructor(id: "optional.some", name: "Some", fields: [VerificationParameter(id: "optional.value", type: wrapped)])]
    }
    if case .result(let successType, let failureType) = type {
      return [
        VerificationConstructor(id: "result.success", name: "Ok", fields: [VerificationParameter(id: "result.value", type: successType)]),
        VerificationConstructor(id: "result.failure", name: "Err", fields: [VerificationParameter(id: "result.error", type: failureType)]),
      ]
    }
    if case .nominal(let typeID, let typeArgs) = type, nominals.catalog.types[typeID]?.kind == .enumeration {
      return try nominals.substitutedConstructors(for: typeID, arguments: typeArgs)
    }
    throw TranslationError("Only switches over modeled enums, Optional, Result, integers, Bool, Character, and String are supported")
  }

  private func switchPattern(_ arm: SwitchCaseSyntax, type: VerificationType,
    constructors: [VerificationConstructor]) throws -> (constructor: VerificationConstructor, payloads: [ExprSyntax]) {
    guard let label = arm.label.as(SwitchCaseLabelSyntax.self), label.caseItems.count == 1,
      let item = label.caseItems.first, item.whereClause == nil else {
      throw TranslationError("Enum switches require one case pattern per arm, without where clauses")
    }
    return try switchPatternItem(item, type: type, constructors: constructors)
  }

  private func switchPatternItem(_ item: SwitchCaseItemSyntax, type: VerificationType,
    constructors: [VerificationConstructor]) throws -> (constructor: VerificationConstructor, payloads: [ExprSyntax]) {
    let pattern = item.pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? item.pattern
    guard let expression = pattern.as(ExpressionPatternSyntax.self)?.expression else {
      throw TranslationError("Only enum case patterns are supported; use default for a catch-all")
    }
    return try switchPatternExpr(expression, type: type, constructors: constructors)
  }

  func switchPatternExpr(_ expression: ExprSyntax, type: VerificationType,
    constructors: [VerificationConstructor]) throws -> (constructor: VerificationConstructor, payloads: [ExprSyntax]) {
    let call = expression.as(FunctionCallExprSyntax.self)
    let optionalPattern = expression.as(OptionalChainingExprSyntax.self)
    let member = (call?.calledExpression ?? expression).as(MemberAccessExprSyntax.self)
    let constructor: VerificationConstructor?
    if case .optional = type {
      // Normalize `value?` / `.some(value)` and `nil` / `.none` by identity,
      // independent of the order of the optional constructors.
      let caseID: String?
      if optionalPattern != nil { caseID = "optional.some" }
      else if expression.is(NilLiteralExprSyntax.self) { caseID = "optional.none" }
      else if let member {
        caseID = try optionalCase(session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset))?.rawValue
      } else { caseID = nil }
      constructor = constructors.first { $0.id == caseID }
    } else if case .result = type, let member {
      let caseID = try resultCase(session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset))?.rawValue
      constructor = constructors.first { $0.id == caseID }
    } else if case .nominal(let typeID, let typeArgs) = type, let member {
      constructor = try nominals.enumCase(at: member, typeID: typeID, arguments: typeArgs, session: session)
    } else { constructor = nil }
    guard let constructor else { throw TranslationError("Switch pattern is not a compiler-bound enum case") }
    let payloads: [ExprSyntax]
    if let call {
      guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == constructor.fields.count else {
        throw TranslationError("Enum patterns must match each associated value separately")
      }
      payloads = call.arguments.map(\.expression)
    } else if let optionalPattern { payloads = [optionalPattern.expression] }
    else { payloads = [] }
    return (constructor, payloads)
  }

  mutating func switchBindings(_ payloads: [ExprSyntax],
    fields: [VerificationParameter]) throws -> [VerificationParameter?] {
    // A bare case name matches its constructor without binding any payloads.
    guard !payloads.isEmpty else { return fields.map { _ in nil } }
    return try zip(payloads, fields).map { expression, field in
      if expression.is(DiscardAssignmentExprSyntax.self) { return nil }
      guard let payload = expression.as(PatternExprSyntax.self)?.pattern else {
        throw TranslationError("Enum payload patterns support only bindings and wildcards")
      }
      let unwrapped = payload.as(ValueBindingPatternSyntax.self)?.pattern ?? payload
      if unwrapped.is(WildcardPatternSyntax.self) { return nil }
      guard let identifier = unwrapped.as(IdentifierPatternSyntax.self) else {
        throw TranslationError("Nested enum payload patterns are unsupported")
      }
      let binding = try session.symbol(at: identifier.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.kind.hasSuffix(".var.local"),
        try verificationType(binding.type, generics: generics, nominals: nominals) == field.type else {
        throw TranslationError("Enum payload binding differs from its compiler-bound slot")
      }
      variables[binding.usr] = field.type
      return VerificationParameter(id: binding.usr, type: refinements[binding.usr] ?? field.type)
    }
  }

}

private final class SwitchCaseBindingDetector: SyntaxVisitor {
  var hasBinding = false
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: ValueBindingPatternSyntax) -> SyntaxVisitorContinueKind {
    hasBinding = true
    return .skipChildren
  }
}
