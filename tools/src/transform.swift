struct DafnyLowering {
  var context = DafnyContext(options: DafnyOptions())
  var directReturns = false
  var wrappingOk = false
  var catchStack: [(label: String, errorVar: String)] = []
  private(set) var lines: [String] = []
  var indentation = 1
  var localTypes: [String: VerificationType] = [:]
  var uninitializedLocals: Set<String> = []

  mutating func write(_ line: String) {
    lines.append(String(repeating: "  ", count: indentation) + line)
  }

  mutating func emitThrow(_ loweredError: String) {
    if let active = catchStack.last {
      write("\(active.errorVar) := Some(\(loweredError));")
      write("break \(active.label);")
    } else if directReturns {
      write("return Err(\(loweredError));")
    } else {
      write("\(context.result) := Err(\(loweredError));")
      write("return;")
    }
  }

  mutating func temporary() -> String {
    context.fresh()
  }

  mutating func statements(_ body: [VerificationStatement]) throws {
    for statement in body {
      switch statement {
      case .declare(let id, let type):
        localTypes[id] = type
        uninitializedLocals.insert(id)
        write("var \(context.variable(id)): \(context.type(type));")
      case .bind(let id, let type, let value):
        let lowered = try expression(value)
        localTypes[id] = type
        uninitializedLocals.remove(id)
        write("var \(context.variable(id)): \(context.type(type)) := \(lowered);")
      case .refinedBind(let id, let type, let value):
        let lowered = try expression(value)
        localTypes[id] = type
        uninitializedLocals.remove(id)
        write("var \(context.variable(id)): \(context.type(type)) := \(lowered);")
      case .assign(let id, let value):
        let lowered = try expression(value)
        uninitializedLocals.remove(id)
        write("\(context.variable(id)) := \(lowered);")
      case .pathUpdate(let id, let steps, let value):
        try emitPathUpdate(rootID: id, steps: steps, rhsExpr: value)
      case .mutatingCall(let targetID, let path, let calleeID, let arguments, let bindResult):
        var loweredArgs: [String] = []
        let (targetValue, loweredSteps) = try evaluatePathForRead(rootID: targetID, steps: path)
        for arg in arguments { loweredArgs.append(try expression(arg)) }
        let newSelf = temporary()
        let selfType = path.last.map { step -> VerificationType in
          switch step { case .field(_, let t), .index(_, let t): t }
        } ?? localTypes[targetID]!
        let callArgs = ([targetValue] + loweredArgs).joined(separator: ", ")
        if let bindResult {
          localTypes[bindResult.id] = bindResult.type
          write("var \(newSelf): \(context.type(selfType)), \(context.variable(bindResult.id)): \(context.type(bindResult.type)) := \(context.callable(calleeID))(\(callArgs));")
        } else {
          write("var \(newSelf): \(context.type(selfType)) := \(context.callable(calleeID))(\(callArgs));")
        }
        applyPathWrite(rootID: targetID, loweredSteps: loweredSteps, newValue: newSelf)
      case .update(let id, let index, let value):
        let position = try expression(index)
        let replacement = try expression(value)
        let sequence = context.variable(id)
        write("assert 0 <= \(position) < |\(sequence)|;")
        write("\(sequence) := \(sequence)[\(position) := \(replacement)];")
      case .insert(let id, let value, let index):
        let inserted = try expression(value)
        let position = try expression(index)
        let sequence = context.variable(id)
        write("assert 0 <= \(position) <= |\(sequence)|;")
        if context.checked { write("assert |\(sequence)| < \(swiftIntMaximum);") }
        write("\(sequence) := \(sequence)[..\(position)] + [\(inserted)] + \(sequence)[\(position)..];")
      case .remove(let id, let index):
        let position = try expression(index)
        let sequence = context.variable(id)
        write("assert 0 <= \(position) < |\(sequence)|;")
        write("\(sequence) := \(sequence)[..\(position)] + \(sequence)[\(position) + 1..];")
      case .branch(let condition, let yes, let no):
        let lowered = try expression(condition)
        let savedTypes = localTypes
        let savedUninit = uninitializedLocals
        write("if \(lowered) {")
        indentation += 1
        try statements(yes)
        indentation -= 1
        let thenUninit = uninitializedLocals
        localTypes = savedTypes
        uninitializedLocals = savedUninit
        write("} else {")
        indentation += 1
        try statements(no)
        indentation -= 1
        let elseUninit = uninitializedLocals
        localTypes = savedTypes
        uninitializedLocals = thenUninit.union(elseUninit)
        write("}")
      case .matched(let match):
        let lowered = try expression(match.input)
        let savedTypes = localTypes
        let savedUninit = uninitializedLocals
        var mergedUninit: Set<String> = []
        write("match \(lowered) {")
        indentation += 1
        for arm in match.cases {
          let values = arm.bindings.map { _ in temporary() }
          write("case \(context.constructor(arm.constructorID))(\(values.joined(separator: ", "))) => {")
          indentation += 1
          for (binding, value) in zip(arm.bindings, values) {
            if let binding {
              localTypes[binding.id] = binding.type
              write("var \(context.variable(binding.id)): \(context.type(binding.type)) := \(value);")
            }
          }
          try statements(arm.body)
          indentation -= 1
          mergedUninit.formUnion(uninitializedLocals)
          localTypes = savedTypes
          uninitializedLocals = savedUninit
          write("}")
        }
        indentation -= 1
        uninitializedLocals = match.cases.isEmpty ? savedUninit : mergedUninit
        write("}")
      case .optionalMatch(let match):
        try optionalMatch(match) { lowering, body in try lowering.statements(body) }
      case .returned(let value):
        if wrappingOk {
          let payload = try value.map { try expression($0) } ?? "()"
          if directReturns { write("return Ok(\(payload));") }
          else { write("\(context.result) := Ok(\(payload));"); write("return;") }
        } else if let value {
          let lowered = try expression(value)
          if directReturns { write("return \(lowered);") }
          else { write("\(context.result) := \(lowered);"); write("return;") }
        } else {
          write("return;")
        }
      case .thrown(let value):
        let lowered = try expression(value)
        emitThrow(lowered)
      case .discard(let value):
        _ = try expression(value)
      case .doCatch(let body, let errorParam, let catchBody):
        let errVar = temporary()
        let label = context.fresh("do_block")
        write("var \(errVar): Option<\(context.type(errorParam.type))> := None;")
        write("label \(label): {")
        indentation += 1
        catchStack.append((label: label, errorVar: errVar))
        let savedTypes = localTypes
        let savedUninit = uninitializedLocals
        try statements(body)
        catchStack.removeLast()
        localTypes = savedTypes
        uninitializedLocals = savedUninit
        indentation -= 1
        write("}")
        write("if \(errVar).Some? {")
        indentation += 1
        context.names.allocate(.declaration(errorParam.id), preferred: context.options.names[errorParam.id] ?? "error")
        localTypes[errorParam.id] = errorParam.type
        write("var \(context.variable(errorParam.id)): \(context.type(errorParam.type)) := \(errVar).value;")
        try statements(catchBody)
        localTypes = savedTypes
        uninitializedLocals = savedUninit
        indentation -= 1
        write("}")
      case .labeledBlock(let label, let body):
        let savedTypes = localTypes
        let savedUninit = uninitializedLocals
        write("label \(label): {")
        indentation += 1
        try statements(body)
        indentation -= 1
        write("}")
        localTypes = savedTypes
        uninitializedLocals = savedUninit
      case .breakLabel(let label):
        write("break \(label);")
      case .append(let id, let value):
        let lowered = try expression(value)
        let sequence = context.variable(id)
        if context.checked { write("assert |\(sequence)| < \(swiftIntMaximum);") }
        write("\(sequence) := \(sequence) + [\(lowered)];")
      case .setInsert(let id, let value):
        let lowered = try expression(value)
        let norm = value.type == .data ? "MakeSwiftData((\(lowered)).bytes, 0)" : lowered
        write("\(context.variable(id)) := \(context.variable(id)) + {\(norm)};")
      case .setRemove(let id, let value):
        let lowered = try expression(value)
        let norm = value.type == .data ? "MakeSwiftData((\(lowered)).bytes, 0)" : lowered
        write("\(context.variable(id)) := \(context.variable(id)) - {\(norm)};")
      case .dictionaryUpdate(let id, let key, let value):
        let loweredKey = try expression(key)
        let normKey = key.type == .data ? "MakeSwiftData((\(loweredKey)).bytes, 0)" : loweredKey
        let loweredValue = try expression(value)
        write("\(context.variable(id)) := \(context.variable(id))[\(normKey) := \(loweredValue)];")
      case .dictionaryRemove(let id, let key):
        let loweredKey = try expression(key)
        let normKey = key.type == .data ? "MakeSwiftData((\(loweredKey)).bytes, 0)" : loweredKey
        write("\(context.variable(id)) := \(context.variable(id)) - {\(normKey)};")
      case .asserted(let value): write("assert \(try context.expression(value));")
      case .runtimeAssert(let value):
        let lowered = try expression(value)
        write("assert \(lowered);")
      case .assumed(let value): write("assume {:axiom} \(try context.expression(value));")
      case .ghostBind(let id, let type, let value):
        localTypes[id] = type
        write("ghost var \(context.variable(id)): \(context.type(type)) := \(try context.expression(value));")
      case .ghostAssign(let id, let value):
        write("\(context.variable(id)) := \(try context.expression(value));")
      case .broken: write("break;")
      case .continued: write("continue;")
      case .loop(let condition, let invariants, let decreases, let body):
        try loop(condition, invariants: invariants, decreases: decreases, body: body)
      case .forRange(let id, let lower, let upper, let inclusive, let invariants, let body):
        try forRange(id, lower: lower, upper: upper, inclusive: inclusive, invariants: invariants, body: body)
      case .forSequence(let id, let indexID, let type, let sequence, let invariants, let body):
        try forSequence(id, indexID: indexID, type: type, sequence: sequence, invariants: invariants, body: body)
      }
    }
  }

  mutating func expression(_ value: VerificationExpression) throws -> String {
    switch value {
    case .variable(let id, _):
      return context.variable(id)
    case .integer(let digits):
      return try checkedInteger(dafnyInteger(digits))
    case .typedInteger(let digits, let type):
      return try checkedInteger(dafnyInteger(digits), type: type)
    case .text: return try context.expression(value, execution: true)
    case .boolean(let value):
      return value ? "true" : "false"
    case .unary(let operation, let operand, let type):
      // A signed literal is one Swift constant: Int.min does not evaluate an
      // out-of-range positive Int before applying unary minus.
      if operation == "-", case .integer(let digits) = operand {
        return try checkedInteger("(-\(dafnyInteger(digits)))", type: type)
      }
      if operation == "-", case .typedInteger(let digits, _) = operand {
        return try checkedInteger("(-\(dafnyInteger(digits)))", type: type)
      }
      let lowered = try expression(operand)
      if operation == "-" { return checkedInteger("(-\(lowered))", type: type) }
      guard operation == "!" else {
        throw TranslationError("unsupported unary operator '\(operation)'")
      }
      return "(!\(lowered))"
    case .binary(let operation, let lhs, let rhs, let type):
      let left = try expression(lhs)
      if operation == "&&" || operation == "||" {
        return try shortCircuit(operation, left, rhs)
      }
      let right = try expression(rhs)
      if operation == "/" || operation == "%" {
        write("assert \(right) != 0;")
        if let bounds = type.fixedBounds, bounds.isSigned {
          write("assert !(\(left) == \(bounds.min) && \(right) == -1);")
        } else if context.checked && type == .int {
          write("assert !(\(left) == \(swiftIntMinimum) && \(right) == -1);")
        }
        return checkedInteger("\(operation == "/" ? "JSTruncDiv" : "JSRem")(\(left), \(right))", type: type)
      }
      if ["&", "|", "^", "<<", ">>"].contains(operation) && type.isIntegerLike {
        if operation == "<<" || operation == ">>" {
          let limit: Int
          switch type {
          case .uint8: limit = 8
          case .fixedInt(.uint16): limit = 16
          case .fixedInt(.uint32), .fixedInt(.int32): limit = 32
          case .fixedInt(.uint64), .fixedInt(.uint): limit = 64
          case .int, .fixedInt(.int64): limit = 63
          default: limit = 63
          }
          if type == .int || type == .fixedInt(.int64) || type == .fixedInt(.int32) {
            write("assert 0 <= \(left) <= \(swiftIntMaximum);")
          }
          write("assert 0 <= \(right) < \(limit);")
        } else if type == .int || type == .fixedInt(.int64) || type == .fixedInt(.int32) {
          write("assert 0 <= \(left) <= \(swiftIntMaximum);")
          write("assert 0 <= \(right) <= \(swiftIntMaximum);")
        }
        let call = try bitwiseHelperCall(operation: operation, left: left, right: right, type: type)
        return checkedInteger(call, type: type)
      }
      let term = "(\(left) \(try dafnyOperator(operation)) \(right))"
      if ["+", "-", "*"].contains(operation) && type.isIntegerLike { return checkedInteger(term, type: type) }
      return term
    case .call(let id, let arguments, let resultType):
      var lowered: [String] = []
      for argument in arguments { lowered.append(try expression(argument)) }
      if resultType == .void {
        write("\(context.callable(id))(\(lowered.joined(separator: ", ")));")
        return "()"
      }
      let result = temporary()
      write("var \(result): \(context.type(resultType)) := \(context.callable(id))(\(lowered.joined(separator: ", ")));")
      return result
    case .count(let sequence):
      let lowered = try expression(sequence)
      return checkedInteger("|\(lowered)|")
    case .index(let sequence, let index, let type):
      let base = try expression(sequence)
      let position = try expression(index)
      write("assert 0 <= \(position) < |\(base)|;")
      let result = temporary()
      write("var \(result): \(context.type(type)) := \(base)[\(position)];")
      return result
    case .array(let values, let type):
      var lowered: [String] = []
      for value in values { lowered.append(try expression(value)) }
      let result = temporary()
      write("var \(result): \(context.type(type)) := [\(lowered.joined(separator: ", "))];")
      return result
    case .conditional(let condition, let yes, let no, let type):
      let test = try expression(condition)
      let result = temporary()
      write("var \(result): \(context.type(type));")
      write("if \(test) {")
      indentation += 1
      write("\(result) := \(try expression(yes));")
      indentation -= 1
      write("} else {")
      indentation += 1
      write("\(result) := \(try expression(no));")
      indentation -= 1
      write("}")
      return result
    case .letIn(let param, let value, let body):
      let lowered = try expression(value)
      let bound = temporary()
      let previous = context.substitutions[param.id]
      let previousLocalType = localTypes[param.id]
      localTypes[param.id] = param.type
      context.substitutions[param.id] = bound
      write("var \(bound): \(context.type(param.type)) := \(lowered);")
      let result = try expression(body)
      context.substitutions[param.id] = previous
      localTypes[param.id] = previousLocalType
      return result
    case .optionalMatch(let match):
      let result = temporary()
      write("var \(result): \(context.type(match.present.type));")
      try optionalMatch(match) { lowering, body in
        let value = try lowering.expression(body)
        lowering.write("\(result) := \(value);")
      }
      return result
    case .slice(let sequence, let lower, let upper, let type):
      let base = try expression(sequence)
      let lo = try lower.map { try expression($0) }
      let hi = try upper.map { try expression($0) }
      if let lo, let hi {
        write("assert 0 <= \(lo) && \(lo) <= \(hi) && \(hi) <= |\(base)|;")
      } else if let lo {
        write("assert 0 <= \(lo) && \(lo) <= |\(base)|;")
      } else if let hi {
        write("assert 0 <= \(hi) && \(hi) <= |\(base)|;")
      }
      let result = temporary()
      write("var \(result): \(context.type(type)) := \(base)[\(lo ?? "")..\(hi ?? "")];")
      return result
    case .quantified:
      return try context.expression(value, execution: true)
    case .matched(let match, let resultType):
      if !needsMatchedStatementLowering(value) {
        return try context.expression(value, execution: true)
      }
      let result: String? = resultType == .void ? nil : temporary()
      if let result {
        write("var \(result): \(context.type(resultType));")
      }
      let lowered = try expression(match.input)
      let savedTypes = localTypes
      let savedUninit = uninitializedLocals
      write("match \(lowered) {")
      indentation += 1
      for arm in match.cases {
        let values = arm.bindings.map { _ in temporary() }
        write("case \(context.constructor(arm.constructorID))(\(values.joined(separator: ", "))) => {")
        indentation += 1
        for (binding, val) in zip(arm.bindings, values) {
          if let binding {
            context.names.allocate(.declaration(binding.id), preferred: context.options.names[binding.id] ?? "tmp")
            localTypes[binding.id] = binding.type
            write("var \(context.variable(binding.id)): \(context.type(binding.type)) := \(val);")
          }
        }
        let armVal = try expression(arm.body)
        if let result { write("\(result) := \(armVal);") }
        indentation -= 1
        localTypes = savedTypes
        uninitializedLocals = savedUninit
        write("}")
      }
      indentation -= 1
      write("}")
      return result ?? "()"
    case .construct(let id, let values, let type, let fieldOrder):
      var arguments: [String] = []
      for value in values { arguments.append(try expression(value)) }
      let ordered = fieldOrder.map { order in order.map { arguments[$0] } } ?? arguments
      let result = temporary()
      write("var \(result): \(context.type(type)) := \(context.constructor(id))(\(ordered.joined(separator: ", ")));")
      return result
    case .project(let base, let id, let type):
      let lowered = try expression(base)
      let result = temporary()
      if id.hasPrefix("tuple#") {
        write("var \(result): \(context.type(type)) := (\(lowered)).\(id.dropFirst("tuple#".count));")
      } else {
        write("var \(result): \(context.type(type)) := (\(lowered)).\(context.variable(id));")
      }
      return result
    case .collectionClosure(let op, let sequence, let parameter, let body, let type):
      let seqVar = try expression(sequence)
      let seqPlaceholder = VerificationExpression.variable("#seq-eval", sequence.type)
      var checkScope = context
      let checkElem = checkScope.fresh("cx")
      checkScope.substitutions[parameter.id] = checkElem
      if let safety = try closureBodySafetyPredicate(body, in: checkScope) {
        let idx = checkScope.fresh("ci")
        write("assert forall \(idx): int {:nowarn} :: 0 <= \(idx) < |\(seqVar)| ==> (var \(checkElem) := (\(seqVar))[\(idx)]; \(safety));")
      }
      var scoped = context
      scoped.substitutions["#seq-eval"] = seqVar
      let term = try scoped.expression(.collectionClosure(op, sequence: seqPlaceholder, parameter: parameter, body: body, type: type))
      let result = temporary()
      write("var \(result): \(context.type(type)) := \(term);")
      return result
    case .zipMap(let lhs, let rhs, let leftParam, let rightParam, let body, let type):
      let aVar = try expression(lhs)
      let bVar = try expression(rhs)
      var checkScope = context
      let cx = checkScope.fresh("cx")
      let cy = checkScope.fresh("cy")
      checkScope.substitutions[leftParam.id] = cx
      checkScope.substitutions[rightParam.id] = cy
      if let safety = try closureBodySafetyPredicate(body, in: checkScope) {
        let idx = checkScope.fresh("ci")
        let nExpr = "(if |\(aVar)| <= |\(bVar)| then |\(aVar)| else |\(bVar)|)"
        write("assert forall \(idx): int {:nowarn} :: 0 <= \(idx) < \(nExpr) ==> (var \(cx) := (\(aVar))[\(idx)]; var \(cy) := (\(bVar))[\(idx)]; \(safety));")
      }
      let aPlaceholder = VerificationExpression.variable("#zip-a", lhs.type)
      let bPlaceholder = VerificationExpression.variable("#zip-b", rhs.type)
      var scoped = context
      scoped.substitutions["#zip-a"] = aVar
      scoped.substitutions["#zip-b"] = bVar
      let term = try scoped.expression(.zipMap(lhs: aPlaceholder, rhs: bPlaceholder,
        leftParam: leftParam, rightParam: rightParam, body: body, type: type))
      let result = temporary()
      write("var \(result): \(context.type(type)) := \(term);")
      return result
    case .dictionaryMerge(let lhs, let rhs, let leftParam, let rightParam, let body, let type):
      let aVar = try expression(lhs)
      let bVar = try expression(rhs)
      if context.checked { write("assert |(\(aVar)).Keys + (\(bVar)).Keys| <= \(swiftIntMaximum);") }
      var checkScope = context
      let cx = checkScope.fresh("cx")
      let cy = checkScope.fresh("cy")
      checkScope.substitutions[leftParam.id] = cx
      checkScope.substitutions[rightParam.id] = cy
      if let safety = try closureBodySafetyPredicate(body, in: checkScope) {
        let k = checkScope.fresh("ck")
        write("assert forall \(k) {:nowarn} :: \(k) in \(aVar) && \(k) in \(bVar) ==> (var \(cx) := (\(aVar))[\(k)]; var \(cy) := (\(bVar))[\(k)]; \(safety));")
      }
      let aPlaceholder = VerificationExpression.variable("#merge-a", lhs.type)
      let bPlaceholder = VerificationExpression.variable("#merge-b", rhs.type)
      var scoped = context
      scoped.substitutions["#merge-a"] = aVar
      scoped.substitutions["#merge-b"] = bVar
      let term = try scoped.expression(.dictionaryMerge(lhs: aPlaceholder, rhs: bPlaceholder,
        leftParam: leftParam, rightParam: rightParam, body: body, type: type))
      let result = temporary()
      write("var \(result): \(context.type(type)) := \(term);")
      return result
    case .builtin(let operation, let values, let type):
      var arguments: [String] = []
      for value in values { arguments.append(try expression(value)) }
      if operation == .intRandomInRange, arguments.count == 1 {
        let r = arguments[0]
        write("assert (\(r)).lowerBound < (\(r)).upperBound;")
        let result = temporary()
        write("var \(result): \(context.type(type)) :| (\(r)).lowerBound <= \(result) < (\(r)).upperBound;")
        return result
      }
      if operation == .intRandomInClosedRange, arguments.count == 1 {
        let r = arguments[0]
        write("assert (\(r)).lowerBound <= (\(r)).upperBound;")
        let result = temporary()
        write("var \(result): \(context.type(type)) :| (\(r)).lowerBound <= \(result) <= (\(r)).upperBound;")
        return result
      }
      switch operation {
      case .textAppendChar where arguments.count == 2:
        write("assert |\(arguments[0])| < \(swiftIntMaximum);")
      case .arrayConcat where context.checked && arguments.count == 2:
        write("assert |\(arguments[0])| + |\(arguments[1])| <= \(swiftIntMaximum);")
      case .arrayRepeating where arguments.count == 2:
        write("assert \(arguments[1]) >= 0;")
        if context.checked { write("assert \(arguments[1]) <= \(swiftIntMaximum);") }
      case .arrayInsertAt where arguments.count == 3:
        write("assert 0 <= \(arguments[2]) <= |\(arguments[0])|;")
        if context.checked { write("assert |\(arguments[0])| < \(swiftIntMaximum);") }
      case .arrayRemoveAt where arguments.count == 2:
        write("assert 0 <= \(arguments[1]) < |\(arguments[0])|;")
      case .setUnion where context.checked && arguments.count == 2:
        write("assert |\(arguments[0]) + \(arguments[1])| <= \(swiftIntMaximum);")
      case .dictionaryUpdateKey where context.checked && arguments.count == 3:
        write("assert |\(arguments[0])[\(arguments[1]) := \(arguments[2])]| <= \(swiftIntMaximum);")
      case .arrayDropFirst, .arrayPrefix, .arraySuffix, .textDropFirst, .textPrefix:
        if arguments.count == 2 { write("assert \(arguments[1]) >= 0;") }
      case .rangeMake, .closedRangeMake:
        if arguments.count == 2 { write("assert \(arguments[0]) <= \(arguments[1]);") }
      case .fixedConvert where arguments.count == 1:
        if let bounds = type.fixedBounds {
          write("assert \(bounds.min) <= \(arguments[0]) <= \(bounds.max);")
        } else if type == .int && context.checked {
          write("assert \(swiftIntMinimum) <= \(arguments[0]) <= \(swiftIntMaximum);")
        }
      case .fixedAdvanced where arguments.count == 2:
        if let bounds = type.fixedBounds {
          write("assert \(bounds.min) <= (\(arguments[0]) as int) + (\(arguments[1]) as int) <= \(bounds.max);")
        } else if type == .int && context.checked {
          write("assert \(swiftIntMinimum) <= (\(arguments[0]) as int) + (\(arguments[1]) as int) <= \(swiftIntMaximum);")
        }
      case .dataZeroFilled where arguments.count == 1:
        write("assert \(arguments[0]) >= 0;")
        if context.checked { write("assert \(arguments[0]) <= \(swiftIntMaximum);") }
      case .dataIndex where arguments.count == 2:
        write("assert (\(arguments[0])).startIndex <= \(arguments[1]) < (\(arguments[0])).startIndex + |(\(arguments[0])).bytes|;")
      case .dataSlice where arguments.count == 3:
        write("assert (\(arguments[0])).startIndex <= \(arguments[1]) && \(arguments[1]) <= \(arguments[2]) && \(arguments[2]) <= (\(arguments[0])).startIndex + |(\(arguments[0])).bytes|;")
      case .dataSliceTo, .dataSliceFrom:
        if arguments.count == 2 {
          write("assert (\(arguments[0])).startIndex <= \(arguments[1]) && \(arguments[1]) <= (\(arguments[0])).startIndex + |(\(arguments[0])).bytes|;")
        }
      case .dataConcat where context.checked && arguments.count == 2:
        write("assert |(\(arguments[0])).bytes| + |(\(arguments[1])).bytes| <= \(swiftIntMaximum);")
        write("assert (\(arguments[0])).startIndex + |(\(arguments[0])).bytes| + |(\(arguments[1])).bytes| <= \(swiftIntMaximum);")
      case .dataConcatSeq where context.checked && arguments.count == 2:
        write("assert |(\(arguments[0])).bytes| + |\(arguments[1])| <= \(swiftIntMaximum);")
        write("assert (\(arguments[0])).startIndex + |(\(arguments[0])).bytes| + |\(arguments[1])| <= \(swiftIntMaximum);")
      case .dataAppendByte where context.checked && arguments.count == 2:
        write("assert |(\(arguments[0])).bytes| < \(swiftIntMaximum);")
        write("assert (\(arguments[0])).startIndex + |(\(arguments[0])).bytes| + 1 <= \(swiftIntMaximum);")
      case .dataAppendData where context.checked && arguments.count == 2:
        write("assert |(\(arguments[0])).bytes| + |(\(arguments[1])).bytes| <= \(swiftIntMaximum);")
        write("assert (\(arguments[0])).startIndex + |(\(arguments[0])).bytes| + |(\(arguments[1])).bytes| <= \(swiftIntMaximum);")
      case .dataRemoveFirst, .dataFirstByte:
        if arguments.count == 1 { write("assert |(\(arguments[0])).bytes| > 0;") }
      case .dataRemoveFirstN where arguments.count == 2:
        write("assert 0 <= \(arguments[1]) <= |(\(arguments[0])).bytes|;")
      case .dataPrefix, .dataDropFirst:
        if arguments.count == 2 { write("assert \(arguments[1]) >= 0;") }
      case .textConcat where arguments.count == 2:
        write("assert |\(arguments[0])| + |\(arguments[1])| <= \(swiftIntMaximum);")
      case .textParseIntRadix where arguments.count == 2:
        write("assert 2 <= \(arguments[1]) <= 36;")
      case .textIndexOffset where arguments.count == 3:
        write("assert (\(arguments[1])).source == \(arguments[0]);")
        write("assert 0 <= (\(arguments[1])).offset + \(arguments[2]) <= |\(arguments[0])|;")
      case .textSlicePrefix, .textSliceSuffix:
        if arguments.count == 2 {
          write("assert (\(arguments[1])).source == \(arguments[0]);")
          write("assert 0 <= (\(arguments[1])).offset <= |\(arguments[0])|;")
        }
      case .textSliceRange where arguments.count == 3:
        write("assert (\(arguments[1])).source == \(arguments[0]) && (\(arguments[2])).source == \(arguments[0]);")
        write("assert 0 <= (\(arguments[1])).offset <= (\(arguments[2])).offset <= |\(arguments[0])|;")
      case .textCharAtIndex where arguments.count == 2:
        write("assert (\(arguments[1])).source == \(arguments[0]);")
        write("assert 0 <= (\(arguments[1])).offset < |\(arguments[0])|;")
      default:
        break
      }
      let result = temporary()
      let term = try context.builtin(operation, arguments: arguments, argumentTypes: values.map(\.type), type: type,
        execution: true, evaluatedArgs: true)
      write("var \(result): \(context.type(type)) := \(term);")
      return result
    case .tryPropagate(let inner, let successType, let targetErrorType):
      let res = try expression(inner)
      write("if (\(res)).Err? {")
      indentation += 1
      if targetErrorType == .anyError, case .result(_, let srcErr) = inner.type, srcErr != .anyError {
        emitThrow("AnyError")
      } else {
        emitThrow("(\(res)).error")
      }
      indentation -= 1
      write("}")
      if successType == .void { return "()" }
      let unwrapped = temporary()
      write("var \(unwrapped): \(context.type(successType)) := (\(res)).value;")
      return unwrapped
    case .tryOptional(let inner, let resultType, let flatten):
      let res = try expression(inner)
      let out = temporary()
      let okValue = flatten ? "(\(res)).value" : "Some((\(res)).value)"
      write("var \(out): \(context.type(resultType)) := if (\(res)).Ok? then \(okValue) else None;")
      return out
    }
  }

  // Expression and statement forms share evaluation, payload binding, and scope.
  private mutating func optionalMatch<Body>(_ match: VerificationOptionalMatch<Body>,
    emit: (inout DafnyLowering, Body) throws -> Void) throws {
    let input = try expression(match.input)
    let stored = temporary()
    write("var \(stored): \(context.type(match.input.type)) := \(input);")
    let savedTypes = localTypes
    defer { localTypes = savedTypes }
    write("if \(stored).Some? {")
    indentation += 1
    if let binding = match.binding {
      context.names.allocate(.declaration(binding.id), preferred: context.options.names[binding.id] ?? "tmp")
      localTypes[binding.id] = binding.type
      write("var \(context.variable(binding.id)): \(context.type(binding.type)) := \(stored).value;")
    }
    try emit(&self, match.present)
    indentation -= 1
    write("} else {")
    indentation += 1
    localTypes = savedTypes
    try emit(&self, match.absent)
    indentation -= 1
    write("}")
  }

  mutating func checkedInteger(_ term: String, type: VerificationType = .int) -> String {
    let result = temporary()
    write("var \(result): int := \(term);")
    if let bounds = type.fixedBounds {
      write("assert \(bounds.min) <= \(result) <= \(bounds.max);")
    } else if context.checked {
      write("assert \(swiftIntMinimum) <= \(result) <= \(swiftIntMaximum);")
    }
    return result
  }

  private mutating func shortCircuit(
    _ operation: String, _ left: String, _ right: VerificationExpression
  ) throws -> String {
    let result = temporary()
    write("var \(result): bool := \(left);")
    write("if \(operation == "&&" ? result : "!" + result) {")
    indentation += 1
    let lowered = try expression(right)
    write("\(result) := \(lowered);")
    indentation -= 1
    write("}")
    return result
  }
}

extension DafnyLowering {
  mutating func forRange(_ id: String, lower: VerificationExpression, upper: VerificationExpression,
    inclusive: Bool, invariants: [VerificationExpression], body: [VerificationStatement]) throws {
    let start = try expression(lower)
    let finish = try expression(upper)
    write("assert \(start) <= \(finish);")
    let end = temporary()
    // Swift's ClosedRange does not compute an Int upper + 1. This is an
    // unbounded mathematical iterator limit, including when upper is Int.max.
    write("var \(end): int := \(finish)\(inclusive ? " + 1" : "");")
    let savedTypes = localTypes
    let iterator = context.variable(id)
    write("for \(iterator): int := \(start) to \(end)")
    for invariant in invariants { write("  invariant \(try context.expression(invariant))") }
    write("{")
    indentation += 1
    if context.checked { write("assert \(swiftIntMinimum) <= \(iterator) <= \(swiftIntMaximum);") }
    localTypes[id] = .int
    try statements(body)
    indentation -= 1
    write("}")
    localTypes = savedTypes
  }

  mutating func forSequence(_ id: String, indexID: String? = nil, type: VerificationType, sequence: VerificationExpression,
    invariants: [VerificationExpression], body: [VerificationStatement]) throws {
    let value = try expression(sequence)
    let snapshot = temporary()
    write("var \(snapshot): \(context.type(sequence.type)) := \(value);")
    let iterator = temporary()
    let savedTypes = localTypes
    let prevIndexSub = indexID.flatMap { context.substitutions[$0] }
    if let indexID { context.substitutions[indexID] = iterator }
    write("for \(iterator): int := 0 to |\(snapshot)|")
    for invariant in invariants { write("  invariant \(try context.expression(invariant))") }
    write("{")
    indentation += 1
    write("var \(context.variable(id)): \(context.type(type)) := \(snapshot)[\(iterator)];")
    localTypes[id] = type
    try statements(body)
    indentation -= 1
    write("}")
    if let indexID { context.substitutions[indexID] = prevIndexSub }
    localTypes = savedTypes
  }

  mutating func loop(_ condition: VerificationExpression, invariants: [VerificationExpression],
    decreases: [VerificationExpression], body: [VerificationStatement]) throws {
    let savedTypes = localTypes
    let savedUninit = uninitializedLocals
    let directCondition = requiresLoweringSafetyChecks(condition)
      ? nil
      : (try? context.expression(condition, execution: true))
    if directCondition == nil && decreases.isEmpty {
      throw TranslationError("a loop with a method-call condition requires an explicit decreases measure")
    }
    write("while \(directCondition ?? "true")")
    for invariant in invariants { write("  invariant \(try context.expression(invariant))") }
    for id in localTypes.keys.sorted() where !uninitializedLocals.contains(id) {
      if let type = localTypes[id], let validity = context.validity(context.variable(id), type: type) {
        write("  invariant \(validity)")
      }
    }
    if !decreases.isEmpty {
      write("  decreases \(try decreases.map { try context.expression($0) }.joined(separator: ", "))")
    }
    write("{")
    indentation += 1
    if directCondition == nil {
      let test = try expression(condition)
      write("if !(\(test)) { break; }")
    }
    try statements(body)
    indentation -= 1
    write("}")
    localTypes = savedTypes
    uninitializedLocals = savedUninit
  }

  private func closureBodySafetyPredicate(_ expr: VerificationExpression, in scope: DafnyContext) throws -> String? {
    var checks: [String] = []
    func collect(_ e: VerificationExpression, in s: DafnyContext) throws {
      switch e {
      case .variable, .integer, .typedInteger, .text, .boolean:
        break
      case .unary(let op, let operand, let type):
        try collect(operand, in: s)
        if op == "-" {
          if let bounds = type.fixedBounds {
            let v = try s.expression(operand, execution: false)
            checks.append("(\(bounds.min) <= -(\(v) as int) <= \(bounds.max))")
          } else if type == .int && s.checked {
            let v = try s.expression(operand, execution: false)
            checks.append("(\(swiftIntMinimum) <= -(\(v) as int) <= \(swiftIntMaximum))")
          }
        }
      case .binary(let op, let lhs, let rhs, let type):
        try collect(lhs, in: s)
        if op == "&&" {
          if let rhsSafety = try closureBodySafetyPredicate(rhs, in: s) {
            let lv = try s.expression(lhs, execution: false)
            checks.append("((\(lv)) ==> (\(rhsSafety)))")
          }
          return
        }
        if op == "||" {
          if let rhsSafety = try closureBodySafetyPredicate(rhs, in: s) {
            let lv = try s.expression(lhs, execution: false)
            checks.append("((!(\(lv))) ==> (\(rhsSafety)))")
          }
          return
        }
        try collect(rhs, in: s)
        if ["+", "-", "*"].contains(op) {
          if let bounds = type.fixedBounds {
            let lv = try s.expression(lhs, execution: false)
            let rv = try s.expression(rhs, execution: false)
            checks.append("(\(bounds.min) <= (\(lv) as int) \(op) (\(rv) as int) <= \(bounds.max))")
          } else if type == .int && s.checked {
            let lv = try s.expression(lhs, execution: false)
            let rv = try s.expression(rhs, execution: false)
            checks.append("(\(swiftIntMinimum) <= (\(lv) as int) \(op) (\(rv) as int) <= \(swiftIntMaximum))")
          }
        }
      case .conditional(let c, let y, let n, _):
        try collect(c, in: s)
        let ys = try closureBodySafetyPredicate(y, in: s)
        let ns = try closureBodySafetyPredicate(n, in: s)
        if ys != nil || ns != nil {
          let cv = try s.expression(c, execution: false)
          checks.append("(if \(cv) then (\(ys ?? "true")) else (\(ns ?? "true")))")
        }
      case .letIn(let param, let value, let body):
        try collect(value, in: s)
        var inner = s
        let bound = inner.fresh()
        inner.substitutions[param.id] = bound
        if let bs = try closureBodySafetyPredicate(body, in: inner) {
          let vv = try s.expression(value, execution: false)
          checks.append("(var \(bound) := \(vv); \(bs))")
        }
      case .optionalMatch(let m):
        try collect(m.input, in: s)
        var inner = s
        let bound = inner.fresh()
        if let binding = m.binding { inner.substitutions[binding.id] = bound }
        let ps = try closureBodySafetyPredicate(m.present, in: inner)
        let abs = try closureBodySafetyPredicate(m.absent, in: s)
        if ps != nil || abs != nil {
          let iv = try s.expression(m.input, execution: false)
          let optTmp = inner.fresh("opt")
          let presentExpr = m.binding == nil ? (ps ?? "true") : "(var \(bound) := \(optTmp).value; \(ps ?? "true"))"
          checks.append("(var \(optTmp) := \(iv); if \(optTmp).Some? then \(presentExpr) else (\(abs ?? "true")))")
        }
      case .matched(let m, _):
        try collect(m.input, in: s)
        var armPreds: [String] = []
        var anySafety = false
        for arm in m.cases {
          var inner = s
          let binders = arm.bindings.map { binding -> String in
            guard let binding else { return "_" }
            let name = inner.fresh()
            inner.substitutions[binding.id] = name
            return name
          }
          let bodySafety = try closureBodySafetyPredicate(arm.body, in: inner)
          if bodySafety != nil { anySafety = true }
          armPreds.append("case \(s.constructor(arm.constructorID))(\(binders.joined(separator: ", "))) => \(bodySafety ?? "true")")
        }
        if anySafety {
          let iv = try s.expression(m.input, execution: false)
          checks.append("(match \(iv) { \(armPreds.joined(separator: " ")) })")
        }
      case .project(let base, _, _), .count(let base), .tryPropagate(let base, _, _), .tryOptional(let base, _, _):
        try collect(base, in: s)
      case .index(let a, let b, _):
        try collect(a, in: s); try collect(b, in: s)
      case .call(_, let args, _), .array(let args, _), .construct(_, let args, _, _):
        for a in args { try collect(a, in: s) }
      case .builtin(let op, let args, let type):
        for a in args { try collect(a, in: s) }
        switch op {
        case .uint8Convert where args.count == 1:
          let v = try s.expression(args[0], execution: false)
          checks.append("(0 <= (\(v) as int) <= 255)")
        case .intConvert where args.count == 1 && s.checked:
          let v = try s.expression(args[0], execution: false)
          checks.append("(\(swiftIntMinimum) <= (\(v) as int) <= \(swiftIntMaximum))")
        case .fixedConvert where args.count == 1:
          let v = try s.expression(args[0], execution: false)
          if let bounds = type.fixedBounds {
            checks.append("(\(bounds.min) <= (\(v) as int) <= \(bounds.max))")
          } else if type == .int && s.checked {
            checks.append("(\(swiftIntMinimum) <= (\(v) as int) <= \(swiftIntMaximum))")
          }
        case .fixedAdvanced where args.count == 2:
          let lv = try s.expression(args[0], execution: false)
          let rv = try s.expression(args[1], execution: false)
          if let bounds = type.fixedBounds {
            checks.append("(\(bounds.min) <= (\(lv) as int) + (\(rv) as int) <= \(bounds.max))")
          } else if type == .int && s.checked {
            checks.append("(\(swiftIntMinimum) <= (\(lv) as int) + (\(rv) as int) <= \(swiftIntMaximum))")
          }
        case .dictionaryLiteral where args.count >= 4:
          let keyCount = args.count / 2
          for i in 0..<keyCount {
            for j in (i + 1)..<keyCount {
              let ki = try s.expression(args[i * 2], execution: false)
              let kj = try s.expression(args[j * 2], execution: false)
              checks.append("((\(ki)) != (\(kj)))")
            }
          }
        default:
          break
        }
      case .slice(let seq, let lo, let hi, _):
        try collect(seq, in: s)
        if let lo { try collect(lo, in: s) }
        if let hi { try collect(hi, in: s) }
      case .collectionClosure(_, let seq, _, _, _):
        try collect(seq, in: s)
      case .dictionaryMerge(let a, let b, _, _, _, _), .zipMap(let a, let b, _, _, _, _):
        try collect(a, in: s); try collect(b, in: s)
      case .quantified:
        break
      }
    }
    try collect(expr, in: scope)
    return checks.isEmpty ? nil : checks.joined(separator: " && ")
  }

  private func needsMatchedStatementLowering(_ expr: VerificationExpression) -> Bool {
    if requiresLoweringSafetyChecks(expr) { return true }
    switch expr {
    case .variable, .integer, .typedInteger, .text, .boolean: return false
    case .call, .tryPropagate: return true
    case .unary(_, let op, _), .count(let op), .project(let op, _, _), .tryOptional(let op, _, _):
      return needsMatchedStatementLowering(op)
    case .binary(_, let l, let r, _), .index(let l, let r, _):
      return needsMatchedStatementLowering(l) || needsMatchedStatementLowering(r)
    case .array(let args, _), .construct(_, let args, _, _):
      return args.contains(where: needsMatchedStatementLowering)
    case .builtin(let op, let args, _):
      let extraOps: Set<BuiltinOp> = [
        .intRandomInRange, .intRandomInClosedRange,
        .dataConcat, .dataConcatSeq, .dataAppendByte, .dataAppendData, .dataZeroFilled,
      ]
      if extraOps.contains(op) { return true }
      return args.contains(where: needsMatchedStatementLowering)
    case .conditional(let c, let y, let n, _):
      return needsMatchedStatementLowering(c) || needsMatchedStatementLowering(y) || needsMatchedStatementLowering(n)
    case .letIn(_, let v, let b):
      return needsMatchedStatementLowering(v) || needsMatchedStatementLowering(b)
    case .optionalMatch(let m):
      return needsMatchedStatementLowering(m.input) || needsMatchedStatementLowering(m.present) || needsMatchedStatementLowering(m.absent)
    case .matched(let m, _):
      return needsMatchedStatementLowering(m.input) || m.cases.contains { needsMatchedStatementLowering($0.body) }
    case .quantified(_, _, let body):
      return needsMatchedStatementLowering(body)
    case .slice(let s, let lo, let hi, _):
      return needsMatchedStatementLowering(s)
        || (lo.map(needsMatchedStatementLowering) ?? false)
        || (hi.map(needsMatchedStatementLowering) ?? false)
    case .collectionClosure(_, let s, _, let b, _):
      return needsMatchedStatementLowering(s) || needsMatchedStatementLowering(b)
    case .dictionaryMerge(let a, let b, _, _, let body, _),
      .zipMap(let a, let b, _, _, let body, _):
      return needsMatchedStatementLowering(a) || needsMatchedStatementLowering(b) || needsMatchedStatementLowering(body)
    }
  }

  private func requiresLoweringSafetyChecks(_ expr: VerificationExpression) -> Bool {
    switch expr {
    case .variable, .integer, .typedInteger, .text, .boolean: return false
    case .unary(_, let op, _), .count(let op), .project(let op, _, _),
      .tryPropagate(let op, _, _), .tryOptional(let op, _, _):
      return requiresLoweringSafetyChecks(op)
    case .binary(let op, let l, let r, let type):
      if (op == "<<" || op == ">>") && type == .fixedInt(.int32) { return true }
      return requiresLoweringSafetyChecks(l) || requiresLoweringSafetyChecks(r)
    case .index(let l, let r, _):
      return requiresLoweringSafetyChecks(l) || requiresLoweringSafetyChecks(r)
    case .call(_, let args, _), .array(let args, _), .construct(_, let args, _, _):
      return args.contains(where: requiresLoweringSafetyChecks)
    case .builtin(let op, let args, _):
      let guardedOps: Set<BuiltinOp> = [
        .rangeMake, .closedRangeMake,
        .textIndexOffset, .textSlicePrefix, .textSliceSuffix, .textSliceRange, .textCharAtIndex,
      ]
      if guardedOps.contains(op) { return true }
      return args.contains(where: requiresLoweringSafetyChecks)
    case .conditional(let c, let y, let n, _):
      return requiresLoweringSafetyChecks(c) || requiresLoweringSafetyChecks(y) || requiresLoweringSafetyChecks(n)
    case .letIn(_, let v, let b):
      return requiresLoweringSafetyChecks(v) || requiresLoweringSafetyChecks(b)
    case .optionalMatch(let m):
      return requiresLoweringSafetyChecks(m.input) || requiresLoweringSafetyChecks(m.present) || requiresLoweringSafetyChecks(m.absent)
    case .matched(let m, _):
      return requiresLoweringSafetyChecks(m.input) || m.cases.contains { requiresLoweringSafetyChecks($0.body) }
    case .quantified(_, _, let body):
      return requiresLoweringSafetyChecks(body)
    case .slice(let s, let lo, let hi, _):
      return requiresLoweringSafetyChecks(s)
        || (lo.map(requiresLoweringSafetyChecks) ?? false)
        || (hi.map(requiresLoweringSafetyChecks) ?? false)
    case .collectionClosure(_, let s, let p, let b, _):
      var checkScope = context
      checkScope.substitutions[p.id] = checkScope.fresh("cx")
      let hasBodySafety = ((try? closureBodySafetyPredicate(b, in: checkScope)) ?? nil) != nil
      return requiresLoweringSafetyChecks(s) || requiresLoweringSafetyChecks(b) || hasBodySafety
    case .dictionaryMerge(let a, let b, let lp, let rp, let body, _),
      .zipMap(let a, let b, let lp, let rp, let body, _):
      var checkScope = context
      checkScope.substitutions[lp.id] = checkScope.fresh("cx")
      checkScope.substitutions[rp.id] = checkScope.fresh("cy")
      let hasBodySafety = ((try? closureBodySafetyPredicate(body, in: checkScope)) ?? nil) != nil
      return requiresLoweringSafetyChecks(a) || requiresLoweringSafetyChecks(b) || requiresLoweringSafetyChecks(body) || hasBodySafety
    }
  }

  private enum LoweredPathStep {
    case field(String)
    case index(String)
  }

  private mutating func evaluatePathForRead(rootID: String, steps: [VerificationPathStep]) throws -> (String, [LoweredPathStep]) {
    var current = context.variable(rootID)
    var lowered: [LoweredPathStep] = []
    for step in steps {
      switch step {
      case .field(let fieldID, _):
        current = "(\(current)).\(context.variable(fieldID))"
        lowered.append(.field(fieldID))
      case .index(let indexExpr, _):
        let idx = try expression(indexExpr)
        write("assert 0 <= \(idx) < |\(current)|;")
        current = "(\(current))[\(idx)]"
        lowered.append(.index(idx))
      }
    }
    return (current, lowered)
  }

  private mutating func applyPathWrite(rootID: String, loweredSteps: [LoweredPathStep], newValue: String) {
    let root = context.variable(rootID)
    if loweredSteps.isEmpty {
      write("\(root) := \(newValue);")
      return
    }
    var prefixes = [root]
    for step in loweredSteps {
      let parent = prefixes.last!
      switch step {
      case .field(let fieldID): prefixes.append("(\(parent)).\(context.variable(fieldID))")
      case .index(let idx): prefixes.append("(\(parent))[\(idx)]")
      }
    }
    var current = newValue
    for i in stride(from: loweredSteps.count - 1, through: 0, by: -1) {
      let parent = prefixes[i]
      switch loweredSteps[i] {
      case .field(let fieldID):
        current = "(\(parent)).(\(context.variable(fieldID)) := \(current))"
      case .index(let idx):
        current = "(\(parent))[\(idx) := \(current)]"
      }
    }
    write("\(root) := \(current);")
  }

  private mutating func emitPathUpdate(rootID: String, steps: [VerificationPathStep], rhsExpr: VerificationExpression) throws {
    let (_, loweredSteps) = try evaluatePathForRead(rootID: rootID, steps: steps)
    let rhs = try expression(rhsExpr)
    applyPathWrite(rootID: rootID, loweredSteps: loweredSteps, newValue: rhs)
  }
}
