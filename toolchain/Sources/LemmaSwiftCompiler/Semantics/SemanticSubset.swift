// The slice of Swift the semantic resolver accepts, published so tools and tests can
// describe the supported surface without reaching into the resolver's internals.
// Purely declarative: the resolver's own type rules live in Resolution/SemanticTypeResolver.

public enum SemanticSupport {
  public static let milestone = "M2"

  public static let initiallySupportedScalarTypes: Set<String> = [
    "Bool",
    "Int",
    "UInt8",
  ]

  public static let initiallySupportedSequenceTypes: Set<String> = ["Array"]
}
