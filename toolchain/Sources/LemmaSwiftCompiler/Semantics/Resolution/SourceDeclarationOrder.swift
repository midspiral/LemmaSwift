// Rejoins the resolver's separate type and callable passes into the declaration sequence a
// reader sees in Swift. Paths define the stable order between files; source positions define the
// authored order within each file.

extension SemanticResolverEngine {
  func sourceOrderedDeclarations(
    datatypes: [TypedDatatype],
    functions: [TypedFunction],
    sourceFiles: [TypedSourceFile]
  ) -> [TypedDeclaration] {
    let orderedFiles = sourceFiles.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
    let fileRanks = Dictionary(
      orderedFiles.enumerated().map { ($0.element.sourcePath, $0.offset) },
      uniquingKeysWith: { first, _ in first }
    )
    var declarations =
      datatypes.map(TypedDeclaration.datatype) + functions.map(TypedDeclaration.function)
    declarations.sort { left, right in
      let leftKey = declarationKey(left, fileRanks: fileRanks)
      let rightKey = declarationKey(right, fileRanks: fileRanks)
      if leftKey.fileRank != rightKey.fileRank { return leftKey.fileRank < rightKey.fileRank }
      if leftKey.file != rightKey.file { return leftKey.file < rightKey.file }
      if leftKey.start != rightKey.start { return leftKey.start < rightKey.start }
      if leftKey.end != rightKey.end { return leftKey.end < rightKey.end }
      if leftKey.kind != rightKey.kind { return leftKey.kind < rightKey.kind }
      return leftKey.symbolID < rightKey.symbolID
    }
    return declarations
  }

  private func declarationKey(
    _ declaration: TypedDeclaration,
    fileRanks: [String: Int]
  ) -> (fileRank: Int, file: String, start: Int, end: Int, kind: Int, symbolID: String) {
    let span: SourceSpan
    let kind: Int
    let symbolID: String
    switch declaration {
    case .datatype(let datatype):
      span = datatype.span
      kind = 0
      symbolID = datatype.symbolID
    case .function(let function):
      span = function.span
      kind = 1
      symbolID = function.symbolID
    }
    return (
      fileRank: fileRanks[span.file] ?? Int.max,
      file: span.file,
      start: span.start.utf8Offset,
      end: span.end.utf8Offset,
      kind: kind,
      symbolID: symbolID
    )
  }
}
