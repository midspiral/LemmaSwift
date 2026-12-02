import Foundation
import SwiftParser
import SwiftSyntax

enum TextProfile: String, CaseIterable {
  case asciiNoCR
  case opaque

  init(validating name: String) throws {
    guard let value = Self(rawValue: name) else {
      throw TranslationError("unsupported text profile '\(name)' (supported: asciiNoCR, opaque)")
    }
    self = value
  }

  func identity() -> String {
    switch self {
    case .asciiNoCR: "ascii-no-cr-1"
    case .opaque: "opaque-canonical-unicode-1"
    }
  }

  func validate(_ value: String) throws {
    switch self {
    case .asciiNoCR:
      guard value.unicodeScalars.allSatisfy({ $0.value < 128 && $0.value != 13 }) else {
        throw TranslationError("asciiNoCR rejects non-ASCII scalars and carriage returns")
      }
    case .opaque:
      // Any valid Swift Unicode scalar sequence is admitted; compile-time
      // literals are canonically normalized (NFC) to match Swift String.==.
      break
    }
  }

  func normalizeLiteral(_ value: String) -> String {
    switch self {
    case .asciiNoCR: value
    case .opaque: value.precomposedStringWithCanonicalMapping
    }
  }

  func require(_ operation: String) throws {
    let supported: Set<String>
    switch self {
    case .asciiNoCR:
      supported = [
        "text.count", "text.isEmpty", "text.concat", "text.equal", "text.compare",
        "text.less", "text.greater", "text.lessOrEqual", "text.greaterOrEqual",
        "text.sequenceContains", "text.hasPrefix", "text.hasSuffix",
        "text.chars", "text.appendChar", "text.dropFirst", "text.prefix",
        "text.fromChar", "text.parseInt", "text.parseIntRadix",
        "text.uppercased", "text.first",
        "text.startIndex", "text.endIndex", "text.indexOffset",
        "text.slicePrefix", "text.sliceSuffix", "text.sliceRange", "text.charAtIndex",
        "text.describeInt", "text.describeBool",
      ]
    case .opaque:
      supported = ["text.isEmpty", "text.equal", "text.sequenceContains"]
    }
    guard supported.contains(operation) else {
      throw TranslationError("\(operation) is not modeled by the \(rawValue) text profile")
    }
  }
}

func decodeTextLiteral(_ node: StringLiteralExprSyntax, profile: String) throws -> String {
  guard let value = node.representedLiteralValue else {
    throw TranslationError("string interpolation is not supported in string literals")
  }
  let model = try TextProfile(validating: profile)
  try model.validate(value)
  return model.normalizeLiteral(value)
}

private func dafnyEscapedString(_ value: String) -> String {
  var output = "\""
  for scalar in value.unicodeScalars {
    switch scalar.value {
    case 34: output += "\\\""
    case 92: output += "\\\\"
    case 10: output += "\\n"
    case 13: output += "\\r"
    case 9: output += "\\t"
    case 32...126: output.unicodeScalars.append(scalar)
    default: output += "\\U{\(String(scalar.value, radix: 16, uppercase: true))}"
    }
  }
  return output + "\""
}

func dafnyTextLiteral(_ value: String, profile: String = "asciiNoCR") -> String {
  let escaped = dafnyEscapedString(value)
  if profile == TextProfile.opaque.rawValue {
    return "OpaqueText(\(escaped))"
  }
  return escaped
}

