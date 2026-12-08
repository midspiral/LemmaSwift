import SwiftSyntax

private struct NestedOuterSwitchArm<Body> {
  let temp: VerificationParameter
  let innerCtors: [VerificationConstructor]
  var coveredInner: Set<String>
  var innerCases: [VerificationMatchCase<Body>]
}

private struct SwitchTarget<Body> {
  let bindTemp: (VerificationParameter, VerificationExpression, Body) -> Body
  let branch: (VerificationExpression, Body, Body) -> Body
  let match: (VerificationMatch<Body>) -> Body
  let optionalMatch: (VerificationOptionalMatch<Body>) -> Body
  let lowerArm: (inout ExpressionTranslator, Int, SwitchCaseSyntax) throws -> Body
}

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
    return try translateSwitch(syntax, target: SwitchTarget(
      bindTemp: { param, value, body in [.bind(param.id, param.type, value)] + body },
      branch: { cond, yes, no in [.branch(cond, yes, no)] },
      match: { [.matched($0)] },
      optionalMatch: { [.optionalMatch($0)] },
      lowerArm: { branch, idx, _ in try lowerArm(&branch, index: idx) }
    ))
  }

  func specificationSwitchExpression(_ syntax: SwitchExprSyntax,
    resultType: VerificationType, allowReturnArms: Bool = false) throws -> VerificationExpression {
    try translateSwitch(syntax, target: SwitchTarget(
      bindTemp: { param, value, body in .letIn(param, value, body) },
      branch: { cond, yes, no in .conditional(cond, yes, no, resultType) },
      match: { .matched($0, resultType) },
      optionalMatch: { .optionalMatch($0) },
      lowerArm: { branch, _, arm in
        guard arm.statements.count == 1, let item = arm.statements.first else {
          throw TranslationError("A specification switch arm must contain exactly one expression")
        }
        if allowReturnArms, let returned = item.item.as(ReturnStmtSyntax.self)?.expression {
          return try branch.expression(returned, expected: resultType)
        }
        guard let value = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
          throw TranslationError("A specification switch arm must contain exactly one expression")
        }
        if allowReturnArms, let nestedSwitch = value.as(SwitchExprSyntax.self) {
          return try branch.specificationSwitchExpression(nestedSwitch, resultType: resultType, allowReturnArms: true)
        }
        return try branch.expression(value, expected: resultType)
      }
    ))
  }

  private func translateSwitch<Body>(_ syntax: SwitchExprSyntax, target: SwitchTarget<Body>) throws -> Body {
    if let tupleResult = try tupleSwitch(syntax, target: target) { return tupleResult }
    if let scalarResult = try scalarSwitch(syntax, target: target) { return scalarResult }
    let rawArms = syntax.cases.compactMap { $0.as(SwitchCaseSyntax.self) }
    var armIdx = 0
    let match = try switchMatch(syntax, target: target) { branch, arm in
      while armIdx < rawArms.count && rawArms[armIdx].id != arm.id { armIdx += 1 }
      return try target.lowerArm(&branch, armIdx, arm)
    }
    return wrapSwitchMatch(match, target: target)
  }

  private func wrapSwitchMatch<Body>(_ match: VerificationMatch<Body>, target: SwitchTarget<Body>) -> Body {
    if case .optional = match.input.type,
      let present = match.cases.first(where: { $0.constructorID == "optional.some" }),
      let absent = match.cases.first(where: { $0.constructorID == "optional.none" }) {
      return target.optionalMatch(VerificationOptionalMatch(
        input: match.input, binding: present.bindings[0],
        present: present.body, absent: absent.body))
    }
    return target.match(match)
  }

  private func isWildcardPayload(_ expr: ExprSyntax) -> Bool {
    if expr.is(DiscardAssignmentExprSyntax.self) { return true }
    if let p = expr.as(PatternExprSyntax.self)?.pattern {
      let unwrapped = p.as(ValueBindingPatternSyntax.self)?.pattern ?? p
      return unwrapped.is(WildcardPatternSyntax.self)
    }
    return false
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
              guard payloads.allSatisfy(isWildcardPayload) else {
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

  private func tupleSwitch<Body>(_ syntax: SwitchExprSyntax,
    target: SwitchTarget<Body>) throws -> Body? {
    var elemExprs: [VerificationExpression] = []
    var bindings: [(VerificationParameter, VerificationExpression)] = []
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
          let param = VerificationParameter(id: "#tsw_\(off)_\(idx)", type: lowered.type)
          bindings.append((param, lowered))
          elemExprs.append(.variable(param.id, param.type))
        }
      }
    } else {
      let subjectExpr = try expression(syntax.subject)
      guard case .tuple(let elementTypes) = subjectExpr.type else { return nil }
      guard elementTypes.count >= 2 && elementTypes.count <= 4 else {
        throw TranslationError("Tuple switches support 2 to 4 elements")
      }
      let baseRef: VerificationExpression
      if case .variable = subjectExpr {
        baseRef = subjectExpr
      } else {
        let param = VerificationParameter(id: "#tsw_\(off)", type: subjectExpr.type)
        bindings.append((param, subjectExpr))
        baseRef = .variable(param.id, param.type)
      }
      for (idx, elemType) in elementTypes.enumerated() {
        elemExprs.append(.project(baseRef, "tuple#\(idx)", elemType))
      }
    }
    let elementTypes = elemExprs.map(\.type)
    let slotConstructors = try elementTypes.map { try tupleConstructors(for: $0) }
    let specs = try parseTupleArmPatterns(syntax, elementTypes: elementTypes, slotConstructors: slotConstructors)

    func build(slot: Int, chosen: [VerificationConstructor], ctx: ExpressionTranslator) throws -> Body {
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
        return try target.lowerArm(&branch, spec.armIndex, spec.arm)
      }
      let elemType = elementTypes[slot]
      let elemExpr = elemExprs[slot]
      let ctors = slotConstructors[slot]
      if elemType == .bool {
        let trueBody = try build(slot: slot + 1, chosen: chosen + [ctors[0]], ctx: ctx)
        let falseBody = try build(slot: slot + 1, chosen: chosen + [ctors[1]], ctx: ctx)
        return target.branch(elemExpr, trueBody, falseBody)
      }
      var matchCases: [VerificationMatchCase<Body>] = []
      for ctor in ctors {
        var slotCtx = ctx
        var slotBindings: [VerificationParameter?] = ctor.fields.map { _ in nil }
        if slot == elementTypes.count - 1 {
          if let (_, matchedPat) = matchingTupleArm(chosen + [ctor], specs: specs),
             let pat = matchedPat?[slot],
             case .matched(_, let payloads) = pat, !payloads.isEmpty {
            slotBindings = try slotCtx.switchBindings(payloads, fields: ctor.fields)
          }
        } else {
          var boundPayloads: [ExprSyntax]? = nil
          for spec in specs where !spec.isDefault {
            for pat in spec.patterns {
              if case .matched(let pc, let payloads) = pat[slot], pc.id == ctor.id, !payloads.isEmpty {
                let hasVar = payloads.contains { e in
                  !e.is(DiscardAssignmentExprSyntax.self) &&
                    ((e.as(PatternExprSyntax.self)?.pattern.as(ValueBindingPatternSyntax.self)?.pattern
                      ?? e.as(PatternExprSyntax.self)?.pattern)?.is(IdentifierPatternSyntax.self) == true)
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
        let body = try build(slot: slot + 1, chosen: chosen + [ctor], ctx: slotCtx)
        matchCases.append(VerificationMatchCase(constructorID: ctor.id, bindings: slotBindings, body: body))
      }
      return wrapSwitchMatch(VerificationMatch(input: elemExpr, cases: matchCases), target: target)
    }

    var root = try build(slot: 0, chosen: [], ctx: self)
    for (param, value) in bindings.reversed() {
      root = target.bindTemp(param, value, root)
    }
    return root
  }

  private enum ScalarSwitchPattern {
    case equal(VerificationExpression)
    case halfOpen(VerificationExpression, VerificationExpression)
    case closed(VerificationExpression, VerificationExpression)
    case partialUpTo(VerificationExpression)
    case partialThrough(VerificationExpression)
    case partialFrom(VerificationExpression)
  }

  private struct ScalarSwitchArmSpec {
    let armIndex: Int
    let arm: SwitchCaseSyntax
    let isCatchAll: Bool
    let catchAllBinding: (usr: String, type: VerificationType)?
    let patterns: [ScalarSwitchPattern]
  }

  private func isScalarSwitchType(_ type: VerificationType) -> Bool {
    if type.isIntegerLike || type == .character || type == .bool || type == .text { return true }
    if case .opaque(_, let cap) = type { return cap.supportsEquatable }
    if case .nominal(let id, _) = type,
      nominals.catalog.types[id]?.kind == .structure {
      return supportsEquality(type, nominals: nominals, equatableGenerics: equatableGenerics)
    }
    return false
  }

  private func scalarSwitchBound(_ expr: ExprSyntax,
    type: VerificationType) throws -> VerificationExpression {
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
    if let ref = expr.as(DeclReferenceExprSyntax.self) {
      let binding = try session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if variables[binding.usr] == type {
        return .variable(aliases[binding.usr] ?? binding.usr, type)
      }
      if let constant = try staticLetConstant(binding: binding, expected: type) {
        return constant
      }
    }
    if let member = expr.as(MemberAccessExprSyntax.self) {
      let off = member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset
      if member.base == nil || isStaticTypeQualifier(member.base!) {
        let binding = try session.symbol(at: off)
        if let constant = try staticLetConstant(binding: binding, expected: type) {
          return constant
        }
      }
    }
    if type == .uint8, let call = expr.as(FunctionCallExprSyntax.self),
      let ascii = try uint8AsciiConstant(call) {
      return ascii
    }
    return try expression(expr, expected: type)
  }

  private func scalarSwitchPattern(_ expr: ExprSyntax,
    type: VerificationType) throws -> ScalarSwitchPattern {
    if type.isIntegerLike {
      if let infix = expr.as(InfixOperatorExprSyntax.self),
        let op = infix.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
        op == "..<" || op == "..." {
        let lo = try scalarSwitchBound(infix.leftOperand, type: type)
        let hi = try scalarSwitchBound(infix.rightOperand, type: type)
        return op == "..<" ? .halfOpen(lo, hi) : .closed(lo, hi)
      }
      if let prefix = expr.as(PrefixOperatorExprSyntax.self),
        prefix.operator.text == "..<" || prefix.operator.text == "..." {
        let hi = try scalarSwitchBound(prefix.expression, type: type)
        return prefix.operator.text == "..<" ? .partialUpTo(hi) : .partialThrough(hi)
      }
      if let postfix = expr.as(PostfixOperatorExprSyntax.self),
        postfix.operator.text == "..." {
        let lo = try scalarSwitchBound(postfix.expression, type: type)
        return .partialFrom(lo)
      }
    }
    return .equal(try scalarSwitchLiteral(expr, type: type))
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
      if type == .uint8, let call = expr.as(FunctionCallExprSyntax.self),
        let ascii = try uint8AsciiConstant(call) {
        return ascii
      }
      if let ref = expr.as(DeclReferenceExprSyntax.self) {
        let binding = try session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        if let constant = try staticLetConstant(binding: binding, expected: type) {
          return constant
        }
      }
      if let member = expr.as(MemberAccessExprSyntax.self) {
        let off = member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset
        if member.base == nil || isStaticTypeQualifier(member.base!) {
          let binding = try session.symbol(at: off)
          if let constant = try staticLetConstant(binding: binding, expected: type) {
            return constant
          }
        }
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
    // Struct or opaque(equatable) verified pure static property / extern static let / static let constant pattern.
    if let ref = expr.as(DeclReferenceExprSyntax.self) {
      let binding = try session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let prop = try verifiedComputedProperty(binding: binding, receiver: nil, type: type),
        pureFunctions.contains(binding.usr) {
        return prop
      }
      if let constant = try staticLetConstant(binding: binding, expected: type) {
        return constant
      }
    }
    if let member = expr.as(MemberAccessExprSyntax.self) {
      let off = member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset
      if member.base == nil || isStaticTypeQualifier(member.base!) {
        let binding = try session.symbol(at: off)
        if let prop = try verifiedComputedProperty(binding: binding, receiver: nil, type: type),
          pureFunctions.contains(binding.usr) {
          return prop
        }
        if let constant = try staticLetConstant(binding: binding, expected: type) {
          return constant
        }
      }
    }
    throw TranslationError("Scalar switch supports only literal or static constant case patterns without where clauses (and default)")
  }

  private func scalarSwitchEqual(_ lhs: VerificationExpression,
    _ rhs: VerificationExpression) throws -> VerificationExpression {
    if lhs.type == .text {
      try TextProfile(validating: textProfile).require("text.equal")
      return .builtin(.textEqual, [lhs, rhs], .bool)
    }
    return .binary("==", lhs, rhs, .bool)
  }

  private func scalarSwitchPatternCondition(subject: VerificationExpression,
    pattern: ScalarSwitchPattern) throws -> VerificationExpression {
    switch pattern {
    case .equal(let lit):
      return try scalarSwitchEqual(subject, lit)
    case .halfOpen(let lo, let hi):
      return .builtin(.rangeContains, [.builtin(.rangeMake, [lo, hi], .range(subject.type)), subject], .bool)
    case .closed(let lo, let hi):
      return .builtin(.closedRangeContains, [.builtin(.closedRangeMake, [lo, hi], .closedRange(subject.type)), subject], .bool)
    case .partialUpTo(let hi):
      return .binary("<", subject, hi, .bool)
    case .partialThrough(let hi):
      return .binary("<=", subject, hi, .bool)
    case .partialFrom(let lo):
      return .binary("<=", lo, subject, .bool)
    }
  }

  private func scalarSwitchCondition(subject: VerificationExpression,
    patterns: [ScalarSwitchPattern]) throws -> VerificationExpression {
    guard let first = patterns.first else {
      throw TranslationError("Scalar switch case requires at least one pattern")
    }
    var cond = try scalarSwitchPatternCondition(subject: subject, pattern: first)
    for pat in patterns.dropFirst() {
      let next = try scalarSwitchPatternCondition(subject: subject, pattern: pat)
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
        specs.append(ScalarSwitchArmSpec(armIndex: currentIdx, arm: arm, isCatchAll: true, catchAllBinding: nil, patterns: []))
        continue
      }
      guard let label = arm.label.as(SwitchCaseLabelSyntax.self), !label.caseItems.isEmpty else {
        throw TranslationError("Unsupported switch case label")
      }
      var patterns: [ScalarSwitchPattern] = []
      var armIsCatchAll = false
      var catchAllBinding: (usr: String, type: VerificationType)? = nil
      for caseItem in label.caseItems {
        guard caseItem.whereClause == nil else {
          throw TranslationError("Switch case where clauses are unsupported")
        }
        if let vb = caseItem.pattern.as(ValueBindingPatternSyntax.self),
          vb.bindingSpecifier.tokenKind == .keyword(.let),
          let ident = vb.pattern.as(IdentifierPatternSyntax.self),
          label.caseItems.count == 1 {
          let sym = try session.symbol(at: ident.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
          armIsCatchAll = true
          catchAllBinding = (sym.usr, subjectType)
          continue
        }
        let pattern = caseItem.pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? caseItem.pattern
        if pattern.is(WildcardPatternSyntax.self) {
          armIsCatchAll = true
          continue
        }
        guard let exprPat = pattern.as(ExpressionPatternSyntax.self) else {
          throw TranslationError("Scalar switch supports only literal or static constant case patterns without where clauses (and default)")
        }
        if exprPat.expression.is(DiscardAssignmentExprSyntax.self) {
          armIsCatchAll = true
          continue
        }
        patterns.append(try scalarSwitchPattern(exprPat.expression, type: subjectType))
      }
      if armIsCatchAll {
        sawCatchAll = true
        specs.append(ScalarSwitchArmSpec(armIndex: currentIdx, arm: arm, isCatchAll: true, catchAllBinding: catchAllBinding, patterns: []))
      } else {
        specs.append(ScalarSwitchArmSpec(armIndex: currentIdx, arm: arm, isCatchAll: false, catchAllBinding: nil, patterns: patterns))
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
          for pat in spec.patterns {
            if case .equal(.boolean(true)) = pat { sawTrue = true }
            if case .equal(.boolean(false)) = pat { sawFalse = true }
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

  private func scalarSwitch<Body>(_ syntax: SwitchExprSyntax,
    target: SwitchTarget<Body>) throws -> Body? {
    let subjectExpr = try expression(syntax.subject)
    guard isScalarSwitchType(subjectExpr.type) else { return nil }
    if nominals.catalog.hasCustomPatternMatchOperator {
      throw TranslationError("Custom '~=' pattern-matching operators are unsupported in switch statements")
    }
    let specs = try parseScalarSwitchArms(syntax, subjectType: subjectExpr.type)
    let off = syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let letParam: VerificationParameter?
    let subjectRef: VerificationExpression
    let needsSnapshot = specs.contains { $0.catchAllBinding != nil }
    if !needsSnapshot, case .variable = subjectExpr {
      letParam = nil
      subjectRef = subjectExpr
    } else {
      let param = VerificationParameter(id: "#ssw_\(off)", type: subjectExpr.type)
      letParam = param
      subjectRef = .variable(param.id, subjectExpr.type)
    }
    let loweredBodies: [Body] = try specs.map { spec in
      var branch = self
      branch.breakTargetsSwitch = true
      if let (usr, bType) = spec.catchAllBinding, case .variable(let subjectVarID, _) = subjectRef {
        branch.variables[usr] = bType
        branch.aliases[usr] = subjectVarID
      }
      return try target.lowerArm(&branch, spec.armIndex, spec.arm)
    }
    var current = loweredBodies[specs.count - 1]
    if specs.count >= 2 {
      for idx in stride(from: specs.count - 2, through: 0, by: -1) {
        let cond = try scalarSwitchCondition(subject: subjectRef, patterns: specs[idx].patterns)
        current = target.branch(cond, loweredBodies[idx], current)
      }
    }
    if let letParam {
      return target.bindTemp(letParam, subjectExpr, current)
    }
    return current
  }

  private func switchMatch<Body>(_ syntax: SwitchExprSyntax, target: SwitchTarget<Body>,
    translate: (inout ExpressionTranslator, SwitchCaseSyntax) throws -> Body) throws -> VerificationMatch<Body> {
    let subject = try expression(syntax.subject)
    let constructors = try switchConstructors(for: subject.type)
    var covered = Set<String>()
    var cases: [VerificationMatchCase<Body>] = []
    var sawDefault = false
    var nestedArms: [String: NestedOuterSwitchArm<Body>] = [:]
    var nestedOrder: [String] = []
    for item in syntax.cases {
      guard let arm = item.as(SwitchCaseSyntax.self), arm.attribute == nil, !sawDefault else {
        throw TranslationError("Conditional/attributed switch cases and cases after default are unsupported")
      }
      var branch = self
      branch.breakTargetsSwitch = true
      if arm.label.is(SwitchDefaultLabelSyntax.self) {
        sawDefault = true
        let body = try translate(&branch, arm)
        for outerID in nestedOrder {
          guard var entry = nestedArms[outerID] else { continue }
          for innerCtor in entry.innerCtors where !entry.coveredInner.contains(innerCtor.id) {
            entry.innerCases.append(VerificationMatchCase(constructorID: innerCtor.id,
              bindings: innerCtor.fields.map { _ in nil }, body: body))
            entry.coveredInner.insert(innerCtor.id)
          }
          let innerMatch = VerificationMatch(input: .variable(entry.temp.id, entry.temp.type), cases: entry.innerCases)
          cases.append(VerificationMatchCase(constructorID: outerID, bindings: [entry.temp],
            body: wrapSwitchMatch(innerMatch, target: target)))
          covered.insert(outerID)
        }
        nestedArms.removeAll()
        nestedOrder.removeAll()
        for constructor in constructors where !covered.contains(constructor.id) {
          cases.append(VerificationMatchCase(constructorID: constructor.id,
            bindings: constructor.fields.map { _ in nil }, body: body))
          covered.insert(constructor.id)
        }
        continue
      }
      if let label = arm.label.as(SwitchCaseLabelSyntax.self), label.caseItems.count > 1 {
        var parsedItems: [(constructor: VerificationConstructor, payloads: [ExprSyntax])] = []
        for item in label.caseItems {
          guard item.whereClause == nil else {
            throw TranslationError("Switch case where clauses are unsupported")
          }
          parsedItems.append(try switchPatternItem(item, type: subject.type, constructors: constructors))
        }
        if parsedItems.allSatisfy({ $0.payloads.allSatisfy(isWildcardPayload) }) {
          let armBody = try translate(&branch, arm)
          for pattern in parsedItems {
            guard nestedArms[pattern.constructor.id] == nil, covered.insert(pattern.constructor.id).inserted else {
              throw TranslationError("Repeated enum cases are unsupported")
            }
            cases.append(VerificationMatchCase(constructorID: pattern.constructor.id,
              bindings: pattern.constructor.fields.map { _ in nil }, body: armBody))
          }
          continue
        }
        var canonicalByName: [String: (id: String, type: VerificationType)] = [:]
        var itemBindingsList: [[VerificationParameter?]] = []
        for (idx, pattern) in parsedItems.enumerated() {
          guard nestedArms[pattern.constructor.id] == nil, covered.insert(pattern.constructor.id).inserted else {
            throw TranslationError("Repeated enum cases are unsupported")
          }
          let namedBindings = try branch.switchNamedBindings(pattern.payloads, fields: pattern.constructor.fields)
          if idx == 0 {
            for entry in namedBindings.compactMap({ $0 }) {
              canonicalByName[entry.name] = (entry.param.id, entry.fieldType)
            }
            itemBindingsList.append(namedBindings.map { $0?.param })
          } else {
            var seenNames: Set<String> = []
            var remapped: [VerificationParameter?] = []
            for entry in namedBindings {
              guard let entry else {
                remapped.append(nil)
                continue
              }
              guard let canonical = canonicalByName[entry.name], canonical.type == entry.fieldType else {
                throw TranslationError("Multi-case switch arm bindings must match in name and type across all patterns")
              }
              seenNames.insert(entry.name)
              branch.aliases[entry.param.id] = canonical.id
              remapped.append(VerificationParameter(id: canonical.id, type: entry.param.type))
            }
            guard seenNames == Set(canonicalByName.keys) else {
              throw TranslationError("Multi-case switch arm bindings must match in name and type across all patterns")
            }
            itemBindingsList.append(remapped)
          }
        }
        let armBody = try translate(&branch, arm)
        for (pattern, bindings) in zip(parsedItems, itemBindingsList) {
          cases.append(VerificationMatchCase(constructorID: pattern.constructor.id,
            bindings: bindings, body: armBody))
        }
        continue
      }
      let pattern = try switchPattern(arm, type: subject.type, constructors: constructors)
      if pattern.payloads.count == 1, pattern.constructor.fields.count == 1,
        !pattern.payloads[0].is(DiscardAssignmentExprSyntax.self),
        !pattern.payloads[0].is(PatternExprSyntax.self),
        let innerCtors = try? switchConstructors(for: pattern.constructor.fields[0].type),
        let innerPat = try? switchPatternExpr(pattern.payloads[0], type: pattern.constructor.fields[0].type, constructors: innerCtors) {
        guard !covered.contains(pattern.constructor.id) else {
          throw TranslationError("Repeated enum cases are unsupported")
        }
        var entry: NestedOuterSwitchArm<Body>
        if let existing = nestedArms[pattern.constructor.id] {
          entry = existing
        } else {
          let field = pattern.constructor.fields[0]
          let temp = VerificationParameter(id: "#nested_\(arm.positionAfterSkippingLeadingTrivia.utf8Offset)", type: field.type)
          entry = NestedOuterSwitchArm(temp: temp, innerCtors: innerCtors, coveredInner: [], innerCases: [])
          nestedOrder.append(pattern.constructor.id)
        }
        guard entry.coveredInner.insert(innerPat.constructor.id).inserted else {
          throw TranslationError("Repeated enum cases are unsupported")
        }
        let innerBindings = try branch.switchBindings(innerPat.payloads, fields: innerPat.constructor.fields)
        entry.innerCases.append(VerificationMatchCase(constructorID: innerPat.constructor.id,
          bindings: innerBindings, body: try translate(&branch, arm)))
        nestedArms[pattern.constructor.id] = entry
        continue
      }
      guard nestedArms[pattern.constructor.id] == nil, covered.insert(pattern.constructor.id).inserted else {
        throw TranslationError("Repeated enum cases are unsupported")
      }
      let bindings = try branch.switchBindings(pattern.payloads, fields: pattern.constructor.fields)
      cases.append(VerificationMatchCase(constructorID: pattern.constructor.id, bindings: bindings,
        body: try translate(&branch, arm)))
    }
    for outerID in nestedOrder {
      guard let entry = nestedArms[outerID] else { continue }
      guard entry.coveredInner == Set(entry.innerCtors.map(\.id)) else {
        throw TranslationError("Enum switch must cover every case or provide a default")
      }
      let innerMatch = VerificationMatch(input: .variable(entry.temp.id, entry.temp.type), cases: entry.innerCases)
      cases.append(VerificationMatchCase(constructorID: outerID, bindings: [entry.temp],
        body: wrapSwitchMatch(innerMatch, target: target)))
      covered.insert(outerID)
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
    try switchNamedBindings(payloads, fields: fields).map { $0?.param }
  }

  private mutating func switchNamedBindings(_ payloads: [ExprSyntax],
    fields: [VerificationParameter]) throws -> [(name: String, fieldType: VerificationType, param: VerificationParameter)?] {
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
      let param = VerificationParameter(id: binding.usr, type: refinements[binding.usr] ?? field.type)
      return (identifier.identifier.text, field.type, param)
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
