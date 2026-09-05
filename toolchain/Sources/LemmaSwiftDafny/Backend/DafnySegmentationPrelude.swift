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
