import Foundation

func dafnyName(_ id: String, prefix: String = "v") -> String {
  prefix + "_" + id.utf8.map { String($0, radix: 16).leftPaddedHex }.joined()
}

private extension String {
  var leftPaddedHex: String { count == 1 ? "0" + self : self }
}

func dafnyVariable(_ id: String) -> String {
  id == "result" ? "result" : dafnyName(id)
}

func dafnyType(_ type: VerificationType) -> String {
  switch type {
  case .int: "SwiftInt"
  case .bool: "bool"
  case .parameter(let name): dafnyName(name, prefix: "T")
  case .sequence(let element): "SwiftArray<\(dafnyType(element))>"
  }
}

let swiftIntMinimum = "-9223372036854775808"
let swiftIntMaximum = "9223372036854775807"

// Swift Array has an Int-sized count, and its values retain their Swift domains.
func dafnyValidity(_ value: String, type: VerificationType, depth: Int = 0) -> String? {
  switch type {
  case .int:
    return "(\(swiftIntMinimum) <= \(value) <= \(swiftIntMaximum))"
  case .bool, .parameter:
    return nil
  case .sequence(let element):
    let length = "(|\(value)| <= \(swiftIntMaximum))"
    let index = "domainIndex\(depth)"
    guard let domain = dafnyValidity("\(value)[\(index)]", type: element, depth: depth + 1) else {
      return length
    }
    return "(\(length) && (forall \(index): int :: 0 <= \(index) < |\(value)| ==> \(domain)))"
  }
}

func dafnyInteger(_ source: String) throws -> String {
  let digits = source.replacingOccurrences(of: "_", with: "")
  guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
    throw TranslationError("only decimal integer literals are supported")
  }
  let normalized = digits.drop(while: { $0 == "0" })
  return normalized.isEmpty ? "0" : String(normalized)
}

func dafnyOperator(_ operation: String) throws -> String {
  guard ["+", "-", "*", "==", "!=", "<", "<=", ">", ">=", "&&", "||"].contains(operation) else {
    throw TranslationError("unsupported operator '\(operation)' in Dafny translation")
  }
  return operation
}

// Contract arithmetic is mathematical. Swift execution is checked separately
// by DafnyLowering, including short-circuit evaluation and trapping operations.
func dafnySpecification(_ expression: VerificationExpression) throws -> String {
  switch expression {
  case .variable(let id, _):
    return dafnyVariable(id)
  case .integer(let value):
    return try dafnyInteger(value)
  case .boolean(let value):
    return value ? "true" : "false"
  case .unary(let operation, let operand, _):
    guard ["!", "-"].contains(operation) else {
      throw TranslationError("unsupported unary operator '\(operation)'")
    }
    return "(\(operation)\(try dafnySpecification(operand)))"
  case .binary(let operation, let lhs, let rhs, _):
    return "(\(try dafnySpecification(lhs)) \(try dafnyOperator(operation)) \(try dafnySpecification(rhs)))"
  case .count(let sequence):
    return "|\(try dafnySpecification(sequence))|"
  case .index(let sequence, let index, _):
    return "\(try dafnySpecification(sequence))[\(try dafnySpecification(index))]"
  case .array(let values, _):
    return "[\(try values.map(dafnySpecification).joined(separator: ", "))]"
  case .call:
    throw TranslationError("function calls in specifications are not supported")
  }
}
