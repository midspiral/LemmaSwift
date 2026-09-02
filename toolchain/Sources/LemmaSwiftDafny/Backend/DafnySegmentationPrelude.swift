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
    output += "function {:axiom} Clusters(s: string): seq<string>\n"
    output += "  ensures (|s| == 0) <==> (Clusters(s) == [])\n"
    output += "  ensures forall i :: 0 <= i < |Clusters(s)| ==> |Clusters(s)[i]| >= 1\n"
    output += "  ensures Flatten(Clusters(s)) == s\n"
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
}
