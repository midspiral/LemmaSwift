/// A selected declaration that survived predeclaration, paired with the file it came from
/// so body, contract, and backend lowering share one resolved declaration boundary.
struct ResolvedFunctionSignature: Sendable {
  let file: RawSourceFile
  let declaration: RawDeclaration
  let genericParameters: [String]
  let parameters: [TypedParameter]
  let returnType: SemanticType
  let returnIntegerType: IntegerVerificationType?
  let integerRefinements: [String: RawTypeRefinement]
}
