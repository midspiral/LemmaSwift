public enum DiagnosticSeverity: String, Codable, Equatable, Sendable {
  case error
  case warning
  case note
}

public struct CompilerDiagnostic: Codable, Equatable, Sendable {
  public let severity: DiagnosticSeverity
  public let code: String
  public let message: String
  public let span: SourceSpan?

  public init(
    severity: DiagnosticSeverity,
    code: String,
    message: String,
    span: SourceSpan? = nil
  ) {
    self.severity = severity
    self.code = code
    self.message = message
    self.span = span
  }
}

// MARK: - Deterministic ordering

extension Array where Element == CompilerDiagnostic {
  /// Diagnostics are appended in whatever order a pipeline stage discovers them, so
  /// every stage sorts before publishing its result. The comparator is total — it falls
  /// through to `message` — so the output is stable no matter how the sort breaks ties.
  ///
  /// The frontend deliberately does NOT use this: it orders by UTF-8 offset with an
  /// `Int.max` sentinel for span-less diagnostics, which is a different contract.
  func sortedForDeterminism() -> [CompilerDiagnostic] {
    sorted { left, right in
      let leftFile = left.span?.file ?? ""
      let rightFile = right.span?.file ?? ""
      if leftFile != rightFile { return leftFile < rightFile }
      let leftOffset = left.span?.start.utf8Offset ?? -1
      let rightOffset = right.span?.start.utf8Offset ?? -1
      if leftOffset != rightOffset { return leftOffset < rightOffset }
      if left.code != right.code { return left.code < right.code }
      return left.message < right.message
    }
  }
}
