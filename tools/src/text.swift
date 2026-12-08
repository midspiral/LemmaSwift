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

  func require(_ operation: BuiltinOp) throws {
    try require(operation.rawValue)
  }

  func require(_ operation: String) throws {
    let supported: Set<String>
    switch self {
    case .asciiNoCR:
      supported = [
        "text.count", "text.isEmpty", "text.concat", "text.equal", "text.compare",
        "text.less", "text.greater", "text.lessOrEqual", "text.greaterOrEqual",
        "text.sequenceContains", "text.hasPrefix", "text.hasSuffix",
        "text.chars", "text.appendChar", "text.dropFirst", "text.dropLast", "text.prefix",
        "text.fromChar", "text.parseInt", "text.parseIntRadix",
        "text.uppercased", "text.lowercased", "text.first",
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
  if profile == TextProfile.opaque.rawValue {
    return "OpaqueText(\(dafnyEscapedString(value)))"
  }
  let scalars = Array(value.unicodeScalars)
  let chunkSize = 16
  guard scalars.count > chunkSize else {
    return dafnyEscapedString(value)
  }
  var chunks: [String] = []
  var index = 0
  while index < scalars.count {
    let end = min(index + chunkSize, scalars.count)
    let piece = String(String.UnicodeScalarView(scalars[index..<end]))
    chunks.append(dafnyEscapedString(piece))
    index = end
  }
  return chunks.dropFirst().reduce(chunks[0]) { "ConcatString(\($0), \($1))" }
}

func dafnyTextOperation(_ operation: BuiltinOp, _ arguments: [String], profile: String) throws -> String? {
  switch operation {
  case .textCount, .textIsEmpty, .textConcat, .textAppendChar, .textFromChar,
       .textDropFirst, .textDropLast, .textPrefix, .textChars, .textUppercased,
       .textLowercased, .textFirst,
       .textStartIndex, .textEndIndex, .textIndexOffset, .textSlicePrefix,
       .textSliceSuffix, .textSliceRange, .textCharAtIndex, .textEqual,
       .textLess, .textGreater, .textLessOrEqual, .textGreaterOrEqual,
       .textSequenceContains, .textHasPrefix, .textHasSuffix,
       .textDescribeInt, .textDescribeBool:
    break
  default:
    return nil
  }
  let model = try TextProfile(validating: profile)
  try model.require(operation)
  let ternary: Set<BuiltinOp> = [.textIndexOffset, .textSliceRange]
  let binary: Set<BuiltinOp> = [
    .textConcat, .textEqual, .textLess, .textGreater, .textLessOrEqual, .textGreaterOrEqual,
    .textSequenceContains, .textHasPrefix, .textHasSuffix,
    .textAppendChar, .textDropFirst, .textDropLast, .textPrefix,
    .textSlicePrefix, .textSliceSuffix, .textCharAtIndex,
  ]
  let expectedArity = ternary.contains(operation) ? 3 : (binary.contains(operation) ? 2 : 1)
  guard arguments.count == expectedArity, let value = arguments.first else {
    throw TranslationError("invalid text operation arity: \(operation.rawValue)")
  }
  let other = arguments.last!
  switch operation {
  case .textCount: return "|\(value)|"
  case .textIsEmpty:
    return model == .opaque ? "(\(value) == OpaqueText(\"\"))" : "(|\(value)| == 0)"
  case .textConcat: return "ConcatString(\(value), \(other))"
  case .textAppendChar: return "ConcatString(\(value), [\(other)])"
  case .textFromChar: return "[\(value)]"
  case .textDropFirst: return "DropFirst(\(value), \(other))"
  case .textDropLast: return "DropLast(\(value), \(other))"
  case .textPrefix: return "PrefixSeq(\(value), \(other))"
  case .textChars: return "StringChars(\(value))"
  case .textUppercased: return "AsciiUppercased(\(value))"
  case .textLowercased: return "AsciiLowercased(\(value))"
  case .textFirst: return "(if |\(value)| == 0 then None else Some(\(value)[0] as SwiftCharacter))"
  case .textStartIndex: return "SwiftTextIndex(\(value), 0)"
  case .textEndIndex: return "SwiftTextIndex(\(value), |\(value)|)"
  case .textIndexOffset: return "SwiftTextIndex(\(arguments[0]), (\(arguments[1])).offset + \(arguments[2]))"
  case .textSlicePrefix: return "(\(arguments[0]))[..(\(arguments[1])).offset]"
  case .textSliceSuffix: return "(\(arguments[0]))[(\(arguments[1])).offset..]"
  case .textSliceRange: return "(\(arguments[0]))[(\(arguments[1])).offset..(\(arguments[2])).offset]"
  case .textCharAtIndex: return "((\(arguments[0]))[(\(arguments[1])).offset] as SwiftCharacter)"
  case .textEqual: return "(\(value) == \(other))"
  case .textLess: return "AsciiLexLess(\(value), \(other))"
  case .textGreater: return "AsciiLexLess(\(other), \(value))"
  case .textLessOrEqual: return "(!AsciiLexLess(\(other), \(value)))"
  case .textGreaterOrEqual: return "(!AsciiLexLess(\(value), \(other)))"
  case .textSequenceContains: return "TextSequenceContains(\(value), \(other))"
  case .textHasPrefix: return "(|\(other)| <= |\(value)| && \(value)[..|\(other)|] == \(other))"
  case .textHasSuffix: return "(|\(other)| <= |\(value)| && \(value)[|\(value)| - |\(other)|..] == \(other))"
  case .textDescribeInt: return "IntToString(\(value))"
  case .textDescribeBool: return "BoolToString(\(value))"
  default: throw TranslationError("unimplemented text operation: \(operation.rawValue)")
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
