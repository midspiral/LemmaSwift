// Native Dafny generic parameter syntax, shared by every declaration shape that repeats a
// callable's signature. Keeping it separate prevents the function and companion-lemma headers
// from drifting as generic support grows.

import LemmaSwiftCompiler

enum DafnyGenericParameterList {
  static func render(
    _ parameters: [String],
    disallowing takenTypeNames: Set<String> = ["Option"],
    span: SourceSpan
  ) throws -> String {
    guard !parameters.isEmpty else { return "" }
    let names = try parameters.map { parameter -> String in
      guard
        let name = DafnyGenericParameterName.spelling(
          parameter,
          disallowing: takenTypeNames
        )
      else {
        throw DafnyBackendError.unrepresentableName(
          qualifiedName: parameter,
          span: span
        )
      }
      return name
    }
    return "<\(names.joined(separator: ", "))>"
  }
}

private enum DafnyGenericParameterName {
  // Pinned to the Dafny 4.11 reserved-word grammar. `arrayN` and `bvN` are handled separately
  // because they are token families rather than a finite list.
  private static let reservedWords: Set<String> = [
    "ORDINAL", "abstract", "allocated", "as", "assert", "assigned", "assume", "bool", "break",
    "by", "calc", "case", "char", "class", "codatatype", "colemma", "const", "constructor",
    "continue", "copredicate", "datatype", "decreases", "else", "ensures", "exists", "expect",
    "export", "extends",
    "false", "for", "forall", "fp32", "fp64", "fresh", "function", "ghost", "if", "imap",
    "import", "in", "include", "inductive", "int", "invariant", "is", "iset", "iterator",
    "label", "lemma", "map", "match", "method", "modifies", "modify", "module", "multiset",
    "nameonly", "nat", "new", "newtype", "nonincreases", "null", "object", "old", "opaque",
    "opened", "predicate", "print", "provides", "reads", "real", "refines", "replaceable",
    "replaces", "requires", "return", "returns", "reveal", "reveals", "seq", "set", "static",
    "string", "then", "this", "trait", "true", "twostate", "type", "unchanged", "var",
    "while", "witness", "yield", "yields",
  ]

  static func spelling(_ source: String, disallowing takenTypeNames: Set<String>) -> String? {
    guard let candidate = DafnyIdentifier.mangled(source), candidate == source,
      !candidate.hasPrefix("_"),
      !reservedWords.contains(candidate),
      !isArrayToken(candidate),
      !isBitVectorToken(candidate),
      !takenTypeNames.contains(candidate)
    else { return nil }
    return candidate
  }

  private static func isArrayToken(_ candidate: String) -> Bool {
    guard candidate.hasPrefix("array") else { return false }
    let suffix = candidate.dropFirst("array".count)
    guard !suffix.isEmpty else { return true }
    guard suffix.allSatisfy(\.isNumber), suffix.first != "0" else { return false }
    return suffix != "1"
  }

  private static func isBitVectorToken(_ candidate: String) -> Bool {
    guard candidate.hasPrefix("bv") else { return false }
    let suffix = candidate.dropFirst(2)
    guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else { return false }
    return suffix == "0" || suffix.first != "0"
  }
}
