import Foundation
import SwiftParser
import SwiftSyntax

enum TextProfile: String, CaseIterable {
  case asciiNoCR, utf8Bytes, unicodeNFC, grapheme

  init(validating name: String) throws {
    guard let value = Self(rawValue: name) else { throw TranslationError("unknown text profile: \(name)") }
    self = value
  }

  var normalizes: Bool { self == .unicodeNFC || self == .grapheme }
  var supportsCharacters: Bool { self == .grapheme }

  func identity() throws -> String {
    switch self {
    case .asciiNoCR: return "ascii-no-cr-1"
    case .utf8Bytes: return "utf8-bytes-1"
    case .unicodeNFC: return "unicode-nfc-1+ucd16.0.0-6ea72b165653"
    case .grapheme:
      let host = try UnicodeResources.requireSupportedGraphemeHost()
      return "grapheme-1+ucd16.0.0-6ea72b165653+seg16.0.0-69362348+17.0.0-aabc0eba; host-conformance=\(host)"
    }
  }

  func validate(_ value: String, isCharacter: Bool = false) throws {
    if self == .asciiNoCR, !value.unicodeScalars.allSatisfy({ $0.value < 128 && $0.value != 13 }) {
      throw TranslationError("asciiNoCR rejects non-ASCII scalars and carriage returns; choose an explicit text profile")
    }
    if isCharacter, !supportsCharacters {
      throw TranslationError("Character requires the grapheme text profile")
    }
    if self == .grapheme {
      _ = try UnicodeResources.requireSupportedGraphemeHost()
      let clusters = try UnicodeResources.stableClusters(value)
      if isCharacter, clusters.count != 1 { throw TranslationError("Character literal must contain one stable grapheme cluster") }
    }
  }

  func require(_ operation: String) throws {
    let universal: Set<String> = ["text.utf8Count", "text.scalarCount", "text.isEmpty", "text.concat",
      "text.describeInt", "text.describeBool"]
    if universal.contains(operation) { return }
    if ["text.equal", "text.sequenceContains"].contains(operation), self != .utf8Bytes { return }
    if ["text.count", "text.hasPrefix", "text.hasSuffix"].contains(operation),
      self == .asciiNoCR || self == .grapheme { return }
    if ["text.first", "text.last", "text.characters", "text.fromCharacter", "text.prefix",
      "text.dropFirst", "text.dropLast", "text.containsCharacter"].contains(operation), self == .grapheme { return }
    throw TranslationError("\(operation) is not modeled by the \(rawValue) text profile")
  }
}

