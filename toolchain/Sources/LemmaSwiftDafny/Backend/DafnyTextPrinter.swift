// The text operations, rendered by profile. Each is exact on the profile that admits it:
// `isEmpty` and the view counts everywhere; concatenation as sequence `+`, wrapped whenever a
// bound or a lemma must travel with it; the affix tests only where sequence prefix is Swift's
// prefix. The resolver refuses what a profile cannot model before this runs, so the throws
// here are the backend's own record of that boundary rather than the diagnostic a user sees.

import LemmaSwiftCompiler
import LemmaSwiftUnicode

extension DafnyExpressionPrinter {
  mutating func render(
    textOperation: VerificationTextOperation,
    operands: [VerificationExpression],
    at span: SourceSpan
  ) throws -> String {
    func operand(_ index: Int) throws -> String {
      guard operands.indices.contains(index) else {
        throw DafnyBackendError.unsupportedExpression(
          description: "a text operation with missing operands", span: span)
      }
      return try render(operands[index])
    }
    switch textOperation {
    case .concat:
      return renderConcatenation(left: try operand(0), right: try operand(1))
    case .isEmpty:
      return "(|\(try operand(0))| == 0)"
    case .unicodeScalarCount:
      // A Dafny `char` is one scalar under the pinned `unicode-char = true`, in every profile.
      return "|\(try operand(0))|"
    case .utf8Count:
      return renderUTF8Count(of: try operand(0))
    case .canonicalEqual:
      requirements.requireCanonicalNormalization()
      return "(NFC(\(try operand(0))) == NFC(\(try operand(1))))"
    case .canonicalNotEqual:
      requirements.requireCanonicalNormalization()
      return "(NFC(\(try operand(0))) != NFC(\(try operand(1))))"
    case .hasPrefix:
      try requireAffixQueries(at: span)
      return "(\(try operand(1)) <= \(try operand(0)))"
    case .hasSuffix:
      try requireAffixQueries(at: span)
      let base = try operand(0)
      let suffix = try operand(1)
      return "(|\(suffix)| <= |\(base)| && \(base)[|\(base)| - |\(suffix)|..] == \(suffix))"
    case .less, .lessOrEqual, .greater, .greaterOrEqual:
      throw DafnyBackendError.unsupportedExpression(
        description: "string ordering, which is outside the current text profile's operations",
        span: span
      )
    }
  }

  /// asciiNoCR: sequence `+` is the whole story, plus Swift's `Int` bound under `swiftChecked`.
  /// utf8Bytes: always through `ConcatString`, because byte-length additivity is a lemma Dafny
  /// must be handed rather than a fact it finds; the bound joins as its precondition when checked.
  private mutating func renderConcatenation(left: String, right: String) -> String {
    switch textProfile {
    case .asciiNoCR:
      guard integerModel == .swiftChecked else { return "(\(left) + \(right))" }
      requirements.requireCheckedTextConcat()
      return "ConcatString(\(left), \(right))"
    case .utf8Bytes:
      requirements.requireScalarTextConcat(checked: integerModel == .swiftChecked)
      return "ConcatString(\(left), \(right))"
    case .unicodeNFC:
      // The wrapper also carries normalization's concatenation congruence, so `a == b` still
      // implies `a + c == b + c` where equality is by normal form.
      requirements.requireScalarTextConcat(checked: integerModel == .swiftChecked)
      requirements.requireCanonicalNormalization()
      return "ConcatString(\(left), \(right))"
    }
  }

  /// `s.utf8.count`: on ASCII every scalar is one byte, so it is `|s|`; on arbitrary text it is
  /// the prelude's `UTF8Length`.
  private mutating func renderUTF8Count(of subject: String) -> String {
    switch textProfile {
    case .asciiNoCR:
      return "|\(subject)|"
    case .utf8Bytes, .unicodeNFC:
      requirements.requireUTF8Length()
      return "UTF8Length(\(subject))"
    }
  }

  private func requireAffixQueries(at span: SourceSpan) throws {
    guard !textProfile.admitsAffixQueries else { return }
    throw DafnyBackendError.unsupportedExpression(
      description:
        "a prefix or suffix test, which the \(textProfile.rawValue) text profile does not model",
      span: span
    )
  }
}
