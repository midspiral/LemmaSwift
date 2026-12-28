struct DafnyLowering {
  var context = DafnyContext(options: DafnyOptions())
  var directReturns = false
  var wrappingOk = false
  var catchStack: [(label: String, errorVar: String)] = []
  private(set) var lines: [String] = []
  var indentation = 1
  var localTypes: [String: VerificationType] = [:]
  var uninitializedLocals: Set<String> = []
  var usesTextIndex = false
  var usesTextOriginCounter = false
  var textOriginCounterName = "textOriginCounter"
  var mutableTextVars: Set<String> = []
  var loopDepth = 0
  var nextAnonymousTextOrigin = 0

  mutating func configureTextOrigins(for function: VerificationFunction) {
    usesTextIndex = functionUsesTextIndex(function)
    guard usesTextIndex else { return }
    let analysis = analyzeTextVariables(in: function.body)
    mutableTextVars = analysis.mutated.union(analysis.declared)
    usesTextOriginCounter = !mutableTextVars.isEmpty || analysis.hasLoopBoundText
  }

  mutating func emitTextOriginPrologue(for function: VerificationFunction) {
    guard usesTextIndex && usesTextOriginCounter else { return }
    textOriginCounterName = context.fresh("textOriginCounter")
    write("var \(textOriginCounterName): int := \(context.nextTextOrigin);")
    for param in function.parameters where param.type == .text && mutableTextVars.contains(param.id) {
      let initOrigin = context.textOrigins[param.id] ?? "0"
      let originVar = context.fresh("\(context.variable(param.id))_origin")
      write("var \(originVar): int := \(initOrigin);")
      context.textOrigins[param.id] = originVar
    }
  }

  private mutating func registerTextBinding(_ id: String, declaredOnly: Bool = false) {
    guard usesTextIndex else { return }
    if loopDepth > 0 || mutableTextVars.contains(id) {
      let originVar = context.fresh("\(context.variable(id))_origin")
      if declaredOnly {
        write("var \(originVar): int := 0;")
      } else {
        write("\(textOriginCounterName) := \(textOriginCounterName) + 1;")
        write("var \(originVar): int := \(textOriginCounterName);")
      }
      context.textOrigins[id] = originVar
    } else {
      _ = context.allocateConstantTextOrigin(for: id)
    }
  }

  private mutating func bumpTextOriginOnAssign(_ id: String) {
    guard usesTextIndex, localTypes[id] == .text, let originVar = context.textOrigins[id] else { return }
    write("\(textOriginCounterName) := \(textOriginCounterName) + 1;")
    write("\(originVar) := \(textOriginCounterName);")
  }

  private mutating func dynamicTextOrigin(of expr: VerificationExpression?) -> String {
    guard let expr else { return "0" }
    if case .variable(let id, _) = expr, let origin = context.textOrigins[id] {
      return origin
    }
    nextAnonymousTextOrigin -= 1
    return "\(nextAnonymousTextOrigin)"
  }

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
        if type == .text { registerTextBinding(id, declaredOnly: true) }
      case .bind(let id, let type, let value):
        let lowered = try expression(value)
        localTypes[id] = type
        uninitializedLocals.remove(id)
        write("var \(context.variable(id)): \(context.type(type)) := \(lowered);")
        if type == .text { registerTextBinding(id) }
      case .refinedBind(let id, let type, let value):
        let lowered = try expression(value)
        localTypes[id] = type
        uninitializedLocals.remove(id)
        write("var \(context.variable(id)): \(context.type(type)) := \(lowered);")
        if type == .text { registerTextBinding(id) }
      case .assign(let id, let value):
        let lowered = try expression(value)
        uninitializedLocals.remove(id)
        write("\(context.variable(id)) := \(lowered);")
        bumpTextOriginOnAssign(id)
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
        let savedOrigins = context.textOrigins
        write("if \(lowered) {")
        indentation += 1
        try statements(yes)
        indentation -= 1
        let thenUninit = uninitializedLocals
        localTypes = savedTypes
        uninitializedLocals = savedUninit
        context.textOrigins = savedOrigins
        write("} else {")
        indentation += 1
        try statements(no)
        indentation -= 1
        let elseUninit = uninitializedLocals
        localTypes = savedTypes
        uninitializedLocals = thenUninit.union(elseUninit)
        context.textOrigins = savedOrigins
        write("}")
      case .matched(let match):
        try matched(match) { lowering, body in try lowering.statements(body) }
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
        let savedOrigins = context.textOrigins
        try statements(body)
        catchStack.removeLast()
        localTypes = savedTypes
        uninitializedLocals = savedUninit
        context.textOrigins = savedOrigins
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
        context.textOrigins = savedOrigins
        indentation -= 1
        write("}")
      case .labeledBlock(let label, let body):
        let savedTypes = localTypes
        let savedUninit = uninitializedLocals
        let savedOrigins = context.textOrigins
        write("label \(label): {")
        indentation += 1
        try statements(body)
        indentation -= 1
        write("}")
        localTypes = savedTypes
        uninitializedLocals = savedUninit
        context.textOrigins = savedOrigins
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
      case .forRange(let id, let indexID, let lower, let upper, let inclusive, let invariants, let body):
        try forRange(id, indexID: indexID, lower: lower, upper: upper, inclusive: inclusive, invariants: invariants, body: body)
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
    case .text(let literal): return dafnyTextLiteral(literal, profile: context.options.textProfile)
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
      if operation == "~" {
        if type == .uint8 { return checkedInteger("(255 - (\(lowered) as int))", type: type) }
        if let bounds = type.fixedBounds, !bounds.isSigned {
          return checkedInteger("(\(bounds.max) - (\(lowered) as int))", type: type)
        }
        return checkedInteger("(-(\(lowered) as int) - 1)", type: type)
      }
      guard operation == "!" else {
        throw TranslationError("unsupported unary operator '\(operation)'")
      }
      return "(!\(lowered))"
    case .binary(let operation, let lhs, let rhs, let type):
      return try binaryExpression(operation, lhs: lhs, rhs: rhs, type: type)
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
      throw TranslationError("quantified expressions are only supported in specifications")
    case .matched(let match, let resultType):
      let result: String? = resultType == .void ? nil : temporary()
      if let result {
        write("var \(result): \(context.type(resultType));")
      }
      try matched(match) { lowering, body in
        let lowered = try lowering.expression(body)
        if let result { lowering.write("\(result) := \(lowered);") }
      }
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
      return try lowerClosureExpression(
        inputs: [sequence], binderPrefix: "i", binderType: "int",
        range: { "0 <= \($1) < |\($0[0])|" },
        params: [parameter], body: body, type: type) { ph in
          .collectionClosure(op, sequence: ph[0], parameter: parameter, body: body, type: type)
      }
    case .zipMap(let lhs, let rhs, let leftParam, let rightParam, let body, let type):
      return try lowerClosureExpression(
        inputs: [lhs, rhs], binderPrefix: "zi", binderType: "int",
        range: { "0 <= \($1) < (if |\($0[0])| <= |\($0[1])| then |\($0[0])| else |\($0[1])|)" },
        params: [leftParam, rightParam], body: body, type: type) { ph in
          .zipMap(lhs: ph[0], rhs: ph[1], leftParam: leftParam, rightParam: rightParam, body: body, type: type)
      }
    case .dictionaryMerge(let lhs, let rhs, let leftParam, let rightParam, let body, let type):
      guard case .dictionary(let keyType, _) = lhs.type else {
        throw TranslationError("Dictionary.merging requires dictionary operands")
      }
      return try lowerClosureExpression(
        inputs: [lhs, rhs], binderPrefix: "mk", binderType: context.type(keyType),
        extraAssert: context.checked ? { "|(\($0[0])).Keys + (\($0[1])).Keys| <= \(swiftIntMaximum)" } : nil,
        range: { "\($1) in (\($0[0])) && \($1) in (\($0[1]))" },
        params: [leftParam, rightParam], body: body, type: type) { ph in
          .dictionaryMerge(lhs: ph[0], rhs: ph[1], leftParam: leftParam, rightParam: rightParam, body: body, type: type)
      }
    case .builtin(let operation, let values, let type):
      return try builtinExpression(operation, values: values, type: type)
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

  private mutating func binaryExpression(_ operation: String, lhs: VerificationExpression,
    rhs: VerificationExpression, type: VerificationType) throws -> String {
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
      let isSigned = type == .int || type == .fixedInt(.int64) || type == .fixedInt(.int32)
      if operation == "<<" || operation == ">>" {
        let limit: Int
        switch type {
        case .uint8: limit = 8
        case .fixedInt(.uint16): limit = 16
        case .fixedInt(.uint32), .fixedInt(.int32): limit = 32
        case .fixedInt(.uint64), .fixedInt(.uint): limit = 64
        default: limit = 63
        }
        if isSigned { write("assert 0 <= \(left) <= \(swiftIntMaximum);") }
        write("assert 0 <= \(right) < \(limit);")
      } else if isSigned {
        if operation == "&" {
          write("assert (\(left) >= 0 || \(right) >= 0) && \(swiftIntMinimum) <= \(left) <= \(swiftIntMaximum) && \(swiftIntMinimum) <= \(right) <= \(swiftIntMaximum);")
        } else {
          write("assert 0 <= \(left) <= \(swiftIntMaximum);")
          write("assert 0 <= \(right) <= \(swiftIntMaximum);")
        }
      }
      let call = try bitwiseHelperCall(operation: operation, left: left, right: right, type: type)
      return checkedInteger(call, type: type)
    }
    let term = "(\(left) \(try dafnyOperator(operation)) \(right))"
    if ["+", "-", "*"].contains(operation) && type.isIntegerLike { return checkedInteger(term, type: type) }
    return term
  }

  private mutating func builtinExpression(_ operation: BuiltinOp,
    values: [VerificationExpression], type: VerificationType) throws -> String {
    var arguments: [String] = []
    for value in values { arguments.append(try expression(value)) }
    if (operation == .intRandomInRange || operation == .intRandomInClosedRange), arguments.count == 1 {
      let r = arguments[0]
      let cmp = operation == .intRandomInRange ? "<" : "<="
      write("assert (\(r)).lowerBound \(cmp) (\(r)).upperBound;")
      let result = temporary()
      write("var \(result): \(context.type(type)) :| (\(r)).lowerBound <= \(result) \(cmp) (\(r)).upperBound;")
      return result
    }
    let textOrigin = operation.descriptor.support.contains(.textIndex)
      ? dynamicTextOrigin(of: values.first) : "0"
    emitBuiltinPreconditions(operation, arguments: arguments, type: type, textOrigin: textOrigin)
    let result = temporary()
    let term = try context.builtin(operation, arguments: arguments, argumentTypes: values.map(\.type), type: type,
      execution: true, evaluatedArgs: true, textOrigin: textOrigin)
    write("var \(result): \(context.type(type)) := \(term);")
    return result
  }

  private mutating func emitBuiltinPreconditions(_ operation: BuiltinOp,
    arguments: [String], type: VerificationType, textOrigin: String = "0") {
    for line in operation.executablePreconditions(arguments: arguments, type: type, checked: context.checked, textOrigin: textOrigin) {
      write(line)
    }
  }

  // Expression and statement forms share evaluation, payload binding, and scope.
  private mutating func matched<Body>(_ match: VerificationMatch<Body>,
    emit: (inout DafnyLowering, Body) throws -> Void) throws {
    let lowered = try expression(match.input)
    let savedTypes = localTypes
    let savedUninit = uninitializedLocals
    let savedOrigins = context.textOrigins
    var mergedUninit: Set<String> = []
    write("match \(lowered) {")
    indentation += 1
    for arm in match.cases {
      let values = arm.bindings.map { _ in temporary() }
      write("case \(context.constructor(arm.constructorID))(\(values.joined(separator: ", "))) => {")
      indentation += 1
      for (binding, value) in zip(arm.bindings, values) {
        if let binding {
          context.names.allocate(.declaration(binding.id), preferred: context.options.names[binding.id] ?? "tmp")
          localTypes[binding.id] = binding.type
          write("var \(context.variable(binding.id)): \(context.type(binding.type)) := \(value);")
          if binding.type == .text { registerTextBinding(binding.id) }
        }
      }
      try emit(&self, arm.body)
      indentation -= 1
      mergedUninit.formUnion(uninitializedLocals)
      localTypes = savedTypes
      uninitializedLocals = savedUninit
      context.textOrigins = savedOrigins
      write("}")
    }
    indentation -= 1
    uninitializedLocals = match.cases.isEmpty ? savedUninit : mergedUninit
    write("}")
  }

  // Expression and statement forms share evaluation, payload binding, and scope.
  private mutating func optionalMatch<Body>(_ match: VerificationOptionalMatch<Body>,
    emit: (inout DafnyLowering, Body) throws -> Void) throws {
    let input = try expression(match.input)
    let stored = temporary()
    write("var \(stored): \(context.type(match.input.type)) := \(input);")
    let savedTypes = localTypes
    let savedOrigins = context.textOrigins
    defer { localTypes = savedTypes; context.textOrigins = savedOrigins }
    write("if \(stored).Some? {")
    indentation += 1
    if let binding = match.binding {
      context.names.allocate(.declaration(binding.id), preferred: context.options.names[binding.id] ?? "tmp")
      localTypes[binding.id] = binding.type
      write("var \(context.variable(binding.id)): \(context.type(binding.type)) := \(stored).value;")
      if binding.type == .text { registerTextBinding(binding.id) }
    }
    try emit(&self, match.present)
    indentation -= 1
    write("} else {")
    indentation += 1
    localTypes = savedTypes
    context.textOrigins = savedOrigins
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

  private mutating func lowerClosureExpression(
    inputs: [VerificationExpression],
    binderPrefix: String,
    binderType: String,
    extraAssert: (([String]) -> String)? = nil,
    range: ([String], String) -> String,
    params: [VerificationParameter],
    body: VerificationExpression,
    type: VerificationType,
    rebuild: ([VerificationExpression]) -> VerificationExpression
  ) throws -> String {
    let cols = try inputs.map { try expression($0) }
    if let condition = extraAssert?(cols) { write("assert \(condition);") }
    var child = DafnyLowering(context: context, directReturns: directReturns, wrappingOk: wrappingOk)
    child.indentation = indentation + 1
    child.localTypes = localTypes
    child.uninitializedLocals = uninitializedLocals
    let binder = child.context.fresh(binderPrefix)
    let indent = String(repeating: "  ", count: indentation + 1)
    let bindingLines = zip(params, cols).map { param, col -> String in
      let elem = child.context.fresh("x")
      child.context.substitutions[param.id] = elem
      child.localTypes[param.id] = param.type
      return "\(indent)var \(elem): \(child.context.type(param.type)) := (\(col))[\(binder)];"
    }
    _ = try child.expression(body)
    if !child.lines.isEmpty {
      context.names = child.context.names
      write("forall \(binder): \(binderType) {:nowarn} | \(range(cols, binder)) ensures true {")
      lines.append(contentsOf: bindingLines)
      lines.append(contentsOf: child.lines)
      write("}")
    }
    var scoped = context
    let placeholders = zip(inputs, cols).enumerated().map { idx, pair -> VerificationExpression in
      let id = "#closure-col-\(idx)"
      scoped.substitutions[id] = pair.1
      return .variable(id, pair.0.type)
    }
    let term = try scoped.expression(rebuild(placeholders))
    let result = temporary()
    write("var \(result): \(context.type(type)) := \(term);")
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
  mutating func forRange(_ id: String, indexID: String? = nil, lower: VerificationExpression, upper: VerificationExpression,
    inclusive: Bool, invariants: [VerificationExpression], body: [VerificationStatement]) throws {
    let startVal = try expression(lower)
    let finish = try expression(upper)
    write("assert \(startVal) <= \(finish);")
    let start: String
    if indexID != nil {
      start = temporary()
      write("var \(start): int := \(startVal);")
    } else {
      start = startVal
    }
    let end = temporary()
    // Swift's ClosedRange does not compute an Int upper + 1. This is an
    // unbounded mathematical iterator limit, including when upper is Int.max.
    write("var \(end): int := \(finish)\(inclusive ? " + 1" : "");")
    let savedTypes = localTypes
    let iterator = context.variable(id)
    let prevIndexSub = indexID.flatMap { context.substitutions[$0] }
    if let indexID { context.substitutions[indexID] = "(\(iterator) - \(start))" }
    write("for \(iterator): int := \(start) to \(end)")
    for invariant in invariants { write("  invariant \(try context.expression(invariant))") }
    write("{")
    indentation += 1
    if context.checked { write("assert \(swiftIntMinimum) <= \(iterator) <= \(swiftIntMaximum);") }
    let savedOrigins = context.textOrigins
    localTypes[id] = .int
    loopDepth += 1
    try statements(body)
    loopDepth -= 1
    context.textOrigins = savedOrigins
    indentation -= 1
    write("}")
    if let indexID {
      if let prevIndexSub { context.substitutions[indexID] = prevIndexSub }
      else { context.substitutions.removeValue(forKey: indexID) }
    }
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
    let savedOrigins = context.textOrigins
    write("var \(context.variable(id)): \(context.type(type)) := \(snapshot)[\(iterator)];")
    localTypes[id] = type
    loopDepth += 1
    if type == .text { registerTextBinding(id) }
    try statements(body)
    loopDepth -= 1
    context.textOrigins = savedOrigins
    indentation -= 1
    write("}")
    if let indexID { context.substitutions[indexID] = prevIndexSub }
    localTypes = savedTypes
  }

  mutating func loop(_ condition: VerificationExpression, invariants: [VerificationExpression],
    decreases: [VerificationExpression], body: [VerificationStatement]) throws {
    let savedTypes = localTypes
    let savedUninit = uninitializedLocals
    let savedOrigins = context.textOrigins
    write("while true")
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
    if case .boolean(true) = condition {
    } else {
      let test = try expression(condition)
      write("if !(\(test)) { break; }")
    }
    loopDepth += 1
    try statements(body)
    loopDepth -= 1
    indentation -= 1
    write("}")
    localTypes = savedTypes
    uninitializedLocals = savedUninit
    context.textOrigins = savedOrigins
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

private func typeContainsTextIndex(_ type: VerificationType) -> Bool {
  if type == .textIndex { return true }
  return type.children.contains(where: typeContainsTextIndex)
}

private func expressionUsesTextIndex(_ expr: VerificationExpression) -> Bool {
  if typeContainsTextIndex(expr.type) { return true }
  if case .builtin(let op, _, _) = expr, op.descriptor.support.contains(.textIndex) { return true }
  var found = false
  expr.forEachChild { child, binders in
    if !found {
      if binders.contains(where: { typeContainsTextIndex($0.type) }) || expressionUsesTextIndex(child) {
        found = true
      }
    }
  }
  return found
}

private func statementsUseTextIndex(_ statements: [VerificationStatement]) -> Bool {
  for stmt in statements {
    switch stmt {
    case .declare(_, let t): if typeContainsTextIndex(t) { return true }
    case .bind(_, let t, let e), .refinedBind(_, let t, let e), .ghostBind(_, let t, let e):
      if typeContainsTextIndex(t) || expressionUsesTextIndex(e) { return true }
    case .assign(_, let e), .ghostAssign(_, let e), .discard(let e), .asserted(let e),
         .assumed(let e), .runtimeAssert(let e), .thrown(let e), .remove(_, let e),
         .append(_, let e), .setInsert(_, let e), .setRemove(_, let e), .dictionaryRemove(_, let e):
      if expressionUsesTextIndex(e) { return true }
    case .update(_, let a, let b), .insert(_, let a, let b), .dictionaryUpdate(_, let a, let b):
      if expressionUsesTextIndex(a) || expressionUsesTextIndex(b) { return true }
    case .returned(let e): if let e, expressionUsesTextIndex(e) { return true }
    case .pathUpdate(_, let steps, let e):
      if expressionUsesTextIndex(e) { return true }
      for step in steps {
        switch step {
        case .field(_, let t): if typeContainsTextIndex(t) { return true }
        case .index(let idx, let t): if typeContainsTextIndex(t) || expressionUsesTextIndex(idx) { return true }
        }
      }
    case .mutatingCall(_, let steps, _, let args, let bind):
      if args.contains(where: expressionUsesTextIndex) { return true }
      if let bind, typeContainsTextIndex(bind.type) { return true }
      for step in steps {
        switch step {
        case .field(_, let t): if typeContainsTextIndex(t) { return true }
        case .index(let idx, let t): if typeContainsTextIndex(t) || expressionUsesTextIndex(idx) { return true }
        }
      }
    case .branch(let c, let y, let n):
      if expressionUsesTextIndex(c) || statementsUseTextIndex(y) || statementsUseTextIndex(n) { return true }
    case .matched(let m):
      if expressionUsesTextIndex(m.input) { return true }
      for arm in m.cases {
        if arm.bindings.compactMap({ $0 }).contains(where: { typeContainsTextIndex($0.type) }) { return true }
        if statementsUseTextIndex(arm.body) { return true }
      }
    case .optionalMatch(let m):
      if expressionUsesTextIndex(m.input) { return true }
      if let b = m.binding, typeContainsTextIndex(b.type) { return true }
      if statementsUseTextIndex(m.present) || statementsUseTextIndex(m.absent) { return true }
    case .loop(let c, let invs, let decs, let body):
      if expressionUsesTextIndex(c) || invs.contains(where: expressionUsesTextIndex)
        || decs.contains(where: expressionUsesTextIndex) || statementsUseTextIndex(body) { return true }
    case .forRange(_, _, let lo, let hi, _, let invs, let body):
      if expressionUsesTextIndex(lo) || expressionUsesTextIndex(hi)
        || invs.contains(where: expressionUsesTextIndex) || statementsUseTextIndex(body) { return true }
    case .forSequence(_, _, let t, let seq, let invs, let body):
      if typeContainsTextIndex(t) || expressionUsesTextIndex(seq)
        || invs.contains(where: expressionUsesTextIndex) || statementsUseTextIndex(body) { return true }
    case .doCatch(let body, _, let catchBody):
      if statementsUseTextIndex(body) || statementsUseTextIndex(catchBody) { return true }
    case .labeledBlock(_, let body):
      if statementsUseTextIndex(body) { return true }
    case .breakLabel, .broken, .continued:
      break
    }
  }
  return false
}

private func functionUsesTextIndex(_ function: VerificationFunction) -> Bool {
  if function.parameters.contains(where: { typeContainsTextIndex($0.type) }) { return true }
  if typeContainsTextIndex(function.resultType) { return true }
  if let err = function.errorType, typeContainsTextIndex(err) { return true }
  if function.requires.contains(where: expressionUsesTextIndex) { return true }
  if function.ensures.contains(where: expressionUsesTextIndex) { return true }
  if function.decreases.contains(where: expressionUsesTextIndex) { return true }
  return statementsUseTextIndex(function.body)
}

private func analyzeTextVariables(in statements: [VerificationStatement], inLoop: Bool = false)
  -> (declared: Set<String>, mutated: Set<String>, hasLoopBoundText: Bool) {
  var declared: Set<String> = []
  var mutated: Set<String> = []
  var hasLoopBound = false
  func merge(_ other: (declared: Set<String>, mutated: Set<String>, hasLoopBoundText: Bool)) {
    declared.formUnion(other.declared)
    mutated.formUnion(other.mutated)
    hasLoopBound = hasLoopBound || other.hasLoopBoundText
  }
  for stmt in statements {
    switch stmt {
    case .declare(let id, .text):
      declared.insert(id)
    case .bind(_, .text, _), .refinedBind(_, .text, _):
      if inLoop { hasLoopBound = true }
    case .assign(let id, _):
      mutated.insert(id)
    case .branch(_, let y, let n):
      merge(analyzeTextVariables(in: y, inLoop: inLoop))
      merge(analyzeTextVariables(in: n, inLoop: inLoop))
    case .matched(let m):
      for arm in m.cases {
        if inLoop && arm.bindings.compactMap({ $0 }).contains(where: { $0.type == .text }) { hasLoopBound = true }
        merge(analyzeTextVariables(in: arm.body, inLoop: inLoop))
      }
    case .optionalMatch(let m):
      if inLoop && m.binding?.type == .text { hasLoopBound = true }
      merge(analyzeTextVariables(in: m.present, inLoop: inLoop))
      merge(analyzeTextVariables(in: m.absent, inLoop: inLoop))
    case .loop(_, _, _, let body), .forRange(_, _, _, _, _, _, let body):
      merge(analyzeTextVariables(in: body, inLoop: true))
    case .forSequence(_, _, let t, _, _, let body):
      if t == .text { hasLoopBound = true }
      merge(analyzeTextVariables(in: body, inLoop: true))
    case .doCatch(let body, _, let catchBody):
      merge(analyzeTextVariables(in: body, inLoop: inLoop))
      merge(analyzeTextVariables(in: catchBody, inLoop: inLoop))
    case .labeledBlock(_, let body):
      merge(analyzeTextVariables(in: body, inLoop: inLoop))
    default:
      break
    }
  }
  return (declared, mutated, hasLoopBound)
}
