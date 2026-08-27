/// One name in scope. The span is the declaration site, so a diagnostic about a later use
/// can still point at where the name came from.
struct LocalBinding: Sendable {
  let type: SemanticType
  let isMutable: Bool
  let span: SourceSpan
}

/// The lexical scope shared by declaration, statement, and expression resolution.
/// `permitsResult` and `inContract` separate contract-only syntax such as `\result` and `==>`
/// from executable body syntax.
struct ExpressionContext: Sendable {
  var bindings: [String: LocalBinding]
  let returnType: SemanticType
  let permitsResult: Bool
  /// True while resolving a specification — a contract clause or a loop invariant. Quantifiers
  /// are allowed here and nowhere else.
  var inContract: Bool
  /// Declaration-wide LemmaScript-style refinements, consulted when their local binding appears.
  var integerRefinements: [String: IntegerVerificationType] = [:]
  /// Generic names are declaration-scoped, so local type annotations resolve them through the
  /// current function context instead of a module-global nominal table.
  var genericParameters: Set<String> = []
  /// Identifies the callable whose Raw parent chain defines lexical declaration lookup.
  var callableSymbolID: String
}
