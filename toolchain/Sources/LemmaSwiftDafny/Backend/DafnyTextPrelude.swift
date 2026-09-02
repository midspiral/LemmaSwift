// The Dafny text support of the utf8Bytes profile. Text is Dafny's own `string` — a sequence
// of Unicode scalars, which is exactly the domain of a Swift `String` — so nothing here defines
// validity. What it defines is the byte count Swift's `s.utf8.count` reports, and the one fact
// about it that raw sequence `+` does not give Dafny for free: additivity across concatenation.
// The adversarial fixtures in the end-to-end tests pin this model against Swift's own runtime.

enum DafnyTextPrelude {
  static func render(_ requirements: DafnyPreludeRequirements) -> String {
    var output = ""
    if requirements.needsIntegerDescription || requirements.needsCanonicalNormalization {
      output += "predicate IsASCII(s: string)\n{\n  forall i :: 0 <= i < |s| ==> s[i] as int < 128\n}\n\n"
    }
    if requirements.needsIntegerDescription { output += DafnyDescriptionPrelude.integer }
    if requirements.needsBooleanDescription { output += DafnyDescriptionPrelude.boolean }
    if requirements.needsUTF8Length { output += utf8Length }
    if requirements.needsCanonicalNormalization {
      output += DafnyNormalizationPrelude.render(literals: requirements.normalizedLiterals)
    }
    if requirements.needsSegmentation {
      output += DafnySegmentationPrelude.render(literals: requirements.clusteredLiterals)
    }
    if requirements.needsClusterOperations { output += DafnySegmentationPrelude.clusterOperations }
    if requirements.needsScalarTextConcat {
      output += concatString(
        checked: requirements.scalarTextConcatIsChecked,
        normalizing: requirements.needsCanonicalNormalization)
    }
    return output
  }

  /// RFC 3629: one to four bytes by the scalar's magnitude. The length is total, and bounded
  /// below by the scalar count, which is what lets one `Int` bound on bytes cover `|s|` too.
  private static let utf8Length = """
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

  /// Concatenation is sequence `+`, wrapped so every use carries the additivity lemma — Dafny
  /// does not unfold a recursive length across `+` on its own. Under `swiftChecked` the
  /// precondition is Swift's own trap condition: the combined byte count must fit `Int`. A
  /// normalizing profile also hands every join the congruence of canonical equivalence.
  private static func concatString(checked: Bool, normalizing: Bool) -> String {
    var output = "function ConcatString(left: string, right: string): string\n"
    if checked {
      output += "  requires InInt64(UTF8Length(left) + UTF8Length(right))\n"
    }
    output +=
      "  ensures UTF8Length(ConcatString(left, right)) == UTF8Length(left) + UTF8Length(right)\n"
    output += "  ensures |ConcatString(left, right)| == |left| + |right|\n"
    if normalizing {
      output += "  ensures NFC(ConcatString(left, right)) == NFC(NFC(left) + NFC(right))\n"
    }
    output += "{\n  UTF8LengthAdditive(left, right);\n"
    if normalizing { output += "  NFCConcatCongruence(left, right);\n" }
    output += "  left + right\n}\n\n"
    return output
  }
}