func dafnyTextOperation(_ operation: String, _ arguments: [String], profile: String) throws -> String? {
  guard operation.hasPrefix("text."), operation != "text.parseInt", operation != "text.parseIntRadix" else { return nil }
  let model = try TextProfile(validating: profile)
  try model.require(operation)
  let ternary: Set<String> = ["text.indexOffset", "text.sliceRange"]
  let binary: Set<String> = [
    "text.concat", "text.equal", "text.less", "text.greater", "text.lessOrEqual", "text.greaterOrEqual",
    "text.sequenceContains", "text.hasPrefix", "text.hasSuffix",
    "text.appendChar", "text.dropFirst", "text.prefix",
    "text.slicePrefix", "text.sliceSuffix", "text.charAtIndex",
  ]
  let expectedArity = ternary.contains(operation) ? 3 : (binary.contains(operation) ? 2 : 1)
  guard arguments.count == expectedArity, let value = arguments.first else {
    throw TranslationError("invalid text operation arity: \(operation)")
  }
  let other = arguments.last!
  switch operation {
  case "text.count": return "|\(value)|"
  case "text.isEmpty":
    return model == .opaque ? "(\(value) == OpaqueText(\"\"))" : "(|\(value)| == 0)"
  case "text.concat": return "ConcatString(\(value), \(other))"
  case "text.appendChar": return "ConcatString(\(value), [\(other)])"
  case "text.fromChar": return "[\(value)]"
  case "text.dropFirst": return "DropFirst(\(value), \(other))"
  case "text.prefix": return "PrefixSeq(\(value), \(other))"
  case "text.chars": return "StringChars(\(value))"
  case "text.uppercased": return "AsciiUppercased(\(value))"
  case "text.first": return "(if |\(value)| == 0 then None else Some(\(value)[0] as SwiftCharacter))"
  case "text.startIndex": return "SwiftTextIndex(\(value), 0)"
  case "text.endIndex": return "SwiftTextIndex(\(value), |\(value)|)"
  case "text.indexOffset": return "SwiftTextIndex(\(arguments[0]), (\(arguments[1])).offset + \(arguments[2]))"
  case "text.slicePrefix": return "(\(arguments[0]))[..(\(arguments[1])).offset]"
  case "text.sliceSuffix": return "(\(arguments[0]))[(\(arguments[1])).offset..]"
  case "text.sliceRange": return "(\(arguments[0]))[(\(arguments[1])).offset..(\(arguments[2])).offset]"
  case "text.charAtIndex": return "((\(arguments[0]))[(\(arguments[1])).offset] as SwiftCharacter)"
  case "text.equal": return "(\(value) == \(other))"
  case "text.less": return "AsciiLexLess(\(value), \(other))"
  case "text.greater": return "AsciiLexLess(\(other), \(value))"
  case "text.lessOrEqual": return "(!AsciiLexLess(\(other), \(value)))"
  case "text.greaterOrEqual": return "(!AsciiLexLess(\(value), \(other)))"
  case "text.sequenceContains": return "TextSequenceContains(\(value), \(other))"
  case "text.hasPrefix": return "(|\(other)| <= |\(value)| && \(value)[..|\(other)|] == \(other))"
  case "text.hasSuffix": return "(|\(other)| <= |\(value)| && \(value)[|\(value)| - |\(other)|..] == \(other))"
  case "text.describeInt": return "IntToString(\(value))"
  case "text.describeBool": return "BoolToString(\(value))"
  default: throw TranslationError("unimplemented text operation: \(operation)")
  }
}

func dafnyTextSupport(profile: String, literals: [String] = [], includeCharacters: Bool = false) throws -> String {
  let model = try TextProfile(validating: profile)
  for value in literals { try model.validate(value) }
  switch model {
  case .asciiNoCR:
    let charBlock = includeCharacters ? """

      type SwiftCharacter = c: char | c as int < 128 && c as int != 13 witness 'a'

      function StringChars(s: SwiftText): seq<SwiftCharacter>
        ensures |StringChars(s)| == |s|
        ensures forall i :: 0 <= i < |s| ==> StringChars(s)[i] == s[i]
      {
        seq(|s|, i requires 0 <= i < |s| => s[i] as SwiftCharacter)
      }
      """ : ""
    return """
      // Text profile: \(model.identity()).
      // Caller premise: every reachable String is ASCII without CR; the verifier does not insert a runtime check.
      predicate IsASCIIWithoutCR(s: string)
      { forall i :: 0 <= i < |s| ==> s[i] as int < 128 && s[i] as int != 13 }

      type SwiftText = s: string | IsASCIIWithoutCR(s) && |s| <= 9223372036854775807 witness ""\(charBlock)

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
  case .opaque:
    return """
      // Text profile: \(model.identity()).
      // No caller premise: every valid Swift String is modeled by its canonical NFC scalar sequence.
      // Admits ==, !=, .isEmpty, Set<String>, Dictionary<String, V>, and [String].contains;
      // character/length operations (.count, +, .hasPrefix, .hasSuffix) are rejected fail-closed.
      datatype SwiftText = OpaqueText(canonical: string)

      predicate TextSequenceContains(values: seq<SwiftText>, target: SwiftText)
      {
        target in values
      }

      """
  }
}
