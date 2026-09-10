struct DafnyLowering {
  private(set) var lines: [String] = []
  private var indentation = 1
  private var nextTemporary = 0

  mutating func write(_ line: String) {
    lines.append(String(repeating: "  ", count: indentation) + line)
  }

  private mutating func temporary() -> String {
    defer { nextTemporary += 1 }
    return "temporary\(nextTemporary)"
  }

  mutating func statements(_ body: [VerificationStatement]) throws {
    for statement in body {
      switch statement {
      case .bind(let id, let type, let value):
        let lowered = try expression(value)
        write("var \(dafnyVariable(id)): \(dafnyType(type)) := \(lowered);")
      case .assign(let id, let value):
        let lowered = try expression(value)
        write("\(dafnyVariable(id)) := \(lowered);")
      case .update(let id, let index, let value):
        let position = try expression(index)
        let replacement = try expression(value)
        let sequence = dafnyVariable(id)
        write("assert 0 <= \(position) < |\(sequence)|;")
        write("\(sequence) := \(sequence)[\(position) := \(replacement)];")
      case .remove(let id, let index):
        let position = try expression(index)
        let sequence = dafnyVariable(id)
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
      case .returned(let value):
        let lowered = try expression(value)
        write("result := \(lowered);")
        write("return;")
      }
    }
  }

  mutating func expression(_ value: VerificationExpression) throws -> String {
    switch value {
    case .variable(let id, _):
      return dafnyVariable(id)
    case .integer(let digits):
      return try checkedInteger(dafnyInteger(digits))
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
    case .binary(let operation, let lhs, let rhs, _):
      let left = try expression(lhs)
      if operation == "&&" || operation == "||" {
        return try shortCircuit(operation, left, rhs)
      }
      let right = try expression(rhs)
      let term = "(\(left) \(try dafnyOperator(operation)) \(right))"
      if ["+", "-", "*"].contains(operation) { return checkedInteger(term) }
      return term
    case .call(let id, let arguments, let resultType):
      var lowered: [String] = []
      for argument in arguments { lowered.append(try expression(argument)) }
      let result = temporary()
      write("var \(result): \(dafnyType(resultType)) := \(dafnyName(id, prefix: "f"))(\(lowered.joined(separator: ", ")));")
      return result
    case .count(let sequence):
      let lowered = try expression(sequence)
      return checkedInteger("|\(lowered)|")
    case .index(let sequence, let index, let type):
      let base = try expression(sequence)
      let position = try expression(index)
      write("assert 0 <= \(position) < |\(base)|;")
      let result = temporary()
      write("var \(result): \(dafnyType(type)) := \(base)[\(position)];")
      return result
    case .array(let values, let type):
      var lowered: [String] = []
      for value in values { lowered.append(try expression(value)) }
      let result = temporary()
      write("var \(result): \(dafnyType(type)) := [\(lowered.joined(separator: ", "))];")
      return result
    }
  }

  private mutating func checkedInteger(_ term: String) -> String {
    let result = temporary()
    write("var \(result): int := \(term);")
    write("assert \(swiftIntMinimum) <= \(result) <= \(swiftIntMaximum);")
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
