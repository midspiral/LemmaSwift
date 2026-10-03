struct DafnyLowering {
  var context = DafnyContext(options: DafnyOptions())
  var directReturns = false
  private(set) var lines: [String] = []
  var indentation = 1
  var localTypes: [String: VerificationType] = [:]

  mutating func write(_ line: String) {
    lines.append(String(repeating: "  ", count: indentation) + line)
  }

  mutating func temporary() -> String {
    context.fresh()
  }

  mutating func statements(_ body: [VerificationStatement]) throws {
    for statement in body {
      switch statement {
      case .bind(let id, let type, let value):
        let lowered = try expression(value)
        localTypes[id] = type
        write("var \(context.variable(id)): \(context.type(type)) := \(lowered);")
      case .refinedBind(let id, let type, let value):
        let lowered = try expression(value)
        localTypes[id] = type
        write("var \(context.variable(id)): \(context.type(type)) := \(lowered);")
      case .assign(let id, let value):
        let lowered = try expression(value)
        write("\(context.variable(id)) := \(lowered);")
      case .update(let id, let index, let value):
        let position = try expression(index)
        let replacement = try expression(value)
        let sequence = context.variable(id)
        write("assert 0 <= \(position) < |\(sequence)|;")
        write("\(sequence) := \(sequence)[\(position) := \(replacement)];")
      case .remove(let id, let index):
        let position = try expression(index)
        let sequence = context.variable(id)
        write("assert 0 <= \(position) < |\(sequence)|;")
        write("\(sequence) := \(sequence)[..\(position)] + \(sequence)[\(position) + 1..];")
      case .branch(let condition, let yes, let no):
        let lowered = try expression(condition)
        write("if \(lowered) {")
        indentation += 1
        try statements(yes)
        indentation -= 1
        write("} else {")
        indentation += 1
        try statements(no)
        indentation -= 1
        write("}")
      case .matched(let match):
        let lowered = try expression(match.input)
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
          write("}")
        }
        indentation -= 1
        write("}")
      case .optionalMatch(let match):
        try optionalMatch(match) { lowering, body in try lowering.statements(body) }
      case .returned(let value):
        let lowered = try expression(value)
        if directReturns { write("return \(lowered);") }
        else { write("\(context.result) := \(lowered);"); write("return;") }
      case .append(let id, let value):
        let lowered = try expression(value)
        let sequence = context.variable(id)
        if context.checked { write("assert |\(sequence)| < \(swiftIntMaximum);") }
        write("\(sequence) := \(sequence) + [\(lowered)];")
      case .setInsert(let id, let value):
        let lowered = try expression(value)
        write("\(context.variable(id)) := \(context.variable(id)) + {\(lowered)};")
      case .setRemove(let id, let value):
        let lowered = try expression(value)
        write("\(context.variable(id)) := \(context.variable(id)) - {\(lowered)};")
      case .dictionaryUpdate(let id, let key, let value):
        let loweredKey = try expression(key)
        let loweredValue = try expression(value)
        write("\(context.variable(id)) := \(context.variable(id))[\(loweredKey) := \(loweredValue)];")
      case .dictionaryRemove(let id, let key):
        let loweredKey = try expression(key)
        write("\(context.variable(id)) := \(context.variable(id)) - {\(loweredKey)};")
      case .asserted(let value): write("assert \(try context.expression(value));")
      case .assumed(let value): write("assume {:axiom} \(try context.expression(value));")
      case .broken: write("break;")
      case .continued: write("continue;")
      case .loop(let condition, let invariants, let decreases, let body):
        try loop(condition, invariants: invariants, decreases: decreases, body: body)
      case .forRange(let id, let lower, let upper, let inclusive, let invariants, let body):
        try forRange(id, lower: lower, upper: upper, inclusive: inclusive, invariants: invariants, body: body)
      case .forSequence(let id, let type, let sequence, let invariants, let body):
        try forSequence(id, type: type, sequence: sequence, invariants: invariants, body: body)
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
    case .unary(let operation, let operand, _):
      // A signed literal is one Swift constant: Int.min does not evaluate an
      // out-of-range positive Int before applying unary minus.
      if operation == "-", case .integer(let digits) = operand {
        return try checkedInteger("(-\(dafnyInteger(digits)))")
      }
      let lowered = try expression(operand)
      if operation == "-" { return checkedInteger("(-\(lowered))") }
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
        if context.checked { write("assert !(\(left) == \(swiftIntMinimum) && \(right) == -1);") }
        return checkedInteger("\(operation == "/" ? "JSTruncDiv" : "JSRem")(\(left), \(right))", type: type)
      }
      let term = "(\(left) \(try dafnyOperator(operation)) \(right))"
      if ["+", "-", "*"].contains(operation) && (type == .int || type == .uint8) { return checkedInteger(term, type: type) }
      return term
    case .call(let id, let arguments, let resultType):
      var lowered: [String] = []
      for argument in arguments { lowered.append(try expression(argument)) }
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
    case .optionalMatch(let match):
      let result = temporary()
      write("var \(result): \(context.type(match.present.type));")
      try optionalMatch(match) { lowering, body in
        let value = try lowering.expression(body)
        lowering.write("\(result) := \(value);")
      }
      return result
    case .slice, .quantified, .matched:
      return try context.expression(value, execution: true)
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
      write("var \(result): \(context.type(type)) := (\(lowered)).\(context.variable(id));")
      return result
    case .builtin(let operation, let values, let type):
      var arguments: [String] = []
      for value in values { arguments.append(try expression(value)) }
      let result = temporary()
      let term = try context.builtin(operation, arguments: arguments, type: type, execution: true)
      write("var \(result): \(context.type(type)) := \(term);")
      return result
    case .collectionOperation(let operation):
      // Swift evaluates the receiver before constructing the inline closure.
      // Snapshot every permitted capture exactly once at that construction point.
      let input = try expression(operation.input)
      let snapshot = temporary()
      write("var \(snapshot): \(context.type(operation.input.type)) := \(input);")
      var initial: String?
      if let value = operation.initial {
        let lowered = try expression(value)
        let stored = temporary()
        write("var \(stored): \(context.type(value.type)) := \(lowered);")
        initial = stored
      }
      var callbackContext = context
      for capture in operation.callback.captures {
        let captured = temporary()
        write("var \(captured): \(context.type(capture.type)) := \(context.variable(capture.id));")
        callbackContext.substitutions[capture.id] = captured
      }
      // Share the advanced allocator so callback binders cannot collide with
      // receiver/capture temporaries or later generated names in this method.
      callbackContext.names = context.names
      let safetyCallback = try callbackContext.collectionSafetyCallback(operation.callback)
      let callback = try callbackContext.collectionCallback(operation.callback)
      context.names = callbackContext.names
      let safety = temporary()
      write("ghost var \(safety): \(context.collectionCallbackType(operation.callback, total: true)) := \(safetyCallback);")
      let predicate = temporary()
      write("var \(predicate): \(context.collectionCallbackType(operation.callback, total: false)) := \(callback);")
      callbackContext.names = context.names
      let facts = try callbackContext.collectionCallbackFacts(operation.callback, predicate: predicate, safety: safety)
      context.names = callbackContext.names
      write("CollectionQueryCallbackFacts(\(facts));")
      let arguments = try operation.kind.dafnyArguments(input: snapshot, predicate: predicate, safety: safety, initial: initial)
      write("\(operation.kind.dafnyTotalReadyFunction)(\(arguments.readiness));")
      write("assert \(operation.kind.dafnyReadyFunction)(\(arguments.readiness));")
      if operation.kind == .filter { write("CollectionFilterFacts(\(arguments.result));") }
      let result = temporary()
      write("var \(result): \(context.type(value.type)) := \(operation.kind.dafnyFunction)(\(arguments.result));")
      return result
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
    if context.checked {
      write(type == .uint8 ? "assert 0 <= \(result) <= 255;"
        : "assert \(swiftIntMinimum) <= \(result) <= \(swiftIntMaximum);")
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

  mutating func forSequence(_ id: String, type: VerificationType, sequence: VerificationExpression,
    invariants: [VerificationExpression], body: [VerificationStatement]) throws {
    let value = try expression(sequence)
    let snapshot = temporary()
    write("var \(snapshot): \(context.type(sequence.type)) := \(value);")
    let iterator = temporary()
    let savedTypes = localTypes
    write("for \(iterator): int := 0 to |\(snapshot)|")
    for invariant in invariants { write("  invariant \(try context.expression(invariant))") }
    write("{")
    indentation += 1
    write("var \(context.variable(id)): \(context.type(type)) := \(snapshot)[\(iterator)];")
    localTypes[id] = type
    try statements(body)
    indentation -= 1
    write("}")
    localTypes = savedTypes
  }

  mutating func loop(_ condition: VerificationExpression, invariants: [VerificationExpression],
    decreases: [VerificationExpression], body: [VerificationStatement]) throws {
    let savedTypes = localTypes
    let directCondition = try? context.expression(condition, execution: true)
    if directCondition == nil && decreases.isEmpty {
      throw TranslationError("a loop with a method-call condition requires an explicit decreases measure")
    }
    write("while \(directCondition ?? "true")")
    for invariant in invariants { write("  invariant \(try context.expression(invariant))") }
    for id in localTypes.keys.sorted() {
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
  }
}
