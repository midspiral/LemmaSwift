import Foundation
import SwiftParser
import SwiftSyntax

enum TextProfile: String, CaseIterable {
  case asciiNoCR

  init(validating name: String) throws {
    guard let value = Self(rawValue: name) else {
      throw TranslationError("unsupported text profile '\(name)' (supported: asciiNoCR)")
    }
    self = value
  }

  func identity() -> String { "ascii-no-cr-1" }

  func validate(_ value: String) throws {
    guard value.unicodeScalars.allSatisfy({ $0.value < 128 && $0.value != 13 }) else {
      throw TranslationError("asciiNoCR rejects non-ASCII scalars and carriage returns")
    }
  }

  func require(_ operation: String) throws {
    let supported: Set<String> = [
      "text.count", "text.isEmpty", "text.concat", "text.equal",
      "text.sequenceContains", "text.hasPrefix", "text.hasSuffix",
      "text.describeInt", "text.describeBool",
    ]
    guard supported.contains(operation) else {
      throw TranslationError("\(operation) is not modeled by the \(rawValue) text profile")
    }
  }
}

func decodeTextLiteral(_ node: StringLiteralExprSyntax, profile: String) throws -> String {
  guard let value = node.representedLiteralValue else {
    throw TranslationError("string interpolation is not supported in string literals")
  }
  try TextProfile(validating: profile).validate(value)
  return value
}

func dafnyTextLiteral(_ value: String) -> String {
  var output = "\""
  for scalar in value.unicodeScalars {
    switch scalar.value {
    case 34: output += "\\\""
    case 92: output += "\\\\"
    case 10: output += "\\n"
    case 9: output += "\\t"
    case 32...126: output.unicodeScalars.append(scalar)
    default: output += "\\U{\(String(scalar.value, radix: 16, uppercase: true))}"
    }
  }
  return output + "\""
}

func dafnyTextOperation(_ operation: String, _ arguments: [String], profile: String) throws -> String? {
  guard operation.hasPrefix("text.") else { return nil }
  let model = try TextProfile(validating: profile)
  try model.require(operation)
  let binary: Set<String> = ["text.concat", "text.equal", "text.sequenceContains", "text.hasPrefix", "text.hasSuffix"]
  guard arguments.count == (binary.contains(operation) ? 2 : 1), let value = arguments.first else {
    throw TranslationError("invalid text operation arity: \(operation)")
  }
  let other = arguments.last!
  switch operation {
  case "text.count": return "|\(value)|"
  case "text.isEmpty": return "(|\(value)| == 0)"
  case "text.concat": return "ConcatString(\(value), \(other))"
  case "text.equal": return "(\(value) == \(other))"
  case "text.sequenceContains": return "TextSequenceContains(\(value), \(other))"
  case "text.hasPrefix": return "(|\(other)| <= |\(value)| && \(value)[..|\(other)|] == \(other))"
  case "text.hasSuffix": return "(|\(other)| <= |\(value)| && \(value)[|\(value)| - |\(other)|..] == \(other))"
  case "text.describeInt": return "IntToString(\(value))"
  case "text.describeBool": return "BoolToString(\(value))"
  default: throw TranslationError("unimplemented text operation: \(operation)")
  }
}

func dafnyTextSupport(profile: String, literals: [String] = []) throws -> String {
  let model = try TextProfile(validating: profile)
  for value in literals { try model.validate(value) }
  return """
    // Text profile: \(model.identity()).
    // Caller premise: every reachable String is ASCII without CR; the verifier does not insert a runtime check.
    predicate IsASCIIWithoutCR(s: string)
    { forall i :: 0 <= i < |s| ==> s[i] as int < 128 && s[i] as int != 13 }

    type SwiftText = s: string | IsASCIIWithoutCR(s) && |s| <= 9223372036854775807 witness ""

    function ConcatString(left: SwiftText, right: SwiftText): SwiftText
      requires |left| + |right| <= 9223372036854775807
      ensures |ConcatString(left, right)| == |left| + |right|
    {
      left + right
    }

    predicate TextSequenceContains(values: seq<SwiftText>, target: SwiftText)
    {
      target in values
    }

    """
}
