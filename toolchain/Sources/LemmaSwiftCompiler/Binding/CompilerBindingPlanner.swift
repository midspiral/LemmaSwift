/// Builds the first implementation slice of compiler-assisted binding: an
/// immutable list of semantic questions that a SourceKit/swiftc producer can
/// answer later. Keeping this layer pure makes the CLI deterministic and keeps
/// existing verification behavior unchanged.
public struct CompilerBindingPlanner: Sendable {
  public init() {}

  public func plan(rawBundle: RawExtractionBundle) -> CompilerBindingPlan {
    var builder = CompilerBindingPlanBuilder()
    for file in rawBundle.files.sorted(by: sourceFilePrecedes) {
      builder.recordInput(file)
      builder.recordFileLevelQueries(file)
      for declaration in file.declarations.sorted(by: declarationPrecedes) {
        builder.recordDeclaration(declaration)
      }
    }
    return builder.makePlan()
  }
}

struct CompilerBindingPlanBuilder {
  private var inputs: [CompilerBindingInput] = []
  private var diagnostics: [CompilerDiagnostic] = []
  private var querySeeds: [CompilerBindingQuerySeed] = []
  private var seenQueryKeys: Set<String> = []

  mutating func recordInput(_ file: RawSourceFile) {
    diagnostics.append(contentsOf: file.diagnostics)
    inputs.append(
      CompilerBindingInput(
        moduleName: file.moduleName,
        sourcePath: file.sourcePath,
        sourceHash: file.sourceHash,
        imports: file.imports.map(\.path).sorted(),
        hasPotentialDeclarationMacros: file.hasPotentialDeclarationMacros
      )
    )
  }

  mutating func recordFileLevelQueries(_ file: RawSourceFile) {
    for importedModule in file.imports {
      recordQuery(
        kind: .cursorInfo,
        reason: .importIdentity,
        span: importedModule.span,
        writtenName: importedModule.path,
        context: nil
      )
    }

    guard file.hasPotentialDeclarationMacros else { return }
    recordQuery(
      kind: .macroExpansion,
      reason: .macroExpansion,
      span: startOfFileSpan(file.sourcePath),
      writtenName: nil,
      context: nil
    )
  }

  mutating func recordQuery(
    kind: CompilerBindingQueryKind,
    reason: CompilerBindingQueryReason,
    span: SourceSpan,
    writtenName: String?,
    context: CompilerBindingContext?
  ) {
    let seed = CompilerBindingQuerySeed(
      kind: kind,
      reason: reason,
      sourcePath: span.file,
      span: span,
      writtenName: writtenName,
      context: context
    )
    guard seenQueryKeys.insert(seed.key).inserted else { return }
    querySeeds.append(seed)
  }

  func makePlan() -> CompilerBindingPlan {
    let queries = querySeeds.sorted(by: querySeedPrecedes).enumerated().map { index, seed in
      seed.query(id: stableID(for: index + 1))
    }
    return CompilerBindingPlan(
      producer: CompilerBindingProducer(
        rawIRSchemaVersion: RawSourceFile.schemaVersion,
        sourceCount: inputs.count
      ),
      inputs: inputs.sorted(by: inputPrecedes),
      queries: queries,
      diagnostics: diagnostics.sortedForDeterminism(),
      summary: CompilerBindingSummary(
        inputCount: inputs.count,
        queryCount: queries.count,
        queriesByKind: counted(queries.map { $0.kind.rawValue }),
        queriesByReason: counted(queries.map { $0.reason.rawValue })
      )
    )
  }
}

private struct CompilerBindingQuerySeed {
  let kind: CompilerBindingQueryKind
  let reason: CompilerBindingQueryReason
  let sourcePath: String
  let span: SourceSpan
  let writtenName: String?
  let context: CompilerBindingContext?

  var key: String {
    [
      kind.rawValue,
      reason.rawValue,
      sourcePath,
      String(span.start.utf8Offset),
      String(span.end.utf8Offset),
      writtenName ?? "",
      context?.declarationSymbolID ?? "",
    ].joined(separator: "\u{1F}")
  }

  func query(id: String) -> CompilerBindingQuery {
    CompilerBindingQuery(
      id: id,
      kind: kind,
      reason: reason,
      sourcePath: sourcePath,
      span: span,
      writtenName: writtenName,
      context: context
    )
  }
}

func sourceFilePrecedes(_ left: RawSourceFile, _ right: RawSourceFile) -> Bool {
  left.sourcePath < right.sourcePath
}

func declarationPrecedes(_ left: RawDeclaration, _ right: RawDeclaration) -> Bool {
  if left.span.file != right.span.file { return left.span.file < right.span.file }
  if left.span.start.utf8Offset != right.span.start.utf8Offset {
    return left.span.start.utf8Offset < right.span.start.utf8Offset
  }
  return left.symbolID < right.symbolID
}

func startOfFileSpan(_ path: String) -> SourceSpan {
  let start = SourcePosition(utf8Offset: 0, line: 1, column: 1)
  return SourceSpan(file: path, start: start, end: start)
}

private func querySeedPrecedes(
  _ left: CompilerBindingQuerySeed, _ right: CompilerBindingQuerySeed
) -> Bool {
  if left.sourcePath != right.sourcePath { return left.sourcePath < right.sourcePath }
  if left.span.start.utf8Offset != right.span.start.utf8Offset {
    return left.span.start.utf8Offset < right.span.start.utf8Offset
  }
  if left.span.end.utf8Offset != right.span.end.utf8Offset {
    return left.span.end.utf8Offset < right.span.end.utf8Offset
  }
  if left.kind.rawValue != right.kind.rawValue { return left.kind.rawValue < right.kind.rawValue }
  if left.reason.rawValue != right.reason.rawValue {
    return left.reason.rawValue < right.reason.rawValue
  }
  if (left.writtenName ?? "") != (right.writtenName ?? "") {
    return (left.writtenName ?? "") < (right.writtenName ?? "")
  }
  return (left.context?.declarationSymbolID ?? "") < (right.context?.declarationSymbolID ?? "")
}

private func inputPrecedes(_ left: CompilerBindingInput, _ right: CompilerBindingInput) -> Bool {
  left.sourcePath < right.sourcePath
}

private func stableID(for ordinal: Int) -> String {
  let digits = String(ordinal)
  let padding = String(repeating: "0", count: max(0, 4 - digits.count))
  return "binding-query-\(padding)\(digits)"
}

private func counted(_ values: [String]) -> [String: Int] {
  var counts: [String: Int] = [:]
  for value in values {
    counts[value, default: 0] += 1
  }
  return counts
}