// Literal decoding is owned by the official Swift parser, including raw strings,
// multiline indentation, and Unicode escapes. Interpolations are translated by
// the expression layer as typed concatenations, not evaluated by this decoder.
func decodeTextLiteral(_ node: StringLiteralExprSyntax, profile: String, isCharacter: Bool = false) throws -> String {
  guard let value = node.representedLiteralValue else {
    throw TranslationError("string interpolation requires modeled compiler-bound interpolation operands")
  }
  try TextProfile(validating: profile).validate(value, isCharacter: isCharacter)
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

func dafnyTextValidity(_ value: String, isCharacter: Bool, profile: String) -> String? {
  let domain = profile == "asciiNoCR" ? "IsASCIIWithoutCR(\(value))" : "true"
  let cluster = isCharacter ? " && IsCluster(\(value))" : ""
  return "(\(domain) && UTF8Length(\(value)) <= 9223372036854775807\(cluster))"
}

func dafnyTextOperation(_ operation: String, _ arguments: [String], profile: String) throws -> String? {
  guard operation.hasPrefix("text.") else { return nil }
  let model = try TextProfile(validating: profile)
  try model.require(operation)
  let binary: Set<String> = ["text.concat", "text.equal", "text.sequenceContains", "text.hasPrefix", "text.hasSuffix",
    "text.prefix", "text.dropFirst", "text.dropLast", "text.containsCharacter"]
  guard arguments.count == (binary.contains(operation) ? 2 : 1), let value = arguments.first else {
    throw TranslationError("invalid text operation arity: \(operation)")
  }
  let other = arguments.last!
  switch operation {
  case "text.count": return model == .grapheme ? "GraphemeCount(\(value))" : "|\(value)|"
  case "text.scalarCount": return "|\(value)|"
  case "text.utf8Count": return "UTF8Length(\(value))"
  case "text.isEmpty": return "(|\(value)| == 0)"
  case "text.concat": return "ConcatString(\(value), \(other))"
  case "text.equal":
    return model.normalizes ? "(NFC(\(value)) == NFC(\(other)))" : "(\(value) == \(other))"
  case "text.sequenceContains": return "TextSequenceContains(\(value), \(other))"
  case "text.hasPrefix":
    return model == .grapheme ? "HasPrefix(\(value), \(other))"
      : "(|\(other)| <= |\(value)| && \(value)[..|\(other)|] == \(other))"
  case "text.hasSuffix":
    return model == .grapheme ? "HasSuffix(\(value), \(other))"
      : "(|\(other)| <= |\(value)| && \(value)[|\(value)| - |\(other)|..] == \(other))"
  case "text.first": return "FirstCluster(\(value))"
  case "text.last": return "LastCluster(\(value))"
  case "text.characters": return "Clusters(\(value))"
  case "text.fromCharacter": return value
  case "text.prefix": return "PrefixClusters(\(value), \(other))"
  case "text.dropFirst": return "DropFirstClusters(\(value), \(other))"
  case "text.dropLast": return "DropLastClusters(\(value), \(other))"
  case "text.containsCharacter": return "ContainsCluster(\(value), \(other))"
  case "text.describeInt": return "IntToString(\(value))"
  case "text.describeBool": return "BoolToString(\(value))"
  default: throw TranslationError("unimplemented text operation: \(operation)")
  }
}

func dafnyTextSupport(profile: String, literals: [String]) throws -> String {
  let model = try TextProfile(validating: profile)
  let identity = try model.identity()
  // Swift String hashing/equality is canonical, so Set<String> would collapse
  // differently spelled literals. Deduplicate their scalar spellings instead.
  var values: [String: String] = [:]
  for value in literals + ["", "a"] {
    try model.validate(value)
    values[dafnyTextLiteral(value)] = value
  }
  var output = "// Text profile: \(identity).\n"
  output += model.normalizes
    ? "// TRUSTED versioned Unicode summaries below; conformance evidence is not a proof of the algorithms.\n"
    : "// Text is a Unicode scalar sequence; only the selected profile's operations are admitted.\n"
  if model == .asciiNoCR {
    output += "// Caller premise: every reachable String is ASCII without CR; the verifier does not insert a runtime check.\n"
  }
  output += """
    predicate IsASCII(s: string)
    { forall i :: 0 <= i < |s| ==> s[i] as int < 128 }

    predicate IsASCIIWithoutCR(s: string)
    { forall i :: 0 <= i < |s| ==> s[i] as int < 128 && s[i] as int != 13 }

    """ + TextDafnyPrelude.utf8Length
  if model.normalizes {
    let normalization = try UnicodeResources.normalization()
    let normalized = values.mapValues { dafnyTextLiteral(normalization.nfc($0)) }
    output += DafnyNormalizationPrelude.render(literals: normalized)
  }
  if model == .grapheme {
    var clustered: [String: [String]] = [:]
    for (spelling, value) in values { clustered[spelling] = try UnicodeResources.stableClusters(value).map(dafnyTextLiteral) }
    output += DafnySegmentationPrelude.render(literals: clustered)
    output += DafnySegmentationPrelude.clusterOperations
  }
  output += TextDafnyPrelude.concatString(normalizing: model.normalizes)
  let domain = model == .asciiNoCR ? "IsASCIIWithoutCR(s) && " : ""
  output += "\ntype SwiftText = s: string | \(domain)UTF8Length(s) <= 9223372036854775807 witness \"\"\n"
  output += model == .grapheme
    ? "type SwiftCharacter = s: SwiftText | IsCluster(s) witness \"a\"\n"
    : "type SwiftCharacter = SwiftText // Character source types are rejected outside grapheme.\n"
  output += "\npredicate TextSequenceContains(values: seq<SwiftText>, target: SwiftText)\n{\n"
  output += model.normalizes
    ? "  exists i: int :: 0 <= i < |values| && NFC(values[i]) == NFC(target)\n"
    : "  target in values\n"
  output += "}\n"
  output += "\n" + DafnyDescriptionPrelude.integer + DafnyDescriptionPrelude.boolean
  return output
}

enum TextDafnyPrelude {
  static let utf8Length = """
    function UTF8ScalarLength(c: char): int
      ensures 1 <= UTF8ScalarLength(c) <= 4
    {
      if c as int < 0x80 then 1
      else if c as int < 0x800 then 2
      else if c as int < 0x10000 then 3
      else 4
    }

    function UTF8Length(s: string): int
      ensures |s| <= UTF8Length(s) <= 4 * |s|
    {
      if |s| == 0 then 0 else UTF8ScalarLength(s[0]) + UTF8Length(s[1..])
    }

    lemma UTF8LengthAdditive(left: string, right: string)
      ensures UTF8Length(left + right) == UTF8Length(left) + UTF8Length(right)
    {
      if |left| == 0 {
        assert left + right == right;
      } else {
        assert (left + right)[1..] == left[1..] + right;
        UTF8LengthAdditive(left[1..], right);
      }
    }


    """

  static func concatString(normalizing: Bool) -> String {
    var output = "function ConcatString(left: string, right: string): string\n"
    output += "  ensures UTF8Length(ConcatString(left, right)) == UTF8Length(left) + UTF8Length(right)\n"
    output += "  ensures |ConcatString(left, right)| == |left| + |right|\n"
    output += "  ensures IsASCIIWithoutCR(left) && IsASCIIWithoutCR(right) ==> IsASCIIWithoutCR(ConcatString(left, right))\n"
    if normalizing { output += "  ensures NFC(ConcatString(left, right)) == NFC(NFC(left) + NFC(right))\n" }
    output += "{\n  UTF8LengthAdditive(left, right);\n"
    if normalizing { output += "  NFCConcatCongruence(left, right);\n" }
    output += "  left + right\n}\n\n"
    return output
  }
}

// Canonical normalization as Dafny sees it under the unicodeNFC profile: an opaque `NFC`
// whose postconditions are the properties of canonical equivalence and the normal form of every
// literal the module spells. Nothing here is proved by Dafny — it is the trusted summary the
// header names, computed by the toolchain's conformance-tested implementation — which is why
// each fact is stated as narrowly as the proofs need and no property is recursive: `IsNFC`
// marks normal forms so idempotence is two plain facts, and concatenation congruence rides on
// `ConcatString` through an axiom lemma the wrapper invokes.

enum DafnyNormalizationPrelude {
  static func render(literals: [String: String]) -> String {
    var output = "ghost predicate {:axiom} IsNFC(s: string)\n\n"
    output += "function {:axiom} NFC(s: string): string\n"
    output += "  ensures IsNFC(NFC(s))\n"
    output += "  ensures IsNFC(s) ==> NFC(s) == s\n"
    output += "  ensures (|NFC(s)| == 0) <==> (|s| == 0)\n"
    // ASCII text has no decompositions and no composing pairs, so it is its own normal form —
    // the fact that lets an interpolated integer's rendering compare as expected.
    output += "  ensures IsASCII(s) ==> NFC(s) == s\n"
    // Keys are Dafny spellings — ASCII, one per scalar sequence — sorted so the same module
    // always renders the same text.
    for spelling in literals.keys.sorted() {
      guard let normalFormSpelling = literals[spelling] else { continue }
      output += "  ensures s == \(spelling) ==> NFC(s) == \(normalFormSpelling)\n"
    }
    output += "\nlemma {:axiom} NFCConcatCongruence(left: string, right: string)\n"
    output += "  ensures NFC(left + right) == NFC(NFC(left) + NFC(right))\n\n"
    return output
  }
}

// Extended grapheme cluster segmentation as Dafny sees it under the grapheme profile: an opaque
// `Clusters` whose postconditions are the shape of any segmentation — clusters are non-empty and
// flatten back to the text — plus the clusters of every literal the module spells, computed by
// the toolchain's conformance-tested UAX #29 implementation and trusted, as the header says.
// Everything else is defined, not assumed: the count is the number of clusters, bounded by the
// scalar count through a proved lemma, and the affix predicates compare clusters by normal form,
// which is how Swift compares Characters.

enum DafnySegmentationPrelude {
  static func render(literals: [String: [String]]) -> String {
    var output = "function Flatten(clusters: seq<string>): string\n"
    output += "{\n  if |clusters| == 0 then \"\" else clusters[0] + Flatten(clusters[1..])\n}\n\n"
    output += "lemma FlattenLengthBound(clusters: seq<string>)\n"
    output += "  requires forall i :: 0 <= i < |clusters| ==> |clusters[i]| >= 1\n"
    output += "  ensures |Flatten(clusters)| >= |clusters|\n{\n}\n\n"
    output += "ghost predicate {:axiom} IsCluster(c: string)\n\n"
    output += "function {:axiom} Clusters(s: string): seq<string>\n"
    output += "  ensures (|s| == 0) <==> (Clusters(s) == [])\n"
    output +=
      "  ensures forall i :: 0 <= i < |Clusters(s)| ==> "
      + "|Clusters(s)[i]| >= 1 && IsCluster(Clusters(s)[i])\n"
    output += "  ensures Flatten(Clusters(s)) == s\n"
    output += "  ensures IsCluster(s) ==> Clusters(s) == [s]\n"
    for spelling in literals.keys.sorted() {
      guard let clusters = literals[spelling] else { continue }
      output += "  ensures s == \(spelling) ==> Clusters(s) == [\(clusters.joined(separator: ", "))]\n"
    }
    output += "\nfunction GraphemeCount(s: string): int\n"
    output += "  ensures 0 <= GraphemeCount(s) <= |s|\n"
    output += "{\n  FlattenLengthBound(Clusters(s));\n  |Clusters(s)|\n}\n\n"
    output += "predicate HasPrefix(s: string, p: string)\n{\n"
    output += "  |Clusters(p)| <= |Clusters(s)|\n"
    output += "  && forall i :: 0 <= i < |Clusters(p)| ==> NFC(Clusters(s)[i]) == NFC(Clusters(p)[i])\n"
    output += "}\n\n"
    output += "predicate HasSuffix(s: string, p: string)\n{\n"
    output += "  |Clusters(p)| <= |Clusters(s)|\n"
    output += "  && forall i :: 0 <= i < |Clusters(p)| ==>\n"
    output += "    NFC(Clusters(s)[|Clusters(s)| - |Clusters(p)| + i]) == NFC(Clusters(p)[i])\n"
    output += "}\n\n"
    return output
  }

  /// The cluster APIs, defined on `Clusters` plus two stability axioms: segmentation looks only
  /// behind, so cutting at a cluster boundary changes no other boundary — the prefix of the
  /// clusters is the clusters of the prefix, and likewise the suffix. A negative count is a
  /// precondition, as it is a trap in Swift; a larger one clamps, as Swift clamps. Membership is
  /// defined recursively with fuel, which Dafny evaluates on a literal; `ContainsInIff` proves its
  /// quantified reading for proof additions that reason about a parameter — kept as a lemma,
  /// because as a postcondition the quantifier made one side of a literal case unprovable.
  static let clusterOperations = """
    lemma {:axiom} ClustersOfPrefix(s: string, k: int)
      requires 0 <= k <= |Clusters(s)|
      ensures Clusters(Flatten(Clusters(s)[..k])) == Clusters(s)[..k]

    lemma {:axiom} ClustersOfSuffix(s: string, k: int)
      requires 0 <= k <= |Clusters(s)|
      ensures Clusters(Flatten(Clusters(s)[k..])) == Clusters(s)[k..]

    function MinInt(a: int, b: int): int
    {
      if a < b then a else b
    }

    function PrefixClusters(s: string, n: int): string
      requires 0 <= n
      ensures Clusters(PrefixClusters(s, n)) == Clusters(s)[..MinInt(n, |Clusters(s)|)]
    {
      ClustersOfPrefix(s, MinInt(n, |Clusters(s)|));
      Flatten(Clusters(s)[..MinInt(n, |Clusters(s)|)])
    }

    function DropFirstClusters(s: string, n: int): string
      requires 0 <= n
      ensures Clusters(DropFirstClusters(s, n)) == Clusters(s)[MinInt(n, |Clusters(s)|)..]
    {
      ClustersOfSuffix(s, MinInt(n, |Clusters(s)|));
      Flatten(Clusters(s)[MinInt(n, |Clusters(s)|)..])
    }

    function DropLastClusters(s: string, n: int): string
      requires 0 <= n
      ensures Clusters(DropLastClusters(s, n)) == Clusters(s)[..|Clusters(s)| - MinInt(n, |Clusters(s)|)]
    {
      ClustersOfPrefix(s, |Clusters(s)| - MinInt(n, |Clusters(s)|));
      Flatten(Clusters(s)[..|Clusters(s)| - MinInt(n, |Clusters(s)|)])
    }

    function FirstCluster(s: string): Option<string>
    {
      if |Clusters(s)| == 0 then None else Some(Clusters(s)[0])
    }

    function LastCluster(s: string): Option<string>
    {
      if |Clusters(s)| == 0 then None else Some(Clusters(s)[|Clusters(s)| - 1])
    }

    predicate {:fuel 10} ContainsIn(clusters: seq<string>, c: string)
      decreases |clusters|
    {
      |clusters| > 0 && (NFC(clusters[0]) == NFC(c) || ContainsIn(clusters[1..], c))
    }

    lemma ContainsInIff(clusters: seq<string>, c: string)
      ensures ContainsIn(clusters, c) <==> exists i :: 0 <= i < |clusters| && NFC(clusters[i]) == NFC(c)
    {
      if |clusters| > 0 { ContainsInIff(clusters[1..], c); }
    }

    predicate ContainsCluster(s: string, c: string)
    {
      ContainsIn(Clusters(s), c)
    }


    """
}

// The renderings interpolation needs, defined in Dafny rather than trusted: an integer's decimal
// text as Swift's `"\(n)"` spells it — a minus sign for negatives, no leading zeros, `"0"` for
// zero — and `true`/`false`. Both are proved to be ASCII, which is what lets every profile carry
// them: the ASCII-no-CR obligation follows from the digit range, and normalization leaves ASCII
// text unchanged. Fuel lets Dafny evaluate a literal's rendering to the width of an Int64.

enum DafnyDescriptionPrelude {
  static let integer = """
    predicate IsDecimalText(s: string)
    {
      forall i :: 0 <= i < |s| ==> s[i] as int == 45 || (48 <= s[i] as int <= 57)
    }

    function DigitChar(d: int): char
      requires 0 <= d < 10
      ensures 48 <= DigitChar(d) as int <= 57
    {
      ('0' as int + d) as char
    }

    function {:fuel 25} NatToString(n: int): string
      requires n >= 0
      decreases n
      ensures |NatToString(n)| >= 1 && IsDecimalText(NatToString(n)) && IsASCII(NatToString(n))
    {
      if n < 10 then [DigitChar(n)] else NatToString(n / 10) + [DigitChar(n % 10)]
    }

    function IntToString(n: int): string
      ensures |IntToString(n)| >= 1 && IsDecimalText(IntToString(n)) && IsASCII(IntToString(n))
    {
      if n < 0 then "-" + NatToString(-n) else NatToString(n)
    }


    """

  static let boolean = """
    function BoolToString(b: bool): string
      ensures IsASCII(BoolToString(b))
    {
      if b then "true" else "false"
    }


    """
}
